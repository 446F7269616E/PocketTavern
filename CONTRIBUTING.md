# 参与贡献 / Contributing

[English](#english) · [功能模块目录](DEVELOPMENT.md#功能模块目录) · [接口清单](docs/SUPPORTED_INTERFACES.md) · [上游来源表](docs/UPSTREAM_SOURCE_MAP.md)

## 提交变更

1. 通过 [Issues](https://github.com/446F7269616E/PocketTavern/issues) 描述可公开讨论的问题或建议。隐私请求请[联系开发者](SUPPORT.md)，漏洞请[私下报告](SECURITY.md)。
2. 从当前默认分支创建小范围分支，一个变更处理一个明确问题。保留用户数据、原始 JSON、未知字段和既有稳定标识。
3. 开始前按[开发文档](DEVELOPMENT.md)定位对应专题，遵循[分层规范](DEVELOPMENT.md#分层实现规范)。可复用功能放入单一模块，避免在视图中重复解析、网络或存储逻辑。
4. 按[文档维护规范](DEVELOPMENT.md#文档维护规范)同步模块目录、专题、上游来源表和接口清单。范围未变时更新原有复核结论。面向用户的变更按[页面分工](docs/LOCALIZATION.md#github-产品文档)同步中英文。
5. 提交 PR，说明触发条件、最终行为、构建结果与待人工验收项。不要提交 API 密钥、聊天、角色卡私有内容、设备日志中的个人信息、签名材料或构建产物。

## 构建与验收范围

两个共享 Scheme 使用同一 `TavernPocket.xcodeproj` 和源码。部署目标为 iOS/iPadOS 18，使用支持工程及 Icon Composer 资源的 Xcode 27.1 或兼容版本。安装到设备时自行配置签名。

在项目根目录执行以下未签名构建。输出位于仓库之外。

```sh
output=$(mktemp -d)
xcodebuild -project TavernPocket.xcodeproj -scheme TavernPocket \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$output/full" CODE_SIGNING_ALLOWED=NO build
xcodebuild -project TavernPocket.xcodeproj -scheme 'TavernPocket App Store' \
  -configuration 'Store Release' -destination 'generic/platform=iOS' \
  -derivedDataPath "$output/store" CODE_SIGNING_ALLOWED=NO build
```

日常开发只做构建检查。运行、网络、性能、辅助功能和设备效果留给人工验收。主机用例及检查要点见[聊天验证方法](docs/validation/README.md)。发行包的构建与校验见[公开分发与对应源码](docs/release/PUBLIC_RELEASE_CHECKLIST.md)。

## 公开提交检查

在公开仓库根目录确认分支、远端和全部暂存内容。脚本使用 Git 和 Python 3 标准库，检查完整索引，包括已跟踪的忽略项、强制添加、私有链接、可疑凭据、个人数据、构建输入与符号链接。

```sh
git rev-parse --show-toplevel
git status --short --branch
git remote -v
git diff --cached --stat
git diff --cached
python3 scripts/check-public-index.py
```

可选的本地 pre-commit 安装方式如下。遇到自定义钩子目录、已有文件或链接时停止，保留原工作流。已有钩子可在成功退出前加入 `python3 scripts/check-public-index.py || exit 1`。

```sh
(
  set -eu
  cd "$(git rev-parse --show-toplevel)"
  test -f scripts/check-public-index.py
  if git config --get core.hooksPath >/dev/null; then exit 1; fi
  hook=$(git rev-parse --git-path hooks/pre-commit)
  test ! -e "$hook" && test ! -L "$hook" || exit 1
  mkdir -p "$(dirname "$hook")"
  set -C
  printf '%s\n' '#!/bin/sh' 'exec python3 scripts/check-public-index.py' > "$hook"
  chmod +x "$hook"
)
```

本地钩子可被跳过，忽略规则无法移除已跟踪文件。脚本按路径和内容特征筛查，可能误报，也无法识别所有改名文件、图片内容、压缩包、动态拼接路径或历史泄露。逐项人工复核，尤其是二进制和新资源。凭据泄露按[安全政策](SECURITY.md)处理。

## 代码来源与许可

在引入第三方代码前，记录仓库、固定提交、文件、复制或改写范围和许可证，并保留通知。参阅[第三方集成](docs/release/THIRD_PARTY_INTEGRATIONS.md)与[许可审视](docs/release/LICENSING_REVIEW.md)。不得把接口兼容性当作可以复制上游实现的许可，也不得仅凭重写语言认定不涉及衍生作品。

贡献者只提交有权提供的代码和素材；说明新增依赖及其许可。贡献适用仓库 [LICENSE](LICENSE) 明确的许可范围，不默认转移著作权。若主协议或上游许可问题仍待处理，维护者应先解决适用范围，再合入涉及再许可的贡献。

## English

1. Use [Issues](https://github.com/446F7269616E/PocketTavern/issues) for public discussions, [support](SUPPORT.md#english) for privacy requests, and [private reporting](SECURITY.md#english) for vulnerabilities.
2. Start a focused branch from the default branch. Read the [module index](DEVELOPMENT.md#功能模块目录) and relevant topic first. Preserve user data, unknown JSON fields, and stable identifiers.
3. Update the relevant technical documentation, source map, and interface list. Keep the [English and Chinese guides](docs/README.md#产品文档--product-documents) in sync. Record sources and licenses for third-party contributions.
4. For code changes, use the [unsigned build commands](#构建与验收范围) for both editions. Leave runtime checks for manual review.
5. Before committing, review the entire staged diff and run the [public index check](#公开提交检查). Exclude credentials, private content, signing materials, and build artifacts. In your pull request, describe the behavior, build results, and remaining manual checks.
