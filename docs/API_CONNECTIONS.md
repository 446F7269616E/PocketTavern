# API 连接与模型目录

本页负责连接身份、授权、目录与请求配置。接收协议、思考增量和归档见[流式输出](STREAMING_AND_REASONING.md)。

## 模块目录

- `Models/APIConnectionModels.swift`：服务地址模板、远端模型描述及连接状态。
- `Services/APIConnectionManager.swift`：手动连接/刷新、取消、陈旧响应隔离及模型目录分页。
- `Services/OpenAICompatibleClient.swift`：OpenAI 兼容、Anthropic Messages、Gemini Generate Content 请求。端点规范化共用 `APIEndpoint`。
- `Models/ChatGenerationModels.swift`、`Services/APIStreamingClient.swift`、`SSEDecoder.swift`：默认流式、思考参数与模型能力；完整契约见 [流式与思考](STREAMING_AND_REASONING.md)。
- `Views/APIProfileEditor.swift`：原生 Form 配置与模型选择；`ChatConnectionMenu.swift`：聊天中的连接/模型切换。
- `Views/APIKeyField.swift`：聊天和语音共用的密钥输入，只绑定原有草稿；录入使用普通 `TextField`、nil 内容类型和 ASCII 键盘，关闭自动大写和纠错。模型配置加载已有密钥或当前草稿连接成功后，改为固定长度圆点和隐藏状态的辅助功能值，重试与状态失效不会重新展示原密钥。行尾清空只改草稿，随后可重新录入。语音设置保留独立的清除操作。
- `Views/SettingsView.swift`：根页导航及私有 `APIConnectionsSettingsView` 二级连接管理。

## 设置入口

文字转语音使用独立的“设置 → 文字转语音”入口，默认系统本机朗读，不复用聊天连接或聊天密钥；其自定义 HTTPS 合成接口契约与隐私边界见 [文字转语音](SPEECH_PLAYBACK.md)。

“设置 → API 连接”进入独立二级管理页。设置根页只显示当前连接名称与共享状态指示；二级页保留连接列表、选择、编辑、左滑删除、添加和无连接空态，编辑仍使用既有 `APIProfileEditor`。打开任一页面都不额外发起网络连接；聊天与设置继续共享选择和连接状态。

## 模型服务授权与数据共享（2026-11-26）

API 编辑页的「第三方服务与数据共享」分组先显示内容接收方的实际 API 根地址，再显示授权开关。页脚说明目录请求和生成请求发送的数据，并提供隐私政策链接。授权默认关闭。目录模式允许在聊天弹窗中明确确认后联网，手动配置检查无需授权。授权按连接 UUID、协议适配类型和规范化 API 根地址在本机记录。换模型、改显示名称保留授权。换接收地址或协议、删除连接、恢复默认和删除全部数据会清除相应许可。撤销通过同一设置开关完成。

模型目录每页、原生聊天和脚本生成共用传输授权检查。模型重定向限已授权的协议、主机、端口和 API 根路径，继续发送前复核许可。手动配置检查在本机完成。已经发出的请求可继续接收回复，撤销阻止尚未发送的请求和后续重定向。远程语音授权独立，关于页的语音重置入口继续只针对语音。

## 发送门禁与稳定连接（2026-11-12 当前）

发送按钮和原生／脚本生成入口共用按目标聊天解析的连接预检。发送需有模型数据授权、有效地址和模型、所需认证，以及有效连接状态或通过检查的手动配置。拒绝时保留输入。进入页面不自动探测，正常连接不按时间轮询。修改名称或保存相同配置保留已有状态，模型切换保留有效连接证据。地址、协议或密钥变化撤销原配置验证。临时请求错误保留连接，明确认证拒绝按实际结果撤销。

重启后不会从存档恢复连接验证结果。默认模式需重新连接，手动模式需重新检查，详见[连接状态](#手动网络契约)。

回复模型记录从 OpenAI/Anthropic 的 `model`、Gemini 的 `modelVersion` 提取，缺省使用本轮请求模型。模型字段只作本条回复元数据，不改变请求路由或能力协商。

## 刷新目录期间发送（2026-11-30）

目录正在刷新时，提交按钮和生成预检读取同一连接最近一次已完成的验证。首次连接须等验证结束。凭据或连接配置变化、HTTP 401 及取消接收方授权按既有路径撤销发送资格。界面继续显示目录刷新状态。

新建连接或编辑不同接收地址时，编辑页内的许可仅用于当前草稿的模型目录请求。分页及重定向继续核验该许可，聊天生成只读取已保存的接收方授权。保存成功后转存对应许可，取消编辑释放草稿许可。对已保存接收方直接操作开关立即生效。

## 进程内连接证据与并发请求（2026-11-12 当前）

模型目录成功（包括空目录）或真实推理成功建立当前配置的连接证据。同一进程内临时断网、DNS／TLS／连接错误、超时、断流、限流、服务错误、模型权限或输出失败只影响该次请求，保留已有绿灯、验证时间与再次发送资格；失败原因继续由请求原有错误出口呈现。已验证连接的目录刷新失败恢复最新已验证状态，首次连接尚无成功证据时仍显示实际失败。后台回前台、切换聊天、切换模型或修改名称不要求重新连接；进程重启后内存证据为空，需要用户手动连接。

HTTP 401 属于明确认证拒绝，撤销该 profile 的连接资格及全部已登记的目录／生成令牌；HTTP 403 仅说明所请求资源或服务权限被拒绝，不据此推断密钥失效。用户修改地址、协议或密钥以及删除配置继续显式失效该 profile。失效前请求即使迟到成功，也不能重新点亮连接；新的手动连接可以建立新的验证。

`APIConnectionManager` 按 profile 登记多个独立生成 operation，完成、失败或取消只移除本轮令牌。同一 profile 可由不同聊天同时使用，不因后一轮开始覆盖前一轮令牌。目录刷新期间，生成结果更新独立 settled 状态，取消目录请求恢复该最新状态。编辑草稿的 `adopt/mergeResults` 按验证时序合并，保存名称或模型不撤销其他生成；验证开始时间和认证拒绝时间防止旧编辑页中的迟到验证覆盖更新的认证拒绝。

发送预检接收可选 conversation UUID，显式目标读取该聊天捕获的 profile／模型选择，不使用另一聊天当前的选择。待恢复 checkpoint 只阻止所属聊天的新请求；checkpoint 正在恢复的短事务仍阻止新的接收，已接收请求的捕获配置复核不会因另一聊天开始恢复而取消。地址、协议、密钥及捕获模型的有效性继续核验；同 profile 的其他聊天切换模型不改变已捕获请求。

临时断网恢复、多聊天并发、刷新／取消目录与认证拒绝交错的实际交互交由人工验收。没有自动重发、探测轮询或持久化连接绿灯。

## 截断与连接状态分离（2026-11-11 当前）

输出上限、上下文上限、拒绝/过滤、工具调用、未知结束原因和无终态 EOF 属于本条回复状态；保留已收正文/思考并显示对应原因，不撤销已有连接绿灯、checkedAt 或发送资格。JSON 回退及数组也必须有服务终态，不能因响应可解析就视为完整；已失败终态不能被 decoder.finish 改为成功。显式 `[DONE]` / `message_stop` 保持兼容。此类错误完成后清除本轮 generation operation，后续可正常发送。

真实 URLSession 故障继续报告本次请求失败，连接证据按上方现行规则保留；明确认证拒绝单独撤销验证。收到部分正文不据此伪造成功，缺少终态不推断为长度上限。完整归档与协议依据见 [流式终态](STREAMING_AND_REASONING.md#回复结束原因与原始收件2026-11-11-当前)。

## 地址模板与选择

预置 GPT/OpenAI、Claude、DeepSeek、Gemini、GLM、Kimi、Qwen 的 API 根地址，只预置地址与协议，不预置模型 ID。选择自定义后地址、模型和密钥为空；名称用灰色服务名/域名占位，空名称保存时取占位值，用户输入自定义名称后正常显示。名称和链接保留常驻标题。保存新连接或编辑名称时，通过共享 ItemNaming 排除自身 UUID 后分配唯一名称，重名自动追加 1、2 等数字；空名称先取服务名/域名，再参与避重。所有已保存连接均可选择使用，取消启用/停用概念；旧停用字段迁为当前默认值。

地址统一校验 http/https、主机与路径；完整 chat/completions、messages、models 或 Gemini generateContent/streamGenerateContent 地址在请求时规范为根地址，保存时保留经校验的原输入。拒绝 URL 中的账号、密码、查询和 fragment，密钥使用独立输入。密钥通过 `LocalCredentialStore` 仅保存于 App 容器内 Application Support/TavernPocket/Private/api-key-<连接UUID>，与语音共用私有存储层；目录0700、文件0600，首次解锁后系统文件保护，目录和文件均排除备份。不调用 Keychain，不读取、迁移或清除旧版 Keychain 条目，升级后旧聊天密钥需重新填写一次。单独删除连接时先删除对应密钥，失败保留连接并报告错误；“删除全部数据”整体清除专有目录及其中的全部密钥，包括已无对应连接的密钥文件；“恢复默认设置”保留密钥。模型目录与生成请求使用禁用 URLCredentialStorage 的独立临时 URLSession。输入不采用 password 内容类型，不进入模型目录缓存、脚本快照和普通状态 JSON。

API 编辑页的地址字段保留“连接失败时可尝试在末尾加上 /v1”。连接区将状态与动作分为独立的系统表单行，正文大小的状态和错误允许换行。成功取得模型列表时显示“模型目录可访问”。空目录、目录不可访问和手动配置继续显示各自说明。连接和取消复用 `APIConnectionActionRow`，采用原生行式按钮和进度指示。语音配置使用独立的真实合成试听流程。

## 手动网络契约

`APIConnectionManager` 维护连接证据，`ModelServiceConsent` 维护数据接收方授权。下表只说明连接条件，发起模型请求还须通过[模型服务授权](#模型服务授权与数据共享2026-11-26)和配置检查。

| 已完成的状态 | 界面含义 | 是否满足发送的连接条件 |
| --- | --- | --- |
| `catalogAvailable`、`catalogEmpty`、`available` | 绿灯，目录可访问或真实推理成功 | 是。目录为空时仍须填写可用模型 ID |
| `manualConfigured` | 橙灯，本机配置通过检查，尚未验证推理 | 仅显式手动模式满足，真实推理成功后转绿 |
| `unknown`、`failed`、`catalogUnsupported` | 红灯，缺少有效验证 | 否。可修正配置后重新连接，或显式选用手动模式并检查 |

- 页面出现、切换服务商、切换聊天连接不会自动枚举模型。
- 目录模式点击「连接」请求模型目录，可取消，不发送推理探测请求。显式手动模式检查本机配置，不发送目录请求。手填模型 ID 本身不会切换到手动模式。
- `APIProfileEditor` 与 `ChatConnectionPopover` 共用 `APIModelCatalogMode` 的联网条件、操作标题和辅助功能提示。手动模式按模型 ID、本机检查、发送授权的顺序引导。`APIConnectionManager.connect` 仅构造本地请求对象，校验地址、认证配置与模型 ID 后返回。检查不会建立授权、发出请求或把橙灯改为绿灯。
- 手动模式的聊天弹窗显示检查结果。未检查、检查失败或已授权时可「编辑连接」。本机检查通过且尚未授权时，点「设置发送授权」打开当前连接的 `APIProfileEditor`，将接收方和开关放在首组。打开编辑器不会勾选授权或发送消息。用户授权后自行发送。参照 [Apple 隐私设计指南](https://developer.apple.com/design/human-interface-guidelines/privacy)。
- OpenAI 兼容服务读取 `GET models` 的 data/id；Anthropic 使用 x-api-key 与 anthropic-version，处理 has_more/last_id；Gemini 使用 x-goog-api-key，处理 nextPageToken，仅保留声明 generateContent 的模型。
- 连接验证只保留在进程内。编辑草稿的验证结果在保存后按时序同步至设置和聊天。重新启动后，按对应目录模式重新连接或检查。
- 刷新目录时界面显示连接中，发送预检读取最近一次已完成的状态。无既有验证时需等首次连接成功。取消或普通失败保留旧目录和已有验证。HTTP 401 撤销验证，HTTP 403 和临时传输错误保留既有验证。
- 取消目录请求先撤销 operation token、再取消子任务并同步恢复最新 settled 状态，已完成但迟到交付的结果不能把取消改成成功。更改地址、协议或密钥、删除连接及认证拒绝会使旧请求 token 失效；切换模型保留已发送请求的独立令牌。取消会停止对应目录网络任务；已取消或旧配置的响应不能改写当前目录/状态。
- 聊天导航栏下方右侧按钮显示状态灯与当前模型，模型为空时显示连接名称。点击后由弹窗顶部菜单切换连接。目录模式提供连接、取消和切换模型操作，模型列表在独立导航页内搜索，选中后返回弹窗。聊天详情持有连接任务，收起弹窗后继续连接，切换配置或离开详情时取消任务。
- 模型列表用可搜索的原生 List 选择，避免把大目录塞进工具栏菜单。切换模型写回当前 profile，已在发送中的请求继续使用其捕获的 profile。连接和模型选择共用全应用的左侧圆形选中标记。

## 显式兼容配置与预设思考参数（2026-11-18 当前）

API 编辑页新增折叠的“兼容性设置”，按连接保存；旧配置缺失时使用协议默认认证、获取模型目录、原消息顺序、原输出上限字段选择及采样参数。不会仅凭未知网关或模型名称推测能力。

| 配置 | 行为与边界 |
| --- | --- |
| 认证 | 协议默认、Bearer、指定密钥请求头或无需认证；密钥仍仅进入原私有凭据存储，指定头须合法且不能覆盖路由/协议保留字段，反射错误统一脱敏 |
| 模型目录 | 默认模式先验证目录。显式手动模式在本机检查地址、认证配置和模型 ID。授权与验证分别判断，详见[连接状态](#手动网络契约)。 |
| OpenAI 输出上限 | 协议默认、max_tokens、max_completion_tokens 或省略；Claude/Gemini 必需或原生上限字段不受此选项影响 |
| 消息后处理 | 默认原样；可合并同角色、单一系统消息并合并角色、严格交替或单条 user。严格模式仅在对话以 assistant 开始时插入公开占位文本；这些操作会改变结构，须按服务要求选用 |
| 省略采样 | 同时省略 temperature/topP/topK/频率/存在惩罚/seed，保留输出上限与停止串，不根据模型名称暗中删除参数 |
| Gemini 思考格式 | 显式选择 thinkingBudget 或 thinkingLevel 才映射非 Auto effort；自动模式不推断格式。真实目录的 thinking/topK 元数据绑定模型 ID，未知能力保持未知 |

认证方式、实际密钥头、目录模式及地址/协议/密钥变更撤销对应连接资格；输出字段/消息后处理/采样选择不撤销已验证的认证证据。捕获请求复核同一连接身份，401 撤销对应目录和生成令牌；临时网络及回复错误仍保留已有验证，无自动重发。手动配置状态不提供伪造的网络验证时间，不能把旧编辑草稿带回为已验证状态。

预设 reasoning_effort/show_thoughts 进入原生与 Helper 共用编码；显式 Auto 不补默认强度，min 归一为 minimal。OpenRouter 用 reasoning 对象，明确提供商按公开协议映射开关；未知 OpenAI 网关默认不附加思考字段，作者明确设置 effort 才选择该字段。GLM/Kimi/Qwen 的公开二态接入只消费请求开关，不发送其他服务的 effort；共享预设中的不适用字段保留在原始数据中。Claude 固定预算按公开比例消费预设上限，不扩大输出限额，显式采样冲突报错。Gemini 默认仅在绑定目录声明支持时请求思考摘要；具体预算/等级支持由服务验证。未支持的原生思考块历史回放不因此宣称兼容。

依据 [ST Chat Completions](https://docs.sillytavern.app/usage/api-connections/openai/)、[ST Reasoning](https://docs.sillytavern.app/usage/prompts/reasoning/)、[Gemini Model 元数据](https://ai.google.dev/api/models)和 [ThinkingConfig](https://ai.google.dev/api/generate-content#ThinkingConfig)。仅参考公开文档和协议，未读取/移植上游应用源码。

## 预设参数与系统消息位置（2026-11-16 当前）

五项常用参数同时读取 canonical 与 ST 的 temp_openai/top_p_openai/freq_pen_openai/pres_pen_openai/openai_max_tokens 等别名，编辑同步已有别名，清空才删除。另消费 stop/stop_sequences/stopping_strings（字符串或纯字符串数组）、seed、top_k/top_k_openai，以及 Claude/Gemini 独立 Use system prompt 开关；不透传整份 raw 或未知字段。显式 [] 保留；seed=-1 及 topK=0/-1 表示不主动设置，seed=0 正常发送。停止串按本轮纯数据宏展开；空成员/非法类型及 OpenAI 超四个、Gemini 超五个均明确报错，不截取列表。

| 协议 | 参数消费与角色适配 |
| --- | --- |
| OpenAI 兼容 | 原 system/user/assistant 顺序保持；发送 seed/stop 及既有五项，官方域名使用 max_completion_tokens，不盲发非标准 top_k |
| Claude | 发送 top_k/stop_sequences；Use system prompt 只提取开头连续 system，其后 system 保持位置映射 user |
| Gemini | 发送 seed/topK/stopSequences 及频率/存在惩罚；Use system prompt 同上，其余角色为 user/model |

开关未提供时保留本机默认 true；显式 false 不提取 system。晚到 system 映射 user 是协议角色限制下的适配，不声称 system 权重语义无损。Claude 自动思考仅在能力/输出上限/采样相容时启用，不扩大预设上限；显式思考要求预算小于上限、采样符合固定版本要求，否则报错。生成 URLRequest 的流式/非流式均为 15 分钟空闲上限，原生/Helper 120 秒首段守卫仍在，目录超时不变。

依据 [ST 系统提示说明](https://docs.sillytavern.app/usage/prompts/prompt-manager/#use-system-prompt)、[OpenAI](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create)、[Claude](https://platform.claude.com/docs/en/build-with-claude/extended-thinking)及[Gemini](https://ai.google.dev/api/generate-content)。固定 Anthropic 版本保持 2023-06-01，未知新模型的采样支持仍由服务决定；未执行真实请求。

## 发送准备与首段响应等待（2026-11-07 当前）

接受发送后先发布本轮状态；同步仅登记脚本 operation 租约及原来源快照，WebKit/大快照构造在独立 Task。发送只等待已就绪/已注册监听器及当前写入，不等待全部 UI 模块/jQuery 异步 ready；未就绪目标按消息 UUID/版本有界补投。整库编码和原子写盘在串行后台队列执行，网络仍等待保存成功，保存失败进入现有失败流程并保留用户消息。同步保存事务共用该队列，旧异步快照不能晚于新事务覆盖磁盘。提示词组装及本轮历史/世界书正则分别由 actor 执行，不在 UI actor 遍历长历史。准备期显示“正在准备提示词”，进入真实请求后才显示“等待模型响应”。

生成 URLSession 关闭 waitsForConnectivity：无网络按实际错误返回；独立 watchdog 从传输开始计 120 秒，尚无正文/可显示思考即取消本次网络等待并报错。SSE ping、注释和空事件不延长该首段期限；已有正文/思考后的 15 分钟空闲及 24 小时总期限保留。此首段限制也适用于同一生成传输的完整 JSON 响应；不自动重试或切换协议。OpenAI 兼容 SSE 可读取 delta 或完整 message，完整 JSON 仍是同一次请求的最终结果。

## 发送前检查

`GenerationFailure.swift` 的发送预检同时校验接收方授权、地址、认证、模型和[最近完成的连接状态](#手动网络契约)。连接状态、目录请求和生成操作分别管理。

模型正常报告长度截断、过滤或未支持工具调用时，保留原连接验证状态；原因继续显示在本条失败消息中，不把结果限制当成网络断连。网络/HTTP/无终结 EOF/无效 SSE 仍按真实失败报告，未添加自动重发。既有 15 分钟空闲、24 小时总限制和独立 URLSession 不变；没有真实请求证据时不宣称消除了外部网络或服务端断流。依据 [Apple 空闲超时](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforrequest)、[SSE EOF 标准](https://html.spec.whatwg.org/multipage/server-sent-events.html#event-stream-interpretation)及[模型流式终结原因](https://developers.openai.com/api/reference/resources/chat/subresources/completions/streaming-events)。

## 官方依据

- [Apple waitsForConnectivity](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/waitsforconnectivity)：false 在缺少连通性时报告实际错误。首段 120 秒是 App 自有策略，不是该系统属性的默认期限。
- [OpenAI 错误类型](https://developers.openai.com/api/docs/guides/error-codes)与 [Claude 错误类型](https://platform.claude.com/docs/en/api/errors)：401 为认证错误，403 为资源权限错误，429 为限流等请求限制。连接证据保留策略属于本 App 的进程内状态管理，不会自动重试这些请求。

- [OpenAI 模型目录](https://platform.openai.com/docs/api-reference/models/list)
- [Claude 模型目录](https://platform.claude.com/docs/en/api/models/list)
- [Gemini models.list](https://ai.google.dev/api/models#method:-models.list)
- [DeepSeek API 根地址](https://api-docs.deepseek.com/)
- [智谱 API 示例](https://docs.bigmodel.cn/cn/best-practice/case/ai-search-engine)
- [Moonshot 官方平台](https://platform.moonshot.cn/docs)
- [Qwen 分区域根地址](https://help.aliyun.com/en/model-studio/base-url)

## 验证范围

只做 Xcode 构建，不调用真实 API、不读取用户密钥做探测、不执行自动测试或模拟器。服务商权限、特定模型参数兼容性与真实连通情况由人工检查。
