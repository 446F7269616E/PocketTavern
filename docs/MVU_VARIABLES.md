# MVU 变量读取、更新与记录

## 回复归档与输入框操作

MVU 的 [handleVariablesInMessage](https://github.com/MagicalAstrogy/MagVarUpdate/blob/d8c59bf2d5981d4a0f0d5185b5b5f4cf10bcc4d6/src/function/update_variables.ts#L1672-L1772) 可能先写回状态栏占位符，再保存聊天与消息变量。模型仍在输出时只接受纯变量补丁。成功归档后，受管脚本处理 `MESSAGE_RECEIVED` 时，桥为当前回复的正文补丁附加读取基线。终结阶段只允许持有本轮文档的脚本修改这条已完成的助手回复，核对聊天、操作、消息与活跃版本 UUID、正文基线和字段集合。切页、批量正文编辑和旧页写入仍被拒绝。`refresh: 'none'` 保存后同步快照，后续 `affected` 刷新再派发消息更新。

输入框上方的[扩展按钮栏](RENDERING_AND_SCRIPTS.md#角色脚本按钮与浮窗)汇总当前聊天各来源的可见操作。受管脚本发布 `Mvu` 并导出 `getMvuData`、`replaceMvuData` 后，桥根据该脚本的[实际按钮监听](https://github.com/MagicalAstrogy/MagVarUpdate/blob/d8c59bf2d5981d4a0f0d5185b5b5f4cf10bcc4d6/src/button.ts#L608-L646)，另显示按钮表中的“重新处理变量”和“重新读取初始变量”。这两项常由库以隐藏状态补入。同一脚本内按名称去重，保留作者原始可见性数据和执行回执。文档销毁时只撤销自身的按钮报告，停放文档恢复订阅后重新发布仍由其受管脚本持有的共享全局。

人工验收覆盖带开场白和初始世界书的角色卡、首次外部资源授权与拒绝、回复有无占位符、普通与流式回复、重生成和切页、两项手动操作、切换聊天后回到缓存页面，以及关闭脚本和普通卡的按钮状态。

## 并行会话变量与上下文（2026-11-12 当前）

临时生成变量由 `AppState.pendingHelperGenerationVariables` 按聊天 UUID 字符串保存，每条继续携带 operation/conversation/message/variant 四项身份。`pendingGenerationVariables(conversationID:)`、`setPendingGenerationVariables`、`clearPendingGenerationVariables(conversationID:operationID:)` 统一读取、更新与条件清理；结束 A 的旧操作不能清除 B 或 A 的另一操作。旧 `helperGenerationVariables` 单条字段仅在新字段缺失时解码迁入，新存档只编码按聊天的字典；明确空的新字典不复活旧条目。

Helper 原生桥按 `context.conversationID` 查询活动操作与草稿，会话进入、结构变更、消息变量写入和临时回复投影均不再读取全局活动单例。相同聊天在真实活动/终结交付期间保持结构保护；另一聊天生成不阻断当前聊天。scope、消息 UUID/回复 UUID、原聊天写盘与失败回滚保持隔离。预设独立页只使用 `context.presetID`，切换到其他聊天/预设不将旧页读写重定向到当前选择。

聊天脚本的预设、姓名、人设卡与所选世界书优先采用原操作捕获值；没有活动操作时通过显式聊天选择读取。Helper 独立 generate/raw 在首次异步准备前捕获目标聊天的 profile、preset、persona、姓名与世界书，模板变量提供显式 preset 重载，后台调用不修改全局选择。每个 HelperSnapshotSession 仍只在有订阅者时连接该聊天的 GenerationStreamSession，保留 80ms WebKit 合并；无订阅者解绑，隐藏生成 owner 的真实订阅保持。

## 流式监听与重复投影（2026-11-12 当前）

宿主流快照继续先同步原聊天、消息 UUID/回复版本与变量，再派发真实事件。`HelperSnapshotSession` 在正文/思考 buffer 身份及 revision、模型字段均未变化且基础状态未失效时复用投影；显式变量保存、归档、版本和预设变化仍使基线失效，不因相同流 revision 漏掉变量写入。宿主可变行与基线复制仅复制 JSON 容器，长消息字符串按不可变值复用；作者未保存编辑、乐观变量与原引用的合并规则保持。

内部 `__tpHasEventListenersDeep` 返回 true/false/null：当前可信 frame 树有真实监听器为 true；所有初始化和 ready 均结清、所有目标 frame 已存在且无监听器才为 false；未 ready、待挂载或接口尚未安装为 null。仅明确 false 可以跳过空 token 事件或 Helper token 参数/全快照编码，隐藏和生成所有者不因可见性被排除；跳过时仍结清现有写队列并传播错误。原生未就绪队列、200 条边界、同轮累计 stream 合并和终态交付保持。详见[流式性能契约](STREAMING_AND_REASONING.md#流式重复工作消除2026-11-12-当前)。

## 冷加载事件可靠交付（2026-11-11 当前）

顶层为仍待挂载的每个受管脚本分别排队，从 `scriptFrames` 读取模块本身的 `__tpDeliverNativeLifecycle` 入口。继承同一脚本 ID 的界面 iframe 不能代收模块事件。子 frame 初始化、监听器注册、ready 结清与显式 flush 都可触发补投。同一个模块暂时失去入口时重新排队，移除或替换模块时清除旧队列。补投前核对消息 UUID 和回复版本，并按当前楼层重新定位。

每个等待目标最多保留 200 条事件。累计流按 generationID 只留最新快照。已有同名事件可投递时先排空再交付新事件。扫描队列和超限时清理失效消息与版本。仍然超限则优先淘汰最早的累计快照，其次才是最早的普通事件。每次积压期间两类淘汰分别首次写入运行日志，记录脚本 ID、容量与被淘汰事件名，不附带消息内容。排队阶段的淘汰不作为监听器异常传入发送流程。初始化等待超时记录脚本 ID 及 frame、module 或 ready 阶段，保留迟到监听器接收剩余事件的机会。

正常及补投批次逐项等待处理和保存，保留首个真实错误并继续其余条目，flush 后消费该错误；不会把未注册、未交付或排队状态报告为变量已更新。后台 owner 与窗口共用捕获原聊天/来源/预设的运行文档；内存警告保留可见/生成租约，脚本进程恢复的初始化重试有界。规则覆盖所有来源和监听器，不依赖库名、私有字段或特定导入资产。

## 自动回复处理（2026-11-10 当前）

`ConversationScriptRuntimeOwner` 独立于按钮和悬浮窗持有已启用、已获资源许可的脚本来源。进入聊天即可初始化，生成租约跨离页保留；同一来源的后台和窗口共用 `ScriptRuntimeDocument`。MVU 及其他作者监听器负责各自协议解析，宿主不按库名或变量业务字段选择逻辑。

`beginGeneration` 同步只登记 operation 租约并以 COW 捕获原聊天的已解析来源；WebKit/文档身份及大快照准备放入独立 Task。`prepareForEvents` 等待取得来源文档，发送只等待已就绪、已注册的实际监听器及其当前写入，不等待所有来源模块或 jQuery 异步 ready。提示变量从此时已确认的状态捕获；既有 PromptBuilder、EJS、世界书检索/正则与持久化仍在网络请求前完成。

未装载或尚无对应监听器且模块/ready 待完成的 frame，按上文的冷加载规则排队。来源 startup Task 完成前保留执行租约，使冷加载期间离页或生成结束仍有机会交付积压事件。已注册处理器的真实结果及保存仍被等待。

初始化失败只按来源/文档去重记录日志，不在每次发送重新弹出同一错误。本次事件监听器或写入错误经 flush 反馈后消费，不污染后续发送；其他已注册处理器继续执行。回复仍先按原聊天、消息与版本归档，再交付终结事件；未就绪来源按同一有界队列在就绪后自动处理。

外部资源未获许可的来源不自动绕过授权。启动任务在后台有界确认模块/ready；按钮动作仍等待目标真实初始化及处理器，普通发送不设全来源 UI 初始化门禁。已收到并归档的正文保持，失败或尚待补投的来源不被标记为变量更新成功。固定事件顺序依据 [ST script.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/script.js)和 [EventEmitter](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/lib/eventemitter.js)。

## 初始化、回执与保存（2026-11-10）

按钮动作在脚本初始化、处理器就绪和前置设置/变量写队列完成后建立通知捕获范围。初始化阶段的版本与加载通知继续写入来源日志；本次处理器及其保存期的通知进入本次结果。前置保存拒绝、处理器异常和后续写入失败均保留为失败证据。协议严格校验请求/文档身份、处理器数量、通知及失败数组；来源已选定后的空回执属于失败。

成功的幂等操作及只修改世界书/设置等操作显示“执行完成”；真实变量变化另保留已保存变化事实。前后变量比较覆盖同一运行环境可访问的脚本作用域和预设身份。世界书设置与脚本主题保存使用可抛错事务，失败还原原值并抛错，同值修改不产生额外保存。

固定 [MVU 版本检查](https://github.com/MagicalAstrogy/MagVarUpdate/blob/b42817925d0391c15fa242a8238d2bbe28eb6319/util/common.ts)只发告警，随后仍初始化；该通知与按钮执行结果分开。`TavernPocket.getRuntimeInfo()` 提供宿主、桥版本和上游引用信息，版本函数保持真实兼容层标识。MVU 本体仍由导入引擎提供。

`ScriptErrorSummary` 从 WebKit 错误提取 `WKJavaScriptExceptionMessage`，仅保留首行最多 280 字符并遮挡常见 Bearer/sk 密钥及 HTTP(S) 地址；按钮、窗口、生成和 owner 共用该摘要。完整初始化失败不成为以后发送的永久状态错误。

## 通用依赖与提示读取（2026-10-27）

宿主在作者脚本前提供正版 Zod 4.4.3、yaml 2.9.1 与既有完整 Lodash，脚本真实身份/顺序目录支持通用单例选择；schema 注册和 MVU 更新仍由实际导入引擎处理，不伪造已加载的共享全局。当前角色与世界书只读数据来自原生快照。角色/预设导入变量与提示快照共用 `HelperImportedVariables`，保留旧二元组形状和本地显式空表优先。

提示阶段新增原版 EJS 编译、只读 getvar/getwi 及 Helper JSON/YAML 数据宏，每次请求隔离 realm，准备失败不发送未处理模板；字符/预设额外变量只在对应明确宏作用域读取，不擅自混入默认 getvar。详见 [提示模板契约](PROMPT_TEMPLATES.md)。完整私有扩展、额外模型工具模式和可写请求钩子不据此成为已适配能力。

## 依赖与模块

MVU 本体仍由用户导入脚本或其外部依赖提供，外部资源遵循既有许可。App 不伪造已加载的 Mvu，不自行替代作者的 schema、命令解析或业务计算。接口依据固定 [MVU b4281792 global](https://github.com/MagicalAstrogy/MagVarUpdate/blob/b42817925d0391c15fa242a8238d2bbe28eb6319/src/function/global/index.ts)，不是对任意未来版本的兼容保证。

| 层 | 位置 | 契约 |
| --- | --- | --- |
| 识别与作用域 | `Services/TavernHelperBridge.swift` | 导入变量回退、本机空表覆盖、聊天/角色/预设/脚本/全局作用域；生成临时消息与归档消息同一身份 |
| 脚本读写 | `Resources/TavernHelperBridge.js` | 克隆读取、固定 UUID/版本、可抛错的内部保存、写队列与基线 |
| 变量记录 | `Models/ChatGenerationModels.swift: HelperGenerationVariables`、`Models/TavernModels.swift: AppState.pendingHelperGenerationVariables` | 生成期间变量的独立持久记录；operation/conversation/message/variant 四项匹配 |
| 归档与恢复 | `Services/AppStore+Generation.swift` | 合并变量后保存回复、再派发生命周期；进程退出恢复已确认变量，不伪造未收到正文 |
| 按钮结果 | `Models/ScriptActionModels.swift`、`Services/ScriptActionExecutionController.swift` | 每运行环境一把动作锁、真实处理器回执、保存前后变量比较、有界作者通知 |
| 按钮界面 | `Views/CharacterScriptActionBar.swift`、`HelperBrowserView.swift` | 胶囊运行进度/结果，菜单操作的原生结果提示；离页不向新页面投递旧提示 |

## 读取与识别

保留上游 Helper 的浅覆盖规则及 latest 语义：读取 latest 忽略 is_system 消息，数值 -1 按实际末尾；写入 latest 按上游落到完整消息数组末尾，二者不擅自改成同一个过滤结果。异步更新在调用时固定实际写目标 UUID/variant UUID，插删消息不会重新按旧数字索引绑定另一条。消息 iframe 额外携带自身版本 UUID，旧页面不能静默读取新版本变量。

普通归档消息、开场白与回复版本沿用同一变量投影。生成中的消息无论流式开关，均有固定临时身份；其变量读取来自匹配的持久记录。未生成的文字仍不写入 AppState。新快照 epoch 接受后，旧 epoch 的迟到结果不再回流；同 epoch 保留 revision 校验。

## 修改、保存与冲突

Helper 的公开 replaceVariables 仍保持 void 契约，同步立即读取的是工作值。内部 commit、跨文档 Mvu.replaceMvuData/replaceCurrentMvuData 和异步 updater 使用真实保存回执。队列调度可在失败后继续，但 flush、事件、RPC 和按钮不能把已捕获错误当成功。

变量请求带 variable_baseline；原生递归比较基线、当前值与目标值，保留不冲突修改，冲突明确拒绝。消息 data/swipes_data 同样有基线，并固定消息及各回复 UUID。setChatMessages 同楼层多个补丁按上游先合并、再使用普通数据字段的优先级，避免逐行执行改变语义。归档前只允许纯变量补丁，归档后的正文写入见[回复归档与输入框操作](#回复归档与输入框操作)。

每次保存失败回滚该次涉及的作用域/会话及临时变量记录，并返回错误。原生编辑、删消息、切换回复/开场白同样先提交存档，再通知脚本；保存失败保留原记录，不派发成功事件。完整作者按钮可能包含多次独立写入、网络或其他副作用，不能据一次失败假定全部副作用已撤销；结果会说明是否已有变量变化。

## 生成与历史恢复

在最后一个备选上点右箭头会发起 `swipe`。新回复沿用消息 UUID，以本轮 operation ID 作为临时版本和归档版本的 UUID。开始与停止事件的公开参数保持原样，内部 `replyTarget` 让迟到的事件只能交付给对应版本。停止时若没有内容或变量可归档，目标仍是保留下来的原版本。切换已存版本只派发 `MESSAGE_SWIPED`。

生成事件由调用方统一等待一次投递与错误反馈，普通编辑和切换仍走后台投递。未开始执行的连续累计流事件只合并同一生成、同一楼层和同一版本的最后一条，不能跨过其他生命周期事件或替换已执行中的监听器。正常生成备选的终态顺序为 `MESSAGE_RECEIVED`、`CHARACTER_MESSAGE_RENDERED`、`MESSAGE_SWIPED`、`GENERATION_ENDED`。中断且有归档时首项改为 `MESSAGE_UPDATED`，主动停止在结束前另发 `GENERATION_STOPPED`。

生成中的活跃页变量保存在单条 HelperGenerationVariables 记录中，绑定 operationID/conversationID/messageID/variantID。正常回复 messageID 与 operationID 相同；重生成保留旧楼层 UUID，新版本使用 operationID。纯变量写入成功后已经写盘。

回复结束时把匹配记录合入对应新消息/新版本，与清理临时记录一起保存，再发消息和生成事件。保存失败保留正文的内存值与变量记录，提示未保存，不发已归档成功事件。变量已保存但没有回复正文时保留变量记录并标记未完成；空 assistant 不加入下次模型上下文。

重启后仅按原 UUID 恢复尚未归档的变量；旧版本保持独立，已归档数据（包括显式空表）优先于旧临时记录。已删除的聊天或回复目标不重新绑定到别处。恢复失败保留原始状态，不能以空数据覆盖。删除聊天/角色卡确认并写盘成功后，才清理该目标运行环境与草稿。

## 按钮执行反馈

对所有脚本按钮使用同一内部协议，不识别特定标题。原生传 requestID/scriptID/name；WebView 验证文档，调用 __tpInvokeScriptButton，等待实际异步监听器、已适配的延迟设置保存和变量队列，再返回 requestID/documentID/handled/notifications/failures。零处理器是独立结果，不算成功。

运行中显示进度，同一聊天或独立预设运行环境禁止重复执行。结束后比较真实保存的聊天、消息各版本、相关作用域和生成中变量记录；归档交接使用同一规范身份，不把记录搬移误算为内容变化。提示区分执行完成、已保存变量变化、作者警告、实际错误及按钮未就绪。本次处理器捕获范围内的 toastr 通知纳入结果，保存结果由真实回执确认。显示内容有界并遮挡常见密钥和资源地址。

原生消息事件入队时捕获 UUID/版本，实际交付时重定位楼层；删除或切换版本后丢弃过期事件，防止旧楼层数字指向邻条消息。跨文档派发先同步原聊天快照，已注册监听器按顺序等待，未就绪目标按有界队列补投；关闭文档、失效的共享库发布和旧回执均不能报告当前动作成功。

## 验证边界

真实初始化、重处理、初始变量重新读取、schema、世界书、多个 HTML 页面和磁盘失败交互仍需人工验收。不承诺任意私有 API、完整 EJS 环境或未来 MVU 版本自动可用。
