# 第三方集成说明

## 当前集成方式

当前运行面以本机模型、原生服务和独立兼容适配实现数据格式及常用接口。四组替换覆盖宿主/正则、预设/变量、消息/世界书/脚本桥、提示词/模板/PNG格式，见[当前来源目录](../UPSTREAM_SOURCE_MAP.md)。用户导入或下载的作者代码仍属于其来源，不自动变成本项目原创内容；通用随包库及其许可保持。

产品兼容范围见[兼容性说明](../zh-Hans/Compatibility.md)。完整版的扩展包按内容适配，用户下载的原包留在本机快照中。App Store 版使用本地资料导入与静态渲染。两版实际随包许可见[发行授权](LICENSING_REVIEW.md#当前发行许可)。

## 模型服务公开响应协议适配（2026-11-18 当前）

协议适配由 `APIStreamDecoder.swift` 等本机代码实现，未随包引入服务商 SDK 或网关代码。响应字段、候选隔离与引用依据见[模型协议适配](../STREAMING_AND_REASONING.md#自定义网关的公开思考字段与错误末片2026-11-18-当前)。

## 历史集成说明（重写前）

以下描述此前的来源记录；现行设计以上方目录为准。

核对日期：2026-11-11。以下表格的正则实现参考、宿主和提示依赖均按重写前的状态登记。现行许可与历史处理见[发行授权](LICENSING_REVIEW.md#历史来源与许可)，当前接口见[接口清单](../SUPPORTED_INTERFACES.md)。

## 来源分类与证据限度

| 分类 | 本项目的含义 | 许可处理 |
| --- | --- | --- |
| 随包原库 | 仓库存有第三方可执行源码并在运行时加载 | 保留该原库真实许可证、版权和附加通知 |
| 复制或改写线索 | 本地注释、表达、流程或历史显示可能采用上游实现 | 记录具体片段，完成衍生与授权判断；不能靠改语言、改名或缩小文件免除义务 |
| 接口与行为适配 | 本地实现对接上游函数名、字段、事件或行为 | 不据此自动认定属于或不属于衍生作品，分别核查受保护表达与实现来源 |
| 格式兼容 | 读写 JSON/PNG/manifest 等格式、保留未知字段 | 导入格式与作者内容权利分开处理 |
| 用户导入资产 | 用户主动导入脚本、扩展、媒体、远程库 | 不纳入项目自有代码授权；转存、随包、再分发时按实际资产重新核查 |

历史来源记录基于文档与代码静态抽查。“App 自有实现”描述模块职责，版权来源按实际代码和许可核对。

### SillyTavern 历史实现参考

固定兼容基线：[`SillyTavern/SillyTavern@06bde939fb1e9c4c8d8641d810f0a916b5bce127`](https://github.com/SillyTavern/SillyTavern/tree/06bde939fb1e9c4c8d8641d810f0a916b5bce127)。该提交 package.json 版本为 1.19.0，README/package 的许可标识为 `AGPL-3.0`；全文见 [上游 LICENSE](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/LICENSE) 和 [本地存档](../../LICENSES/SillyTavern-AGPL-3.0.txt)。

| 本地模块 | 上游文件或契约 | 实际用途及边界 |
| --- | --- | --- |
| [TavernRegexEngine.js](../../Sources/TavernPocket/Resources/TavernRegexEngine.js)、[NativePluginRuntime.swift](../../Sources/TavernPocket/Services/NativePluginRuntime.swift) | `public/scripts/extensions/regex/engine.js`、`public/scripts/utils.js` | 原生/网页共享正则阶段、placement/depth、替换、宏处理。`parse` 明记沿用 literal/flag parser，且模式与异常分支对应上游 `regexFromString`，属于历史改写线索。 |
| [TavernPopup.js](../../Sources/TavernPocket/Resources/TavernPopup.js) | `public/scripts/popup.js`、`public/script.js` 的旧 `callPopup` | Popup 类型、结果常量、选项和回调的窄契约。本地创建 dialog。 |
| [TavernHostModules.js](../../Sources/TavernPocket/Resources/TavernHostModules.js)、[TavernHostData.js](../../Sources/TavernPocket/Resources/TavernHostData.js)、[TavernHelperBridge.js](../../Sources/TavernPocket/Resources/TavernHelperBridge.js) | `script.js`、`st-context.js`、`extensions.js`、`world-info.js`、`PromptManager.js`、`openai.js` | 有限公开模块入口、宿主数据、事件、预设与输入锚点，指向本机状态；不随包运行上游整站或 Node 服务。 |
| [HelperSlashPipeline.swift](../../Sources/TavernPocket/Services/HelperSlashPipeline.swift)、[AppStore+Scripts.swift](../../Sources/TavernPocket/Services/AppStore+Scripts.swift) | Slash 命令行为、输入/发送顺序 | 命令子集，不含完整 STScript 解释器；App 便捷命令与上游命令分别登记。 |
| [TavernModels.swift](../../Sources/TavernPocket/Models/TavernModels.swift)、[SillyTavernImporter.swift](../../Sources/TavernPocket/Services/SillyTavernImporter.swift)、[PNGCardMetadataExtractor.swift](../../Sources/TavernPocket/Services/PNGCardMetadataExtractor.swift)、[PromptBuilder.swift](../../Sources/TavernPocket/Services/PromptBuilder.swift) | 角色卡、人设卡、世界书、预设、主题、PNG metadata 与提示排序 | 格式与行为参考。部分历史基线仅记录 release 分支，不能将现有固定提交倒填为全部历史来源。 |
| [PluginAdapter.swift](../../Sources/TavernPocket/Services/PluginAdapter.swift)、[NativePluginRuntime.swift](../../Sources/TavernPocket/Services/NativePluginRuntime.swift) | manifest、同步数据上下文、模块路径 | 有限插件适配；逐函数历史来源尚不完整，不承诺完整扩展宿主。 |

SillyTavern 源码参照见[上游源码引用表](../UPSTREAM_SOURCE_MAP.md)，发行许可见[发行授权](LICENSING_REVIEW.md#当前发行许可)。

## 独立依赖与作者资源

两版均随包提供 jQuery、lodash、marked、highlight.js、Zod、yaml 和 Vue。EJS 执行文件仅随完整版。各库使用自己的许可，版本及源码见[许可存档](../../LICENSES/README.md)和[第三方通知](../../Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt)。

MVU、角色卡、预设、主题 CSS、媒体和远程脚本按其实际来源授权处理。用户提供文件不等于其授权项目再分发。仓库示例和发布包只应包含有明确再分发权的内容。
