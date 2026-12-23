# Pocket Tavern 开发文档

[功能模块目录](#功能模块目录) · [分层实现规范](#分层实现规范) · [文档分工](#文档分工)

按功能查找源码入口和负责说明该行为的专题。用户指南、贡献方式和发行资料见[项目文档目录](docs/README.md)。

## 文档分工

| 要解决的问题 | 维护位置 |
| --- | --- |
| 项目是什么、怎样下载 | [README](README.zh-Hans.md) 与英文版 |
| 如何上手、有哪些功能、资料如何处理 | [双语产品文档](docs/README.md#产品文档--product-documents)，页面分工见[产品文档维护](docs/LOCALIZATION.md#github-产品文档) |
| 如何反馈问题、提交隐私请求或报告漏洞 | [支持渠道](SUPPORT.md)、[隐私政策](docs/zh-Hans/Privacy.md)和[安全报告](SECURITY.md) |
| 去哪里改、如何分层 | 本页的模块目录与分层规范 |
| 行为、状态和失败分支怎样实现 | 下表链接的各专题，每个行为只在主责专题展开 |
| 有哪些接口、依据来自哪里 | [接口清单](docs/SUPPORTED_INTERFACES.md)与[来源表](docs/UPSTREAM_SOURCE_MAP.md)分别维护支持范围和上游证据 |
| 如何贡献、复现发行包和验证 | [贡献指南](CONTRIBUTING.md)、[对应源码](docs/release/PUBLIC_RELEASE_CHECKLIST.md)、[验证方法](docs/validation/README.md) |
| 每版有哪些用户可见变化 | [变更记录](CHANGELOG.md) |

## 文档维护规范

- 功能说明以当前源码行为为准。修改功能时更新对应专题文档，删除或替换过时行为描述；文档不能用旧轮次的构建结果推断当前运行能力。
- 修改导入格式、脚本接口、网络协议、权限或上游映射时，同步维护[上游源码引用表](docs/UPSTREAM_SOURCE_MAP.md)和[接口清单](docs/SUPPORTED_INTERFACES.md)。范围未变时在原有条目明确复核结论，避免重复追加日期记录。
- `docs/en/` 与 `docs/zh-Hans/` 分别维护英文与简体中文产品文档。两种语言同步更新操作路径、适用版本、数据处理范围和政策修订日期。已发行应用按固定文件名打开默认分支上的文档。
- 按[仓库内容与文档](AGENTS.md#仓库内容与文档)要求记录稳定实现、决策依据和重要技术变更。文档不得包含本机密钥、用户内容、绝对路径或临时构建日志。提交前按[公开提交检查](CONTRIBUTING.md#公开提交检查)核对完整索引。
- 普通编码完成后按项目约定只做构建检查；运行行为留给人工验收。文档变更不运行应用、模拟器或自动测试。

## 构建版本与功能差异

两版的未签名构建命令见[贡献指南](CONTRIBUTING.md#构建与验收范围)，发行源码包和固定提交构建见[公开分发与对应源码](docs/release/PUBLIC_RELEASE_CHECKLIST.md)。

完整版与 App Store 版使用同一 Xcode 工程、共享源码和资料格式，由 `AppEdition` 及构建配置选择功能范围。公共行为先在共享实现中维护，版本专属能力通过集中入口限制。

| 显示名称 | Xcode Scheme | 主要功能范围 |
| --- | --- | --- |
| Pocket Tavern + | `TavernPocket` | 作者脚本、兼容插件、EJS 模板和可授权的交互式网页内容 |
| Pocket Tavern | `TavernPocket App Store` | 本地资料、模型与语音、正则、原生 Markdown 和静态 HTML/CSS |

版本对照见[兼容性说明](docs/zh-Hans/Compatibility.md)，实现入口见 [AppEdition](Sources/TavernPocket/Models/TavernHelperModels.swift) 和 [Config](Config/)。

商店版的 `Store Debug` 和 `Store Release` 在应用目标中设置 `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO`，由 Xcode 在生成的 Info.plist 中声明仅使用豁免加密。引入新的加密实现或第三方依赖时需复核该声明。完整版沿用原配置。

## 功能模块目录

[应用与导航](#应用与导航) · [工程与协作](#工程与协作) · [数据与导入](#数据与导入) · [持久化与恢复](#持久化与恢复) · [编辑与诊断](#编辑与诊断) · [会话与滚动](#会话与滚动) · [会话缓存](#会话缓存) · [提示与消息](#提示与消息) · [模型与语音](#模型与语音) · [生成生命周期](#生成生命周期) · [网页与脚本](#网页与脚本) · [插件与资源](#插件与资源) · [布局与主题](#布局与主题)

### 应用与导航

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [启动与欢迎页](docs/NAVIGATION_AND_SETTINGS.md) | [`TavernPocketApp.swift`](Sources/TavernPocket/TavernPocketApp.swift)、[`Services/AppLaunchPreferences.swift`](Sources/TavernPocket/Services/AppLaunchPreferences.swift)、[`Views/WelcomeView.swift`](Sources/TavernPocket/Views/WelcomeView.swift)、[`Views/AboutView.swift`](Sources/TavernPocket/Views/AboutView.swift)、[`Views/DebugSettingsView.swift`](Sources/TavernPocket/Views/DebugSettingsView.swift) | 首次同意记录、关于页回看、完整版开发者调试开关 |
| [聊天入门](docs/NAVIGATION_AND_SETTINGS.md) | [`Models/ChatSetupProgress.swift`](Sources/TavernPocket/Models/ChatSetupProgress.swift)、[`Views/ChatSetupView.swift`](Sources/TavernPocket/Views/ChatSetupView.swift)、[`Views/RootView.swift`](Sources/TavernPocket/Views/RootView.swift)、[`Views/CharacterListView.swift`](Sources/TavernPocket/Views/CharacterListView.swift)、[`Views/DebugSettingsView.swift`](Sources/TavernPocket/Views/DebugSettingsView.swift) | 一次性自动展示、四项资源进度、列表置顶续办与完成后保留入口 |
| [首次启动角色卡](docs/NAVIGATION_AND_SETTINGS.md) | [`Models/FirstLaunchCharacters.swift`](Sources/TavernPocket/Models/FirstLaunchCharacters.swift)、[`Services/AppStore.swift`](Sources/TavernPocket/Services/AppStore.swift) | 首次建库时创建教程和编码助手两张卡及各自的聊天 |
| [导航](docs/NAVIGATION_AND_SETTINGS.md) | [`Views/RootView.swift`](Sources/TavernPocket/Views/RootView.swift)、[`RootTabSwipeGesture.swift`](Sources/TavernPocket/Views/RootTabSwipeGesture.swift) | 四项原生 TabView/Tab 系统标签栏，聊天 NavigationSplitView；紧凑根页空白横滑、各页面独立添加 |
| [列表搜索与删除确认](docs/NAVIGATION_AND_SETTINGS.md) | [`Views/CollapsibleSearchPresentation.swift`](Sources/TavernPocket/Views/CollapsibleSearchPresentation.swift)、[`ChatDeletionConfirmation.swift`](Sources/TavernPocket/Views/ChatDeletionConfirmation.swift) | 原生搜索抽屉收起、捕获聊天身份的共享系统 alert |
| [内容与空态](docs/NAVIGATION_AND_SETTINGS.md) | [`Views/ItemContentView.swift`](Sources/TavernPocket/Views/ItemContentView.swift)、[`Views/LongTextEditor.swift`](Sources/TavernPocket/Views/LongTextEditor.swift)、[`Views/LibraryEmptyStateView.swift`](Sources/TavernPocket/Views/LibraryEmptyStateView.swift) | 原生内容查看、按资源与权限开放编辑、长文本和空态 |
| [预设与统一选中](docs/NAVIGATION_AND_SETTINGS.md) | [`Views/PresetsView.swift`](Sources/TavernPocket/Views/PresetsView.swift)、[`Views/SelectionIndicator.swift`](Sources/TavernPocket/Views/SelectionIndicator.swift) | 紧凑系统勾选、固定文字对齐、无选择行高光、按上游 prompt_order 开关 |
| [设置](docs/NAVIGATION_AND_SETTINGS.md) | [`Views/SettingsView.swift`](Sources/TavernPocket/Views/SettingsView.swift)、[`TavernHelperSettingsView.swift`](Sources/TavernPocket/Views/TavernHelperSettingsView.swift) | 连接与身份/聊天体验/应用/高级；系统分组行、独立运行、开发者和日志页面 |

### 工程与协作

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [仓库地址与产品文档](docs/LOCALIZATION.md) | [`Services/AppProjectLinks.swift`](Sources/TavernPocket/Services/AppProjectLinks.swift)、[`Views/AppDocumentView.swift`](Sources/TavernPocket/Views/AppDocumentView.swift)、[`Services/AppLocalization.swift`](Sources/TavernPocket/Services/AppLocalization.swift)、[`Resources/TavernLocalization.js`](Sources/TavernPocket/Resources/TavernLocalization.js) | GitHub 统一地址、双语在线文档、上游原链接及随包第三方通知 |
| [发布与许可](docs/release/LICENSING_REVIEW.md) | [`LICENSE`](LICENSE)、[`LICENSES/`](LICENSES)、[`docs/release/LICENSING_REVIEW.md`](docs/release/LICENSING_REVIEW.md)、[`docs/release/THIRD_PARTY_INTEGRATIONS.md`](docs/release/THIRD_PARTY_INTEGRATIONS.md)、[`docs/release/PUBLIC_RELEASE_CHECKLIST.md`](docs/release/PUBLIC_RELEASE_CHECKLIST.md) | 项目许可、第三方来源、对应源码和构建复现 |
| [应用图标](docs/APP_ICON.md) | [`Resources/AppIcon.icon`](Sources/TavernPocket/Resources/AppIcon.icon)、[`TavernPocket.xcodeproj`](TavernPocket.xcodeproj) | 奶油像素啤酒杯、系统默认/深色/透明/着色外观与 Liquid Glass 材质 |
| [构建版本与功能差异](#构建版本与功能差异) | [`Config/`](Config)、[`Models/TavernHelperModels.swift`](Sources/TavernPocket/Models/TavernHelperModels.swift) 的 `AppEdition` | 版本能力与编译条件 |
| [上游源码索引](docs/UPSTREAM_SOURCE_MAP.md) | [docs/UPSTREAM_SOURCE_MAP.md](docs/UPSTREAM_SOURCE_MAP.md) | SillyTavern 固定提交中的源码入口及本地对应模块 |
| [接口总清单](docs/SUPPORTED_INTERFACES.md) | [docs/SUPPORTED_INTERFACES.md](docs/SUPPORTED_INTERFACES.md) | 浏览器 Helper、原生扩展、RPC、模型/语音/文件接入的实际支持与限制 |
| [自动回归](docs/validation/README.md) | [`Package.swift`](Package.swift)、[`Tests/CoreHarness/`](Tests/CoreHarness)、[共享 Scheme](TavernPocket.xcodeproj/xcshareddata/xcschemes/) | 主机复用生产核心源码、macOS WebKit 离线执行、iOS 测试目标编译 |
| [关于页与离线通知](docs/LOCALIZATION.md) | [`Views/AboutView.swift`](Sources/TavernPocket/Views/AboutView.swift)、[`Views/AppDocumentView.swift`](Sources/TavernPocket/Views/AppDocumentView.swift) | 二级关于页、真实版本信息、双语产品文档外链和离线第三方许可通知 |

### 数据与导入

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [原始数据](docs/FORMAT_COMPATIBILITY.md) | [`Models/JSONValue.swift`](Sources/TavernPocket/Models/JSONValue.swift) | 保留未知字段，兼容 JSON 数据树 |
| [兼容模型](docs/FORMAT_COMPATIBILITY.md) | [`Models/TavernModels.swift`](Sources/TavernPocket/Models/TavernModels.swift) | 卡、预设、世界书、人设卡、对话、迁移 |
| [导入](docs/FORMAT_COMPATIBILITY.md) | [`Services/SillyTavernImporter.swift`](Sources/TavernPocket/Services/SillyTavernImporter.swift)、[`Services/PNGCardMetadataExtractor.swift`](Sources/TavernPocket/Services/PNGCardMetadataExtractor.swift)、[`Models/ImportKind.swift`](Sources/TavernPocket/Models/ImportKind.swift)、[`Views/ImportView.swift`](Sources/TavernPocket/Views/ImportView.swift)、[`Services/TavernJSONDocument.swift`](Sources/TavernPocket/Services/TavernJSONDocument.swift) | 格式识别，JSON/PNG 元数据；不承担 UI |
| [导入调度](docs/FORMAT_COMPATIBILITY.md) | [`Services/AppStore+Import.swift`](Sources/TavernPocket/Services/AppStore+Import.swift) | 统一分类导入、合并与覆盖状态保留 |
| [条目命名](docs/FORMAT_COMPATIBILITY.md) | [`Services/ItemNaming.swift`](Sources/TavernPocket/Services/ItemNaming.swift) | 按角色卡分配“新聊天N”、同角色重名后缀、长度约束、默认会话名识别；不改变源身份 |
| [会话与世界书状态](docs/CHAT_COMPATIBILITY.md) | [`Services/AppStore+Chat.swift`](Sources/TavernPocket/Services/AppStore+Chat.swift)、[`Views/WorldBookView.swift`](Sources/TavernPocket/Views/WorldBookView.swift)、[`Views/LibraryView.swift`](Sources/TavernPocket/Views/LibraryView.swift) | 按角色查询/打开会话与世界书条目动作 |
| [预设显示投影](docs/FORMAT_COMPATIBILITY.md) | [`Services/PresetPresentationCache.swift`](Sources/TavernPocket/Services/PresetPresentationCache.swift)、[`Views/PresetsView.swift`](Sources/TavernPocket/Views/PresetsView.swift) | 源变更观察、轻量计数、提示预览与开关、独立行身份；`AppStore+Scripts.swift` 的 `RuntimeScriptProjectionCache` 缓存当前来源运行投影 |

### 持久化与恢复

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [持久化与调度](docs/RESOURCE_STORAGE.md) | [`Services/AppStore.swift`](Sources/TavernPocket/Services/AppStore.swift) | 选择、开关、聊天请求、App 私有密钥文件与原子写入 |
| [独立用户资源与系统存储](docs/RESOURCE_STORAGE.md) | [`Services/AppResourcePaths.swift`](Sources/TavernPocket/Services/AppResourcePaths.swift)、[`StatePersistence.swift`](Sources/TavernPocket/Services/StatePersistence.swift)、[`PluginResourcePersistence.swift`](Sources/TavernPocket/Services/PluginResourcePersistence.swift)、[`Services/RecycleBin.swift`](Sources/TavernPocket/Services/RecycleBin.swift)、[`Views/RecycleBinView.swift`](Sources/TavernPocket/Views/RecycleBinView.swift) | 逐项文件、旧库迁移、系统文件共享、事务恢复、外部删除及空间统计 |
| [输入草稿](docs/RESOURCE_STORAGE.md) | [`Services/ChatDraftPersistence.swift`](Sources/TavernPocket/Services/ChatDraftPersistence.swift)、[`Models/ChatComposerState.swift`](Sources/TavernPocket/Models/ChatComposerState.swift) | 按会话保存、300ms独立小文件合批、离页/场景切换刷盘、恢复写入隔离 |
| [全局草稿本](docs/RESOURCE_STORAGE.md) | [`Models/ChatDraftNote.swift`](Sources/TavernPocket/Models/ChatDraftNote.swift)、[`Services/ChatDraftNotebook.swift`](Sources/TavernPocket/Services/ChatDraftNotebook.swift)、[`ChatDraftNotebookPersistence.swift`](Sources/TavernPocket/Services/ChatDraftNotebookPersistence.swift)、[`Views/ChatDraftNotebookSheet.swift`](Sources/TavernPocket/Views/ChatDraftNotebookSheet.swift) | 草稿列表、增删编辑、追加回填、逐项用户文件与冲突保护 |
| [整库迁移](docs/RESOURCE_STORAGE.md) | [`Services/AppBackup.swift`](Sources/TavernPocket/Services/AppBackup.swift)、[`BackupZIP.swift`](Sources/TavernPocket/Services/BackupZIP.swift)、[`BackupInstallation.swift`](Sources/TavernPocket/Services/BackupInstallation.swift)、[`AppStore+Recovery.swift`](Sources/TavernPocket/Services/AppStore+Recovery.swift)、[`Views/BackupSettingsSection.swift`](Sources/TavernPocket/Views/BackupSettingsSection.swift) | 后台 ZIP 导出、系统文件保存、备份校验和整库替换，见[资源存储](docs/RESOURCE_STORAGE.md) |
| [恢复](docs/RESOURCE_STORAGE.md) | [`Services/AppStore+Recovery.swift`](Sources/TavernPocket/Services/AppStore+Recovery.swift)、[`Views/RecoverySettingsView.swift`](Sources/TavernPocket/Views/RecoverySettingsView.swift) | 恢复默认偏好、确认后删除 App 专有资料及私有凭据文件、取消旧任务 |

### 编辑与诊断

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [开发者资源编辑](docs/DEVELOPER_AUTHORING.md) | [`Models/CharacterCardAuthoring.swift`](Sources/TavernPocket/Models/CharacterCardAuthoring.swift)、[`PresetEditingDraft.swift`](Sources/TavernPocket/Models/PresetEditingDraft.swift)、[`WorldBookEditingDraft.swift`](Sources/TavernPocket/Models/WorldBookEditingDraft.swift)、[`Services/AppStore+CharacterAuthoring.swift`](Sources/TavernPocket/Services/AppStore+CharacterAuthoring.swift)、[`AppStore+AssetAuthoring.swift`](Sources/TavernPocket/Services/AppStore+AssetAuthoring.swift)、[`Views/CharacterCardEditor.swift`](Sources/TavernPocket/Views/CharacterCardEditor.swift)、[`Views/DeveloperPresetEditor.swift`](Sources/TavernPocket/Views/DeveloperPresetEditor.swift)、[`Views/DeveloperWorldBookEditor.swift`](Sources/TavernPocket/Views/DeveloperWorldBookEditor.swift) | 草稿与正式角色、提示顺序和世界书条目的本机编辑与保存 |
| [逐消息生成日志](docs/DEVELOPER_AUTHORING.md) | [`Services/ChatGenerationLogs.swift`](Sources/TavernPocket/Services/ChatGenerationLogs.swift)、[`Views/ChatGenerationLogsView.swift`](Sources/TavernPocket/Views/ChatGenerationLogsView.swift) | 会话隔离的本机生成诊断及消息和回复版本筛选 |
| [开发者编辑](docs/DEVELOPER_AUTHORING.md) | [`Models/ItemContentTarget.swift`](Sources/TavernPocket/Models/ItemContentTarget.swift)、[`Services/AppStore+ContentEditing.swift`](Sources/TavernPocket/Services/AppStore+ContentEditing.swift)、[`Views/ItemContentView.swift`](Sources/TavernPocket/Views/ItemContentView.swift)、[`Views/LongTextEditor.swift`](Sources/TavernPocket/Views/LongTextEditor.swift)、[`PresetsView.swift`](Sources/TavernPocket/Views/PresetsView.swift) | 精确来源/路径及旧快照校验、文本/JSON编辑、生成参数表单与原子保存 |
| [日志导出](docs/DEVELOPER_AUTHORING.md) | [`Services/LogExport.swift`](Sources/TavernPocket/Services/LogExport.swift)、[`Views/LogExportControls.swift`](Sources/TavernPocket/Views/LogExportControls.swift) | 运行与生成日志按稳定身份选取，使用系统文件导出器保存 JSON |

### 会话与滚动

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [会话预览](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Models/TavernModels.swift`](Sources/TavernPocket/Models/TavernModels.swift)、[`Services/AppStore+Chat.swift`](Sources/TavernPocket/Services/AppStore+Chat.swift)、[`Services/MessagePresentationCache.swift`](Sources/TavernPocket/Services/MessagePresentationCache.swift)、[`Services/StatePersistence.swift`](Sources/TavernPocket/Services/StatePersistence.swift)、[`Views/ChatTranscriptView.swift`](Sources/TavernPocket/Views/ChatTranscriptView.swift) | 可见末条、显示正则摘要、入页补写与列表搜索 |
| [聊天](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Views/CharacterListView.swift`](Sources/TavernPocket/Views/CharacterListView.swift)、[`Views/ChatView.swift`](Sources/TavernPocket/Views/ChatView.swift) | 分栏选择、标题菜单、快捷区、更多菜单与输入，见[聊天页面实现](docs/CHAT_PAGE_IMPLEMENTATION.md) |
| [聊天展示与定位](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Views/ChatTranscriptView.swift`](Sources/TavernPocket/Views/ChatTranscriptView.swift)、[`ChatTranscriptList.swift`](Sources/TavernPocket/Views/ChatTranscriptList.swift)、[`ChatTranscriptLayoutContext.swift`](Sources/TavernPocket/Views/ChatTranscriptLayoutContext.swift) | 最新 N 条进入准备、布局合批、UUID 可复用列表、单目标平滑跟随、历史阅读保持、真实非零视口的生成归档交接 |
| [发送锚点与历史窗口](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Models/ChatTranscriptScrollPolicy.swift`](Sources/TavernPocket/Models/ChatTranscriptScrollPolicy.swift)、[`ChatTranscriptRenderWindow.swift`](Sources/TavernPocket/Models/ChatTranscriptRenderWindow.swift) | latest/submittedTurn/reading、轮次空间、历史加载窗口、自动展开数量、UUID 与挂载/有效视口测量规则；不裁切存档或上下文 |
| [消息动作与快捷工具](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Models/ChatTools.swift`](Sources/TavernPocket/Models/ChatTools.swift)、[`Services/AppStore+MessageActions.swift`](Sources/TavernPocket/Services/AppStore+MessageActions.swift)、[`Views/ChatMessageActions.swift`](Sources/TavernPocket/Views/ChatMessageActions.swift)、[`Views/ChatView.swift`](Sources/TavernPocket/Views/ChatView.swift)、[`Views/ChatToolsSettingsView.swift`](Sources/TavernPocket/Views/ChatToolsSettingsView.swift) | 系统长按操作、原文编辑/复制/删除/收藏、分支复制及聊天导航、更多菜单与左右快捷工具共用分组、右侧自动悬浮窗/收藏默认值 |
| [聊天上下文](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Views/ChatContextSheets.swift`](Sources/TavernPocket/Views/ChatContextSheets.swift) | 人设卡快捷选择、当前角色脚本开关、当前聊天/角色/消息/角色脚本变量编辑 |
| [原生输入通道](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Models/ChatComposerState.swift`](Sources/TavernPocket/Models/ChatComposerState.swift)、[`Views/ChatView.swift`](Sources/TavernPocket/Views/ChatView.swift) | 按聊天busy/Submission与展示租约、独立草稿观察、焦点和真实几何、脚本最小聊天栏锚点 |
| [消息派生与头像](docs/CHAT_PAGE_IMPLEMENTATION.md) | [`Services/MessagePresentationCache.swift`](Sources/TavernPocket/Services/MessagePresentationCache.swift)、[`AvatarThumbnailStore.swift`](Sources/TavernPocket/Services/AvatarThumbnailStore.swift) | 有界显示缓存、原生 ImageIO 下采样 |

### 会话缓存

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [展开期视觉与网页缓存](docs/CHAT_SESSION_CACHE.md) | [`Views/ChatMessageDocumentCache.swift`](Sources/TavernPocket/Views/ChatMessageDocumentCache.swift)、[`ChatTranscriptLayoutContext.swift`](Sources/TavernPocket/Views/ChatTranscriptLayoutContext.swift) | 按展开生命周期保持视觉投影/DOM，真实准备完成后提交缓存访问，离页有界停放与认领 |
| [展开与交互文档生命周期](docs/CHAT_SESSION_CACHE.md) | [`Views/ChatMessageDocumentCache.swift`](Sources/TavernPocket/Views/ChatMessageDocumentCache.swift)、[`Views/HelperBrowserView.swift`](Sources/TavernPocket/Views/HelperBrowserView.swift)、[`Services/ConversationSessionCache.swift`](Sources/TavernPocket/Services/ConversationSessionCache.swift) | 展开与单元格挂载分离，离页按[会话缓存](docs/CHAT_SESSION_CACHE.md)规则停放或释放文档 |

### 提示与消息

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [提示词](docs/CHAT_COMPATIBILITY.md) | [`Services/PromptBuilder.swift`](Sources/TavernPocket/Services/PromptBuilder.swift)、[`WorldInfoSelection.swift`](Sources/TavernPocket/Services/WorldInfoSelection.swift)、[`NativeWorldInfoRetriever.swift`](Sources/TavernPocket/Services/NativeWorldInfoRetriever.swift) | actor 后台组装、预设顺序、宏、人设卡、世界书适配、本机句子向量与聊天组装 |
| [提示模板与变量快照](docs/PROMPT_TEMPLATES.md) | [`Services/PromptTemplateRenderer.swift`](Sources/TavernPocket/Services/PromptTemplateRenderer.swift)、[`PromptTemplateVariables.swift`](Sources/TavernPocket/Services/PromptTemplateVariables.swift)、[`HelperImportedVariables.swift`](Sources/TavernPocket/Services/HelperImportedVariables.swift)、[`Resources/TavernPromptTemplates.js`](Sources/TavernPocket/Resources/TavernPromptTemplates.js) | 独立请求 realm、原版 EJS 编译、只读变量与世界书包含、JSON/YAML 数据宏 |
| [开场白](docs/CHAT_COMPATIBILITY.md) | [`Models/TavernModels.swift`](Sources/TavernPocket/Models/TavernModels.swift)、[`Services/AppStore+Chat.swift`](Sources/TavernPocket/Services/AppStore+Chat.swift)、[`Views/GreetingSelectionView.swift`](Sources/TavernPocket/Views/GreetingSelectionView.swift)、[`ChatContextSheets.swift`](Sources/TavernPocket/Views/ChatContextSheets.swift) | 默认/备选投影、选择状态、宏/正则、默认历史保护与按卡启用的重置兼容 |
| [回复版本](docs/CHAT_COMPATIBILITY.md) | [`Models/ChatMessageVariant.swift`](Sources/TavernPocket/Models/ChatMessageVariant.swift)、[`Services/AppStore+Variants.swift`](Sources/TavernPocket/Services/AppStore+Variants.swift)、[`Views/ChatResponseControls.swift`](Sources/TavernPocket/Views/ChatResponseControls.swift) | 当前轮重生成、版本选择、独立消息变量与运行上下文 |
| [正则目录与运行](docs/CHAT_COMPATIBILITY.md) | [`Services/AppStore+Regex.swift`](Sources/TavernPocket/Services/AppStore+Regex.swift)、[`Views/RegexManagementView.swift`](Sources/TavernPocket/Views/RegexManagementView.swift)、[`Resources/TavernRegexEngine.js`](Sources/TavernPocket/Resources/TavernRegexEngine.js) | 全局、角色、预设与插件规则的来源目录、稳定开关身份及分阶段运行 |

### 模型与语音

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [应用网络配置](docs/API_CONNECTIONS.md) | [`Info.plist`](Sources/TavernPocket/Info.plist)、[`TavernPocket.xcodeproj`](TavernPocket.xcodeproj) | 生成式应用信息与 WebKit 导入内容的 ATS 例外；URLSession 不增加全局豁免 |
| [API 密钥输入](docs/API_CONNECTIONS.md) | [`Views/APIKeyField.swift`](Sources/TavernPocket/Views/APIKeyField.swift) | 聊天连接成功与已存密钥使用圆点遮挡，行尾清空草稿。语音沿用普通输入 |
| [本地凭据](docs/API_CONNECTIONS.md) | [`Services/LocalCredentialStore.swift`](Sources/TavernPocket/Services/LocalCredentialStore.swift)、[`SpeechCredentialStore.swift`](Sources/TavernPocket/Services/SpeechCredentialStore.swift)、[`AppStore.swift`](Sources/TavernPocket/Services/AppStore.swift)、[`AppStore+Recovery.swift`](Sources/TavernPocket/Services/AppStore+Recovery.swift) | 聊天/语音共用 App 私有密钥存储、按连接隔离、排除备份、随全部数据删除 |
| [文字转语音](docs/SPEECH_PLAYBACK.md) | [`Models/SpeechPlaybackConfiguration.swift`](Sources/TavernPocket/Models/SpeechPlaybackConfiguration.swift)、[`Services/AppStore+SpeechPlayback.swift`](Sources/TavernPocket/Services/AppStore+SpeechPlayback.swift)、[`SpeechCredentialStore.swift`](Sources/TavernPocket/Services/SpeechCredentialStore.swift)、[`SpeechTextContent.swift`](Sources/TavernPocket/Services/SpeechTextContent.swift)、[`SpeechSynthesisClient.swift`](Sources/TavernPocket/Services/SpeechSynthesisClient.swift)、[`SpeechPlaybackSession.swift`](Sources/TavernPocket/Services/SpeechPlaybackSession.swift)、[`Views/SpeechPlaybackSettingsView.swift`](Sources/TavernPocket/Views/SpeechPlaybackSettingsView.swift)、[`ChatSpeechPlaybackView.swift`](Sources/TavernPocket/Views/ChatSpeechPlaybackView.swift) | 系统本机朗读、独立可选接口、正文准备、分段播放与取消 |
| [失败解释](docs/API_CONNECTIONS.md) | [`Services/GenerationFailure.swift`](Sources/TavernPocket/Services/GenerationFailure.swift) | 生成前连接预检、HTTP/网络/空响应解释、密钥脱敏后详情 |
| [API 连接与目录](docs/API_CONNECTIONS.md) | [`Models/APIConnectionModels.swift`](Sources/TavernPocket/Models/APIConnectionModels.swift)、[`Services/APIConnectionManager.swift`](Sources/TavernPocket/Services/APIConnectionManager.swift)、[`Services/GenerationFailure.swift`](Sources/TavernPocket/Services/GenerationFailure.swift)、[`Views/APIProfileEditor.swift`](Sources/TavernPocket/Views/APIProfileEditor.swift)、[`Views/ChatConnectionMenu.swift`](Sources/TavernPocket/Views/ChatConnectionMenu.swift)、[`Services/OpenAICompatibleClient.swift`](Sources/TavernPocket/Services/OpenAICompatibleClient.swift)、[`Services/ExternalServiceConsent.swift`](Sources/TavernPocket/Services/ExternalServiceConsent.swift)、[`Views/ExternalServiceConsentSection.swift`](Sources/TavernPocket/Views/ExternalServiceConsentSection.swift) | 目录连接、手动配置检查、接收方授权和发送资格 |

### 生成生命周期

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [流式与思考](docs/STREAMING_AND_REASONING.md) | [`Models/ChatGenerationModels.swift`](Sources/TavernPocket/Models/ChatGenerationModels.swift)、[`APIStreamingModels.swift`](Sources/TavernPocket/Models/APIStreamingModels.swift)、[`Models/APITransportTypes.swift`](Sources/TavernPocket/Models/APITransportTypes.swift)、[`Services/SSEDecoder.swift`](Sources/TavernPocket/Services/SSEDecoder.swift)、[`APIStreamDecoder.swift`](Sources/TavernPocket/Services/APIStreamDecoder.swift)、[`APIStreamingClient.swift`](Sources/TavernPocket/Services/APIStreamingClient.swift)、[`AppStore+Generation.swift`](Sources/TavernPocket/Services/AppStore+Generation.swift)、[`Views/ReasoningView.swift`](Sources/TavernPocket/Views/ReasoningView.swift)、[`StreamingMessageView.swift`](Sources/TavernPocket/Views/StreamingMessageView.swift) | 原生 SSE、有界累计快照、生成 session 显式订阅、可观察增量文字与 SwiftUI 单一尺寸所有权、思考分离、停止与部分内容归档 |
| [生成正则与终结](docs/STREAMING_AND_REASONING.md) | [`Services/GenerationRegexProcessor.swift`](Sources/TavernPocket/Services/GenerationRegexProcessor.swift)、[`Services/AppStore+Generation.swift`](Sources/TavernPocket/Services/AppStore+Generation.swift) | 请求与终结阶段正则、停止及截断后的部分归档。流式增量不运行实时正则 |
| [多聊天生成调度](docs/STREAMING_AND_REASONING.md) | [`Services/AppStore+GenerationRegistry.swift`](Sources/TavernPocket/Services/AppStore+GenerationRegistry.swift)、[`AppStore+Generation.swift`](Sources/TavernPocket/Services/AppStore+Generation.swift) | 按聊天 active/finishing、按操作任务、配置捕获/恢复、错误归属、停止与删除隔离 |
| [生成后台执行与恢复](docs/STREAMING_AND_REASONING.md) | [`Services/GenerationBackgroundExecution.swift`](Sources/TavernPocket/Services/GenerationBackgroundExecution.swift)、[`AppStore+BackgroundGeneration.swift`](Sources/TavernPocket/Services/AppStore+BackgroundGeneration.swift) | 逐操作有限 UIKit 租约/到期取消、多文件私有恢复记录、原操作幂等归档 |

### 网页与脚本

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [Helper 数据投影缓存](docs/RENDERING_AND_SCRIPTS.md) | [`Services/HelperSnapshotProjectionCache.swift`](Sources/TavernPocket/Services/HelperSnapshotProjectionCache.swift) | 单桥逐消息、脚本/按钮/变量、预设及正则派生值复用；不裁剪数据或改变接口 |
| [脚本目录与只读宿主数据](docs/RENDERING_AND_SCRIPTS.md) | [`Resources/TavernScriptHost.js`](Sources/TavernPocket/Resources/TavernScriptHost.js)、[`TavernHostData.js`](Sources/TavernPocket/Resources/TavernHostData.js) | 真实启用脚本顺序、作者设置挂载、当前角色/语言/世界书原始数据接口 |
| [代码高亮与诊断](docs/RENDERING_AND_SCRIPTS.md) | [`Services/CodeSyntaxHighlighter.swift`](Sources/TavernPocket/Services/CodeSyntaxHighlighter.swift)、[`ChatDiagnostics.swift`](Sources/TavernPocket/Services/ChatDiagnostics.swift) | 离线 highlight.js actor/精确 token 投影、有界缓存；Debug 结构日志 |
| [MVU 与变量保存](docs/MVU_VARIABLES.md) | [`Models/ChatGenerationModels.swift`](Sources/TavernPocket/Models/ChatGenerationModels.swift)、[`Services/AppStore+GenerationVariables.swift`](Sources/TavernPocket/Services/AppStore+GenerationVariables.swift)、[`TavernHelperBridge.swift`](Sources/TavernPocket/Services/TavernHelperBridge.swift)、[`AppStore+Generation.swift`](Sources/TavernPocket/Services/AppStore+Generation.swift)、[`Resources/TavernHelperBridge.js`](Sources/TavernPocket/Resources/TavernHelperBridge.js) | 变量作用域、基线、消息/回复身份、按聊天临时记录与旧档迁移、归档/恢复 |
| [聊天扩展按钮与执行回执](docs/RENDERING_AND_SCRIPTS.md#角色脚本按钮与浮窗) | [`Models/ScriptActionModels.swift`](Sources/TavernPocket/Models/ScriptActionModels.swift)、[`Services/AppStore+Scripts.swift`](Sources/TavernPocket/Services/AppStore+Scripts.swift)、[`Services/ScriptActionExecutionController.swift`](Sources/TavernPocket/Services/ScriptActionExecutionController.swift)、[`Views/CharacterScriptActionBar.swift`](Sources/TavernPocket/Views/CharacterScriptActionBar.swift)、[`HelperBrowserView.swift`](Sources/TavernPocket/Views/HelperBrowserView.swift) | 当前聊天跨来源按钮目录、ChatScriptActionBar 前两项与更多菜单、运行锁、异步处理器与写入结果、作者通知、变量变化及错误摘要 |
| [脚本浮窗与操作按钮](docs/RENDERING_AND_SCRIPTS.md) | [`Views/CharacterScriptOverlay.swift`](Sources/TavernPocket/Views/CharacterScriptOverlay.swift)、[`CharacterScriptActionBar.swift`](Sources/TavernPocket/Views/CharacterScriptActionBar.swift)、[`Resources/TavernScriptOverlay.js`](Sources/TavernPocket/Resources/TavernScriptOverlay.js)、[`TavernPopup.js`](Sources/TavernPocket/Resources/TavernPopup.js) | 角色/预设独立脚本宿主、父文档节点来源、浮窗入口、Popup 子集、独立弹窗与紧凑胶囊按钮 |
| [脚本窗口会话](docs/RENDERING_AND_SCRIPTS.md) | [`Views/ScriptWindowSession.swift`](Sources/TavernPocket/Views/ScriptWindowSession.swift)、[`ScriptRunnerView.swift`](Sources/TavernPocket/Views/ScriptRunnerView.swift)、[`CharacterScriptOverlay.swift`](Sources/TavernPocket/Views/CharacterScriptOverlay.swift)、[`HelperBrowserView.swift`](Sources/TavernPocket/Views/HelperBrowserView.swift) | 左侧胶囊切换/右侧退出、按来源独立文档与前台复用、同源配套库、执行所有权、切源/退出前排空与保存 |
| [输入与 Slash 管道](docs/RENDERING_AND_SCRIPTS.md) | [`Services/HelperSlashPipeline.swift`](Sources/TavernPocket/Services/HelperSlashPipeline.swift)、[`Resources/TavernHelperBridge.js`](Sources/TavernPocket/Resources/TavernHelperBridge.js) | 输入只改 composer、同源 iframe 有序发送、send/trigger 分离 |
| [公开宿主模块](docs/RENDERING_AND_SCRIPTS.md) | [`Resources/TavernHostModules.js`](Sources/TavernPocket/Resources/TavernHostModules.js) | 模块入口与真实上下文绑定、显式导出及能力查询 |
| [预设前端数据接口](docs/RENDERING_AND_SCRIPTS.md) | [`Services/HelperPresetAdapter.swift`](Sources/TavernPocket/Services/HelperPresetAdapter.swift)、[`TavernHelperBridge+Presets.swift`](Sources/TavernPocket/Services/TavernHelperBridge+Presets.swift)、[`Resources/TavernHelperBridge.js`](Sources/TavernPocket/Resources/TavernHelperBridge.js)、[`TavernHostModules.js`](Sources/TavernPocket/Resources/TavernHostModules.js) | Helper/原版设置双向投影、启停与 prompt_order 协调、稳定 ID 三方合并、保存中编辑重定基线、PromptManager 数据入口、原子保存 |
| [网页资源导出](docs/RENDERING_AND_SCRIPTS.md) | [`Services/HelperResourceExporter.swift`](Sources/TavernPocket/Services/HelperResourceExporter.swift)、[`Resources/TavernResourceExport.js`](Sources/TavernPocket/Resources/TavernResourceExport.js)、[`Views/HelperBrowserView.swift`](Sources/TavernPocket/Views/HelperBrowserView.swift) | Blob/data 分块导出、WKDownload、临时文件与系统共享；按文档释放 |
| [原生 Markdown](docs/RENDERING_AND_SCRIPTS.md) | [`Services/NativeMarkdownContent.swift`](Sources/TavernPocket/Services/NativeMarkdownContent.swift)、[`Views/NativeMarkdownView.swift`](Sources/TavernPocket/Views/NativeMarkdownView.swift)、[`Services/ChatTextStyler.swift`](Sources/TavernPocket/Services/ChatTextStyler.swift)、[`Services/CodeSyntaxHighlighter.swift`](Sources/TavernPocket/Services/CodeSyntaxHighlighter.swift) | Foundation 块级语义投影、标题、嵌套列表、引用、代码、表格、图片及主题文字。显示投影和代码高亮各自复用有界缓存。 |
| [渲染与脚本接口](docs/RENDERING_AND_SCRIPTS.md) | [`Services/TavernHelperBridge.swift`](Sources/TavernPocket/Services/TavernHelperBridge.swift)、[`MessageHTMLContent.swift`](Sources/TavernPocket/Services/MessageHTMLContent.swift)、[`Views/HelperBrowserView.swift`](Sources/TavernPocket/Views/HelperBrowserView.swift)、[`Resources/TavernHelperBridge.js`](Sources/TavernPocket/Resources/TavernHelperBridge.js)、[`Views/MessageHTMLWebView.swift`](Sources/TavernPocket/Views/MessageHTMLWebView.swift)、[`Services/TavernHelperRuntime.swift`](Sources/TavernPocket/Services/TavernHelperRuntime.swift) | App 自带 WebKit、HTML/CSP、原生数据接口、归档与生成中消息快照、先同步后派发事件、脚本按钮 |

### 插件与资源

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [插件](docs/PLUGIN_COMPATIBILITY.md) | [`PluginModels`](Sources/TavernPocket/Models/PluginModels.swift)、[`PluginManager`](Sources/TavernPocket/Services/PluginManager.swift)、[`PluginSourceDownloader`](Sources/TavernPocket/Services/PluginSourceDownloader.swift)、[`GitHubPluginDownloader`](Sources/TavernPocket/Services/GitHubPluginDownloader.swift)、[`PluginArchiveReader`](Sources/TavernPocket/Services/PluginArchiveReader.swift)、[`PluginAdapter`](Sources/TavernPocket/Services/PluginAdapter.swift)、[`NativePluginRuntime`](Sources/TavernPocket/Services/NativePluginRuntime.swift)、[`Views/PluginsView.swift`](Sources/TavernPocket/Views/PluginsView.swift)、[`Views/PluginSettingsView.swift`](Sources/TavernPocket/Views/PluginSettingsView.swift) | URL 校验、下载直链/发布包/快照、ZIP 解压、兼容分类、模块转译与运行状态 |
| [聊天后台脚本与自动事件](docs/RUNTIME_RESOURCE_LOADING.md) | [`Services/ConversationScriptRuntimeOwner.swift`](Sources/TavernPocket/Services/ConversationScriptRuntimeOwner.swift)、[`Views/ScriptWindowSession.swift`](Sources/TavernPocket/Views/ScriptWindowSession.swift) | 轻量可见/生成租约、来源捕获、异步启动、已注册事件/写入等待及未就绪目标有界补投 |
| [资源加载性能与运行设置](docs/RUNTIME_RESOURCE_LOADING.md) | [docs/RUNTIME_RESOURCE_LOADING.md](docs/RUNTIME_RESOURCE_LOADING.md) | 资源许可、缓存与性能 |
| [资源进度与重载](docs/RUNTIME_RESOURCE_LOADING.md) | [`Services/HelperResourceLoadProgress.swift`](Sources/TavernPocket/Services/HelperResourceLoadProgress.swift)、[`HelperResourceNetworking.swift`](Sources/TavernPocket/Services/HelperResourceNetworking.swift)、[`Resources/TavernResourceObserver.js`](Sources/TavernPocket/Resources/TavernResourceObserver.js)、[`Views/HelperBrowserView.swift`](Sources/TavernPocket/Views/HelperBrowserView.swift)、[`ScriptRunnerView.swift`](Sources/TavernPocket/Views/ScriptRunnerView.swift) | 真实已发现资源计数、失败/长等待、保存后刷新及按运行面共享私有缓存 |
| [外部资源许可](docs/RUNTIME_RESOURCE_LOADING.md) | [`Services/HelperExternalResourceConsent.swift`](Sources/TavernPocket/Services/HelperExternalResourceConsent.swift)、[`Models/TavernHelperModels.swift`](Sources/TavernPocket/Models/TavernHelperModels.swift)、[`MessageHTMLContent.swift`](Sources/TavernPocket/Services/MessageHTMLContent.swift) | 首次依赖预检、动态阻拦兜底、一次持久全局授权、旧 CSP 文档升级、撤销 |
| [资源请求与隔离页反馈](docs/RUNTIME_RESOURCE_LOADING.md) | [`Services/HelperResourceNetworking.swift`](Sources/TavernPocket/Services/HelperResourceNetworking.swift)、[`Resources/TavernResourceNetworking.js`](Sources/TavernPocket/Resources/TavernResourceNetworking.js)、[`TavernResourceObserver.js`](Sources/TavernPocket/Resources/TavernResourceObserver.js)、[`Views/HelperBrowserView.swift`](Sources/TavernPocket/Views/HelperBrowserView.swift) | 标准显式资源代理、有界传输/排队/取消、只读请求瞬时错误恢复、所有 frame 的只读 CSP/资源状态、原生调用来源校验 |
| [脚本管理](docs/PLUGIN_COMPATIBILITY.md) | [`Services/AppStore+Scripts.swift`](Sources/TavernPocket/Services/AppStore+Scripts.swift)、[`Views/ScriptRunnerView.swift`](Sources/TavernPocket/Views/ScriptRunnerView.swift) | 主库/已移除库独立导航、角色/预设来源二级列表、启停、导入、运行、软删除与迁移 |

### 布局与主题

| 功能 | 源码与配置 | 维护范围 |
| --- | --- | --- |
| [主题与聊天颜色](docs/APPEARANCE_AND_RECOVERY.md) | [`Models/ChatAppearance.swift`](Sources/TavernPocket/Models/ChatAppearance.swift)、[`AppTheme.swift`](Sources/TavernPocket/Models/AppTheme.swift)、[`Services/AppStore+Appearance.swift`](Sources/TavernPocket/Services/AppStore+Appearance.swift)、[`ChatTextStyler.swift`](Sources/TavernPocket/Services/ChatTextStyler.swift)、[`Views/ThemeSettingsView.swift`](Sources/TavernPocket/Views/ThemeSettingsView.swift) | 主题持久化与来源继承、原生语义文字颜色、简单 inline HTML、CSS 变量桥 |
| [相册背景](docs/APPEARANCE_AND_RECOVERY.md) | [`Services/ChatBackgroundStore.swift`](Sources/TavernPocket/Services/ChatBackgroundStore.swift)、[`Views/ChatBackgroundView.swift`](Sources/TavernPocket/Views/ChatBackgroundView.swift) | 系统选图、后台下采样与模糊缓存、本机图片生命周期 |
| [大屏与折叠界面](docs/ADAPTIVE_LAYOUT.md) | [`Views/RootView.swift`](Sources/TavernPocket/Views/RootView.swift)、[`CharacterListView.swift`](Sources/TavernPocket/Views/CharacterListView.swift)、[`ChatView.swift`](Sources/TavernPocket/Views/ChatView.swift)、聊天视口/HTML 宿主 | size class 自适应导航、同一聊天选择、可读内容列与当前窗口几何 |

## 分层实现规范

- 使用 Swift 6、SwiftUI Observation 和 iOS 18 部署目标；优先遵循平台控件与系统生命周期。
- **模型层**：使用 Codable 值类型表示角色卡、预设、世界书、人设卡、会话、消息和设置。保留导入数据中的未知字段；新增字段提供旧存档兼容解码。来源数据与本机运行开关、选择状态等覆盖值分开保存。
- **服务层**：集中处理导入、提示词组装、网络请求、持久化、调度与兼容适配。视图不得复制格式解析、协议映射或业务写盘逻辑。耗时解析放入适合的 actor/后台任务，并对取消、会话身份和失败回滚作显式处理。
- **状态与持久化**：会话由稳定 UUID 关联角色卡，同一角色卡可有多个会话。异步请求捕获发起时的会话/消息/回复版本身份，只写回该身份；旧数据读取失败不得覆盖有效资料。密钥只经本机凭据存储，不进入日志、导出或脚本上下文。
- **SwiftUI 界面层**：视图负责呈现状态和调度动作；状态变更由明确的模型或服务所有者完成。遵循系统导航、表单、可访问性和动态字体行为，避免在视图中加入并行的业务状态。
- **网页与脚本层**：Markdown 和静态 HTML 优先使用本机渲染，交互式 HTML 由 WebKit 承载。脚本通过已登记的原生桥接契约读取或修改数据；按来源隔离运行状态和文档生命周期。不得以模拟完整 SillyTavern DOM 或私有模块的方式宣称兼容。
- **插件层**：下载、解包、格式适配和执行状态分开建模。下载成功不等于可运行；接口支持范围以[接口清单](docs/SUPPORTED_INTERFACES.md)记录的实际实现为准。
- **性能与缓存**：缓存只服务于派生展示或重复解析，必须有明确身份键、容量边界和失效规则，不裁切存档或提示上下文。未经测量不报告设备性能提升比例。
