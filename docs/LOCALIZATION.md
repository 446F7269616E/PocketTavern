# Pocket Tavern 本地化与产品文档

界面支持简体中文 `zh-Hans` 与英语 `en`，源语言为简体中文。商店版显示 **Pocket Tavern**，完整版显示 **Pocket Tavern +**，两种语言均读取构建的 `CFBundleDisplayName`。工程、模块、Bundle ID、存储目录与 `TavernPocket` 脚本命名空间沿用既有标识。

## 分层与入口

| 层 | 位置 | 契约 |
| --- | --- | --- |
| 应用语言 | `Services/AppLocalization.swift`、`Info.plist`、工程已知语言 | 以 `Bundle.main.preferredLocalizations` 为来源，遵守 iOS 应用语言设置；不写 `AppleLanguages` 或另存语言开关。 |
| 原生控件及诊断 | `Resources/Localizable.xcstrings` | 自有文本用 `String(localized:)`，插值及复数集中维护。品牌与技术字面量明确免翻译；不根据历史固定键数判断覆盖。 |
| 自有脚本控件 | `Resources/TavernLocalization.js` | 集中词典 `__tpLocalize(key, ...values)`，语言逐级回退；作者文本不递归翻译。内部语言函数不作为上游 API。 |
| WebKit / JavaScriptCore | `Views/HelperBrowserView.swift`、`Services/NativePluginRuntime.swift` | documentStart 注入语言与词典，再加载自有资源。内嵌 JS 的文字和语言通过 JSON 编码传递。 |
| 在线产品文档 | `Services/AppProjectLinks.swift`、`Views/AboutView.swift`、`docs/en/`、`docs/zh-Hans/` | 关于页按用途提供 Terms、Privacy、Help、DataStorage 和 Compatibility。 |
| 许可与版本源码 | `Services/AppProjectLinks.swift`、`Views/AboutView.swift`、`Views/AppDocumentView.swift` | 关于页展示对应源码及许可说明。许可证和第三方通知优先读取随包资源，并支持打开在线文本。 |

## 内容与身份边界

- 由 `AppLocalization` 选择产品名和界面语言。欢迎页的地区提示使用 `isSimplifiedChinese`，正文可在辅助字号下换行。
- 聊天工具栏使用短标题 `chat.world.short`，辅助功能和管理页沿用完整名称。人设卡在英语界面显示为 Persona Card。
- 教程卡与编码助手按首次建库语言写入。新卡使用 `tutorial.help.about`，旧键 `tutorial.help` 用于识别历史模板。切换语言不会重写用户已有的卡片、聊天或阅读位置。
- 模型编辑页和快捷连接共用手动检查与发送授权文案。服务结束原因使用脱敏后的原文插值。

只翻译 App 自有标签、空态、按钮、状态、默认名与错误。角色卡、预设、提示词、聊天、作者 HTML/JS/CSS、URL、协议字段、事件、命令、变量路径、原始 JSON 及远端错误原文保留。导入启发式中的中文名称不是界面文案。

新聊天用 `新聊天%lld` / `New Chat %lld` 的完整格式；旧标题和稳定 ID 不随语言重写。英语数量使用复数变体，参数顺序用位置占位符，不拼接片段。动态内容通过类型化插值进入目录；密钥和资源诊断仍按各自模块遮挡。

## GitHub 产品文档

[产品文档目录](README.md#产品文档--product-documents)维护两种语言的页面配对。应用由 [AppProjectLinks](../Sources/TavernPocket/Services/AppProjectLinks.swift) 生成默认分支 `main` 上的链接。界面语言以 zh 开头时使用 `zh-Hans`，其他语言回退到 `en`。旧版本沿用相同的文件名和路径。

| 文件 | 负责内容 | 核对依据 |
| --- | --- | --- |
| `Help.md` | 首次对话、目录与手动配置、常见问题 | [首次建库与聊天入门](NAVIGATION_AND_SETTINGS.md#聊天入门)、[连接状态](API_CONNECTIONS.md#手动网络契约) |
| `Features.md` | 日常操作和设置入口，从帮助与文档目录进入 | [设置层级](NAVIGATION_AND_SETTINGS.md#设置层级)、[编辑权限](DEVELOPER_AUTHORING.md) |
| `Compatibility.md` | 双版本对照、文件和协议支持范围 | [接口清单](SUPPORTED_INTERFACES.md) |
| `DataStorage.md` | 文件位置、备份、覆盖、回收站和重置 | [资源存储](RESOURCE_STORAGE.md)、[恢复操作](APPEARANCE_AND_RECOVERY.md) |
| `Privacy.md` | 发送时机、接收方、授权范围、保留与删除、隐私请求 | [模型](API_CONNECTIONS.md)、[语音](SPEECH_PLAYBACK.md)、[外部资源](RUNTIME_RESOURCE_LOADING.md#外部资源的单一授权)及[存储](RESOURCE_STORAGE.md) |
| `Terms.md` | 使用责任、费用、内容权利与软件许可 | [项目许可](../LICENSE)、[发行授权](release/LICENSING_REVIEW.md) |

界面名称取自 `AppDocument` 和字符串目录。支持地址与 `AppProjectLinks.contact` 保持一致。公开反馈、隐私请求和漏洞报告分别指向[支持渠道](../SUPPORT.md)、隐私政策与[安全报告](../SECURITY.md)。

## 后续语言与维护

1. 在 String Catalog 增加语言并补齐文本、插值、复数及欢迎页的公共说明；同步工程已知语言和 `Info.plist`。
2. 在 `docs/<language>/` 添加完整 Terms/Privacy/Help/Features/DataStorage/Compatibility 并更新 `AppProjectLinks` 的集中回退规则；不要复制 View，也不要恢复两套产品文档主副本。
3. 自有 JS 的新语言集中加至词典；保留缺失键回退，不翻译作者内容。
4. 保持编译器本地化提取开启；当前约定完成编码只构建。中英页面、登录限制、外链、动态字体、在线许可、存储说明、发送授权及未支持语言回退留人工验收。

界面语言规范参考 [Apple String Catalog](https://developer.apple.com/documentation/Xcode/localizing-and-varying-text-with-a-string-catalog)。
