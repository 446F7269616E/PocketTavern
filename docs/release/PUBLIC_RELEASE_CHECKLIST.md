# 公开分发与对应源码

## 获取发行版源码

在 [GitHub Releases](https://github.com/446F7269616E/PocketTavern/releases) 选择与应用版本、构建号匹配的发行页，下载附件中的完整对应源码包和 SHA-256 校验清单。运行 `shasum -a 256 文件名`，将结果与清单中的同名文件对照。

写入源码提交号的构建可在“设置 → 关于 → 此版本对应源码”打开固定提交。完整源码包另含 [固定归档清单](../../LICENSES/SOURCE_ARCHIVES.tsv)中的八份上游源码和两份 npm 输入，以及 [Zod 和 YAML 的浏览器封装与构建说明](../../LICENSES/bundled-source/README.md)。两版共用一份源码包，其中包含仅完整版启用的 EJS。

## 对应源码与发行构建

解压源码包，在包含 `TavernPocket.xcodeproj` 的目录构建。Xcode 版本及部署目标见[贡献指南](../../CONTRIBUTING.md)。工程直接使用 `Sources/TavernPocket/Resources/` 中的随包资源。两版功能范围见[开发文档](../../DEVELOPMENT.md#构建版本与功能差异)。

| 版本 | 共享 Scheme | 归档配置 |
| --- | --- | --- |
| Pocket Tavern + | `TavernPocket` | `Release` |
| Pocket Tavern | `TavernPocket App Store` | `Store Release` |

日常编译使用[未签名构建命令](../../CONTRIBUTING.md#构建与验收范围)。下例从同一份源码生成两份归档。将 `revision` 设为发行页所列的 40 位小写提交 SHA。构建设置 `POCKET_TAVERN_SOURCE_REVISION` 将其写入 `Info.plist` 的 `PocketTavernSourceRevision`。本地修改后可留空。设备安装需另行配置签名。

```sh
(
set -eu
revision=''
output=$(mktemp -d)
printf '%s\n' "$output"
archive_edition() {
  xcodebuild -project TavernPocket.xcodeproj -scheme "$1" \
    -configuration "$2" -destination 'generic/platform=iOS' \
    -archivePath "$output/$3.xcarchive" \
    POCKET_TAVERN_SOURCE_REVISION="$revision" CODE_SIGNING_ALLOWED=NO archive
}
archive_edition TavernPocket Release TavernPocket
archive_edition 'TavernPocket App Store' 'Store Release' TavernPocket-AppStore
)
```

## 从固定提交生成完整源码包

在已检出发行提交的 Git 仓库根目录执行。以下命令从该提交导出项目文件，按同一提交的清单下载依赖并逐项校验 SHA-256。输出目录位于仓库外。

```sh
(
set -eu
revision=$(git rev-parse --verify HEAD)
output=$(mktemp -d)
folder="PocketTavern-$revision"
git archive --format=tar --prefix="$folder/" \
  --output="$output/project.tar" "$revision"
tar -xf "$output/project.tar" -C "$output"
vendor="$output/$folder/LICENSES/upstream-source"
mkdir -p "$vendor"
sed '1d' "$output/$folder/LICENSES/SOURCE_ARCHIVES.tsv" > "$output/archives.tsv"
while IFS="$(printf '\t')" read -r file url checksum; do
  curl --fail --silent --show-error --location --proto '=https' \
    --proto-redir '=https' --retry 2 --output "$vendor/$file" "$url"
  printf '%s  %s\n' "$checksum" "$vendor/$file" | shasum -a 256 -c -
done < "$output/archives.tsv"
tar -czf "$output/$folder-source.tar.gz" -C "$output" "$folder"
shasum -a 256 "$output/$folder-source.tar.gz"
)
```

## 再分发

用同一提交生成二进制与完整对应源码，保留[根许可证](../../LICENSE)、[第三方通知](../../Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt)及[适用许可](LICENSING_REVIEW.md)。在每个二进制版本的下载页提供无需登录的免费源码下载入口，列明版本、构建号、完整提交 SHA 和附件的 SHA-256。源码或构建输入发生变化时重新生成对应归档。
