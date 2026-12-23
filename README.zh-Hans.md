# Pocket Tavern

[English](README.md) · [下载](https://github.com/446F7269616E/PocketTavern/releases/latest) · [首次聊天](docs/zh-Hans/Help.md) · [文档目录](docs/README.md)

Pocket Tavern 是一款**完全免费、开源的本地提示词工程工具**，适用于运行 iOS 或 iPadOS 18 及以上版本的 iPhone 和 iPad。您可以快速添加、使用和测试大语言模型（LLM）API，在对话中调整提示词，比较不同模型的回复。

![Pocket Tavern 在 iPad、iPhone Duo 外屏和 iPhone 上展示同一段「城市花房」对话](docs/assets/pocket-tavern-devices.png)

**本应用本身不提供任何 AIGC 服务或 LLM API。要使用应用的全部功能，您需要自行导入相应的 API 配置。**

**使用时，请遵守 [Pocket Tavern 使用条款](docs/zh-Hans/Terms.md)、您自行接入的各模型服务商的用户协议，以及您所在国家或地区的适用法律法规。**

Pocket Tavern 无需注册账户，聊天和导入资料保存在本机。生成回复时，**您选择的模型服务会收到提示词和选入的上下文，并可能按用量计费。**

## 主要特色

- **快速接入模型**　通过预置的主流服务商入口添加 API 连接，在聊天顶部随时切换连接和模型。
- **对比提示词效果**　使用内置角色或导入兼容 SillyTavern 的角色卡。为同一角色建立多个独立会话，分别尝试不同的提示词预设和生成参数。
- **多种文本渲染**　支持纯文本、Markdown 和静态 HTML，代码块提供语法高亮。
- **本地文件管理**　导入角色卡、预设和世界书，在系统“文件”中管理资料，误删的项目可从应用内回收站恢复。
- **原生 Swift 开发**　为 iPhone 和 iPad 原生构建，兼顾运行性能与低功耗。

## 选择版本

两版都支持流式回复、预设、世界书、人设卡、正则规则、Markdown、静态 HTML、语音朗读和整库备份。

- **Pocket Tavern（商店版）** 渲染本地内容，不运行作者脚本。
- **Pocket Tavern +（完整版）** 另支持兼容脚本、插件、交互式 HTML、EJS 模板和可选的外部资源加载。

文件格式、模型协议和两版功能对照见[兼容性说明](docs/zh-Hans/Compatibility.md)。

## 下载与安装

1. 从[最新发行页](https://github.com/446F7269616E/PocketTavern/releases/latest)下载对应版本的未签名 IPA 和 SHA-256 清单。核对校验值后，使用自己的证书和描述文件签名再安装。也可以[从源码构建](CONTRIBUTING.md#构建与验收范围)。
2. 按[帮助与支持](docs/zh-Hans/Help.md)添加模型连接。打开“编码助手”即可尝试对话，也可在“聊天入门”导入自己的角色卡。

## 文档与支持

- [功能说明](docs/zh-Hans/Features.md) · [数据存储与备份](docs/zh-Hans/DataStorage.md)
- [隐私政策](docs/zh-Hans/Privacy.md) · [使用条款](docs/zh-Hans/Terms.md)
- [获取帮助或反馈问题](SUPPORT.md) · [私下报告漏洞](SECURITY.md)
- [变更记录](CHANGELOG.md) · [参与贡献](CONTRIBUTING.md) · [对应源码与构建](docs/release/PUBLIC_RELEASE_CHECKLIST.md)

## 许可

项目有权授权的原创贡献采用 [AGPL-3.0-only](LICENSE)。随包组件适用[各自的许可](Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt)。Pocket Tavern 由独立开发者维护，与 SillyTavern 及所支持的模型服务商没有官方隶属关系。
