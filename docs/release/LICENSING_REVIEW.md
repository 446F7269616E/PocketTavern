# Pocket Tavern 发行授权

## 当前发行许可

本项目有权授权的原创贡献采用 [AGPL-3.0-only](../../LICENSE)。完整版与 App Store 版使用同一主许可证。项目免费提供，面向学习与交流。商业使用、修改和再分发依各自适用的许可证处理。随包第三方库保留各自的版权和许可。

| 内容 | 来源与许可 |
| --- | --- |
| 代码与文档贡献 | [根许可证](../../LICENSE)给出授权范围，[贡献指南](../../CONTRIBUTING.md)记录贡献条件。 |
| SillyTavern | 兼容参考版本为 [1.19.0，提交 `06bde939fb1e9c4c8d8641d810f0a916b5bce127`](https://github.com/SillyTavern/SillyTavern/tree/06bde939fb1e9c4c8d8641d810f0a916b5bce127)。两版均携带[参考许可全文](../../LICENSES/SillyTavern-AGPL-3.0.txt)。本机模块与上游文件的映射见[来源表](../UPSTREAM_SOURCE_MAP.md)。 |
| 酒馆助手兼容层 | [历史来源与许可](#历史来源与许可)记录实现替换范围。现行公开标识与行为见[接口清单](../SUPPORTED_INTERFACES.md)。 |
| 随包库 | 完整版包含八个库。App Store 版排除 EJS 的两份执行文件，保留 EJS 许可文本及其余七个库。参见[第三方通知](../../Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt)和[固定版本与构建输入](../../LICENSES/README.md)。 |
| 图标与其他素材 | 应用图标的来源与制作过程见[图标记录](../APP_ICON.md)。第三方标志、示例、角色卡、媒体和字体按各自许可处理。用户自行导入的资源按其自身授权处理。 |

## 源码公开与 App Store 分发

发行时保留版权、许可、适用的修改及交互界面通知。按 [AGPL 第 6(d) 节](../../LICENSE)通过网络分发时，向二进制接收者提供免费、同等可访问的完整对应源码，包括同一版本的应用源码、依赖的首选修改形式和相关构建脚本。参见[公开分发与对应源码](PUBLIC_RELEASE_CHECKLIST.md)。

依据 [AGPL 第 3、6 节](../../LICENSE)，安装信息义务取决于用户产品随交易转移占有和使用权等适用条件。第 13 节涉及允许用户经网络与修改版交互的部署。当前本机应用向用户所选服务发送模型等 API 请求。

App Store 和对外 TestFlight 分发分别适用其渠道条款。相关条款见 [Apple 开发者协议及 Schedule 1](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)、[标准 EULA](https://www.apple.com/legal/internet-services/itunes/dev/stdeula/)、[媒体服务条款](https://www.apple.com/legal/internet-services/itunes/)、[自定义 EULA 最低条款](https://www.apple.com/legal/internet-services/itunes/dev/minterms/)和 [TestFlight 条款](https://www.apple.com/legal/internet-services/itunes/testflight/)。

### 渠道额外授权

项目权利人只能为自己拥有或获准另行授权的作品签发许可。随包内容中保留的 SillyTavern 或其他项目受保护实现按其实际许可处理。若渠道条件对 AGPL 已授予的权利施加额外限制，需取得相关权利人的相应许可或替换受影响作品。无法同时满足适用条款时，暂停该二进制的分发。见 [AGPL 第 7、10、12 节](../../LICENSE)。

## 历史来源与许可

2026-11-11 的本机重写覆盖正则和宿主、预设和变量、消息与脚本桥、提示词与格式。开发人员接触过此前实现。旧正则 `parse` 的 literal/flag 表达式及异常路径与 SillyTavern 的 `utils.js/regexFromString` 对应，后改为逐字符扫描。旧 Popup、提示排序、宏和插件桥也曾有实现或行为参考。现行事件表按本机规则构建，保留公开的事件标识与映射。具体模块和历史依据见[第三方集成说明](THIRD_PARTY_INTEGRATIONS.md)。

旧酒馆助手的固定来源及原许可对应当时的版本。旧版本既有的授予和义务依其原许可处理。
