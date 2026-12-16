# Pocket Tavern

[English](README.md)

Pocket Tavern 是一款面向 iPhone 和 iPad 的开源聊天应用。您可以导入兼容 SillyTavern 的角色卡和提示词资料，连接自己选择的模型服务，并在设备上管理聊天与导入资料。

## 功能

- 使用导入的角色卡聊天，并为每张角色卡管理多个独立会话。
- 使用预设、世界书、人设卡和正则规则组织对话。
- 连接兼容的模型 API，查看流式回复。
- 阅读 Markdown 和支持的 HTML 内容，并可使用文字转语音。
- 完整版支持运行兼容脚本和插件。

## 版本

| 功能 | Pocket Tavern | Pocket Tavern + |
| --- | --- | --- |
| 本地角色卡、预设、聊天和 Markdown | 支持 | 支持 |
| 本地静态 HTML 渲染 | 支持 | 支持 |
| 交互式作者 JavaScript 和脚本窗口 | — | 支持 |
| EJS 提示模板 | — | 支持 |
| 从本地文件导入正则规则 | 支持 | 支持 |
| 通过 URL 导入兼容脚本和插件 | — | 支持 |

完整版仅在设置启用后加载外部资源。商店版渲染本地内容且不运行作者脚本。详情见[兼容性说明](docs/zh-Hans/Compatibility.md)。

## 系统要求

- 运行 iOS/iPadOS 18 或更高版本的 iPhone 或 iPad。
- 如需生成回复，需要模型服务及其凭据。服务访问和用量可能另有条款或费用。

## 下载与安装

在[最新 GitHub 发行页](https://github.com/446F7269616E/PocketTavern/releases/latest)下载商店版或完整版未签名 IPA 和 SHA-256 清单。在设备上安装前需使用自己的开发证书与描述文件签名，也可以[从源码构建](CONTRIBUTING.md#构建与验收范围)。

参阅[基础上手](docs/zh-Hans/Help.md)完成连接配置、导入角色并发送第一条消息。

## 文档

- [基础上手](docs/zh-Hans/Help.md) · [功能说明](docs/zh-Hans/Features.md)
- [兼容性](docs/zh-Hans/Compatibility.md) · [隐私政策](docs/zh-Hans/Privacy.md) · [用户数据存储](docs/zh-Hans/DataStorage.md)
- [使用条款](docs/zh-Hans/Terms.md) · [English setup guide](docs/en/Help.md)
- [全部项目文档](docs/README.md) · [对应源码与构建](docs/release/PUBLIC_RELEASE_CHECKLIST.md)

## 贡献与支持

提交 Pull Request 前请阅读[贡献指南](CONTRIBUTING.md)。请通过 [GitHub Issues](https://github.com/446F7269616E/PocketTavern/issues) 反馈问题，并在提交前移除凭据和私人聊天内容。

## 许可

项目原创代码采用 [AGPL-3.0-only](LICENSE)。第三方组件保留各自许可，详见[第三方许可通知](Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt)。
