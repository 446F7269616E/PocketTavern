import Foundation

struct PluginAdapter {
    func canImport(data: Data, fileName: String) -> Bool {
        #if POCKET_TAVERN_APP_STORE
        guard URL(fileURLWithPath: fileName).pathExtension.lowercased() == "json",
              let raw = try? JSONValue.decode(data: data) else { return false }
        return !regexRules(from: raw).isEmpty
        #else
        if URL(fileURLWithPath: fileName).pathExtension.lowercased() == "js" { return true }
        guard let raw = try? JSONValue.decode(data: data) else { return false }
        return !scripts(from: raw).isEmpty || !regexRules(from: raw).isEmpty
        #endif
    }

    func importData(_ data: Data, fileName: String) throws -> InstalledPlugin {
        let name = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        #if POCKET_TAVERN_APP_STORE
        guard URL(fileURLWithPath: fileName).pathExtension.lowercased() == "json" else {
            throw PluginError.unsupported(String(localized: "请选择正则 JSON 文件。"))
        }
        let raw = try JSONValue.decode(data: data)
        let rules = regexRules(from: raw)
        guard !rules.isEmpty else { throw PluginError.unsupported(String(localized: "此 JSON 没有可导入的正则规则。")) }
        return InstalledPlugin(name: raw["scriptName"]?.stringValue ?? raw["name"]?.stringValue ?? name,
                               compatibility: .nativeData, issues: regexIssues(rules), regexRules: rules)
        #else
        if URL(fileURLWithPath: fileName).pathExtension.lowercased() == "js" {
            guard let source = String(data: data, encoding: .utf8) else { throw PluginError.unsupported(String(localized: "脚本不是 UTF-8 文本。")) }
            let script = TavernScript(id: UUID().uuidString, name: name, content: source, enabled: true, info: String(localized: "导入的 JavaScript 脚本"), scope: .global, raw: .string(source))
            // A loose standard-extension module has no browser base directory.
            // Route its known SillyTavern imports through the same native module
            // adapter as ZIP plugins; CDN module scripts remain WebKit scripts.
            let nativeImport = source.range(of: #"\bfrom\s*['\"](?:\.\./)+(?:[^'\"]*/)?(?:script|extensions|utils|SlashCommandParser|SlashCommand|SlashCommandArgument|SlashCommandEnumValue)\.js['\"]"#, options: .regularExpression) != nil
            if nativeImport {
                do {
                    let module = try NativeExtensionTranspiler().transpile(files: ["index.js": data], entry: "index.js")
                    let blocked = ScriptCapabilityScanner.blockedFeatures(in: module)
                    guard blocked.isEmpty else { throw PluginError.unsupported(String(localized: "未开放：\(blocked.joined(separator: "、"))")) }
                    return InstalledPlugin(name: name, compatibility: .nativeExtension,
                                           issues: [String(localized: "标准 SillyTavern 模块已转为本机数据扩展；使用同步事件和数据接口。")], moduleSource: module)
                } catch {
                    return InstalledPlugin(name: name, compatibility: .downloadOnly,
                                           issues: [error.localizedDescription], scripts: [script])
                }
            }
            let issues = scriptIssues([script])
            return InstalledPlugin(name: name, compatibility: .nativeData, issues: issues, scripts: [script])
        }
        let raw = try JSONValue.decode(data: data)
        let importedScripts = scripts(from: raw)
        let rules = regexRules(from: raw)
        guard !importedScripts.isEmpty || !rules.isEmpty else {
            throw PluginError.unsupported(String(localized: "此 JSON 没有可导入的脚本或正则规则。"))
        }
        let issues = scriptIssues(importedScripts) + regexIssues(rules)
        return InstalledPlugin(name: raw["name"]?.stringValue ?? raw["scriptName"]?.stringValue ?? name,
                               compatibility: .nativeData, issues: issues, scripts: importedScripts, regexRules: rules)
        #endif
    }

    func adapt(snapshot: PluginSnapshot, allowsNativeModule: Bool = true) throws -> InstalledPlugin {
        guard let data = snapshot.files["manifest.json"],
              let raw = try? JSONValue.decode(data: data), raw.objectValue != nil,
              raw["display_name"]?.stringValue != nil, raw["js"]?.stringValue != nil else { throw PluginError.invalidManifest }
        let manifest = PluginManifest(raw: raw)
        var scripts: [TavernScript] = []
        var rules: [PluginRegexRule] = []
        for path in snapshot.files.keys.sorted() where path.lowercased().hasSuffix(".json") && path != "manifest.json" {
            guard let data = snapshot.files[path], let json = try? JSONValue.decode(data: data) else { continue }
            // Only recognize native data shapes, never execute a bundle to extract them.
            scripts += self.scripts(from: json)
            rules += regexRules(from: json)
        }
        let dataCompatibility: PluginCompatibility = scripts.isEmpty && rules.isEmpty ? .downloadOnly : .nativeData
        var plugin = InstalledPlugin(name: manifest.name, manifest: manifest, repositoryURL: snapshot.repositoryURL,
                                     revision: snapshot.revision, versionReference: snapshot.versionReference,
                                     compatibility: dataCompatibility, issues: snapshot.notices,
                                     scripts: uniqueScripts(scripts), regexRules: uniqueRules(rules))
        guard allowsNativeModule else { return plugin }
        if !manifest.requires.isEmpty { plugin.issues.append(String(localized: "需要 Extras 服务模块：\(manifest.requires.joined(separator: "、"))")) }
        if !manifest.dependencies.isEmpty { plugin.issues.append(String(localized: "需要上游扩展依赖：\(manifest.dependencies.joined(separator: "、"))")) }
        if raw["generate_interceptor"] != nil { plugin.issues.append(String(localized: "尚未适配 generate_interceptor 提示词拦截器。")) }
        guard manifest.requires.isEmpty, manifest.dependencies.isEmpty, raw["generate_interceptor"] == nil else { return plugin }
        do {
            let module = try NativeExtensionTranspiler().transpile(files: snapshot.files, entry: manifest.javascript ?? "")
            // Lifecycle activate must be explicitly invoked by the native bridge.
            let hooks = raw["hooks"]?.prettyPrintedString() ?? "{}"
            let source = module + "\n__tpSetHooks(\(hooks));"
            let blocked = ScriptCapabilityScanner.blockedFeatures(in: module)
            guard blocked.isEmpty else { throw PluginError.unsupported(String(localized: "未开放：\(blocked.joined(separator: "、"))")) }
            if manifest.stylesheet != nil { plugin.issues.append(String(localized: "CSS 文件已保存；原生界面不加载浏览器样式。")) }
            plugin.compatibility = .nativeExtension
            plugin.moduleSource = source
        } catch {
            plugin.issues.append(error.localizedDescription)
        }
        return plugin
    }

    func scripts(from raw: JSONValue) -> [TavernScript] {
        func isScriptNode(_ value: JSONValue, needsID: Bool = false) -> Bool {
            if ["script", "folder"].contains(value["type"]?.stringValue ?? "") { return true }
            return value["content"]?.stringValue != nil && (value["name"] != nil || needsID && value["id"] != nil)
        }
        let nodes: [JSONValue]
        if let array = raw.arrayValue { nodes = array }
        else if isScriptNode(raw, needsID: true) { nodes = [raw] }
        else {
            let containers: [([String], Bool)] = [
                (["scripts"], true), (["tavern_helper", "scripts"], false),
                (["extensions", "tavern_helper", "scripts"], false),
                (["extensions", "TavernHelper_scripts"], false)
            ]
            guard let found = containers.lazy.compactMap({ path, requiresNode -> [JSONValue]? in
                guard let children = raw.value(at: path)?.arrayValue,
                      !requiresNode || children.contains(where: { isScriptNode($0) }) else { return nil }
                return children
            }).first else { return [] }
            nodes = found
        }
        return TavernScript.flattened(from: nodes, scope: .global)
    }

    func regexRules(from raw: JSONValue) -> [PluginRegexRule] {
        let values: [JSONValue]
        if raw["findRegex"]?.stringValue != nil { values = [raw] }
        else if let array = raw.arrayValue { values = array }
        else { values = raw["regex_scripts"]?.arrayValue ?? raw["regex"]?.arrayValue ?? [] }
        return values.compactMap { node in
            guard node["findRegex"]?.stringValue != nil, node["replaceString"]?.stringValue != nil else { return nil }
            return PluginRegexRule(id: node["id"]?.stringValue ?? UUID().uuidString, raw: node)
        }
    }

    private func scriptIssues(_ scripts: [TavernScript]) -> [String] {
        // Browser scripts use WebKit. JavaScriptCore's finite extension scanner
        // must not reject DOM, CSS, timers or browser modules in this path.
        []
    }

    private func regexIssues(_ rules: [PluginRegexRule]) -> [String] {
        rules.compactMap { rule in
            if rule.raw["substituteRegex"]?.intValue ?? 0 != 0 || (rule.raw["replaceString"]?.stringValue ?? "").range(of: #"\{\{(?!match\}\})"#, options: .regularExpression) != nil {
                return String(localized: "\(rule.name)：支持 {{match}} 与已知角色/用户数据宏；执行宏和第三方注册宏尚未适配，无法解析的查找宏会跳过该规则。")
            }
            return nil
        }
    }

    private func uniqueScripts(_ scripts: [TavernScript]) -> [TavernScript] {
        var seen: Set<String> = []
        return scripts.filter { seen.insert($0.id).inserted }
    }

    private func uniqueRules(_ rules: [PluginRegexRule]) -> [PluginRegexRule] {
        var seen: Set<String> = []
        return rules.filter { seen.insert($0.id).inserted }
    }
}

/// A deliberately finite ES-module translation, rejecting imports outside its documented bridge.
/// Declarations are identified lexically so comments and quoted code never become module imports.
private struct NativeExtensionTranspiler {
    private let nativeNames: Set<String> = [
        "getContext", "extension_settings", "eventSource", "event_types", "saveSettingsDebounced", "saveMetadata",
        "executeSlashCommands", "executeSlashCommandsWithOptions", "registerSlashCommand", "SlashCommandParser",
        "SlashCommand", "SlashCommandArgument", "SlashCommandNamedArgument", "SlashCommandEnumValue", "ARGUMENT_TYPE",
        "isTrueBoolean", "isFalseBoolean", "substituteParams", "name1", "name2", "chat", "chat_metadata", "this_chid"
    ]

    func transpile(files: [String: Data], entry: String) throws -> String {
        guard GitHubPluginDownloader.isSafeRelativePath(entry) else { throw PluginError.missingFile(entry) }
        var modules: [String: String] = [:]
        var visiting: Set<String> = []
        func visit(_ path: String) throws {
            if modules[path] != nil || visiting.contains(path) { return }
            guard let data = files[path], let source = String(data: data, encoding: .utf8) else { throw PluginError.missingFile(path) }
            let extraBlocked: [(String, String)] = [
                (#"\bjQuery\b|\$\s*\("#, String(localized: "jQuery / 浏览器界面")),
                (#"\bwindow\s*\.|\bnavigator\s*\.|\blocation\s*\."#, String(localized: "浏览器全局对象")),
                (#"\bsetTimeout\s*\(|\bsetInterval\s*\("#, String(localized: "后台定时器")),
                (#"\bWebSocket\b|\bWorker\b|\bHTMLElement\b"#, String(localized: "浏览器后台 / 元素 API")),
                (#"\bimport\s*\(|\bimport\s*\.\s*meta"#, String(localized: "动态 ES 模块"))
            ]
            for (pattern, reason) in extraBlocked where source.range(of: pattern, options: .regularExpression) != nil {
                throw PluginError.unsupported(String(localized: "\(path) 需要 \(reason)。"))
            }
            visiting.insert(path)
            var edits: [(NSRange, String)] = []
            var exports: [String] = []
            let full = source as NSString
            for declaration in ModuleLexicalScanner.declarations(in: source) {
                let tail = full.substring(from: declaration.offset)
                if declaration.keyword == "import" {
                    let match = try match(#"^import\s+(?:(.*?)\s+from\s+)?(['"])([^'"]+)\2\s*;?"#, in: tail)
                    guard let match else { throw PluginError.unsupported(String(localized: "\(path)：不支持此 import 语法。")) }
                    let text = tail as NSString
                    let specifier = text.substring(with: match.range(at: 3))
                    let binding = match.range(at: 1).location == NSNotFound ? "" : text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let localPath = try? resolve(specifier, relativeTo: path)
                    let localExists = localPath.map { files[$0] != nil } ?? false
                    let native = !localExists && isNativeImport(specifier)
                    let moduleExpression: String
                    if native { moduleExpression = "__tpNative" }
                    else {
                        let resolved = try localPath ?? resolve(specifier, relativeTo: path)
                        try visit(resolved)
                        moduleExpression = "__tpRequire(\(quote(resolved)))"
                    }
                    let replacement = try importBinding(binding, expression: moduleExpression, native: native)
                    edits.append((NSRange(location: declaration.offset, length: match.range.length), replacement))
                } else {
                    if let match = try match(#"^export\s+\{([^}]+)\}\s*;?"#, in: tail) {
                        let group = (tail as NSString).substring(with: match.range(at: 1))
                        guard !(tail as NSString).substring(from: match.range.length).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("from ") else {
                            throw PluginError.unsupported(String(localized: "\(path)：尚不支持再导出模块。"))
                        }
                        let assignments = try group.split(separator: ",").map { fragment -> String in
                            let pair = fragment.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: " as ")
                            guard pair.count <= 2, pair.allSatisfy(isIdentifier) else { throw PluginError.unsupported(String(localized: "不支持此 export 别名。")) }
                            return "exports[\(quote(pair.last!))] = \(pair.first!);"
                        }.joined(separator: "\n")
                        edits.append((NSRange(location: declaration.offset, length: match.range.length), assignments))
                    } else if let match = try match(#"^export\s+default\s+"#, in: tail) {
                        edits.append((NSRange(location: declaration.offset, length: match.range.length), "exports.default = "))
                    } else if let match = try match(#"^export\s+(?:(?:async\s+)?function\s*\*?\s+|class\s+|(?:const|let|var)\s+)([A-Za-z_$][\w$]*)"#, in: tail) {
                        exports.append((tail as NSString).substring(with: match.range(at: 1)))
                        let prefix = try self.match(#"^export\s+"#, in: tail)!
                        edits.append((NSRange(location: declaration.offset, length: prefix.range.length), ""))
                    } else { throw PluginError.unsupported(String(localized: "\(path)：不支持此 export 语法。")) }
                }
            }
            let body = NSMutableString(string: source)
            for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
                body.replaceCharacters(in: range, with: replacement)
            }
            modules[path] = String(body) + "\n" + exports.map { "exports[\(quote($0))] = \($0);" }.joined(separator: "\n")
            visiting.remove(path)
        }
        try visit(entry)
        let definitions = modules.keys.sorted().map { path in
            "__tpModules[\(quote(path))] = function(exports) { 'use strict';\n\(modules[path]!)\n};"
        }.joined(separator: "\n")
        return """
        var __tpModules = Object.create(null), __tpModuleCache = Object.create(null);
        function __tpRequire(path) {
          if (__tpModuleCache[path]) return __tpModuleCache[path];
          var exports = Object.create(null); __tpModuleCache[path] = exports;
          if (!__tpModules[path]) throw new Error('Missing module: ' + path);
          __tpModules[path](exports); return exports;
        }
        \(definitions)
        var __tpEntry = __tpRequire(\(quote(entry)));
        """
    }

    private func importBinding(_ binding: String, expression: String, native: Bool) throws -> String {
        if binding.isEmpty { return "\(expression);" }
        if binding.hasPrefix("{") && binding.hasSuffix("}") {
            let names = binding.dropFirst().dropLast().split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return try names.map { name in
                let pair = name.components(separatedBy: " as ")
                guard pair.count <= 2, pair.allSatisfy(isIdentifier), !native || nativeNames.contains(pair[0]) else {
                    throw PluginError.unsupported(String(localized: "尚未适配上游模块成员：\(name)"))
                }
                return "var \(pair.last!) = \(expression)[\(quote(pair.first!))];"
            }.joined(separator: "\n")
        }
        if binding.hasPrefix("* as ") {
            guard !native else { throw PluginError.unsupported(String(localized: "上游模块需使用明确的具名 import。")) }
            let name = String(binding.dropFirst(5))
            guard isIdentifier(name) else { throw PluginError.unsupported(String(localized: "不支持此模块名称。")) }
            return "var \(name) = \(expression);"
        }
        guard !native, isIdentifier(binding) else { throw PluginError.unsupported(String(localized: "尚未适配 default 或组合 import：\(binding)")) }
        return "var \(binding) = \(expression).default;"
    }

    private func isNativeImport(_ path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return ["script.js", "extensions.js", "utils.js", "SlashCommandParser.js", "SlashCommand.js", "SlashCommandArgument.js", "SlashCommandEnumValue.js"].contains(name) && path.hasPrefix("../")
    }

    private func resolve(_ specifier: String, relativeTo path: String) throws -> String {
        guard specifier.hasPrefix("./") || specifier.hasPrefix("../"), !specifier.contains("?") && !specifier.contains("#") else {
            throw PluginError.unsupported(String(localized: "无法加载外部模块：\(specifier)"))
        }
        var parts = path.split(separator: "/").dropLast().map(String.init)
        for part in specifier.split(separator: "/").map(String.init) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { throw PluginError.unsupported(String(localized: "模块引用超出插件目录：\(specifier)")) }
                parts.removeLast()
            } else { parts.append(part) }
        }
        let result = parts.joined(separator: "/")
        guard GitHubPluginDownloader.isSafeRelativePath(result) else { throw PluginError.unsupported(String(localized: "无效模块路径。")) }
        return result
    }

    private func match(_ pattern: String, in source: String) throws -> NSTextCheckingResult? {
        try NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators).firstMatch(in: source, range: NSRange(source.startIndex..., in: source))
    }

    private func isIdentifier(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z_$][\w$]*$"#, options: .regularExpression) != nil
    }

    private func quote(_ value: String) -> String { JSONValue.string(value).prettyPrintedString() }
}

private enum ModuleLexicalScanner {
    struct Declaration { let keyword: String; let offset: Int }

    static func declarations(in source: String) -> [Declaration] {
        let chars = Array(source.utf16)
        var index = 0, depth = 0
        var result: [Declaration] = []
        while index < chars.count {
            let character = chars[index]
            if character == 34 || character == 39 || character == 96 {
                let quote = character
                index += 1
                while index < chars.count {
                    if chars[index] == 92 { index += 2; continue }
                    if chars[index] == quote { index += 1; break }
                    index += 1
                }
                continue
            }
            if character == 47, index + 1 < chars.count, chars[index + 1] == 47 {
                while index < chars.count && chars[index] != 10 { index += 1 }
                continue
            }
            if character == 47, index + 1 < chars.count, chars[index + 1] == 42 {
                index += 2
                while index + 1 < chars.count && !(chars[index] == 42 && chars[index + 1] == 47) { index += 1 }
                index = min(index + 2, chars.count)
                continue
            }
            if character == 123 { depth += 1 }
            if character == 125 { depth = max(0, depth - 1) }
            if depth == 0, isIdentifierStart(character) {
                let start = index
                while index < chars.count && isIdentifierPart(chars[index]) { index += 1 }
                let word = String(decoding: chars[start..<index], as: UTF16.self)
                if word == "import" || word == "export" { result.append(.init(keyword: word, offset: start)) }
                continue
            }
            index += 1
        }
        return result
    }

    private static func isIdentifierStart(_ value: UInt16) -> Bool {
        (65...90).contains(value) || (97...122).contains(value) || value == 95 || value == 36
    }
    private static func isIdentifierPart(_ value: UInt16) -> Bool { isIdentifierStart(value) || (48...57).contains(value) }
}
