#!/usr/bin/env python3
"""Read the complete proposed Git index. Report only categories and quoted paths."""
import html
import json
import os
import posixpath
import re
import subprocess
import sys
import tempfile
from urllib.parse import unquote

ENV = dict(os.environ, GIT_OPTIONAL_LOCKS="0", GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1")
GIT = ["git", "-c", "core.fsmonitor=false"]
INTERNAL = {
    "docs/chat_refactor_report.md", "docs/development_log.md",
    "docs/release/app_store_submission.md",
}
CREDENTIAL = re.compile(
    r"-----BEGIN (?:[A-Z0-9 ]*PRIVATE KEY|(?:TRUSTED )?CERTIFICATE)-----"
    r"|(?<![\w-])(?:sk-[\w-]{20,}|gh[pousr]_\w{24,}|github_pat_\w{30,}|"
    r"AKIA[A-Z0-9]{16}|ASIA[A-Z0-9]{16}|AIza[\w-]{35}|xox[baprs]-[\w-]{15,})"
    r"|(?i:\bBearer\s+[a-z0-9._~+/=-]{20,}|https?://[^/\s:@]+:[^/\s@]+@)"
    r"""|(?i:\b(?:[\w-]+[_-])?(?:api[_-]?key|(?:access[_-]?|refresh[_-]?)?token|"""
    r"""password|client[_-]?secret|secret)["']?\s*[:=]\s*["'][a-z0-9_./+=~-]{8,}["'])"""
)
PLAIN_SECRET = re.compile(r"""^\s*(?:export\s+)?(?:[\w-]+[_-])?(?:api[_-]?key|password|token|secret)\s*[:=]\s*[a-z0-9_./+=~-]{8,}\s*$""", re.I | re.M)
LOCAL = re.compile(r"(?<![\w:/])(?:/(?:users|home|volumes|private/var/folders)/|[a-z]:/+users/)"
                   r"|file:/+/(?:users|home|volumes|private/var/folders)/", re.I)
LINK = re.compile(r"""(?:\]\(\s*|^\s*\[[^\]\n]+\]:\s*|\b(?:href|src)\s*=\s*["']?)(?:<([^>\n]+)>|([^\s)"'<>]+))""",
                  re.I | re.M)
PRIVATE = re.compile(r"""(?:^|[/\s="'(:>])private(?:[/;"')<#?]|$)""", re.I)
BUILD = (".pbxproj", ".xcconfig", ".xcscheme", ".xcworkspacedata", ".plist", ".sh", ".entitlements", ".xcfilelist", ".bash", ".zsh")


def git(*args, cwd=None):
    return subprocess.check_output(GIT + list(args), cwd=cwd, env=ENV, stderr=subprocess.DEVNULL)


def path_risks(path):
    parts = path.split("/")
    name = parts[-1]
    if "private" in parts:
        yield "private"
    if path in INTERNAL or (path.startswith("docs/validation/") and path != "docs/validation/readme.md") or (
        set(parts) & {"design", "reports", "tasks", "internal", "management", "appstore", "localonly", "archive", ".codex", ".claude", ".cursor"}
        or re.search(r"(?:^|[-_])(?:tasks?|reports?|worklog|todo|plan|migration|内部报告|任务报告|工作记录|开发计划)\.md$", name)
        or name.endswith((".fig", ".sketch", ".psd", ".ai"))
    ):
        yield "internal"
    if set(parts) & {".build", "build", "deriveddata", "xcuserdata", ".swiftpm", ".xcodebuildmcp",
                     "__pycache__", "node_modules", ".ds_store"} or any(
        part.endswith((".xcarchive", ".xcresult", ".dsym", ".app")) for part in parts
    ) or name.endswith((".ipa", ".log", ".xcuserstate", ".pyc", ".o", ".dmg", ".zip", ".tar.gz")):
        yield "artifact"
    if (name.startswith(".env") and name != ".env.example") or name in {
        ".netrc", ".npmrc", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", "speech-api-key"
    } or name.endswith((".p12", ".pfx", ".p8", ".pem", ".cer", ".crt", ".der", ".key", ".jks",
                         ".keystore", ".mobileprovision", ".provisionprofile", ".keychain-db")) or re.search(
        r"(?:^|[_.-])(?:secrets?|credentials?|api[-_]?keys?|tokens?|passwords?)(?:$|[_.-])", name
    ):
        yield "credential-file"
    if set(parts) & {"chats", "chatlogs", "characters", "personas", "backups", "user-data", "userdata",
                     "聊天记录", "角色卡"} or name.endswith((".jsonl", ".sqlite", ".sqlite3", ".db", ".charx", ".ptbackup")) or (
        name in {"state.json", "composerdrafts.json", "settings.json", "plugins-index.json"}
        or re.search(r"(?:chat|conversation|character|聊天|角色卡).*\.(?:json|txt|png|csv)$", name)
    ):
        yield "personal-data"


def content_risks(path, data):
    if re.search(rb"(?:tEXt|zTXt|iTXt)(?:chara|ccv3)\0", data, re.I) or re.search(
        rb'"spec"\s*:\s*"chara_card_v[23]"', data
    ) and path.endswith(".json"):
        yield "personal-data"
    encoding = "utf-16" if data.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8"
    text = data.decode(encoding, "replace")
    # The invalid-URL fixture must exercise rejection of embedded credentials.
    if path == "tests/tavernpockettests/compatibilitytests.swift":
        text = re.sub(r"https:/" r"/[a-z]+:password@example[.]invalid/script[.]js", "", text)
    if CREDENTIAL.search(text) or PLAIN_SECRET.search(text):
        yield "credential"
    normalized = text.replace("\\/", "/").replace("\\", "/")
    if LOCAL.search(normalized):
        yield "local-path"
    if path.endswith((".md", ".markdown", ".mdx")):
        for link in LINK.finditer(normalized):
            target = unquote(html.unescape(link[1] or link[2])).replace("\\", "/")
            if PRIVATE.search(target) or LOCAL.search(target) or target.lower().startswith("file:"):
                yield "private-link"
                break
    if path.endswith(BUILD) or posixpath.basename(path) in {"package.swift", "makefile", "project.yml"}:
        if PRIVATE.search(unquote(normalized)):
            yield "private-dependency"


def blobs(entries):
    with subprocess.Popen(GIT + ["cat-file", "--batch"], env=ENV, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
        for path, (mode, oid) in entries.items():
            if mode not in (b"100644", b"100755", b"120000"):
                continue
            proc.stdin.write(oid + b"\n")
            proc.stdin.flush()
            actual, kind, size = proc.stdout.readline().split()
            if actual != oid or kind != b"blob":
                raise ValueError()
            data = proc.stdout.read(int(size))
            if len(data) != int(size) or proc.stdout.read(1) != b"\n":
                raise ValueError()
            yield path, mode, data
        proc.stdin.close()
        if proc.wait():
            raise ValueError()


def main():
    root = os.fsdecode(git("rev-parse", "--show-toplevel")[:-1])
    if os.path.basename(root).casefold() == "private" or not os.path.samefile(root, "."):
        print("public-root-required .", file=sys.stderr)
        return 2
    ENV["GIT_DIR"] = os.fsdecode(git("rev-parse", "--absolute-git-dir")[:-1])
    if ENV.get("GIT_INDEX_FILE"):
        ENV["GIT_INDEX_FILE"] = os.path.abspath(ENV["GIT_INDEX_FILE"])
    entries, risks = {}, set()
    for record in git("ls-files", "--stage", "-z").split(b"\0"):
        if not record:
            continue
        header, raw = record.split(b"\t", 1)
        mode, oid, stage = header.split()
        path = os.fsdecode(raw)
        if stage != b"0":
            risks.add(("conflict", path))
        elif mode == b"160000":
            risks.add(("gitlink", path))
        elif mode not in (b"100644", b"100755", b"120000"):
            risks.add(("unsupported-mode", path))
        entries[path] = (mode, oid)
        for risk in path_risks(path.casefold().replace("\\", "/")):
            risks.add((risk, path))

    # Let Git evaluate both live and staged ignore rules, including nested files.
    ignored = ("ls-files", "-z", "--cached", "--ignored", "--exclude-standard")
    with tempfile.TemporaryDirectory() as temp:
        for path, mode, data in blobs(entries):
            if mode == b"120000":
                target = os.fsdecode(data)
                dest = posixpath.normpath(posixpath.join(posixpath.dirname(path), target))
                if (target.startswith("/") or "\\" in target or "private" in target.casefold().split("/")
                        or entries.get(dest, (None,))[0] not in (b"100644", b"100755")):
                    risks.add(("unsafe-symlink", path))
                continue
            if posixpath.basename(path) == ".gitignore":
                if ".." in path.split("/") or path.startswith("/"):
                    raise ValueError()
                dest = os.path.join(temp, path)
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                with open(dest, "xb") as rules:
                    rules.write(data)
            for risk in content_risks(path.casefold(), data):
                risks.add((risk, path))
        for directory in (root, temp):
            for raw in git("--work-tree=" + directory, *ignored, cwd=directory).split(b"\0"):
                if raw:
                    risks.add(("ignored", os.fsdecode(raw)))
    for category, path in sorted(risks):
        print(category, json.dumps(path), file=sys.stderr)
    return int(bool(risks))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.SubprocessError):
        print("index-read-error .", file=sys.stderr)
        sys.exit(2)
