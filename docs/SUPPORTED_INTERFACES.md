# 当前可接入接口清单

核对日期：2026-12-16。本文以当前仓库实现为准。“提供符号”“数据可保存”“原生生成器实际消费”是不同层级，不能互相替代。这里只完成静态源码清点，不表示已经执行所有第三方脚本或通过设备运行验收。上游来源和本地适配位置见 [上游源码位置表](UPSTREAM_SOURCE_MAP.md)，详细生命周期见 [渲染与脚本契约](RENDERING_AND_SCRIPTS.md)。

## 1. 运行面与前提

完整版 Pocket Tavern + 提供下列脚本执行面。商店版 Pocket Tavern 保留本地导入、正则、原生 Markdown、静态 HTML、模型请求和语音。商店版关闭作者脚本、EJS、运行时 RPC、插件下载及渲染资源联网。共享数据字段可以随存档保留。详见[两版配置](../DEVELOPMENT.md#构建版本与功能差异)。

公开兼容入口中的 `TavernPocket`、原接口名、参数、事件、变量路径与历史存储标识保留。App 自有原生/脚本控件及诊断跟随 iOS 应用语言，当前支持简体中文与英文；导入内容和远端错误原文不自动翻译。不要以中文错误文本作为接口成功/失败协议，应依赖实际返回值、异常及事件契约。新增 `__tpUILanguage/__tpLocalize` 属于宿主内部语言层。版本和权限范围未因本地化扩大，详见 [语言与产品文档](LOCALIZATION.md)。

| 运行面 | 可用范围 | 前提与边界 |
| --- | --- | --- |
| 消息 HTML、角色脚本、聊天中的脚本悬浮窗 | 本文的 WebKit Helper、上下文、事件、变量、受管前端 | 消息脚本须完整展开；聊天独立来源在可见/生成租约内自动执行已启用且资源许可满足的脚本，原生窗口按显式入口呈现。绑定原聊天/消息/版本，停放期间撤销原生调用，过期/已删除目标拒绝写入 |
| 独立预设悬浮窗 | 当前预设、全局/预设/脚本/extension 变量、预设保存、按钮、主题、事件 | 仅明确点击入口才创建，预设库选用/滑动不运行隐藏宿主；无聊天、角色、输入框或生成权限，不借用选中聊天 |
| 同源受管 iframe | 继承所属宿主与脚本身份 | 作者 sandbox 保持；不凭资源诊断取得原生数据权限 |
| 隔离、跨域网页 | WebKit 浏览器能力、只读资源阻拦/状态报告 | 无完整 Helper、原生消息/变量/设置/网络桥权限 |
| 原生 JavaScriptCore 插件 | 本文第 8 节的独立同步子集 | 无 DOM、WebKit、网络；不能套用完整浏览器 Helper 清单 |

远程脚本、MVU 和作者 schema 工具来自用户导入资产或作者远程依赖；Vue、jQuery、lodash、marked、highlight.js、Zod、yaml 及 App 桥由应用随包提供，完整版提示阶段另用随包 EJS 编译器。外部资源另需全局许可；App 密钥不作为脚本数据公开。能力检测 `typeof`、`TavernPocket.getCapabilities()` 只能证明当前面有入口，还应核对该入口的限制。

## 2. WebKit 公开脚本函数

主入口：[TavernHelperBridge.js 的 `const helpers`](../Sources/TavernPocket/Resources/TavernHelperBridge.js#L799)。对象中函数同时赋给 `window` 与 `window.TavernHelper`；`getTavernContext` 在后续上下文初始化时补入。下面按职责列出全部公开函数名，保留实现中的拼写（例如 `substitudeMacros`）。

### 2.1 变量与消息

| 符号 | 当前行为 | 限制 |
| --- | --- | --- |
| `getVariables`、`getAllVariables` | 同步克隆读取，包含同宿主待保存投影；后者按实现合并全局、角色、脚本、聊天及当前消息之前的消息变量 | 不是全部作用域的嵌套数据库快照 |
| `replaceVariables`、`insertOrAssignVariables`、`insertVariables`、`deleteVariable`、`updateVariablesWith` | 整表替换、合并、保留已存在值、删除 lodash 路径、同步/异步 updater；进入共享有序写队列 | `replaceVariables` 等调用本身不返回持久化回执 Promise；立即读到工作值不等于已经写盘，退出流程会等待写队列 |
| `registerVariableSchema` | 在当前文档按 scope 登记 schema | 仅登记，不宣称自动执行任意 schema 校验、迁移或真实 MVU 解析 |
| `getChatMessages` | 范围/单索引读取，支持负索引、`{{lastMessageId}}`、role/hide_state 筛选及 `include_swipes` 投影 | 独立预设无聊天数据；`include_swipes=true` 投影移除当前页 `message/data/extra`，保留 swipes 系列 |
| `setChatMessages`、`setChatMessage` | 修改既有消息、隐藏/名称/变量/extra、选页和替换 swipe 数组。旧单条接口归入同一写通道 | 模型输出期间只允许纯变量补丁。成功归档后，受管脚本可在接收事件中按 UUID、版本和正文基线更新本轮回复正文。`refresh: 'none'` 不派发 `MESSAGE_UPDATED`。详见[归档契约](MVU_VARIABLES.md#回复归档与输入框操作) |
| `createChatMessages`、`deleteChatMessages`、`rotateChatMessages` | 插入、按序号删除、按 begin/middle/end 旋转现有区间，最终绑定真实消息身份 | 生成期间拒绝结构变更；插入点、范围及过期身份校验，不提供跨聊天写入 |
| `getLastMessageId`、`getCurrentMessageId` | 返回快照末尾索引、调用文档当前消息索引 | 当前消息接口需要消息运行上下文 |

模型自动展开 N 与读取相互独立：最新 N 仅计模型，用户/系统不收起且有独立文档资格，手动历史模型追加展开不挤掉自动 N；未展开历史模型不启动文档；`getChatMessages`、变量、Prompt、搜索和导出继续读取完整数据，读取不会使历史展开。`HelperSnapshotProjectionCache` 仅复用精确输入的派生片段，不改变接口或返回数据范围。

变量 `option.type`：`chat`（默认）、`global`、`character`、`message`、`preset`、`script`、`extension`。消息可指定 `message_id`；缺省/latest 取最新未隐藏消息，显式 `-1` 为末索引；写入绑定消息 UUID+回复版本。脚本可指定 `script_id`，extension 必须给 `extension_id`；预设绑定 preset UUID。独立预设只接受 global/preset/script/extension。消息协议字段包括 `message_id`、`uuid`、`variant_uuid`、`name`、`role`、`message`、`is_hidden`、`data`、`extra`、`swipe_id`、`variant_uuids`、`swipes`、`swipes_data`、`swipes_info`；`extra.reasoning` 对应原生思考。

实现定位：[JS 变量队列](../Sources/TavernPocket/Resources/TavernHelperBridge.js#L417)、[原生 `call` 消息分支](../Sources/TavernPocket/Services/TavernHelperBridge.swift#L150)、[`ChatMessage.applyHelperPatch`](../Sources/TavernPocket/Services/TavernHelperBridge.swift#L1269)。

### 2.2 脚本、iframe、角色和世界书

| 符号 | 当前行为与限制 |
| --- | --- |
| `getScriptId`、`getScriptName`、`getScriptInfo`、`getScriptButtons`、`getButtonEvent` | 当前有效脚本身份/按钮；没有所属脚本时抛错，ID 为 App 的来源隔离身份 |
| `replaceScriptButtons`、`updateScriptButtonsWith`、`appendInexistentScriptButtons` | 替换、updater 更新、按名称添加不存在按钮；按钮原生校验 `name/visible`，运行覆盖不改导入源码 |
| `getScriptTrees` | 按 `options.type` 读取当前有效 global/preset/character 扁平脚本树；不提供任意来源树编辑 |
| `getIframeName`、`getMessageId`、`reloadIframe` | 生成 Helper 风格 iframe 名、解析消息名、请求浏览器 reload；最终导航仍受消息页面保持策略约束 |
| `getCharacterNames`、`getCharacterIds`、`getCharacter` | 角色目录名称/头像 ID、按需读取已导入角色数据；目标可为 current、名称、头像 ID |
| `getCurrentCharacterName`、`getCurrentCharacterId`、`getCharData` | 当前角色快照；`getCharData` 只接受 current 或当前名称 |
| `getWorldbookNames`、`getGlobalWorldbookNames`、`getWorldbook` | 列出已导入独立/内嵌书、当前选中的全局书及按名读取；停用或未绑定不阻止只读，未提供通用书条目写接口 |
| `getLorebooks`、`getLorebookEntries` | 旧命名兼容；后者输出旧版扁平字段，可用 `options.filter` 做已实现字段过滤 |
| `getCharWorldbookNames`、`getChatWorldbookName` | 查询角色 primary/additional 绑定；当前 additional 为空，当前聊天独立书返回 null；非 current 聊天拒绝 |
| `getCharLorebooks`、`getCurrentCharPrimaryLorebook`、`getChatLorebook` | 上述绑定查询的旧别名/投影，遵守同样空值边界 |
| `getLorebookSettings`、`setLorebookSettings` | 读取普通克隆快照及所选全局书，缺失属性为 undefined；显式保存拒绝未知键，保存字段不意味着原生检索器消费全部上游算法 |

条目筛选、递归、纳入组与预算见[世界书选择](CHAT_COMPATIBILITY.md#世界书)。

世界书设置白名单：布尔 `include_names`、`recursive`、`case_sensitive`、`match_whole_words`、`use_group_scoring`、`overflow_alert`；非负整数 `scan_depth`、`context_percentage`（0…100）、`budget_cap`、`min_activations`、`max_depth`、`max_recursion_steps`；`selected_global_lorebooks` 为已导入名称数组；`insertion_strategy` 为 evenly/character_first/global_first。实现：[原生设置分支](../Sources/TavernPocket/Services/TavernHelperBridge.swift#L759)。

### 2.3 预设、正则、生成和工具

| 符号 | 当前行为与限制 |
| --- | --- |
| `getPresetNames`、`getLoadedPresetName`、`getPreset` | 名称目录及当前 Helper 格式预设；内容只接受 in_use/current/当前名称，其他已导入但未加载名称不能直接操作 |
| `replacePreset`、`updatePresetWith`、`setPreset` | 当前预设替换、同步/异步 updater、局部合并。替换由 `getPreset` 返回的对象时沿用读取时的 UUID 和基线。其余更新捕获开始时的 UUID 和基线，冲突检测后保存。新增自定义提示项需要高级开发者模式。options 支持 render=debounced/immediate/none |
| `isPresetSystemPrompt`、`isPresetPlaceholderPrompt`、`isPresetNormalPrompt` | 按实现固定 ID 集合分类提示项 |
| `getTavernRegexes` | 当前 global/character/preset 的只读规则，旧 scope/enable_state 参数投影；其他角色或预设名称拒绝，未提供任意正则目录写接口 |
| `formatAsTavernRegexedString` | 本机正则引擎转换，source 为 user_input/ai_output/slash_command/world_info/reasoning，destination 为 display/prompt；支持 depth 和 character_name |
| `isCharacterTavernRegexesEnabled` | 当前实现仅判断是否有 characterID | 
| `substitudeMacros` | 浏览器同步入口只替换 char/user/lastMessageId；其他完整原生宏处理不应据此推断可用 |
| `triggerSlash` | 等待已排队写入/输入草稿后进入原生有限 Slash 管道；见第 7 节 |
| `generate`、`generateRaw` | 使用当前原生连接。前者由 PromptBuilder 组装，支持 max_chat_history 和 injects。后者要求完整 ordered_prompts。两者支持 preset_name、user_input、should_stream、generation_id，返回正文且不自动写聊天历史。 |
| `injectPrompts`、`uninjectPrompts` | 聊天脚本文档登记、更新和撤销附加提示。支持 in_chat/none、深度、角色、should_scan、同步/异步 filter 及 once。独立预设页和 Raw 生成无消费。 |
| `getTavernHelperVersion` | 返回 App 兼容层标识 `0.4.0-tavern-pocket` |
| `TavernPocket.getRuntimeInfo` | App 自有同步读取，返回宿主实现、桥版本、安装身份与兼容标识的克隆快照。旧 `apiReferenceVersion`、`apiReferenceCommit` 键返回 null |
| `getTavernVersion` | 暴露符号但恒报“当前宿主为 Pocket Tavern”未适配错误 |
| `getTavernContext` | `SillyTavern.getContext()` 的便捷别名，见第 4 节 |
| `errorCatched` | 包装同步异常和 Promise 拒绝并记录；不保证将失败转换为成功结果 |

预设可修改提示项启停、名称、content、role、position、extra、顺序、used/unused 与普通项增删；系统/占位项及稳定身份受约束，保留未知原始字段。生成器消费 temperature/top_p/max_completion_tokens/frequency_penalty/presence_penalty，并按服务消费 seed/topK/停止串；其余声明内设置只按类型保存，不据此增加多模态、工具或任意高级采样。`generate/generateRaw` 明确拒绝 tools/image/overrides/custom_api/should_return_reasoning，Raw 另拒绝普通生成的 injects。普通 generate 的 user_input 在组装前进入临时历史，source/prompt 正则各一阶段，不归档；raw 调用仍拥有 ordered_prompts 顺序。流式事件来自真实网络，思考取决于服务返回。实现：[HelperPresetAdapter](../Sources/TavernPocket/Services/HelperPresetAdapter.swift)、[预设持久化桥](../Sources/TavernPocket/Services/TavernHelperBridge+Presets.swift)、[生成分支](../Sources/TavernPocket/Services/TavernHelperBridge.swift)。

原生预设库手动开关优先于 Helper 与 Host 对同一提示项的 enabled 写入。脚本可保存其他提示项的启停及受支持的内容编辑。Host 的 `prompts` 与 `prompt_order` 投影共用有效开关，延迟保存绑定排队时的预设 UUID。已切换的来源文档无法保存到新选中的预设。已复核公开符号、选项、变量作用域和模型协议范围。

当前 Helper 预设 `settings` 接受以下完整字段集合（更新时须保留原完整结构，不能随意新增/删去键）。原版 `oai_settings` 字段别名转换见 [`HelperPresetAdapter.settingFields`](../Sources/TavernPocket/Services/HelperPresetAdapter.swift)。

| 字段 | 接受类型/取值 | 原生消费 |
| --- | --- | --- |
| `temperature`、`top_p`、`max_completion_tokens`、`frequency_penalty`、`presence_penalty` | 依次为非负有限数、0…1、正整数、-2…2、-2…2 | 当前生成参数通道实际消费；各服务的序列化字段以第 10 节三类协议实现为准 |
| `seed`、`top_k` | seed 为整数；top_k 为大于等于 -1 的整数 | OpenAI/Gemini 发送 seed（-1 不设置，0 保留）；Claude/Gemini 发送正 topK（0/-1 不设置）；Helper topK 别名读写与请求一致 |
| `max_context`、`reply_count`、`repetition_penalty`、`min_p`、`top_a` | 前两项正整数，repetition_penalty 非负有限数，min_p/top_a 为 0…1 | 类型校验后保存，不宣称增加对应服务端采样能力 |
| `should_stream`、`squash_system_messages`、`request_thoughts`、`request_images`、`enable_function_calling`、`enable_web_search`、`allow_sending_videos`、`wrap_user_messages_in_quotes` | 布尔 | 保存/往返字段；App 现有流式设置和连接能力仍有各自通道，不据这些字段认定任意功能已启用 |
| `reasoning_effort` | auto/min/low/medium/high/max | 保存/往返字段 |
| `allow_sending_images` | disabled/auto/low/high | 保存/往返字段，不增加当前纯文本请求的图片输入 |
| `character_name_prefix` | none/default/content/completion | 保存/往返字段 |

### 2.4 事件与共享全局

| 符号 | 当前行为与限制 |
| --- | --- |
| `eventOn`、`eventOnButton`、`eventMakeFirst`、`eventMakeLast`、`eventOnce` | 注册监听、脚本按钮事件、首/末顺序、一次性监听 |
| `eventRemoveListener`、`eventClearEvent`、`eventClearListener`、`eventClearAll` | 删除指定监听、事件、某函数的全部监听或当前文档全部监听 |
| `eventEmit` | 派发并返回本实现的异步结果，可信文档间按相同 store/会话中继 |
| `eventEmitAndWait` | 当前实现调用 emit 并内部捕错，**不返回可等待的 Promise**；不能依名字认定 await 等待完成 |
| `initializeGlobal`、`waitGlobalInitialized` | 同一 WebView 共享真实引用，跨 WebView 通过 JSON 描述/异步 RPC 发布和等待；文档释放撤销发布 |

`tavern_events` 提供 82 个常量键，全部可作为显式监听/派发名称，**有常量不代表 App 自动产生该上游生命周期**。原生源码明确使用的主要事件为 CHAT_CHANGED、MESSAGE_SENT/RECEIVED/UPDATED/DELETED/SWIPED、USER_MESSAGE_RENDERED、CHARACTER_MESSAGE_RENDERED、CHARACTER_FIRST_MESSAGE_SELECTED、PRESET_CHANGED、GENERATION_STARTED/STOPPED/ENDED；APP_READY 由文档初始化产生，SETTINGS_UPDATED 由实际设置提交产生，STREAM_TOKEN_RECEIVED 由生成快照更新产生。实际事件名/参数映射在 [事件接收段](../Sources/TavernPocket/Resources/TavernHelperBridge.js#L1600) 与 [`AppStore.dispatchPluginEvent`](../Sources/TavernPocket/Services/AppStore.swift#L352)。完整常量键以本文件末尾附录为准。

原聊天脚本快照、脚本变量准入、默认数据和窗口报告使用每桥独立 `RuntimeScriptProjectionCache` 按 conversation.character 构建；切到 B 不将 A 后台桥替换为 B 的脚本。按钮/窗口的显式 UI 启动继续验证 selected 上下文，原预设校验保持。`ScriptErrorSummary` 统一提取 WebKit JS 异常首行、最多 280 字符并遮挡常见密钥和 HTTP(S) 地址；未新增公开错误协议。

`iframe_events`：GENERATION_ENDED、GENERATION_REQUESTED、GENERATION_STARTED、MESSAGE_IFRAME_RENDER_ENDED、MESSAGE_IFRAME_RENDER_STARTED、REASONING_TOKEN_RECEIVED_FULLY、REASONING_TOKEN_RECEIVED_INCREMENTALLY、STREAM_TOKEN_RECEIVED_FULLY、STREAM_TOKEN_RECEIVED_INCREMENTALLY。生成事件带 generation_id，累计和增量分开；rendered/render ended 表示各自通道阶段，不等同远程全部资源完成。

MVU 不是 App 内置解析器。已有真实库发布 `Mvu` 后，跨文档代理只对发布者声明的方法补齐同步变量适配：`getMvuData`、`replaceMvuData`、`getCurrentMvuData`、`replaceCurrentMvuData`、`getMvuVariable`、`getRecordFromMvuData`；`waitGlobalInitialized('Mvu')` 也等待消息 `stat_data`。真实库的解析、schema 修改和状态计算仍由库执行；跨运行页面同步 `Mvu.isDuringExtraAnalysis` 明确拒绝。其他跨文档函数走异步 RPC，不能当同步返回值使用。实现：[共享全局与 MVU 分支](../Sources/TavernPocket/Resources/TavernHelperBridge.js#L603)。

## 3. 浏览器辅助对象与 App 自有接口

| 对象/入口 | 符号 | 范围 |
| --- | --- | --- |
| `builtin` | `duringGenerating`、`uuidv4`、`parseRegexFromString`、`renderMarkdown` | 本机状态、随机 UUID、正则解析和内置 marked；未提供未列出的 builtin 函数 |
| `TavernPocket` | `version`、`host`、`capabilities`、`sharedGlobals`、`supports`、`getCapabilities` | App 自有元信息/能力声明；supports 只判断 Helper 函数存在，不能排除该函数内部拒绝参数或整个运行面不可用 |
| `TavernPocket` | `getTheme`、`updateTheme` | 读取/真实保存受支持主题补丁，不是上游 Helper API |
| `TavernPocket.composer` | `getState`、`setText`、`focus`、`send` | 原生当前聊天输入、焦点、追加发送；独立预设不可用 |
| `TavernPocket.fetchResource` | `(input, init)` | 显式外部 HTTP(S) 原生资源请求，需脚本和外部资源许可；详见资源契约 |
| 虚拟宿主 `fetch('/proxy/<绝对URL>')` | 原始/整体 encodeURIComponent URL | 仅接管显式资源代理，普通 fetch 保留 WebKit 行为；不等于完整 ST 服务端 |
| `toastr` | `info`、`success`、`warning`、`error` | 当前写运行日志，不承诺原版 toast UI |
| 原生输入兼容 DOM | `#form_sheld`、`#send_form`、`#nonQRFormItems`、`#send_textarea`、`#send_but` | 只提供当前聊天最小输入代理，支持属性赋值、input/change、jQuery 事件、发送；不是完整 `#chat` 消息 DOM |
| 脚本运行目录/作者设置 | `#tavern_helper div[data-script-id]`、`#extensions_settings2` | 真实启用脚本身份和顺序的隐藏目录、作者控件挂载区；仅脚本运行面，随文档释放，不是完整 ST 设置 DOM |
| 基础校验/序列化库 | `z`、`YAML` | 正版 Zod 4.4.3 与 yaml 2.9.1；可信同源子 frame 复用顶层对象，不提供作者 MVU/schema 引擎 |
| 浏览器响应式界面库 | `Vue` | 正版 Vue 3.5.44 完整全局生产构建，含模板编译器；允许脚本的文档启动前注入，不附带作者界面或扩展 |
| 浏览器本地导出 | Blob/data download、`window.open`、WKDownload | 进入系统共享，单文件最多 64 MiB；不是任意服务器导出接口 |

主题字段：main_text_color/italics_text_color/underline_text_color/quote_text_color/user_mes_blur_tint_color/bot_mes_blur_tint_color/chat_tint_color/input_background_color/font_scale/custom_css/bold_text_color/font_size/line_spacing。资源请求为有界缓冲响应，支持 Request/init、文本/JSON/Blob/ArrayBuffer、AbortSignal、重定向；4 MiB 请求体、16 MiB 响应、4 并发/64 在途与等待；不提供代理 SSE、XHR、原生 Cookie 会话或绕过系统 ATS。详细限制见 [加载恢复与资源代理](RENDERING_AND_SCRIPTS.md#html-与资源加载恢复2026-10-25)。

## 4. SillyTavern 上下文兼容面

实现：[JS `window.SillyTavern`、`getContext`、`promptManager`](../Sources/TavernPocket/Resources/TavernHelperBridge.js#L1398)。

| 入口 | 明确提供的成员 | 真实行为 |
| --- | --- | --- |
| `SillyTavern` | `getCurrentChatId`、`chat`、`name1`、`name2`、`extensionSettings`、`chatMetadata`、`saveChat`、`saveSettings`、`saveSettingsDebounced`、`saveMetadata`、`saveMetadataDebounced`、`getContext`；Popup 五成员见下 | 本地工作副本和已实现保存队列，非完整 ST 宿主 |
| `getContext()` 数据 | `chatId`、`groupId`、`chat`、`extensionSettings`、`name1`、`name2`、`chatMetadata`、`powerUserSettings`、`chatCompletionSettings`、`characterId`、`characters` | chatId 为当前聊天 UUID，独立预设无聊天 ID。groupId 为 null。characterId 为当前目录索引，characters 为轻量目录 |
| `getContext()` 保存 | `saveChat`、`saveMetadata`、`saveMetadataDebounced`、`saveSettings`、`saveSettingsDebounced` | saveChat 保存现有消息允许字段，结构增删用 Helper；metadata 只保存 variables，设置只提交已适配变化项和基线 |
| `getContext()` 行为 | `getCurrentChatId`、`generate`、`stopGeneration`、`executeSlashCommands`、`executeSlashCommandsWithOptions`、`substituteParams` | generate 只接受 normal、空 options、dryRun=false；基于当前历史，不复制用户输入；Slash options 名称不代表已实现任意上游选项 |
| `getContext()` 事件 | `eventSource.on/once/off/removeListener/emit`、`eventTypes` | 与当前浏览器 Helper 事件中继共用 |
| Popup 导出 | `Popup`、`callGenericPopup`、`callPopup`、`POPUP_TYPE`、`POPUP_RESULT` | 仅当脚本运行/内置 Popup 模块可用，见第 6 节 |

`chatCompletionSettings` 与 `/scripts/openai.js` 的 `oai_settings` 同源保存当前预设；`powerUserSettings` 只处理上述主题白名单；extensionSettings 保留显式删除与 null 的区别，variables 经专用变量通道。修改本地 JS 对象不等于已保存；退出/切源刷新已适配设置和写队列。

新增只读数据入口同时由 `SillyTavern` 与 `getContext()` 提供：`getCharacterCardFields({chid?})` 返回当前已载入角色的 12 个文本/开场白字段；非当前 chid 和群聊不支持。`loadWorldInfo(name)` 异步返回保留未知字段及真实条目启用/模式覆盖的原格式 entries 字典，未找到为 null，无名称为 undefined；独立预设无聊天书读取权限。`getCurrentLocale()` 返回当前界面语言标签。`characters`、`characterId`、`chatCompletionSettings` 两个入口一致，当前角色 data 惰性克隆。未新增世界书写入、工具调用、服务端请求头或可写请求前钩子。

`promptManager` 数据子集：`serviceSettings`、`configuration`、`activeCharacter`；`getPromptById`、`getPromptIndexById`、`getPromptOrderForCharacter`、`getPromptOrderEntry`、`getPromptsForCharacter`、`setPrompts`、`addPrompt`、`removePromptOrderForCharacter`、`addPromptOrderForCharacter`、`saveServiceSettings`、`render`、`renderDebounced`。render 仅发本地预设上下文更新事件，不构造 ST 设置编辑器 DOM；数据修改要走 saveServiceSettings/设置保存才落盘。

## 5. 虚拟 ES Module 导入路径

路径解析到 `https://tavern-pocket.invalid` 的本地 Blob 模块。它们是 [TavernHostModules.js](../Sources/TavernPocket/Resources/TavernHostModules.js) 和 [`__tpMountImports`](../Sources/TavernPocket/Resources/TavernHelperBridge.js#L1456) 明确导出的适配器；未知模块或未知导出维持真实模块链接错误，不以空对象成功替代。

| 路径 | 当前导出 |
| --- | --- |
| `/scripts/st-context.js` | `getContext`、`eventSource`、`event_types`、`saveSettingsDebounced` |
| `/scripts/extensions.js` | 上述四项 + `extension_settings`、`saveMetadataDebounced` |
| `/script.js` | 上述四项 + `chat`、`chat_metadata`、`name1`、`name2`、`this_chid`、`characters`、`saveChatConditional`、`saveMetadata`、`saveSettings`、`substituteParams`、`Generate`、`stopGeneration`、`callPopup`、`getCharacterCardFields` |
| `/scripts/world-info.js` | `loadWorldInfo`（只读） |
| `/scripts/i18n.js` | `getCurrentLocale` |
| `/scripts/slash-commands.js` | `executeSlashCommands`、`executeSlashCommandsWithOptions` |
| `/scripts/power-user.js` | `power_user` |
| `/scripts/openai.js` | `oai_settings`、`promptManager` |
| `/scripts/popup.js`、`/popup.js` | `Popup`、`callGenericPopup`、`POPUP_TYPE`、`POPUP_RESULT`；**不导出旧 callPopup** |

作者设置远程 base 或使用其他主机的同名路径，不会自动映射成这些虚拟模块；远程模块加载仍遵守 WebKit/外部许可。

## 6. Popup 子集

实现：[TavernPopup.js](../Sources/TavernPocket/Resources/TavernPopup.js)。支持 `new Popup(content,type,inputValue,options)`、实例 `show/complete/completeAffirmative/completeNegative/completeCancelled`（含实现的公开状态）、`Popup.show.text/confirm/input`、`Popup.util.popups/lastResult/isPopupOpen/getTopmostModalLayer`、`callGenericPopup`。content 接 HTML 字符串、Element/DocumentFragment 或 jQuery 节点。

| 项目 | 接受值/行为 | 拒绝或限制 |
| --- | --- | --- |
| `POPUP_TYPE` | TEXT=1、CONFIRM=2、INPUT=3、DISPLAY=4 | CROP=5 只提供常量，构造明确拒绝 |
| `POPUP_RESULT` | AFFIRMATIVE=1、NEGATIVE=0、CANCELLED=null、CUSTOM1…CUSTOM9=1001…1009 | 非有限数字/非法类型拒绝 |
| options | okButton/cancelButton/rows/placeholder/tooltip/wide/wider/large/transparent/allowHorizontalScrolling/allowVerticalScrolling/leftAlign/animation/defaultResult/customButtons/customInputs/allowEscapeClose/onClosing/onClose/onOpen | animation 只接受 slow/fast/none；cropImage/cropAspect 非空及 allowEscapeClose=false 拒绝；未知键拒绝 |
| customButtons | text/tooltip/result/classes/icon/action/appendAtEnd | 字段类型校验，未知键拒绝 |
| customInputs | id/label/tooltip/defaultState/type/rows/min/max/step/disabled/autoFocus | type 仅 checkbox/text/textarea/number；状态经 inputResults Map 提供 |
| 旧 `callPopup` | text/char_not_selected/confirm/new_chat/input；支持 okButton/rows/wide/wider/large/allowHorizontalScrolling/allowVerticalScrolling/cropAspect（文字类型忽略该旧裁剪项） | 不模拟隐式宿主操作或原版 dialogue_popup；其他类型/选项拒绝 |

onClosing 的 falsy 返回按当前契约否决关闭。Popup DOM 与脚本所属来源独立管理，不等同系统原生 alert，也不表示所有旧扩展私有弹窗可直接运行。

## 7. Slash 子集

浏览器入口为 `triggerSlash` 或上下文 executeSlashCommands*，经 [HelperSlashPipeline](../Sources/TavernPocket/Services/HelperSlashPipeline.swift) 进入原生会话；最多 1 MiB/64 个管道段，双引号与转义内的竖线保留，支持 `{{pipe}}`。不支持完整 STScript 闭包、任意命名参数或群组目标。

| 命令 | 接受范围 |
| --- | --- |
| `/setinput 内容` | 只改当前聊天 composer；不支持命名参数 |
| `/send 内容` | 追加用户消息，不自动开始生成；可 at=整数、return=none/text、raw=true/false；生成中拒绝 |
| `/trigger` | 用现有历史开始普通生成，不复制用户消息；只支持 await=true/false |
| `/swipe direction=left/right`、`/greeting n` | 选择既有回复页/开场白；沿原有允许重置开关和原生身份验证 |
| `/del N`、`/cut index`、`/cut start-end` | 删除末 N 条或零起始闭区间，支持负索引与 lastMessageId；生成/恢复期间拒绝 |
| `/echo`、`/getvar`、`/setvar 名称=值` | 原生窄运行时的日志/聊天变量，setvar 尝试 JSON 否则字符串 |
| 插件注册命令 | 仅由实际启用且适配的原生插件提供，不等于上游所有 Slash 都存在 |

实现还包括 [`AppStore.runSlash`](../Sources/TavernPocket/Services/AppStore.swift#L321)、[`runNativeHelperSlash`](../Sources/TavernPocket/Services/AppStore+Scripts.swift#L98)、[`TavernHelperRuntime.executeSlash`](../Sources/TavernPocket/Services/TavernHelperRuntime.swift#L112)。未知命令返回明确未识别/未适配结果，不能据命令字符串入口推断支持全部上游命令。

## 8. 原生 JavaScriptCore 插件与窄运行器

这与第 2 节 WebKit 不是同一运行面。[NativePluginRuntime](../Sources/TavernPocket/Services/NativePluginRuntime.swift) 为每插件/聊天保留同步 JSContext，回调返回 Promise 会明确拒绝。提供：

| 分类 | 接口/数据 | 限制 |
| --- | --- | --- |
| 上下文 | `SillyTavern.getContext/getContext`，chat/chatMetadata/extensionSettings/characters/characterId/name1/name2/eventTypes | 当前聊天和插件设置的同步工作值；成功执行后收集写回，失败丢弃部分写入 |
| 模块/全局原生导出 | getContext/eventSource/event_types/saveSettingsDebounced/saveMetadata/executeSlashCommands/executeSlashCommandsWithOptions/registerSlashCommand/SlashCommandParser/SlashCommand/SlashCommandArgument/SlashCommandNamedArgument/SlashCommandEnumValue/ARGUMENT_TYPE/isTrueBoolean/isFalseBoolean/substituteParams | 不暴露任意模块，不支持浏览器渲染/后台网络；两个 save* 在该面是同步标记/返回 true，最终写入由宿主调用收集 |
| 数据别名 | extension_settings/chat_metadata/chat/this_chid/name1/name2 | 同步 Getter，不能据此推断 WebKit 完整宿主能力 |
| eventSource | on/once/removeListener/off/emit | 同步回调；APP_INITIALIZED/APP_READY 注册时调用初始化监听 |
| 命令注册 | `SlashCommandParser.addCommandObject`、各 `fromProps`、registerSlashCommand | name/callback/aliases，简化参数解析和 defaultValue；不是完整 SlashCommand 类型系统 |
| TavernHelper | getVariables/getAllVariables/replaceVariables/insertOrAssignVariables/triggerSlash | 仅当前聊天变量，未实现 WebKit 多作用域 Helper |
| console/toastr | log/warn/error；info/success/warning/error | 日志输出，无 toast UI |
| 生命周期 | 显式导出 activate/enable hooks | 同步执行，不承诺全部 ST 扩展生命周期 |

另有 [TavernHelperRuntime](../Sources/TavernPocket/Services/TavernHelperRuntime.swift) 的一次性窄数据运行器：仅 TavernHelper getVariables/getAllVariables/replaceVariables/insertOrAssignVariables/triggerSlash、console 和 `_th_impl._log`，以及 echo/getvar/setvar/send；扫描并拒绝未开放浏览器能力。它不是脚本悬浮窗宿主。

## 9. 内部原生 RPC 清单

这些 method 是 App 浏览器桥内部协议，**不等于对作者承诺稳定的上游公共 API**。标准封包为 `{method,args,scriptID?,documentID}`，由 WKScriptMessageHandlerWithReply 返回结果/错误；原生同时验证 WebView、文档、frame 来源、脚本所属来源、聊天/消息/版本/预设身份和运行策略。

| method 组 | 功能/调用方 |
| --- | --- |
| `ready`、`contentReady`、`height`、`messageFocus`、`overlayRegions` | 页面/测量/输入焦点/悬浮窗命中区域回报，按主 frame/测量代次限制 |
| `messageRenderFailed` | 受管主消息文档的混排解析失败回执，进入原生原文与重试流程 |
| `externalResourceBlocked`、`resourceLoadStatus`、`resourceLoadStatusBatch` | 隔离页面也可只读上报 CSP 和资源状态，不授予数据权限；新 batch 按 frameID/sequence/documentID 核验，最多32状态/批，pending/loaded/failed/stalled/cleared及unknown HTTP观测，旧单条保留 |
| `resourceFetch`、`resourceFetchCancel`、`resourceExport` | 有许可的资源传输、取消和导出 |
| `variables` | 绑定作用域的变量保存 |
| `setChatMessages`、`createChatMessages`、`deleteChatMessages`、`rotateChatMessages` | 消息变更 |
| `saveHostChat`、`saveHostChatVariables`、`composer` | 原版 context 工作值保存、页变量、原生输入/生成动作 |
| `getPreset`、`replacePreset`、`saveHostPresetSettings` | 当前预设读取/保存 |
| `saveHostExtensionSettings`、`setLorebookSettings`、`setTheme` | 扩展、世界书配置和主题补丁 |
| `getWorldbook`、`getLorebookEntries`、`getCharacter`、`loadWorldInfo` | 按需只读；后者返回原格式世界书而非 Helper 条目数组 |
| `generate`、`generateRaw`、`triggerSlash`、`substitudeMacros` | 已实现生成/命令/原生宏路径 |
| `scriptButtons`、`floatingWindows` | 当前脚本按钮覆盖与窗口发现。聊天输入框汇总角色、全局、当前预设和插件来源的 Helper 脚本按钮，前两项常显，其余操作通过系统弹出菜单调用。聊天快捷工具独立显示，预设悬浮窗入口位于预设页左上角，窗口发现条件与执行接口不变。内部按钮报告可携带当前 MVU 发布者实际注册的两项操作，公开 Helper 签名不变 |
| `eventDispatch`、`eventEmit`、`globalPublish`、`globalLookup`、`globalInvoke`、`globalUnpublish`、`log` | 会话事件、全局发布/RPC/撤销、日志；预设白名单另接受 `emitEvent` |
| `getPresetNames`、`getLoadedPresetName`、`getScriptTrees`、`getTavernRegexes` | 独立预设的原生白名单读取分支；浏览器公开入口通常直接读快照 |

实现：[HelperBrowserView.Coordinator.userContentController](../Sources/TavernPocket/Views/HelperBrowserView.swift#L786)、[`TavernHelperBridge.call/callPreset/callRuntimeEvent`](../Sources/TavernPocket/Services/TavernHelperBridge.swift)、[`callPresetContent`](../Sources/TavernPocket/Services/TavernHelperBridge+Presets.swift)。未知 method 拒绝。作者应调用第 2–6 节公开入口，而不是依赖内部 method 或 `__tp*` 名称。

脚本按钮的 `__tp-script-button-status` 是原生 Hub 与已激活文档之间的只读内部事件，验证实际装载来源及 documentID；不是新增公开 Helper/RPC 方法。状态等待不重发作者动作，处理器就绪后 action 单次派发并等待真实保存，许可确认暂停宿主等待预算。无作者脚本 HTML 只有主题/视口状态，不加载完整聊天；完整 Helper 能力继续由有可见/生成/显式操作租约的运行文档提供。内部 `__tpStartScriptInitialization` 只触发初始化，等待模块/ready 的启动任务在后台完成；它不是公开 Helper/RPC 方法，显式按钮仍等待目标处理器就绪。

## 10. 网络与文件接入

### 10.1 模型服务

模型目录和生成请求由应用主动发起。请求前校验连接 UUID、协议类型与根地址对应的[模型服务授权](API_CONNECTIONS.md#模型服务授权与数据共享2026-11-26)。手动模式的本机检查不访问模型服务。允许发送的验证状态见[连接状态表](API_CONNECTIONS.md#手动网络契约)。远程语音和网页资源分别授权。

七个预置服务模板和自定义地址最终只进入三类协议；模板名称不代表绕过服务商权限、兼容所有模型或支持服务商全部 API。

| 协议/模板 | 请求地址与认证 | 接受的响应和限制 | 本地依据 |
| --- | --- | --- | --- |
| OpenAI Compatible；GPT、DeepSeek、GLM、Kimi、Qwen、自定义 | 根地址下 `GET models`、`POST chat/completions`；Bearer key | `choices[0].delta` 流式或 `message` 单次正文；思考读取 `reasoning_content`，为空时读取 `reasoning`；可读 content 文本/文本段及 refusal。不是 Responses API、Completions 或任意 OpenAI REST API 客户端 | `Models/APIConnectionModels.swift` 的 `APIServicePreset`；`Services/APIConnectionManager.swift` 的 `APIClient.listModels`；`Services/OpenAICompatibleClient.swift` 的 `generationRequest`；`Services/APIStreamDecoder.swift` 的 `openAI` |
| Anthropic Messages；Claude、自定义 Anthropic | 根地址下 `GET models?limit=1000[&after_id=…]`、`POST messages`；`x-api-key` 与 `anthropic-version: 2023-06-01` | `message_start/content_block_start/content_block_delta/message_delta/message_stop`；text 与 thinking 分离，tool_use/input_json_delta 不作为答案；模型目录读取 capabilities 决定思考类型 | 同上 `listModels/generationRequest` 与 `APIStreamDecoder.anthropicEvent/anthropicParts` |
| Gemini；Google、自定义 Gemini | 根地址下 `GET models?pageSize=1000[&pageToken=…]`；`POST models/{model}:generateContent` 或 `:streamGenerateContent?alt=sse`；`x-goog-api-key` | `candidates[0].content.parts[].text`；`thought:true` 放思考；模型目录仅保留支持 generateContent 的项；functionCall 不作为答案 | 同上 `listModels/generationRequest` 与 `APIStreamDecoder.gemini` |

`APIEndpoint.init(profile:)` 接受完整 HTTP(S) 根地址，必须有 host，不接受内嵌账号密码、非空 query 或 fragment；可规范化常见完整资源地址（chat/completions、messages、models、Gemini generateContent/streamGenerateContent）为根目录。未包含资源尾缀的空根路径默认补 `/v1`，Gemini 默认补 `/v1beta`；明确填写完整资源地址时保留其实际根目录。HTTP 语法可接受不表示系统 ATS 对任意 HTTP 站点放行。

接入参数为文本消息与五项基础采样/长度参数、按提供商消费的 seed/topK/停止串和独立系统提示开关；停止串来自原始预设 stop/stop_sequences/stopping_strings，可为字符串或字符串数组，展开已支持纯数据宏，保留显式 []，非法类型/空成员/超服务数量报错，不裁剪。Claude/Gemini 仅提取开头连续 system，后续 system 保持位置映射 user；显式关闭开关不提取。未接多模态输入、函数/工具执行或任意未声明采样字段。服务报告工具片段后继续收正文至真实终态，再返回不支持原因；截断和过滤保留已收到正文及明确状态，不编造成功结尾。完整条件见[API 参数与角色](API_CONNECTIONS.md#预设参数与系统消息位置2026-11-16-当前)。

`APIStreamDecoder` 接受真实 SSE（UTF-8 字节按事件行完成后解码）、声明 `application/x-ndjson`/`application/ndjson` 的 JSON 行、以及普通 JSON 完整响应兜底。SSE 支持 `[DONE]` 和协议终结事件；没有有效终结的 EOF 按中断处理，JSON 完整响应不伪装实时分片。NDJSON 单条上限 8 MiB，完整 JSON 上限 16 MiB，未判定序言上限 64 KiB。原生聊天流使用独立临时会话，空闲超时 15 分钟、资源总时限 24 小时，不自动重发模型生成请求。

### 10.2 文字转语音

| 接入面 | 实际输入/输出 | 边界 | 本地依据 |
| --- | --- | --- | --- |
| 默认系统朗读 | 本机系统音色/语速，由原生音频播放层朗读 | 默认不向远端发送正文，无语音识别/转录接口 | `Models/SpeechPlaybackConfiguration.swift`、`Services/SpeechPlaybackSession.swift` |
| 用户配置的 HTTPS 语音合成 | POST audio/speech，model/input/voice/response_format:"mp3"/speed，可选Bearer；返回MP3 | 明确为OpenAI兼容语音子集，4096 Unicode scalars客户端限制，模型和音色必填、倍率0.25…4、24 MiB上限；HTTPS/地址/重定向保护保留；无models请求/目录验证，不支持任意厂商SSML/私有JSON | `SpeechPlaybackConfiguration`、`SpeechSynthesisClient.synthesize` |
| 语音原文试听/凭据 | 用户原文一次合成，不trim或分段；实播放成功/失败为结果，保存才提交草稿 | 去掉LLM连接状态与模型获取；App私有受保护/不备份密钥，无Keychain；聊天朗读3500 UTF-16顺序分段保留 | `SpeechPlaybackSession.start(treatsTextAsPlainText:)`；`SpeechCredentialStore`；`SpeechPlaybackSettingsView` |

### 10.3 导入文件与插件包

| 输入 | 可接受形态/识别依据 | 限制/范围 | 本地依据 |
| --- | --- | --- | --- |
| 角色卡 JSON | object，`chara_card_*` spec、嵌套 data 或 V1 name/description/first_mes 等结构 | 保留未知字段。脚本与变量兼容 `extensions.tavern_helper` 对象和键值对数组 | `Services/SillyTavernImporter.swift: isCharacterCard`、`HelperExtensionTable` |
| 角色卡 PNG | PNG `tEXt` 中 Base64 `ccv3` 或 `chara` JSON object | ccv3 优先；只识别实现的 tEXt 形态，普通图片/非相应元数据会拒绝 | `Services/PNGCardMetadataExtractor.swift: extract` |
| 预设 JSON | prompts/temperature/temp/top_p/chat_completion_source/max_tokens/max_new_tokens/instruct 等结构标记 | 导入分类支持不等同所有生成字段已被原生模型请求消费 | `SillyTavernImporter.isPreset/apiFamily` |
| 设置、主题、世界书、人设卡 JSON | 设置以 main_api/extension_settings/world_info_settings 识别；主题以受支持颜色/theme/type等标记；世界书以 entries；人设卡以 personas/persona/persona_description/spec或对应字段识别 | 仅代码明确分类，保留 raw；用户从人设卡入口导入角色卡时可转为人设卡；不是聊天 JSONL/任意备份导入入口 | `SillyTavernImporter.classify/isPersonaDocument`；`Services/AppStore+Import.swift: importData` |
| 插件和脚本 URL | HTTPS 文件直链和兼容的公开仓库根地址 | 拒绝含 URL 用户凭据、降级重定向和 HTML 网页。含查询参数的直链仅用于当次下载。首次导入返回停用记录，确认后启用其默认内容。直链按内容摘要检查更新 | `Services/PluginSourceDownloader.swift`；`Services/PluginManager.swift: install(sourceURL:)` |
| 脚本 JSON | script/folder 树、数组、scripts 包装，以及 `tavern_helper.scripts`、`extensions.tavern_helper.scripts`、`extensions.TavernHelper_scripts` 包装 | 按数据形状识别并解析。直链下载上限 32 MiB | `Services/PluginAdapter.swift: scripts(from:)` |
| JavaScript `.js`/`.mjs` | UTF-8，普通浏览器脚本用 WebKit。已识别的标准上游静态 import 可尝试本机扩展转换 | 直链下载上限 32 MiB，兼容范围按当前宿主接口判定 | `PluginAdapter.importData` |
| 正则 JSON | findRegex + replaceString 对象/数组，或 regex_scripts/regex 包装 | 使用已有正则引擎与宏子集，动态/第三方宏非全部适配 | `PluginAdapter.regexRules(from:)` |
| 插件 ZIP/内部目录载入 | 标准 manifest.json 必须含 display_name、js，入口需安全相对路径。可定位外层目录包装中的 manifest | 原生入口不可适配时可启用包内独立脚本/正则。ZIP 下载上限 128 MiB，解包 stored/deflate，最多 3,000 项、单文件 32 MiB、总解压 128 MiB。拒绝分卷、ZIP64、加密、符号链接、不安全路径、重复路径、CRC 不符。目录载入供内部使用 | `Services/PluginArchiveReader.swift`；`PluginAdapter.adapt`；`PluginManager.importData/importDirectory` |

### 10.4 本机资源与后台执行

| 能力 | 实现与边界 |
| --- | --- |
| 应用备份 | 数据管理通过系统文件选择器保存包含 `PocketTavern.ptbackup` 的 ZIP，替换导入支持同格式 ZIP 与原始版本 1 备份。压缩使用系统 zlib，无新增第三方依赖。含公开资源、回收站、设置、索引和草稿，排除专用密钥和中断恢复文件。与 SillyTavern 单项导入分开处理。 |
| 本机日志 | 运行日志及按聊天生成日志支持用户选择单条或多条导出 JSON 数组。生成日志使用已有脱敏快照。未开放脚本读取入口。 |
| 用户资源逐项管理 | Documents 中聊天、角色、预设、世界书、人设卡、主题、插件、原始包、背景图和草稿文件；公开文件共享，由 iOS 系统文件/存储界面管理。私有设置、密钥及恢复记录不公开；存储格式包装不作为新的 ST 导入格式。 |
| 外部删除同步 | 启动、前台及保存前核对，旧排队快照受删除记录过滤；原会话生成和脚本按 UUID 清理，不转写其他聊天。详见 [资源存储](RESOURCE_STORAGE.md)。 |
| 草稿本与收藏 | 原生列表 CRUD、重命名、置顶、正文追加回填及收藏定位，无新增 Helper/RPC。 |
| 回复模型元数据 | OpenAI/Anthropic model、Gemini modelVersion；缺省使用请求模型，保存到本条及其回复版本。 |
| 后台接收 | 默认开启，仅未完成生成持有 UIKit 有限租约；关闭/完成/停止/错误/到期释放。原生到期原始收件可按操作 UUID 恢复，Helper 字符串生成取消，不创建额外聊天消息。 |

## 11. 提示模板与变量宏

正常生成和 Helper generate 在请求模型前通过独立请求 realm 渲染 EJS 3.1.10；getvar/getLocalVar/getGlobalVar/getMessageVar 为只读快照函数，getwi/getWorldInfo 支持当前/指定世界书的递归包含和停用条目读取。未提供扩展私有 InitialVariables、写变量/写世界书、任意网络或磁盘 include。Helper `get_*_variable`、`format_*_variable`、`format_*_variable_quoted` 覆盖 message/chat/character/preset/global，按固定基线输出 JSON/YAML；角色/预设不混入默认 getvar。关闭脚本时只读数据宏仍可用，EJS 代码明确拒绝。错误阻止模型请求；输入/编译缓存/包含/输出有界，异步截止不抢占同步死循环。完整参数、来源与验收边界见 [提示模板](PROMPT_TEMPLATES.md)。

## 附录：声明的 tavern_events 常量键

兼容常量按键读取。项目支持的常量键及字符串值见 [tavern_events](../Sources/TavernPocket/Resources/TavernHelperBridge.js#L1448)。属性枚举次序由本机目录组织方式决定。实际发送的事件及派发顺序见上文。

APP_READY、CHARACTER_DELETED、CHARACTER_DUPLICATED、CHARACTER_EDITED、CHARACTER_EDITOR_OPENED、CHARACTER_FIRST_MESSAGE_SELECTED、CHARACTER_MANAGEMENT_DROPDOWN、CHARACTER_MESSAGE_RENDERED、CHARACTER_PAGE_LOADED、CHARACTER_RENAMED、CHARACTER_RENAMED_IN_PAST_CHAT、CHATCOMPLETION_MODEL_CHANGED、CHATCOMPLETION_SOURCE_CHANGED、CHAT_CHANGED、CHAT_COMPLETION_PROMPT_READY、CHAT_COMPLETION_SETTINGS_READY、CHAT_CREATED、CHAT_DELETED、CONNECTION_PROFILE_CREATED、CONNECTION_PROFILE_DELETED、CONNECTION_PROFILE_LOADED、CONNECTION_PROFILE_UPDATED、EXTENSIONS_FIRST_LOAD、EXTENSION_SETTINGS_LOADED、EXTRAS_CONNECTED、FILE_ATTACHMENT_DELETED、FORCE_SET_BACKGROUND、GENERATE_AFTER_COMBINE_PROMPTS、GENERATE_AFTER_DATA、GENERATE_BEFORE_COMBINE_PROMPTS、GENERATION_AFTER_COMMANDS、GENERATION_ENDED、GENERATION_STARTED、GENERATION_STOPPED、IMAGE_SWIPED、IMPERSONATE_READY、MAIN_API_CHANGED、MEDIA_ATTACHMENT_DELETED、MESSAGE_DELETED、MESSAGE_EDITED、MESSAGE_FILE_EMBEDDED、MESSAGE_REASONING_DELETED、MESSAGE_REASONING_EDITED、MESSAGE_RECEIVED、MESSAGE_SENT、MESSAGE_SWIPED、MESSAGE_SWIPE_DELETED、MESSAGE_UPDATED、MORE_MESSAGES_LOADED、MOVABLE_PANELS_RESET、OAI_PRESET_CHANGED_AFTER、OAI_PRESET_CHANGED_BEFORE、OAI_PRESET_EXPORT_READY、OAI_PRESET_IMPORT_READY、ONLINE_STATUS_CHANGED、OPEN_CHARACTER_LIBRARY、PRESET_CHANGED、PRESET_DELETED、PRESET_RENAMED、PRESET_RENAMED_BEFORE、SD_PROMPT_PROCESSING、SECRET_DELETED、SECRET_EDITED、SECRET_ROTATED、SECRET_WRITTEN、SETTINGS_LOADED、SETTINGS_LOADED_AFTER、SETTINGS_LOADED_BEFORE、SETTINGS_UPDATED、SMOOTH_STREAM_TOKEN_RECEIVED、STREAM_REASONING_DONE、STREAM_TOKEN_RECEIVED、TEXT_COMPLETION_SETTINGS_READY、TOOL_CALLS_PERFORMED、TOOL_CALLS_RENDERED、USER_MESSAGE_RENDERED、WORLDINFO_ENTRIES_LOADED、WORLDINFO_FORCE_ACTIVATE、WORLDINFO_SCAN_DONE、WORLDINFO_SETTINGS_UPDATED、WORLDINFO_UPDATED、WORLD_INFO_ACTIVATED。

后续接口、参数、运行面、权限、事件生产点或未实现边界改变时，必须同步更新本文；来源核验变化同时更新 [上游源码位置表](UPSTREAM_SOURCE_MAP.md)，再更新相关专题文档。不得只追加同名符号而保留旧支持承诺。

## 变量及按钮补充（2026-10-26）

变量写入增加内部 variable_baseline 三方冲突校验；公开 Helper void 语义保留，异步 updater/跨文档 Mvu 替换等待真实 commit。生成期间纯变量目标用持久 operation/conversation/message/variant 记录，归档时合入；非流式也使用同一临时身份。消息 data/swipes_data 带基线，旧版本/旧快照/过期数字楼层不能重绑定。脚本按钮的 App 内部 __tpInvokeScriptButton 回执等待真实监听器与已适配保存，报告处理器数、作者通知和失败；它不是新增上游公开 API。完整范围与未适配能力见 [MVU契约](MVU_VARIABLES.md)。

当前资源授权与缓存参数详见 [运行与资源](RUNTIME_RESOURCE_LOADING.md)，取代旧双门控及全部代理请求无缓存的历史描述；`cache`仅接受default/no-store/reload/no-cache/force-cache/only-if-cached，不改变方法/响应/认证边界。

## 维护记录

按[文档维护规范](../DEVELOPMENT.md#文档维护规范)复核[双语产品文档](README.md#产品文档--product-documents)中的版本差异、模型与语音授权、外部资源和备份行为。Helper、RPC、事件、导入、网络、存档及权限范围不变。
