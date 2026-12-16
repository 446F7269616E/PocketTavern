# iOS 插件兼容层

本页的脚本与插件能力适用于完整版。App Store 版保留本地正则 JSON 导入、启停和编辑。参见[构建版本](../DEVELOPMENT.md#构建版本与功能差异)。

## 可执行内容授权（2026-11-29）

首次启用安装型脚本或插件会显示权限范围。确认后沿用原有脚本、正则和目录默认开关。旧存档标记启用、从存档还原、外部编辑文件和下载新版本时都校验本机授权。可执行内容或下载版本变化需要再次确认，停用或删除可撤销授权。纯正则包沿用原开关。见[插件权限清单](RENDERING_AND_SCRIPTS.md#插件权限清单2026-11-29)。

## 扩展包的本机适配（2026-11-25）

ZIP、GitHub 快照及内部目录导入统一按 `manifest.json`、JS 入口和包内结构识别。满足原生桥约束的入口可编译为本机模块。其余包有独立脚本或正则时按数据导入，空包留作快照。仓库地址与版本只用于下载、更新和展示。旧浏览器归档继续按旧记录读取，其原生偏好迁移与资料启用状态沿用原存档。

## 脚本附加提示词（2026-11-22 当前）

| 入口 | 发送行为 |
| --- | --- |
| `injectPrompts(prompts, {once})` | 在当前聊天的活动脚本文档中登记。按 ID 更新，返回 `uninject()`，只移除该次登记；`uninjectPrompts(ids)` 按 ID 移除当前文档的登记。关闭来源后不再采集其提示。 |
| `generate({injects})` | 接受同形状但省略 ID 的单轮注入。监听 `GENERATION_REQUESTED` 后取值，合并本聊天已登记的提示。 |
| `tavern_events.GENERATION_AFTER_COMMANDS` | 原生发起的生成，在原生开始事件之后、采集提示和变量之前交付给已就绪脚本。参数依次为生成类型、空选项对象和 `false`。未就绪来源不补投本次发送钩子。 |

支持 `position: in_chat/none`、非负整数 `depth`、三种消息角色、字符串 `content`、布尔 `should_scan` 和同步/异步布尔 `filter`。`should_scan: true` 将渲染后的文本用于世界书关键字扫描。`none` 不发给模型。已启用的一次性提示在本轮准备采集中领取，即使后续请求失败也不会重放。登记随运行文档存活，运行面重建时可由作者脚本重新登记。合并上限为 128 项和 512 KiB 正文，各活动文档的筛选有 15 秒截止。独立预设管理页不消费聊天注入。

Helper Raw 仍要求作者提供完整角色/正文顺序。Raw 的注入选项与占位项、未适配的 `overrides`、原生扩展私有提示拦截器仍缺少消费端。Helper 的生成返回与流式事件保留完整的接收正文。原生自动归档另有 source 正则阶段。

## 脚本生成配置与事件回填（2026-11-18 当前）

Helper `generate`、`generateRaw` 的 `preset_name` 缺省或为 `in_use` 时沿用原运行上下文的预设；明确指定名称时，要求本机存在唯一同名预设。目标预设只提供本次提示和生成参数，不改变全局选择，不启动目标脚本，正则仍取原运行上下文。`generateRaw` 的提示顺序继续完全由调用者提供。

| 参数 | 实际消费与校验 |
| --- | --- |
| `preset_name`、`generation_id` | 可选非空字符串；找不到或无法唯一确定预设时失败 |
| `user_input` | 可选字符串；普通生成先加入临时历史，Raw 在完整消息数组后追加；不写入聊天 |
| `max_chat_history` | 仅普通生成接受非负整数或 `all`；先裁已有历史，再加入临时输入 |
| `injects` | 仅普通生成接受本轮注入数组，按上方契约消费 |
| `should_stream` | 可选布尔值，缺省 false；字符串或其他类型不转为默认值 |
| `ordered_prompts` | 仅 Raw 接受；每项只含 `role`、`content`，角色须为 system/user/assistant，正文须为字符串 |

未知顶层配置、方法不适用的参数，以及 tools/image/overrides/custom_api/should_return_reasoning/should_silence/tool_choice/json_schema 等尚未适配选项明确报错。Raw 占位符及省略完整消息数组的默认构造仍未适配。

`GENERATION_REQUESTED` 先交付本次可修改的配置，等待监听完成后再捕获送往原生桥的配置；监听器修改 `user_input`、`preset_name` 等受支持字段会进入同一次请求。请求的 generation ID 在请求、开始、流式和结束事件中保持同一身份。普通生成保留 source/prompt 正则各一阶段，Raw 不额外重排或执行这些阶段。

参考：[ST 扩展生成 API](https://docs.sillytavern.app/for-contributors/writing-extensions/#generating-text)。

## 独立资源文件（2026-11-11 当前）

`PluginResourcePersistence` 将旧私有 plugins.json 迁移为 Documents/TavernPocket/Plugins 内逐项权威文件，私有索引保留原 UUID；原始包迁至 PluginSnapshots。写入先协调目录并合并外部删除/修改，再提交索引；系统删除记录后停止原运行上下文并移除相应快照，不让旧设置保存恢复已删插件。快照可单独移除，已嵌入运行记录的源码仍由插件记录持有。插件协议、转译和执行能力已复核无变化；详见 [资源存储](RESOURCE_STORAGE.md)。

## 模块与入口

| 模块 | 职责 |
| --- | --- |
| `Models/PluginModels.swift` | 安装记录、无损 manifest、运行能力、正则及进度 |
| `Services/PluginSourceDownloader.swift` | 校验资源 URL，处理 HTTPS 文件和兼容仓库地址，下载进度与内容版本 |
| `Services/GitHubPluginDownloader.swift` | 最新正式 release、固定 commit、发布附件或文件快照 |
| `Services/PluginArchiveReader.swift` | 标准 ZIP 的 stored/deflate、入口及目录前缀识别 |
| `Services/PluginAdapter.swift` | 脚本/正则识别、标准 ES 模块有限转译、兼容性分类 |
| `Services/NativePluginRuntime.swift` | JavaScriptCore 同步事件、上下文、命令和正则桥 |
| `Services/PluginManager.swift` | 独立原子存档、启停、更新、删除、运行调度 |
| `Views/PluginsView.swift` | 原生脚本管理与 URL 导入、版本与适配状态 |
| `Services/AppStore+Scripts.swift`、`Views/ScriptRunnerView.swift` | 来源隔离、逐项开关、导入、查看/共享、软删除与运行界面 |
| `Services/TavernHelperBridge.swift`、`Views/HelperBrowserView.swift` | App 自带浏览器与原生数据桥；详见渲染文档 |

插件包记录在 commit 时通过共享 ItemNaming 分配唯一显示名称，同名新记录自动追加数字后缀；按 UUID/仓库更新时保留已保存的本机名称。此规则不改变 manifest、脚本名称、源 ID 或安装身份。

插件持久化独立于 AppState。各插件记录位于 Documents/TavernPocket/Plugins，下载文件存入 PluginSnapshots 下的独立目录。详见[资源存储](RESOURCE_STORAGE.md)。更新失败时保留原记录和文件，无法读取存档时禁止覆写为空。下载成功和原生可运行分别建模。新安装默认停用，用户开启后才处理扩展事件。脚本启用状态独立管理。当前来源中启用且满足资源许可的脚本随可见或生成中的聊天加载。手动窗口与后台执行共用同来源文档。

## 导入和下载（2026-11-27）

开发者模式启用后，原生内容页可编辑插件源码、清单、脚本正文/原始数据和正则 JSON；普通模式保持只读。`PluginManager.saveEditedContent` 校验源快照，保留插件 UUID、本机名称、settings、来源、启用状态与脚本/正则 ID，原子写盘失败回滚，成功后重置原生扩展会话缓存。原生扩展文本通过 JavaScriptCore 仅语法解析和既有能力扫描，不在保存时执行代码。

修改清单的 js/css/hooks/依赖或拦截器声明，会读取本机 snapshot 并通过现有 PluginAdapter 重建实际 moduleSource/兼容状态，不重新下载。若完整文件缺失、已有原生模块修改后无法重建，或原生源码已经单独修改而重建会覆盖它，保存明确报错，要求合并到完整插件包后导入。元数据直接更新本机 manifest；下载快照保留来源证据，不宣称同步上游仓库。脚本/正则写回实际运行库记录；角色、预设和全局设置的内嵌脚本写回对应 raw 路径，而非另存一份无法运行的预览副本。

完整脚本管理只在插件页；App 运行偏好只在“设置 → 聊天与脚本”，插件及脚本详情不再链接该设置。当前角色的脚本开关、按钮与浮窗由聊天页承接，跨来源目录管理仍保留在插件模块。详见 [渲染与脚本](RENDERING_AND_SCRIPTS.md)。

- 插件页和脚本管理共用 HTTPS URL 下载。支持 UTF-8 的 JS/MJS、script/folder JSON、脚本数组、SillyTavern 正则对象或数组，以及带插件清单的 ZIP。角色卡、预设和全局设置内嵌的脚本和正则随相应文件导入。内部目录读取继续用于 ZIP 解包和兼容处理。
- 可使用普通 HTTPS 下载直链，也兼容公开 GitHub 仓库根地址 `/owner/repo`（可带 `.git` 或尾部斜杠）、原始文件下载地址和可直接下载的发布附件。HTML 网页（包括 `/blob/` 和 `/tree/`）不作为安装内容。
- 仓库优先使用最新正式发布的可安装 ZIP 附件。无可用附件时使用发布标签对应的固定提交，无正式发布时使用默认分支的固定提交。草稿和预发布不参与选择。
- 发布包可以有公共目录前缀，按有效清单和 JS 入口定位。多个同级入口需要指明要导入的插件包。缺少已构建的 JS 时记录原因，保留仓库快照供查看。
- JS/JSON 直链下载上限为 32 MiB，ZIP 为 128 MiB。ZIP 解包支持 stored/deflate 并校验 CRC，拒绝加密、ZIP64、分卷、符号链接和越界路径。快照单文件上限 32 MiB，解压总量上限 128 MiB，最多 3,000 个文件。仓库子模块和符号链接记录未下载原因。
- 仓库源文件下载最多并行 4 项。表单显示进度、取消和错误。通过 HTTPS 保留下载链路，拒绝降级重定向或含用户凭据的地址。
- 不带查询参数的直链保存不含锚点的原地址，检查更新比较内容摘要。仓库更新按版本比较。带查询参数的链接仅用于当次下载，导入记录不保留其地址。新条目先以停用状态保存，可启用时询问用户。点“启用”只打开条目总开关，脚本沿用作者的 `enabled` 和文件夹状态，正则沿用 `disabled`；独立 JS/MJS 默认开启。点“暂不启用”保留停用条目。仅下载的快照直接保存。更新准备好后原子替换存档，保留可兼容的启用状态和设置。新版本不可运行或首次获得原生模块执行能力时停用。

## 支持矩阵

| 输入 | 实际支持 |
| --- | --- |
| 脚本树 | 来源隔离、文件夹初始停用继承、本机开关/软删除；WebKit 执行浏览器脚本，数据接口委托 Swift |
| 依赖桌面网页宿主的扩展包 | 保存原包与 manifest。包内可识别的独立脚本或正则可作为数据启用。网页入口依旧保存在快照中。 |
| 正则 JSON | JavaScript RegExp、flags、顺序、placement、disabled、markdownOnly/promptOnly、depth、`{{match}}`、编号/具名捕获组、trimStrings |
| 标准扩展的同步数据逻辑 | 有限 ES 模块转译、持久上下文、聊天事件、Slash 命令、扩展设置、聊天元数据 |
| 网页 UI、Extras、其他扩展依赖 | 下载并保存，显示未适配原因，禁止作为已兼容扩展启用 |

正则 placement 使用上游值：用户 1、助手 2、Slash 3、世界书 5、思考 6。`transform` 支持 `additionalScripts`，可接入当前卡和预设的 `extensions.regex_scripts`，支持 `isMarkdown` 与 `depth`。普通规则在 source 阶段运行；显示阶段再运行 markdownOnly，请求阶段再运行 promptOnly，避免重复处理。`substituteRegex` 的 RAW/ESCAPED 模式支持本机已知的数据宏；无法解析的查找宏跳过规则，执行宏和第三方注册宏保持未适配说明。replacement 与 trimStrings 使用同一受支持的数据宏上下文。无效模式保留原文本。

## 标准扩展桥的有限契约

扩展 ES 模块可引用快照内相对路径模块，并使用具名、default、namespace import；支持常见具名声明、default export 和具名列表。上游模块的 import 限定在已适配名字，拒绝动态模块、再导出、不支持的组合 import 或成员。转译使用词法定位顶层声明，不执行源文件来判断兼容性；循环依赖使用模块缓存。

原生提供以下接口：

- `SillyTavern.getContext()`：chat、characters、characterId、name1/name2、chatMetadata、extensionSettings，以及已列出的桥方法。未知属性运行时明确抛错。
- `eventSource.on/once/off/removeListener/emit`：APP_INITIALIZED/APP_READY 在订阅时执行，CHAT_CHANGED/MESSAGE_SENT/MESSAGE_RECEIVED/PRESET_CHANGED 由应用调度。消息事件参数是消息在 chat 中的索引。
- `SlashCommandParser.addCommandObject`、`SlashCommand.fromProps`、参数描述 fromProps、别名和具名参数默认值。支持同步 callback，空格和引号参数；返回值记入日志。复杂 STscript 管线和闭包语法未实现。
- `extension_settings` / `extensionSettings` 独立按插件保存；`chat_metadata` / `chatMetadata` 映射到当前对话变量。saveSettingsDebounced/saveMetadata 的修改由本地持久化负责。
- `executeSlashCommands` / `executeSlashCommandsWithOptions` 支持本插件注册命令、/echo、/getvar、/setvar 名称=值、/send；返回含 pipe 的结果。substituteParams 仅 char/user；console/toastr 写日志。
- 生命周期 activate/enable 可通过 manifest hooks 调用；install/update/delete/disable hooks 未执行。

仅支持同步回调：async/Promise 回调明确失败，不宣称异步完成。DOM、jQuery、浏览器存储、定时器、任意网络和后端服务不提供；也不传递 API 配置或 App 私有密钥。上下文支持 chat 消息内容修改、增删和对话变量；角色列表是当前角色的只读数据快照，修改角色卡未实现。

事件返回 `PluginRuntimeResult.messages` 和 `variables` 为完整快照；调用者必须写回事件对应的 conversationID。事件链依次接收上一扩展的成功修改，失败扩展的部分写入不落盘。出错的模块停用并返回具体原因，下次开启重新创建上下文。

## 上游依据与验证范围

- [官方安装入口与扩展管理](https://docs.sillytavern.app/extensions/)：原版支持通过 Git 仓库地址安装，原生版本改为发布/提交快照下载。
- [官方 UI Extensions 开发文档](https://docs.sillytavern.app/for-contributors/writing-extensions/)：核对 manifest、getContext、事件、设置、Slash 注册和扩展依赖的约定。浏览器扩展具有网页运行环境，本实现提供其中明确列出的原生子集。
- [上游正则引擎](https://github.com/SillyTavern/SillyTavern/blob/release/public/scripts/extensions/regex/engine.js)：核对 placement、scope、only 条件、捕获组替换和 trimStrings。

2026-10-16：插件设置以原生控件编辑已提供的字段，高级 JSON 单独收纳；脚本管理、默认入口迁移、App 自带运行环境、原生按钮、事件与性能边界见新渲染文档。

## 2026-10-17 格式与本机数据接口

导入优先保持 script/folder 格式；兼容 scripts 数组中含 name/content 而省略 type 的脚本，以及 tavern_helper.scripts、extensions.tavern_helper.scripts、extensions.TavernHelper_scripts 包装。嵌套 folder 的停用继承保持原有约定，来源 UUID 和原始 JSON 不丢失。只按数据形状识别，不执行下载内容来识别格式。

单个 `.js` 引用已列明的相对 SillyTavern 模块时，走与 ZIP 相同的 ES 模块转译和 JavaScriptCore 本机扩展桥，避免为纯数据扩展创建 WebView。依赖 DOM/定时器/未适配模块的此类脚本保存为需要适配并禁用；CDN ES 模块和普通浏览器脚本仍保留 WebKit 路径。不能把未知模块静默当作本机兼容。异步扩展回调限制保持不变。

本机扩展上下文的 swipe_id/swipes/variables/swipe_info 与 Swift 回复版本读写互通；`eventTypes` 和导入的 event_types 使用相同上游事件值。HTML 脚本的开场白切换、读取接口和未支持功能参见[原生渲染与脚本](RENDERING_AND_SCRIPTS.md)。

## 2026-10-17 正则边界与脚本查询修复

- 原文 source、显示 display 和请求 prompt 使用同一 `Resources/TavernRegexEngine.js` 语义。普通规则（两个 only 均 false）仅在 source 执行一次；markdownOnly 仅显示，promptOnly 仅请求；两个 only 都 true 时两条派生路径都执行，原文不改。JavaScriptCore 使用一个隔离环境和最多 256 个编译模式的缓存，WebKit 使用同一文件，不重复创建引擎。
- 顺序按上游 global → preset → character；本机插件导入的全局正则保留插件内/安装顺序。本机单条启停覆盖在原 raw JSON 之外；非法表达式保留原文。匹配替换、编号/具名捕获组、trimStrings 与 regex literal/flags 解析依据固定上游引擎及 utils.js。
- 显示和请求按真实消息楼层计算 depth（末楼 0），不把预设/人设卡/世界书注入误算成用户或助手聊天；世界书使用 placement 5 和原条目的 at_depth 深度。新输入、完成正文和完成思考的普通规则不传 depth，与官方 source 调用一致；暂停的部分输出保持原文。
- Helper `getTavernRegexes` 的 destination.display/prompt 直接对应 markdownOnly/promptOnly，修复反置，支持 placement 6、旧 scope 与 enable_state；无参数的旧入口按上游返回 global+character，不混入 preset。`formatAsTavernRegexedString` 是同步接口，使用已缓存原生规则投影、source/destination/depth/character_name；不写消息或源规则。其他未加载角色/预设的同步正则查询仍明确报错。
- `PluginManager.lastErrorMessage` 独立承载操作错误；成功管理操作清除错误、取消下载不作为错误。删除成功文案可以由 UI 移除而不丢失真实错误。

依据：[SillyTavern 06bde939 的 regex/engine.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/extensions/regex/engine.js)、同提交 `public/script.js`、`public/scripts/{utils,world-info}.js`。
