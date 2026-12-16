# 流式输出与思考展示

发送、流式显示和成品交接的页面流程见[聊天页面实现](CHAT_PAGE_IMPLEMENTATION.md)。本页维护增量收件、模型协议与归档细节。

## 模块目录

| 层 | 入口 | 职责 |
| --- | --- | --- |
| 输出与配置模型 | `Models/ChatGenerationModels.swift`、`APIStreamingModels.swift` | 临时草稿、持久消息状态、思考参数、远端能力及共享分块流式快照 |
| 请求 | `Services/OpenAICompatibleClient.swift` | 三种协议共用编码、认证、思考参数、错误脱敏；保留脚本单响应接口 |
| 字节与协议 | `Services/SSEDecoder.swift`、`APIStreamDecoder.swift`、`APIStreamingClient.swift` | URLSession.AsyncBytes、SSE/显式 NDJSON 分帧、完整 JSON 回退、各协议正文、思考与终态映射、累计快照和取消 |
| 聊天调度 | `Services/AppStore+Generation.swift` | 捕获请求上下文、更新临时草稿、停止、统一归档与事件 |
| 生成正则与终结 | `Services/GenerationRegexProcessor.swift` | 独立后台 JSC、提示/最终 source 处理与单次归档；旧实时正则开关不生效 |
| 原生界面 | `Views/ChatView.swift`、`ChatTranscriptView.swift`、`StreamingMessageView.swift`、`ReasoningView.swift` | 思考展示、原生流式文本、停止按钮、按真实消息定位 |

## 默认行为

聊天默认请求流式输出，可在聊天与脚本设置中关闭。思考展示直接启用；API 返回的思考内容或摘要在正文上方保留折叠入口，实时和历史思考均默认收起，用户可以手动展开。切换回复版本时使用对应版本的展示状态。思考只作为原生文字显示，不执行其中的 HTML/JS。

这一结构参考 [SillyTavern Reasoning](https://docs.sillytavern.app/usage/prompts/reasoning/) 的思考块与正文分离、可折叠展示及默认不回传思考历史的做法。模型是否思考、是否返回公开思考文本/摘要由服务能力决定；不从加密签名推导或伪造内容。

Gemini 按配置或可用模型能力决定是否请求 `includeThoughts`，用 `parts.thought` 区分思考与正文。Claude 自动模式优先使用已声明的 adaptive 能力，在既有输出上限允许时才使用固定预算，采样冲突走明确的配置校验。能力未知时沿用模型默认。请求映射及能力更新见[API 连接](API_CONNECTIONS.md)。

API 编辑器不再显示生成设置。旧存档的思考覆盖在加载时清空，原生聊天与脚本共用默认请求行为；底层保留兼容参数类型以读取旧数据。Claude 固定预算自动协商、Gemini 摘要请求均由请求层处理。参数不被服务接受时显示错误，不静默重发请求。

## 网络与生命周期

- 一次生成只发送一次请求，不自动重试。使用系统 URLSession.bytes，流式请求声明 `Accept: text/event-stream`。SSE 支持 UTF-8 BOM、LF/CRLF/CR、多行 data 和注释；单行、单事件和单次 JSON 有容量边界。
- OpenAI 兼容解析 delta.content、reasoning_content/reasoning；Claude 按 block 类型处理 text_delta/thinking_delta；Gemini 使用 streamGenerateContent?alt=sse 并区分 thought parts。
- 仅响应 Content-Type 明确为 `application/x-ndjson` 或 `application/ndjson` 时，按 LF/CRLF 分隔的完整 UTF-8 记录增量解析；忽略空保活行，单条记录上限 8MiB。末条可没有换行，但仍需 provider 终结标记；不根据 JSON 首字符猜测 NDJSON。
- 服务忽略流式并返回普通 JSON 时，同一次响应在收完后作为单次最终结果显示，不发布模拟进度或重新播放字符动画，也没有第二个兜底请求。`APIStreamPublisher.finish(with:)` 将终结片段的末文先存入共享 raw 缓冲，再原子交接完成；失败末文同样先保留后返回错误。HTTP/协议错误隐藏请求密钥，工具调用明确显示尚未接入工具执行。
- 流式需协议终结标志，提前断流视为中断；达到输出或上下文长度上限保留部分内容和失败标记，对已保存部分应用正则并渲染，不能把内容可渲染误认为协议正常完成。
- 单独 actor 按正文/思考累积 `GenerationTextBuffer`；每 1,024 个字符封存不可变块，仅可变尾部参与下一批字符串复制。快照共享封存块，以 buffer UUID/revision 判等；主线程不比较全文或每批拼接全文。终结归档才分别拼接完整正文与思考。
- `APIStreamingClient` 在解析到正文或思考增量时立即发布累计快照。`bufferingNewest(1)` 只合并尚未消费的展示快照。原始收件持续累积，终结归档不依赖界面刷新，也不按分片写盘。
- 请求捕获原会话、角色、预设、人设卡、连接与正则来源。临时 GenerationDraft 不写 AppState；Helper 运行页按独立有界频率读取真实收件的临时消息投影，终结后用同一 UUID 一次替换为持久消息，保存 reasoning 与 completed/stopped/failed。
- 点击停止先同步冻结本次操作的完整收件缓冲，再取消网络并归档，包含尚未被 UI 消费的尾批；取消、失败的旧回调按操作 UUID 拒收，不影响新请求。无任何内容时不伪造助手消息。取消不将连接判为失败。
- 2026-11-01：完成/停止/失败的归档条件直接读取冻结 raw 正文/思考及匹配的变量记录，消息版本 UUID 使用 operation.id；临时 generationDraft 缺失不再阻止保存。中断部分仍经一次 source 正则并保存状态/错误，重生成追加到原轮可切换版本，不改变显示策略或提示词。

## 网关批量返回分片（2026-12-13）

当 HTTP 正文是 JSON 数组时，`APIStreamParser` 按数组顺序累计主候选的正文和思考。OpenAI 兼容响应跳过仅有其他索引的分片和空 `choices` 用量片，其他候选的结束原因不会提前截断主回复。单个完整响应仍校验主候选。Claude 数组可同时识别完整消息与按类型编码的流事件，流事件以 `message_stop` 完成。错误或截断片中的正文先交给原始收件缓冲，缺少终态的数组按中断处理。响应开头连续空白在识别 JSON 或 SSE 时只扫描一次。[OpenAI 分片结构](https://developers.openai.com/api/reference/resources/chat/subresources/completions/streaming-events/) · [Claude 事件顺序](https://platform.claude.com/docs/en/build-with-claude/streaming)

## 自定义网关的公开思考字段与错误末片（2026-11-18 当前）

`APIStreamDecoder` 对 OpenAI 兼容响应先按真实类型选择 `delta` 或 `message` 对象；首字段为 JSON null 时可使用另一有效对象。JSON、SSE 和显式 NDJSON 共用内容提取，正文与思考保持原有空白和顺序，不添加分隔符。缺少 Content-Type 时仍可按响应前缀识别 JSON/SSE；NDJSON 继续要求明确的 `application/x-ndjson` 或 `application/ndjson`，不凭换行猜测协议，也不把无终态 EOF 当成成功。

| 响应形状 | 接收行为 |
| --- | --- |
| `content` 字符串或普通 text chunks | 进入正文；原有文字块提取保持 |
| Mistral `content[].type=thinking`，内部 `thinking` 为 text chunks | 进入独立思考通道；同一片可同时含正文与思考 |
| `reasoning_content`、`reasoning`、OpenRouter `reasoning_details` | 依次选择首个非空表示，最后才回退至 content 中的 typed thinking，避免镜像字段重复拼接 |
| `reasoning_details[].type=reasoning.text/reasoning.summary` | 分别读取公开 `text`/`summary`，按片段顺序接收 |
| encrypted、signature 或未声明为公开文本的数据 | 不解码、不显示，也不作为正文或历史思考回传 |

顶层 `error` 与已选中候选的 `choice.error` 先保留同帧合法正文/思考，再交付错误。只读取公开错误消息及 typed `error_type`/`code`/`type`，不读取 `metadata.raw`；`context_length_exceeded` 与 `max_tokens_exceeded` 分别映射既有上下文上限、输出截断错误。候选明确的截断、上下文、过滤或工具终态优先于通用错误，错误消息沿用统一脱敏。候选 0 隔离、末片先写原始收件、工具片段后继续接收及严格 EOF 契约保持；其他候选的嵌套错误不能终结当前候选。

这些支持限于公开文本的接收和展示。当前消息历史仍仅把正文送入提示词，不序列化或重放服务商原生 thinking blocks、`reasoning_details` 身份、签名或加密内容；Mistral 等要求完整原生思考回放的多轮/工具流程不属于完整兼容范围。新增公开思考读取不表示已实现其原生推理会话或与其他客户端得到相同回复。

协议依据：[OpenRouter reasoning details](https://openrouter.ai/docs/guides/best-practices/reasoning-tokens)、[OpenRouter 错误形状与元数据](https://openrouter.ai/docs/api_reference/errors-and-debugging)、[Mistral typed thinking](https://docs.mistral.ai/inference/conversations/reasoning)。

## 候选隔离与工具片段后的完整收件（2026-11-16 当前）

OpenAI choices 和 Gemini candidates 只消费 index=0；缺 index 的旧服务仍按默认候选兼容，显式其他候选的正文、思考或 finishReason 不能混入当前回复。usage 空片段仍忽略。

tool_calls/function_call、Claude tool_use/server_tool_use/input_json_delta 及 Gemini functionCall 先登记不支持工具标记，继续接收同一响应后续文本/思考，到真实服务终态或 [DONE] 才结算不支持错误；不执行工具或重试。截断、过滤、上下文等具体错误保持优先，无真实终态 EOF 仍是 interrupted。JSON/SSE/NDJSON 共用结算；JSON 数组仍按服务终态结束，失败之前的内容不丢。

publisher 在失败前先追加末片原始收件，native 冻结完整原文后做一次 source 正则并归档，不依赖显示草稿；Helper 也从同一流接收，正常完整终态才返回字符串。旧单响应 APIClient.generate/responseSnapshot 的失败直接抛错契约保持。参照 [OpenAI 流式候选](https://developers.openai.com/api/reference/resources/chat/subresources/completions/streaming-events)、[Claude 块事件](https://platform.claude.com/docs/en/build-with-claude/streaming)及[Gemini Candidate](https://ai.google.dev/api/generate-content)。

## 回复结束原因与原始收件（2026-11-11 当前）

`APIStreamDecoder` 在 SSE、显式 NDJSON、JSON 回退及 JSON 数组统一保留服务终态：输出长度上限为 truncated，上下文上限单独记录；拒绝/过滤、未支持工具及未知结束原因分别返回明确回复级错误，不推断为网络掉线或完整成功。显式 `[DONE]`、Anthropic `message_stop` 仍可正常结束；无终态 EOF 使用 interrupted。JSON 不再无条件成功，失败终态不会被后续 finish 覆盖。

解析数组后续片段失败时保留前面正文、思考与模型信息；末片文本先进入原始收件再交付终态错误。原生、Helper 和后台恢复共用回复级终态分类，归档正文、思考与回复版本保持，不自动拼造缺失正文或重发。`APIConnectionManager.recordGeneration` 在清理本次请求 operation 后保留回复级错误及传输失败前的连接证据、时间和发送资格；明确认证拒绝独立撤销验证。目录刷新有独立状态，不受回复结束原因改写。

协议依据：[OpenAI Chat Completions](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create)、[Anthropic stop_reason](https://platform.claude.com/docs/en/build-with-claude/handling-stop-reasons)、[Gemini GenerateContent](https://ai.google.dev/api/generate-content)。

## 多聊天生成所有权（2026-11-12 当前）

`AppStore+GenerationRegistry` 以 conversation UUID 管理 `activeGenerations` 与 `finishingGenerations`，准备/网络任务和连接令牌分别以 operation UUID 标识。同一聊天从业务接受到归档后的终结事件交付保持单操作锁，A 的锁不阻止 B；同 profile 同模型、同 profile 不同模型以及不同 profile 均使用各自捕获的请求。进程内聊天选择保存 profile/model、预设、人设卡和世界书，切回恢复对应选择；已删除连接不回退至其他服务。

操作捕获的预设、人设卡、姓名与世界书持续供提示词、正则宏、Helper及终结事件使用，包括明确未选择预设/人设卡的情况。`generation(for:)` 仅返回仍未归档的活动操作，防止成品和临时行重复；`generationSource(for:)` 同时涵盖终结阶段，保证事件来源保持。停止和删除只取消对应聊天，恢复默认/删除全部数据取消并等待所有原生及独立 Helper 请求。服务实际并发上限按真实错误处理，不自动重发。

连接验证与请求失败分别处理，临时断网、超时或服务错误不撤销已有验证，401及配置变更单独失效。现行规则见 [API连接](API_CONNECTIONS.md#进程内连接证据与并发请求2026-11-12-当前)，下方历史记录不覆盖本节。

## 可见聊天的流式订阅（2026-11-12 当前）

`ChatGenerationRow` 按显式 conversationID 取得独立 streamSession；行与文字呈现分别要求实际挂载及 `chatPresentationActive`，离屏、切换聊天或 scene 非 active 均移除订阅并停止可选显示时钟。隐藏视图的 input/session onChange 不能重新接上订阅。切回先无动画应用该 session 最新 draft，再接后续真实增量；不会从旧文字或旧打字进度重播已收内容。

`ChatTranscriptView` 在失去可见资格时结束当前展示生命周期、按既有 ready/租约规则停放 HTML 并撤下列表；隐藏 lifetime 不重算消息展开/角色索引投影。再次激活读取当前聊天存档和活动操作，正在生成时直接进入实时行，终结后按原成品交接流程显示。收件、保存、后台期限和脚本事件由业务 owner 继续维护，不依赖文字观察者存活。

## 并行聊天的后台收件与恢复（2026-11-12 当前）

后台租约按 operation UUID 分别保存 UIKit identifier 与到期回调，结束或到期只释放对应租约、冻结并取消对应聊天的任务，不遍历取消其他操作。Helper 的独立字符串请求同样各持有自己的到期取消闭包。该拆分不增加 iOS 实际允许的后台总时长；每个 identifier 仍按 [Apple beginBackgroundTask](https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(withname:expirationhandler:)) 要求独立结束。

私有 `GenerationRecovery` 目录改为 `<operation UUID>.json` 多 checkpoint 并存，旧 `InterruptedGeneration.json` 保留读取。新旧同一 operation 记录去重，恢复按创建时间逐条串行处理；删除、已归档和原回复目标不存在仍按原 UUID 处理。恢复只跳过对应聊天仍活动/终结中的操作，不因 B 正在收件而阻止恢复 A，也不取消 B。恢复期间的短事务标志可阻止接收新请求，已在运行的网络任务继续收件。

`hasPendingCheckpoint(conversationID:)` 只拦有待恢复记录的目标聊天；保存和清除均以 operation UUID 定位，不覆盖或删除其他聊天的 checkpoint。每条恢复完成后再次核验恢复代次、原聊天与该聊天活动身份，正文/思考/模型及匹配的临时变量一起归档。写盘失败保留该条 checkpoint，后续恢复先核对已存在的回复身份以避免重复追加。

并行网络、后台实际期限与切换显示由人工验收。

## 限时后台接收与回复模型（2026-11-11 当前）

`TavernHelperConfiguration.backgroundGenerationEnabled` 默认 true，缺失字段按开启解码。“尽可能在后台运行”只为未结束的原生或 Helper 生成持有 `UIApplication.beginBackgroundTask` 租约；设置关闭、完成、取消和错误均释放，闲置时不启动任务。无音频保活、定时轮询或后台刷新任务。此接口只申请 iOS 允许的有限执行时间，不把 SSE 改为不支持流式回调的后台下载。

`GenerationBackgroundExecution` 管理租约和私有原始收件 checkpoint。系统到期时冻结原生生成收件、保存原文/思考/模型/变量和本次请求 source 规则快照、取消网络，并在到期回调返回前结束系统任务；不等待作者代码完成。正常终结仍经既有 source 处理及持久化，成功后清除 checkpoint。启动或回前台由 `AppStore+BackgroundGeneration` 异步恢复，保持原 operation/conversation/message/variant UUID 并去重，先同步外部删除，再恢复仍存在的目标；原变量恢复路径在 checkpoint 存在时让位，避免只恢复空变量页而丢失正文。Helper 的字符串生成到期取消，不另造聊天消息。

`APIStreamUpdate` 与原始收件保留 responseModel；OpenAI/Anthropic 读取真实 `model`，Gemini 读取 `modelVersion`。缺失时使用操作捕获的 requestedModel，最终写入 `ChatMessage.modelName` 及对应 `ChatMessageVariant`；生成、折叠和展开头部均显示，旧档缺省为空。字段不影响提示词、网络路由或模型能力协商。

后台 checkpoint 的恢复短事务与新接收互斥：发送先尝试恢复，异步 source 正则处理及写盘结束后重新核验取消、恢复代次和目标聊天的生成资格；待恢复或未保存的记录只阻止所属聊天的新请求。Helper 字符串生成共用恢复门禁，其他已运行聊天不被取消。恢复返回主 actor 后再次核对原聊天无活动/终结操作，防止旧回复在新轮快照后补入。实现依据为 [Swift actor 可重入语义](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0306-actors.md#actor-reentrancy)。

官方依据：[Apple Extending your app’s background execution time](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time) 与 [beginBackgroundTask](https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(expirationhandler:))。系统到期和真实持续时间按真机人工验收。

## 发送与成品交接

- 生成同步轻量登记原聊天/来源/operation。WebKit 构造异步进行，只等待已就绪/已注册处理器与当前写入。每个未就绪脚本独立排队最多 200 条，同一 generationID 的累计 stream 合并，满载优先淘汰累计快照，详见[冷加载事件可靠交付](MVU_VARIABLES.md#冷加载事件可靠交付2026-11-11-当前)。startup 完成前保留租约，初始化错误不反复阻塞下一轮。
- 发送前持久化使用同一串行后台 writer，提示词组装使用 actor、本次请求正则使用独立 JSC actor，避免整库编码和历史准备阻塞 UI。网络在写盘成功后开始，准备/请求两个状态明确区分。
- 传输无网络立即返回实际错误；120 秒无正文/思考触发本次首段超时，心跳不算内容；收到内容后的长思考空闲上限仍为 15 分钟，总期限 24 小时。保留单次请求、停止冻结、UUID 隔离及部分归档。

## HTML 成品等待与重试（2026-11-30）

归档回复的 HTML 在实际渲染及测高确认前，保留本次请求流式文字。HTML 长时间等待时，原有文字区域显示等待状态及手动重试按钮。确认渲染失败时切换到可选原文与重试，只有真实成品进入正常就绪与已读流程。见[原生渲染](RENDERING_AND_SCRIPTS.md#html-分类与失败回执2026-11-30)。

## 显示、提示词与插件

流式阶段使用 `StreamingTextPresentation` 的可观察 AttributedString 和 SwiftUI `Text`。每个网络增量立即发布完整累计快照，文字模型只提取新后缀并增量着色，不逐批解析完整 Markdown 或重载 WebView；高度由 SwiftUI 自动布局与原生单元格负责。实时气泡与自适应行高更新禁用继承动画；没有速度选项、字符时钟或 TextKit 高度回传，封存块之间不插入换行。

正常完成、停止、失败及截断从冻结的完整 raw 收件执行一次后台 source 正则，再归档并渲染 Markdown/HTML。存档不等待 UI 消费，finalizing 发布包含尾批的完整快照，当前行在成品真实就绪后交接；正文和思考分开，提示词只读取正文。归档不再用零高度成品等待 ready，具体尺寸和身份规则见本文开头。

## 实时行高与手动阅读（2026-11-10 当前）

实时气泡整体禁用继承的 SwiftUI 事务动画，UITableView 宿主 intrinsic-size 失效和自适应布局使用 `UIView.performWithoutAnimation`，避免每批文字换行驱动整行尺寸插值。消息 UUID 与成品层的一次透明度交接保持。

接触页面即撤销自动跟随并清除待执行的定位、旧偏移恢复和焦点补定位；布局协调在入队与执行时均检查接触、tracking、dragging 和 decelerating。UIKit 拥有触摸及惯性滚动，后续显式发送、版本切换或消息定位重新授权跟随。依据 [Apple 自适应单元格动画说明](https://developer.apple.com/videos/play/wwdc2022/10068/)。

分页、自动展开和滚动优先级见[聊天页面](CHAT_PAGE_IMPLEMENTATION.md#进入聊天分页与滚动)。消息网页的就绪和宿主认领见[缓存生命周期](CHAT_SESSION_CACHE.md)。

## 网页宿主流式同步（2026-10-27）

备选回复首次同步时包含已有的所有版本及本次请求临时页。基线稳定时，`updatingSwipeText` 只更新当前页有变化的正文或思考，内部 `activeSwipeOnly` 补丁省去历史版本数组。顶层网页核对同一楼层、版本、页码及列长度，复用基线变量和历史页，恢复完整消息后再同步子页。仅文字变化的补丁复用 UUID 索引。变量、页数或基线改变时仍需完整同步，已取消、停放或被新请求取代的旧回执不触发全量恢复。

最后一个订阅退出时解绑流观察、取消节流任务并释放接收缓存。归档后清除临时文字投影。备选事件的投递与终态顺序见 [生成与历史恢复](MVU_VARIABLES.md#生成与历史恢复)。

`HelperSnapshotSession` 的首次载入、设置/变量/历史消息变化继续发布完整快照；单次生成中消息 UUID、回复版本和数量稳定时，内部 `Delivery.stream` 只编码当前临时消息、该消息变量、末条宏和真实流式 revision。补丁携带 runtimeSnapshotID、runtimeBaseRevision、runtimeRevision，是相对固定完整基线的绝对值，中间批次被合并也可正确应用。Session.value 始终保留完整当前数据；显式读取和新文档的完整 JSON 按 revision 惰性编码。

网页 `__tpApplyStreamSnapshot` 验证聊天、代次、基线、消息及版本后只更新该条消息。完整同步时建立 UUID→工作行/基线索引，流式不再逐批建立全历史 Map、深比较全部消息或重投影预设/主题。当前消息仍沿用作者未保存字段、in-flight 保存、乐观消息变量与原工作引用的合并规则；受管子页先同步再派发既有 STREAM_TOKEN_RECEIVED。原生发现基线失配时补发当前完整数据，刚加入的子页可复用 top 完整状态恢复。新生成、归档/停止/失败、编辑/删除和版本变化仍按完整同步处理，公开 Helper 接口保持。

后台悬浮窗展示工作按需启停见 [运行与资源](RUNTIME_RESOURCE_LOADING.md#未打开悬浮窗时的运行边界2026-10-27)。

## 流式重复工作消除（2026-11-12 当前）

2026-12-16 补充。可见文字首段立即排版，收到密集更新时，同一缓冲区的连续追加合并到距上次排版约 16 ms 的一次任务。正文与展开的思考各读本通道最新值。替换、结束和重新挂载立即同步，离屏取消等待。直接复用 `GenerationTextBuffer.appendedText` 取得增量，引号按连续区间着色。布局合并仅作用于文字展示，原始收件、脚本事件和最终存档按原时序处理。

传输取消仍直接取消 URLSession 请求。读取已缓冲字节时最多每 1024 字节检查一次任务取消，在交付每个解码分片、结束及解析 HTTP 错误前也检查。停止时仍以同步冻结的实际收件为准。归档完成后的二次写入条件见[迁移和写入](RESOURCE_STORAGE.md#迁移和写入)。

真实正文/思考增量仍立即发布，`bufferingNewest(1)`、停止冻结、末片、终态及完整归档保持；没有重新引入发布定时器、逐字限速或流式正则。`APIStreamPublisher` 只跳过无正文/思考且模型字段也未改变的非终结元数据片。模型名真实变化仍进入草稿，`ChatGenerationRow` 的结构比较包含模型名，使服务返回的模型头部更新可见。

Helper 字符串生成消费期间只保留 `APIStreamUpdate` 的块快照，成功结束才拼接返回字符串。自定义 full/incremental 事件按通道 buffer UUID/revision 处理，未变的正文或思考通道不重复拼接；增量从新封存块与上一批可变尾部提取，不截取整段 NSString。Hub 无同 Store/聊天注册项时才省去事件字符串构造，不按可见性或 ready 排除隐藏和生成所有者。空通道同样推进游标，不为清空伪造 token 事件，之后追加从空值继续。

`HelperSnapshotSession.publish` 在构造临时消息前比较操作 UUID 与完整收件快照的轻量身份；未变化且基线未失效时直接复用，显式读取保持当前完整数据。buffer UUID/revision 的变化会覆盖旧通道投影，包括空值及替换；基线失效仍走完整重建。原生投影按通道缓存一次完整字符串，另一通道变化时复用未变内容。浏览器宿主行复制已知 JSON 容器时复用不可变字符串，避免 message/swipes/别名与基线反复 stringify/parse 长正文；作者可变引用、未保存字段、变量与 in-flight 合并保持。

整棵可信 frame 初始化/ready 均结束且无 token 监听器时，不再为原生 `STREAM_TOKEN_RECEIVED` 建立空的异步事件/写队列链；快照仍先同步。未初始化、jQuery ready pending、来源 frame 尚未挂载或查询接口未安装均保守保留原交付与有界补投。Helper 自定义 token 事件的跨 WebKit 接收复用三态查询，只在明确 false 时跳过全快照/参数编码并结清写队列；true、null 和未知结果均走原路径，写队列错误继续向调用方传播。

依据 [Apple SwiftUI 性能说明](https://developer.apple.com/documentation/Xcode/understanding-and-improving-swiftui-performance)与 [WWDC25 性能讲解](https://developer.apple.com/videos/play/wwdc2025/306/)缩小重复更新和派生工作。

## 非流式与失败处理

关闭流式时同一次请求发送 stream:false（Gemini 非流式端点），等待完整结果；兼容服务即使忽略参数返回 SSE，仍收件供停止/失败归档而不逐批显示。完整 JSON 不伪装流式。最终 source 正则、思考和部分归档保持。

请求失败与连接验证分开处理。`APIConnectionManager.recordGeneration` 仅在服务明确返回 HTTP 401 时因本次错误撤销验证。HTTP 403、429、5xx、超时、传输中断、解析失败、截断、过滤和停止均保留此前验证。修改认证相关配置或撤销授权按[连接管理](API_CONNECTIONS.md#手动网络契约)处理。

用户点击停止只保留部分文字及气泡停止标记，不再写入全局弹窗状态。发送接收入口检查当前配置、密钥、模型及连接状态，拒绝时保留输入；业务接收后按提交版本消费草稿，后续持久化/服务失败不恢复已消费输入。实际请求前复核操作与配置身份，不伪造成功连接。`GenerationFailure` 将 HTTP 400/401/403/404/408/409/413/422/429/5xx、离线/DNS/连接丢失/证书/超时、空回复及流式解析/长度/工具调用/过滤等失败提供具体解释。服务细节先经请求密钥脱敏，失败部分消息保存可选 generationError，随回复版本切换；人工编辑正文后清除旧失败状态。回复失败不自动重试，继续由末尾右箭头触发。

## 协议参考

- [Claude 模型能力](https://platform.claude.com/docs/en/api/models)、[思考与摘要](https://platform.claude.com/docs/en/build-with-claude/thinking)
- [Gemini 思考摘要](https://ai.google.dev/gemini-api/docs/generate-content/thinking)
- [DeepSeek 思考模式](https://api-docs.deepseek.com/guides/thinking_mode/)、[Qwen 流式输出](https://help.aliyun.com/en/model-studio/stream)
- [OpenAI 流式](https://developers.openai.com/api/docs/guides/streaming-responses)、[Claude 流式](https://platform.claude.com/docs/en/build-with-claude/streaming)、[Gemini 流式](https://ai.google.dev/api/generate-content#method:-models.streamgeneratecontent)、[SSE 标准](https://html.spec.whatwg.org/multipage/server-sent-events.html)、[NDJSON 规范](https://github.com/ndjson/ndjson-spec/blob/master/README.md)
