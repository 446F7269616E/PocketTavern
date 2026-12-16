# 角色聊天与提示词兼容

本页维护会话与回复身份、输入归属、消息操作及提示组装。页面布局和定位见[聊天页面](CHAT_PAGE_IMPLEMENTATION.md)，导入字段见[格式契约](FORMAT_COMPATIBILITY.md)，上游引用见[固定来源](UPSTREAM_SOURCE_MAP.md)。

## 模块与接口

- `Views/CharacterListView.swift` 拥有“聊天”导航栈，以 Conversation 为行，支持搜索、置顶、重命名和确认删除。每行右侧时间下方保留固定状态槽，原会话正在生成时显示加载图标；返回列表不停止生成。右上 + 的角色库新建独立聊天，也可确认删除卡及关联全部聊天；普通会话删除保留卡。导航传精确 conversationID，不再按角色自动打开最近一条。
- `Views/ChatView.swift` 为会话详情，保留旧 characterID 调用的兼容入口。`Views/ChatTranscriptView.swift` 独立持有每个会话的消息显示与定位状态。标题菜单管理会话，快捷区管理连接、预设和角色资源。更多菜单与左右工具设置共用[分组清单](NAVIGATION_AND_SETTINGS.md#更多菜单与快捷工具)。左侧默认最新消息，右侧自动选择悬浮窗或收藏消息。原生脚本动作在输入框上方，开场白与回复箭头位于消息列表末尾。聊天主 UIScrollView 局部关闭 scrollsToTop，首条工具继续可用。实时输出保持原生文字，完成、停止或失败后均经正则与 presentation 渲染保存部分。详见 [渲染与脚本](RENDERING_AND_SCRIPTS.md)。
- `Views/WorldBookView.swift` 以原生分段控件修改常驻/关键词/向量三态，另有独立条目启用开关；点击条目文字打开原生内容页，默认只读，开发者模式可编辑源条目正文。没有额外“查看内容”按钮、折叠层、角色书总开关或页底说明。模式与开关只写运行覆盖；外部世界书仍按整书选择参与。
- `Services/AppStore+Chat.swift` 提供 `openCharacter(id:)`、`conversations(for:)`、`conversation(for:)`、`setWorldBookEntryEnabled(characterID:entryID:enabled:)` 和 `setWorldBookEntryMode(characterID:entryID:mode:)`。会话查询按 `characterID` 过滤；首条消息、请求捕获和响应写回由 `AppStore` 核心负责。
- `Views/GreetingSelectionView.swift` 与 `AppStore+Chat.selectGreeting` 提供开场白选择；`createConversation(greetingID:)` 与首条替换共用 `makeGreetingMessage` 的宏/正则管线。
- `Services/AppStore+Generation.swift` 提供默认流式、停止与归档；`Views/ReasoningView.swift` 和 `StreamingMessageView.swift` 提供无开关的自动思考展示与原生临时输出。详情见 [流式与思考](STREAMING_AND_REASONING.md)。
- `Services/PromptBuilder.swift` 保持 `APIChatMessage(role:content:)`。`messages` 为 async，向量检索交给 `NativeWorldInfoRetriever` actor；可选末参数为 `persona: PlayerPersona? = nil`、`settings: SillyTavernSettings? = nil`。调用方须在 await 前捕获所选源、原会话与操作身份，恢复后校验；提供已选择的外部世界书、人设卡及已导入的设置。

## 切聊天时输入即时交接（2026-11-14 当前）

`selectConversation` 跨聊天选择、新建聊天及删除成功后的清理同步撤销旧 composer，先于 SwiftUI 的失活/离页回调。撤销只清展示 owner、发送闭包、焦点和坐标，不清按聊天的草稿、pending Submission 或后台生成。旧页发送不能通过闭包自动选回原聊天；原生输入、草稿 setter、发送和停止均验证当前选择及相应页面资格。已接收的提交继续核验原聊天、版本和正文消费。

同聊天更换 owner 也清共享焦点和几何；页面失活、离页及 conversationID 改变显式清本地 FocusState，避免 owner 已撤销后焦点监听跳过清理。新激活 owner 重放自己的输入/表单/发送按钮坐标。系统 `TextField(axis:.vertical)` 在行数上限内保留垂直理想高度，按当前宽度换行，超过纵向上限仍由控件滚动。依据 [Apple fixedSize](https://developer.apple.com/documentation/swiftui/view/fixedsize(horizontal:vertical:)) 和 [lineLimit](https://developer.apple.com/documentation/swiftui/view/linelimit(_:))。

人工检查 A 加载后退出→B、A→B→A 快速切换、A 后台生成时 B 的发送/停止、多行输入及输入法组合文字；不以构建替代实际交互验收。

## 并行聊天与输入所有权（2026-11-12 当前）

聊天界面、列表生成图标、开场白/回复版本及消息编辑菜单统一使用显式 conversationID 查询。`generation(for:)` 提供本聊天尚未归档的活动操作；`isGenerating(conversationID:)` 同时覆盖活动生成与归档后的终结事件交付锁。停止按钮只停止当前聊天活动操作，终结交付期间发送仍禁用；其他聊天可以独立编辑、发送和生成。

Composer 的 generation busy 和 pending Submission 均按聊天保存，A 的未结束提交不会禁用 B。提交完成、业务接受和草稿消费继续核验原聊天、编辑版本及正文。输入展示使用单调递增的 `PresentationLease`：实际可见交接签发新租约，恢复/普通重算只能重用本页租约，旧页不能覆盖后来激活的 owner；失活仍只清理匹配 owner。外部导航已提交选择的 ChatView 不再在迟到 onAppear 中改回另一聊天。

页面可见资格由实际出现、所选聊天和 scenePhase 共同决定；非当前页面不申领输入、不发布焦点/几何或安排消息列表。切回当前聊天重新申领租约，并读取其独立草稿和当前生成 session。人工验收 A 生成→B 发送→A、A 缓存→B 准备→A、同页重建、终结交付锁、输入法组合文字及旧页迟到卸载。

## 输入草稿与发送接收（2026-11-12 当前）

未发送输入按 conversation UUID 保存到独立草稿文件，离页、切换聊天和重启后恢复。发送以业务接收为边界：连接预检、恢复或命令校验失败时保留；消息或生成操作被接收后清空对应提交的输入。清理按会话和输入版本验证，等待期间的新编辑不被旧发送覆盖。模型开始生成后的停止或服务失败不恢复已消费的输入。应用内移入回收站保留输入草稿，清空回收站时清理对应 UUID 的草稿。系统外部删除在资源同步后清理，删除全部资料则清空全部草稿。首次草稿读取未完成时，离页/后台刷盘等待读取结束，再保存期间的新编辑。

`ChatComposerState` 的按聊天草稿表是唯一可观察正文，活动输入身份只管理编辑、发送、焦点与几何权限。原生输入绑定捕获聊天 UUID 和页面 owner；读取直接取该聊天草稿，页面刷新、交接及离页不向控件投影临时空串，旧控件回调不能写入另一聊天或新 owner。切换聊天才改变 TextField 身份，恢复设置期间暂停编辑，恢复结束重新附着当前可见输入。

发送先同步捕获正文／编辑版本并登记独立提交事务，再进行业务校验与异步提交；事务不随页面卸载或重新激活释放，拒绝或任务返回后才结束，避免页面重建间隙重复发送。业务接收仅消费同一聊天、同一编辑版本且正文仍一致的草稿，生成期间输入保持可编辑。异步磁盘读取只合入尚未编辑的聊天；包括草稿目录定位在内的任何读取错误都会阻止覆盖原档。保存继续采用 300ms 合并、序列与 epoch 校验及原子写入。

页面刷新、输入法组合文字、快速切换聊天、生成中编辑和磁盘失败的实际交互留人工验收。

发送连接检查集中在接收入口。生成在等待持久化后被取消时进入 stopped 终结事务，释放生成状态，后续发送可重新入队。EJS 编译修复见 [提示模板](PROMPT_TEMPLATES.md#ejs-客户端编译2026-11-09)。

## 原生输入与 Slash 命令（2026-11-30）

聊天输入始终检查当前会话的输入所有权及忙碌状态。本机 Slash 命令可以在未连接模型时提交，`/trigger` 等实际发起生成的操作仍按目标会话检查模型、连接与发送授权。命令成功且没有输出时不弹出空提示。非空结果和错误按发起会话显示，切换会话时由原会话保留提示。

## 开场白

`ImportedCharacter.greetings` 读取 `data.first_mes` 和 `data.alternate_greetings`，兼容旧顶层格式。默认开场白在前，完全相同内容去重，以 SHA-256 内容标识保存选择；原卡 raw JSON 不被修改。单角色会话不混入 CCV3 的 group_only_greetings。字段核验依据：[CCV3 规范](https://github.com/kwaroran/character-card-spec-v3/blob/main/SPEC_V3.md)；原版备选开场白为新聊天首条的可切换消息，见 [SillyTavern 角色设计](https://docs.sillytavern.app/usage/core-concepts/characterdesign/)。

聊天页通过最新消息下方的列表末尾箭头切换开场白，右上菜单移除重复入口。保留的原生开场白选择组件显示序号与纯文本预览，输入摘要最多扫描 16K 字符并显示 180 字；剥离 HTML、script/style 和围栏标记，不执行预览中的代码。当前会话为空或只有一条助手消息时替换首条；有后续消息则选择后创建新会话，并保留旧历史，列表提前说明该行为。生成中禁用选择，操作捕获并验证角色/会话 UUID，防止跨会话修改。

切换后的首条使用新消息 UUID，经过同样的宏展开和普通助手正则，再由显示阶段处理 Markdown/HTML。旧消息的 helperData 随消息替换一并删除；聊天与全局变量保留。直接替换后分发 CHARACTER_FIRST_MESSAGE_SELECTED。Conversation.selectedGreetingID 为兼容可选字段；旧档仅在首条内容匹配时推断勾选。当前已选择开场白不改写角色卡默认值。

开场白重置兼容仅按角色卡启用：在“聊天 → 脚本 → 此角色卡的兼容选项”开启“切换开场白时清理后续消息”。默认关闭，原生选择在已有后续消息时仍新建聊天以保护历史；普通 Helper 首楼切页也不自动删消息。开启后，原生选择在当前聊天切换并清理后续；Helper `/greeting` 或 `setChatMessages` 只有首楼真实 swipe 变化、前后正文都映射原卡开场白且开场白身份发生变化时，才在同次有效调用中保留新开场白并清理后续。普通正文编辑、相同开场白、普通助手回复版本不会触发。消息变量随被删除消息移除，聊天/全局变量不清空；生成中禁止改写。旧HTML仍受原消息/版本/文档校验约束，不恢复其切页后的任意后续写权限。

## 会话与回复版本

2026-10-23：新建会话统一经 createConversation 按 characterID 分配该角色未占用的“新聊天N”名称，含角色库、聊天菜单、首次打开角色与切换开场白后另建会话。角色 A 和角色 B 均可从“新聊天1”开始；同角色使用最小可用正整数避重，不共用全库计数。ItemNaming 集中默认基名、缺失字段回退值与名称归一化；手动重命名也只检查同角色并排除自身 UUID。首条及后续用户消息均不再修改标题。旧档保存的标题和 usesDefaultTitle 标记保留，兼容识别“新对话N”，不批量重命名历史聊天。

聊天详情按[系统标签位置](ADAPTIVE_LAYOUT.md#导航与状态)在导航栏或详情顶部显示会话标题，绑定角色卡时同时显示头像和角色名副标题。通过列表手动重命名后直接更新当前标题，不从正文派生。

列表以会话 UUID 标识每一行，旧档缺少 `isPinned` 时按未置顶处理。确认删除后先提交回收站和活动索引，成功后才停止相应会话的生成、清理运行资源和事件。失败回滚。删除角色卡还会处理其关联会话，见[回收站](RESOURCE_STORAGE.md#回收站2026-11-25)。

点击会话、切换同角色聊天和进入分支统一调用 `CharacterListView.openConversation`，先由 `AppStore.selectConversation` 交接输入和业务选择，再更新列表与详情。重复选择同一会话及角色不重复派发事件。选择 UUID 用 UserDefaults 保存，冷启动仅恢复业务上下文。详情激活时可[补写预览](CHAT_PAGE_IMPLEMENTATION.md#聊天列表预览)，无需同步编码全库。

消息列表末尾的左右箭头在开场阶段选择相邻开场白；有用户消息后操作末条助手的同轮版本。右侧到最后一个版本时生成新版本，移除单独重新生成按钮；不追加重复用户消息。请求快照排除原尾回复，原回复保留到生成终结，失败无内容时仍恢复原版。有内容的停止/失败结果也作为版本保留。

2026-11-01 中断归档修复：终结时以当前操作冻结的真实收件判断有无正文/思考，使用操作 UUID 保存回复，不再依赖临时显示草稿是否存在或已展示多少内容。停止、断流、网络失败及长度截断的已收内容均进入原有版本追加路径；仅思考的回复也保留。已有变量记录继续按原规则合入，完全无内容且无变量时不新增空页；原轮提示词、切页与生成期间禁切规则不变。

ChatMessage.variants 与 selectedVariantIndex 为可选字段；旧消息首次产生替代版本时才初始化。每个版本保存正文、思考、完成状态、时间及 message data/extra/hidden。切换前先保存当前版本的变量变化，再加载所选版本；聊天与全局变量不随版本回滚。消息 UUID 保持为同一轮身份，activeVariantID 用于 HTML 重建和旧页面写入校验，变量编辑也验证该 ID。

## 草稿本、收藏列表与回复模型（2026-11-11 当前）

快捷工具的“草稿本”使用独立的全局草稿列表保存候选提示词。长按可编辑正文、重命名、置顶或取消置顶、删除。草稿标题与正文独立保存，置顶项排在前面。点选草稿将正文追加到当前聊天输入末尾，保留已有文字；模型生成期间仍可编辑草稿和输入框，提交后的输入清理继续按会话及编辑版本核验。草稿本与按聊天自动保存的输入草稿分别持有，不随发送消费。

收藏快捷工具始终打开原生列表，包括只有一条收藏时。列表展示消息预览，点选按原会话和消息 UUID 定位，沿用历史窗口展开及显式定位规则。

新生成回复在消息头名称右侧显示本条回复的模型。优先采用接口返回的模型标识，接口缺失时使用本轮捕获的请求模型；生成中、归档及回复版本切换使用同一身份，不随之后切换连接或模型改写。旧消息缺少模型记录时不补猜。

聊天列表右下角显示对应聊天文件的磁盘占用，存储迁移及系统删除契约见 [资源存储](RESOURCE_STORAGE.md)。红灯发送门禁与后台接收见 [API 连接](API_CONNECTIONS.md)及[流式与思考](STREAMING_AND_REASONING.md)。

## 回复未读与缓存设置（2026-11-10）

`Conversation.unreadAssistantReplyIDs` 记录新归档助手回复的版本 UUID，包含重新生成和有内容的中止/失败回复；旧档默认空，不把已有历史变为未读。删除或隐藏的消息不显示残留未读状态。真实可见列表行在对应内容/版本就绪且成品交接完成后提交读回执，成功持久化才清除，失败保留原状态。返回缓存聊天时，首屏遮罩保留到列表真实布局/定位及当前宿主测高确认；遮罩前不发布可见行或消费未读。

聊天条目以标题旁蓝点表示缓存，以时间下方、右侧箭头同一高度的红点表示未读模型回复。设置“缓存聊天数量”支持 1...3、默认 2，读取与保存归一化，缩小数量只淘汰超额缓存，不改变消息或网页渲染身份。

## 消息操作与快捷工具

菜单和默认工具位置见[导航与设置](NAVIGATION_AND_SETTINGS.md#更多菜单与快捷工具)。

消息气泡使用系统 contextMenu 提供编辑、复制、创建分支、删除、收藏/取消收藏。HTML 内部仍保留 WebKit 的选字菜单，气泡周围 14pt 原生内边距提供同一消息菜单的可用触点。编辑页通过 `LongTextEditor` 编辑当前版本的原始正文，不预览或执行 HTML/JavaScript；保存及确认删除捕获 conversationID、messageID、activeVariantID，由 Store 校验，当前会话生成中禁用编辑/删除/分支，收藏仍可使用。空白正文不能保存。复制写入当前版本原始正文。

`AppStore.branchConversation(conversationID:through:variantID:)` 复制原会话从首条到指定消息（包含该条）的值快照，保留角色关联、开场白选择、思考、回复版本、消息变量和收藏标记；原聊天不变。新会话使用“原名 · 分支N”避重命名，分配新会话、消息及版本 UUID，旧 HTML/脚本回调不能写入新分支。聊天变量复制创建时的当前值，不声称能回滚到所选消息的历史变量状态；全局、角色和脚本作用域继续共享，不复制草稿、事件和临时运行按钮。分支成为聊天列表独立条目，创建后通过 `chatBranchNavigation` 环境动作将侧栏和详情切换到新会话；收藏列表内创建时先关闭弹窗。上游前缀复制并打开分支的语义参考 [bookmarks.js](https://github.com/SillyTavern/SillyTavern/blob/release/public/scripts/bookmarks.js)。

`ChatMessage.pinnedAt` 缺失视为未收藏，消息收藏不改变聊天时间顺序或提示词顺序。收藏列表保留原消息上下文操作，点击可定位原消息。快捷配置保存于 `ChatToolsConfiguration`，导航左侧默认“最新消息”，右侧默认 automatic（当前角色有窗口时为悬浮窗，否则为收藏消息），可显式选择其他工具；更多菜单保持独立。

收藏快捷按钮统一打开列表，点选后定位；没有收藏时展示添加提示。

左右箭头按执行时的当前版本分流已有下一页与重新生成，防止快速点击沿用旧视图索引；消息缓存包含 activeVariantID，只刷新受影响的消息。开场白/回复版本改变后刷新当前内容和定位；思考默认收起，展开状态由会话级可观察对象按版本 UUID 保留。原生宿主显式注入 AppStore、分支导航与主题色，保留长按菜单和弹窗。角色菜单切换、分支和重新进入创建独立展示状态，生成任务仍归 AppStore 所有。聊天 UITableView 关闭 scrollsToTop，其他页面保持默认。

## 提示词组装

思考内容单独存为 ChatMessage.reasoning，不拼入后续聊天正文。只有思考且没有正文的助手消息不进入 API 历史，避免空 assistant turn。临时流式草稿不进入 PromptBuilder；终结后才按原会话 UUID 归档。

读取模型层投影的 `promptItems`，按预设的 `prompt_order` 顺序组装，只使用实际启用的项目。原始预设和覆盖开关独立保存。仅有旧版字符串字段或空 `prompts` 的预设使用默认标记顺序；支持 `main_prompt`、`system_prompt`、`nsfw_prompt`、`jailbreak_prompt` 和 `post_history_instructions`。

动态标记包含 `worldInfoBefore`、`worldInfoAfter`、`personaDescription`、`charDescription`、`charPersonality`、`scenario`、`dialogueExamples` 和 `chatHistory`；自定义项目保留请求角色。`injection_position: 1` 使用 `injection_depth` 与 `injection_order` 插入历史。普通发送只执行无触发限制或含 `normal` 的项目。角色卡的 `system_prompt` 与 `post_history_instructions` 分别覆盖主提示词和历史后提示词，并尊重 `forbid_overrides`。

`{{char}}`、`{{user}}`、`{{description}}`、`{{personality}}`、`{{scenario}}`、`{{persona}}`、`{{mesExamples}}`、对应长名称及覆盖中的 `{{original}}` 按不区分大小写的数据宏展开；人设卡名字用于 `{{user}}`。最多展开四轮以防循环。未知或需要执行的宏保留原文。人设卡位置 4 按导入的深度与角色插入，位置 9 不自动注入描述。示例对话识别 `<START>` 及角色/玩家名称的发言前缀；无法识别的示例作为系统文本保留。

## 提示完整性与分层顺序（2026-12-13）

现代预设 `prompt_order` 引用了内置动态项但 `prompts` 缺定义时，仅补已引用的 worldInfoBefore/After、personaDescription、charDescription/Personality、scenario、dialogueExamples、chatHistory，沿用原顺序、首条身份、启停与覆盖，不追加被排除项。旧格式保留原默认目录。任何格式中启用的未知/自定义引用缺定义时明确中止准备；缺 main/nsfw/jailbreak 等可编辑正文也不擅造内容。Helper 列表改写须补齐或明确禁用该引用，普通设置修改不受阻。

聊天深度按真实可发送历史计数，0 位于最新一条之后。先按指定深度从深到浅插入，同一深度内按 `injection_order` 升序，同一顺序内依次发送 assistant、user、system。只有深度、顺序与角色均相同的内容才合并，预设在扩展前，各自保持来源顺序和非空正文的原始空白。只有一条历史时，深度 4 和 2 都位于首条之前，深度 4 仍独立排在深度 2 前。这里采用固定版本反转历史后的最终顺序，连接的显式消息后处理在组装后执行。[SillyTavern 注入实现](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/openai.js#L770-L828)

显式 `new_chat_prompt` 在历史前、`new_example_chat_prompt` 在每个非空示例块前插入，均不占历史深度。角色卡 `extensions.depth_prompt` 的 prompt/depth/role 进入历史注入，缺深度默认 4。世界书位置 5/6 按示例角色解析，未识别的示例段保留 system 文本。

禁用历史/示例和位置 None 的人设卡不执行其无消费方模板。补 charInstruction、charDepthPrompt、charCreatorNotes、charVersion、mesExamplesRaw 等公开纯数据宏；未知执行宏仍按原范围处理。Helper generate 的 user_input 先进入临时历史，参与世界书/正则/深度和后置指令后再发送，不写聊天；generateRaw 保持作者 ordered_prompts。参照 [ST Prompt Manager](https://docs.sillytavern.app/usage/prompts/prompt-manager/)、[Character Design](https://docs.sillytavern.app/usage/core-concepts/characterdesign/)及[宏说明](https://docs.sillytavern.app/usage/core-concepts/macros/)，未复制上游实现。

## 提示词、世界书与脚本注入复核（2026-11-22 当前）

普通发送、明确重新生成、右箭头新回复分别以 `normal`、`regenerate`、`swipe` 选择预设和世界书触发项。预设相对人设卡标记采用导入人设卡的深度和角色。预设明确设为历史内注入时采用预设的位置和角色。人设卡位置 2/3 需要当前未实现的 Author’s Note 锚点，位置 9 禁止自动描述注入。角色卡覆盖继续尊重 `forbid_overrides`，同时读取导入设置的 `prefer_character_prompt` 和 `prefer_character_jailbreak`。缺省保留历史默认行为。

无有效发送位置的注入不执行模板。其他启用提示仍能通过 `{{worldInfoBefore}}`/`{{worldInfoAfter}}` 显式消费世界书，即使默认占位项关闭。世界书扫描读取嵌套及旧版平铺设置，支持 Include Names、条目触发、角色深度备注和作者备注匹配。隐藏或仅含思考的历史不会占用扫描窗口。正则在选中条目发送时使用 placement 5，按来源和配置顺序执行普通与仅提示规则一次。细节见[提示模板](PROMPT_TEMPLATES.md)及[脚本契约](PLUGIN_COMPATIBILITY.md)。

## 脚本请求配置的实际消费（2026-11-18 当前）

Helper 普通生成可用 `preset_name` 指定本机唯一同名预设的提示及参数；缺省或 `in_use` 沿用原运行上下文。选择只限本次请求，原角色、人设卡、世界书及来源脚本保持原作用域，正则仍来自原运行上下文，不激活目标预设的脚本或改写全局选择。

普通生成的 `max_chat_history` 支持 `all` 或非负整数；`user_input` 仍在裁剪后的临时历史中执行一次 source 阶段及一次 prompt 阶段，参与世界书、深度和后置指令，不写聊天。Raw 仍要求完整且角色合法的 role/content 数组，保持原顺序后追加输入；不接受普通生成的历史裁剪参数。支持字段的错误类型、未知字段及未适配选项明确拒绝，避免调用者误以为其已影响模型请求。

`GENERATION_REQUESTED` 监听器对配置的修改在监听完成后用于同次请求，generation ID 在后续事件中保持一致。此前 marker/启停/顺序、Utility、Character’s Note、原白边、模板一次执行及缓存交接修复保持。完整范围及官方契约见[脚本生成配置与事件回填](PLUGIN_COMPATIBILITY.md#脚本生成配置与事件回填2026-11-18-当前)。

## 世界书

角色内嵌书默认参与，条目源启用状态与用户覆盖先于匹配；外部书使用当前会话选中或角色卡关联的书，并按 UUID 去重。三态与停用开关独立：`constant=true` 为常驻，优先于 `vectorized=true`；其余为关键词。角色卡 `enabled=false` 与独立书 `disable=true` 均默认关闭，重新导入保留用户单条覆盖。旧角色书总开关不再参与运行，保留存档键仅为迁移兼容。

实现常驻条目、主关键词、次关键词的四种 `selectiveLogic`、扫描深度、大小写与整词设置、正则关键词、概率及插入顺序。默认扫描最近两条消息；导入设置的 `world_info_depth`、`world_info_case_sensitive`、`world_info_match_whole_words` 可覆盖默认值。关键词态没有主关键词时不自动激活；向量态仍保留上游的关键词激活路径。

向量态额外使用 Apple NaturalLanguage 本机句子向量按余弦相似度召回，后台 actor 运行，索引缓存最多 512 个分块、8 MiB，最多保留 4 种语言模型；不联网、不轮询，不在输入文字时计算。查询取最近两条可见消息；读取导入 `extension_settings.vectors.query`、`max_entries`、`score_threshold`，默认 2/5/0.25，数量/阈值作边界收敛。单条内容最多取前 8192 字符，查询最多取最新 8192 字符，按 512 字符分块，以最相似分块排名；命中后注入完整条目，仍执行概率与位置规则。没有向量候选时跳过查询拼接和 actor 调用。卡和不同书的同名 uid 使用快照内索引隔离。

这是本机检索适配，未移植上游服务端 `/api/vector/*`、第三方嵌入模型或向量数据库；不同模型得分与结果不保证相同，不沿用上游默认关闭的外部向量服务总开关。Apple 无可用句子模型、无法识别语言或聊天/条目语言不同时不做向量召回，仍可用关键词触发；条目行展示本机语言能力，不能视为所有语言/跨语言召回支持。

支持位置 0（角色前）、1（角色后）、4（历史指定深度）、5/6（示例前后），以及由可消费提示引用的具名位置 7。嵌入卡优先读取 `extensions.position`，否则 `before_char` 为 0、其余为 1。缺少独立 Author’s Note 锚点时，位置 2/3 不注入。[WorldInfoSelector](../Sources/TavernPocket/Services/WorldInfoSelection.swift) 处理角色过滤、消息数延迟、递归扫描与延迟层级、纳入组竞争、最少激活和来源优先级。关键词正则在独立 JavaScriptCore 环境中匹配。预算按 UTF-8 字节估算，百分比预算需要预设的上下文长度。黏性、冷却及 Quick Replies 自动化字段随原始数据保留。编辑入口见[开发者资源编辑与生成日志](DEVELOPER_AUTHORING.md)。

## 预设覆盖世界书的位置

固定核对 [SillyTavern 06bde939 的 openai.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/openai.js) `preparePromptsForChatCompletion`、`populationInjectionPrompts`，及同提交 `PromptManager.js` 的 `INJECTION_POSITION/getPromptCollection`。当前世界书 before/after 标记已经读取预设的相对顺序、角色、绝对位置和深度；本轮补上 wi_format 的 {0} 包装、normal/swipe 触发选择、同深度/优先级按上游最终 assistant→user→system 合并角色桶。预设绝对提示优先级升序进入最终 API 历史；世界书条目原 order 只决定书内容内部顺序，其深度注入参与扩展优先级 100，预设同角色内容在扩展内容前，避免把条目 order 误当预设优先级。关闭条目仍不自动注入；命名插槽、预算、完整扩展插入仍按既有兼容边界处理。

## 正则与性能

正则按全局设置、角色卡、预设和插件区分来源。聊天正则管理页只显示当前卡及当前使用预设的规则，按来源 UUID 分组；切换预设同步更新目录，未使用预设不展示或运行，插件规则仍在插件详情管理。正文可点开原生 JSON 内容，开发者模式沿用原编辑契约；独立开关的覆盖值保存在 AppState.regexEnabledOverrides，原始表达式不改写。`EmbeddedRegexProjection` 统一运行、目录和内容定位的 ID，保留源规则 ID、匿名源索引及重复 ID 后缀，避免查看/编辑错位和旧覆盖失效。显示规则立即失效缓存并重算；消息写入和请求规则作用于后续操作。条目、预设提示项的开关循环读取已解析投影与覆盖表，不再逐项重新解析整个原始树。头像通过 ImageIO actor 下采样，聊天草稿不触发重复正则与 Markdown 解析，滚动动画尊重 Reduce Motion。

2026-10-18 核对官方 [regex/engine.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/extensions/regex/engine.js) 与 [preset-manager.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/preset-manager.js)：预设规则为 `extensions.regex_scripts`，单规则开关为 `disabled`；上游宿主许可另存 settings 的 `extension_settings.preset_allowed_regex[apiId]`，不是独立预设必需字段。本机沿用导入后按当前预设和逐条覆盖运行的契约；现有导入无损保留该扩展，无需改写导入格式或重新导入旧预设。
