# 聊天页面实现

本文记录聊天详情、消息列表、生成和网页之间的交接。协议与作者接口见[接口清单](SUPPORTED_INTERFACES.md)，实现沿革和各轮验证见[开发文档](../DEVELOPMENT.md)。

## 页面入口与所有权

`ChatView` 用 `showsConnection` 控制模型按钮上的 `ChatConnectionPopover`。紧凑宽度也使用浮窗，高度不足时内容可滚动。目录模式复用 `APIModelSelectionView`。手动模式在本机检查配置，编辑和发送授权均打开该连接的 `APIProfileEditor`。见[连接管理](API_CONNECTIONS.md#手动网络契约)。

| 层 | 当前职责 | 源码 |
| --- | --- | --- |
| 根导航 | 聊天列表左上导入角色卡、右上新建聊天。列表高亮和详情会话 UUID 分开保存，搜索、滑动或返回引起的高亮清空不会删除会话选择。紧凑设备进入单栏详情，宽屏使用系统分栏。聊天内换会话和创建分支走同一选择流程。 | [CharacterListView](../Sources/TavernPocket/Views/CharacterListView.swift)、[RootView](../Sources/TavernPocket/Views/RootView.swift) |
| 教程入口 | 缺项或启用「始终显示聊天入门」时，列表首行打开独立设置表单。会话选择与教程展示分别管理。 | [聊天入门](NAVIGATION_AND_SETTINGS.md#聊天入门) |
| 详情外壳 | 顶部有系统标签时，会话标题位于详情快捷区上方，其余布局使用导航栏中央。绑定角色时显示角色名与头像。左右快捷工具采用相同的[尺寸与居中规则](ADAPTIVE_LAYOUT.md#导航与状态)。右侧快捷工具和「更多」分开显示，iOS 27 起「更多」同时收纳系统溢出项。首排快捷入口显示当前预设、连接状态和模型，未选模型时显示连接名。绑定角色时第二排显示正则、脚本（仅完整版）与世界书。按钮单行排列，按宽度依次采用图文、文字或图标，英文世界书短名为 World。输入区由底部安全区承载，正文和输入共用可读宽度。 | [ChatView](../Sources/TavernPocket/Views/ChatView.swift)、[ChatConnectionMenu](../Sources/TavernPocket/Views/ChatConnectionMenu.swift) |
| 消息页面 | `ChatTranscriptView` 按会话 UUID 隔离。页面生命周期持有展开集合、进入准备、布局测量和网页缓存。显示资格同时依赖页面可见、场景 active 和聊天选中。 | [ChatTranscriptView](../Sources/TavernPocket/Views/ChatTranscriptView.swift)、[ChatTranscriptLayoutContext](../Sources/TavernPocket/Views/ChatTranscriptLayoutContext.swift) |
| 原生列表 | 正向 `UITableView` 配合 diffable snapshot 和 `UIHostingConfiguration`。列表持有纵向滚动、实际行框和定位请求。SwiftUI 行负责内容及自然高度。 | [ChatTranscriptList](../Sources/TavernPocket/Views/ChatTranscriptList.swift) |
| 业务与存档 | `AppStore` 持有完整会话、消息版本、草稿及逐聊天生成状态。分页、折叠、展示缓存和滚动位置属于展示层。 | [AppStore](../Sources/TavernPocket/Services/AppStore.swift)、[TavernModels](../Sources/TavernPocket/Models/TavernModels.swift) |

点击会话标题可将聊天移到回收站。绑定角色时可新建同角色聊天，该角色有多个聊天时还可切换。左侧快捷工具默认回到最新，右侧自动选择当前角色可用的悬浮窗，否则打开收藏。同一动作可同时配置在两侧。「更多」展示全部可选动作，和左右工具设置共用 `ChatToolSections`，分类、顺序和条件见[更多菜单与快捷工具](NAVIGATION_AND_SETTINGS.md#更多菜单与快捷工具)。脚本窗口仍按当前来源和执行权限判断能否打开。

## 聊天列表预览

聊天入门与会话行共用原生 `.plain` 列表，整行铺满当前列宽，保留头像和正文的行内留白以及系统分隔线。分栏布局和详情选择仍由 NavigationSplitView 管理。

会话列表的预览和搜索共用 `Conversation.listPreview`。列表搜索还匹配会话标题与角色名，不检索全部历史正文。摘要取最后一条可见消息的当前版本，保留隐藏尾部对应的正则深度。正文复用聊天详情的显示正则结果，从前 4,096 个字符提取最多 180 字纯文本。只读摘要时延后富文本排版。正则清空显示正文后沿用消息类型占位，思考、变量和 HTML 使用对应的本地化标签。

生成期间，`sourcePreset(for:)` 使用本轮保存的预设，包含收尾阶段。切换预设不会改写在途请求。消息完成归档、切换版本或开场白、编辑、删除、创建分支与恢复中断回复时维护受影响的摘要。流式分片和预设切换不重算列表摘要。旧档缺摘要时先显示「消息」，无消息时显示「开始聊天」。每次进入详情首次激活时按该会话有效的显示规则复核一次，摘要改变才提交单聊天写入，保留原消息和排序时间。见[资源存储](RESOURCE_STORAGE.md)。

## 进入聊天、分页与滚动

| 设置 | 现行默认值 | 作用 |
| --- | --- | --- |
| 显示消息数量 | 最近 50 条，可选 20、50、100、200、500、1000 或全部 | 决定列表的历史窗口。加载更早消息以此为分页大小。 |
| 自动展开模型回复 | 最新 2 条，可选 2...5 | 只计助手消息。进行中的新回复占一名额，重生成使用原消息行。用户与系统消息始终完整。 |
| 缓存聊天数量 | 2，可选 1...3 | 限制完成准备后的前台保留会话数。 |

设置入口在[聊天运行设置](../Sources/TavernPocket/Views/TavernHelperSettingsView.swift)，窗口和计数规则在[消息窗口](../Sources/TavernPocket/Models/ChatTranscriptRenderWindow.swift)。

1. **进入准备。** 活动页面建立当前展开集合，认领缓存后以真实宽度准备最新 N 条已归档助手消息，准备范围可以包含首屏之外的自动展开消息。准备行与正式行使用同一个消息组件。生成可以提前打开列表，慢 HTML 按原流程放行；未完成网页仍可在准备宿主继续加载。
2. **首次定位。** 列表在不透明遮罩下完成原生布局。目标消息、原生行高和偏移得到确认，可见的已就绪网页由当前列表宿主重新确认高度，然后撤掉遮罩并开始发布可见行。网页 DOM 的就绪回执和当前列表行已完成布局是两项独立条件。
3. **分页和手动展开。** 加载按钮按实际窗口向前插一页，窗口可包含定位工具额外载入的范围。手动加载的起点以消息 UUID 保留，追加新消息时保持这段历史；起点删除时使用保存的位置估值。折叠助手行只持有元信息，点按展开后加入本次页面的展开集合，离页清空手动展开。索引、全量消息读取、提示词、正则、搜索与导出仍使用完整会话。
4. **行高与阅读位置。** 分页及单条展开在改变状态前捕获可见消息 UUID 和行内偏移。快照串行提交，行按 UUID 复用并只重配变化项。SwiftUI 回报自然高度，UIKit 负责自适应；布局后仍沿用旧高度时，用当前宿主宽度和配置的实测值批量重排，保留单元格及网页宿主。恢复阅读位置前核对实际行框，外层单元格裁切布局过渡帧。
5. **滚动优先级。** `latest` 跟随最新内容，`submittedTurn(UUID)` 按新发送的用户消息和实际视口定位，`reading` 维持手动阅读。显式跳转、发送和回复版本操作使用各自的请求；接触、拖动和惯性时保护用户位置。HTML 只在命中区域实际可消费该方向拖动时使用内部滚动，原生只读文本的纵拖由列表处理。网页编辑焦点由当前文档和测量代次报告，外层列表做最小必要位移。

会话的连接、模型、预设、人设卡和世界书选择由 `AppStore+GenerationRegistry` 在进程内按 UUID 记忆。重启时恢复存档选中项，独立的页面选择仍从空值开始。

详见[滚动策略](../Sources/TavernPocket/Models/ChatTranscriptScrollPolicy.swift)、[原生列表](../Sources/TavernPocket/Views/ChatTranscriptList.swift)和[聊天分页](CHAT_PAGE_IMPLEMENTATION.md#进入聊天分页与滚动)。

## 输入、发送与回复版本

- **草稿和输入资格。** `ChatComposerInput` 通过聊天 UUID、输入 owner 和展示租约绑定 `ChatComposerState`。草稿在每个聊天独立保存，焦点和真实输入区几何来自当前可见控件。持久化 300ms 合批，离页或场景失活主动刷盘。发送事务保留原文与编辑代次，在业务接受时消费匹配的草稿；连接拒绝或用户此时另写的内容仍留在输入框。见[输入状态](../Sources/TavernPocket/Models/ChatComposerState.swift)、[草稿持久化](../Sources/TavernPocket/Services/ChatDraftPersistence.swift)。
- **Slash 与模型发送。** `AppStore.submit` 按请求捕获目标会话。前导 `/` 进入 Slash 管道，本机命令允许在没有模型连接时提交，空结果不弹窗。实际生成，包括命令触发，检查恢复状态、连接配置、接收方授权、密钥、所选模型和已验证或手动配置状态。模型目录刷新时沿用仍有效的已结算连接结果。见[发送入口](../Sources/TavernPocket/Services/AppStore.swift)、[预检](../Sources/TavernPocket/Services/GenerationFailure.swift)、[API 连接](API_CONNECTIONS.md)。
- **生成与归档。** 每个聊天只有一轮活跃或终结生成，其他聊天可独立运行。接受时捕获模型、连接、角色、预设、人设卡、世界书与正则，之后切换界面不会改变归属。按源、提示和展示阶段分别处理正则，以本轮配置组装提示词。发送前按现有保存顺序持久化，源操作 UUID 约束收件和归档。后台接收由系统有限授权，恢复检查点按操作和聊天匹配。见[生成调度](../Sources/TavernPocket/Services/AppStore%2BGeneration.swift)、[流式与思考](STREAMING_AND_REASONING.md)、[提示模板](PROMPT_TEMPLATES.md)。
- **实时与成品。** 流式默认开启，SwiftUI Text 展示真实正文和独立折叠思考。流式快照与原始收件分开，结束、停止或失败从已收内容归档，保存对应状态。关闭流式等完整结果。普通新回复沿用生成行 UUID，重生成复用被替换的消息行；成品按活动版本隔离。HTML 真正显示且测高前保留最后的文字层，慢加载提供等待与重试，明确失败展示可选原文。
- **消息操作。** 末行提供开场白或回复版本箭头。右箭头先切已有下一版，到末尾可生成新版本；只剩用户消息时可从同一轮重试。普通变更按会话、消息和当前版本保存。长按提供编辑原文、复制、收藏、创建分支及删除；折叠行只在动作触发时查原文。会话级删除经确认移入回收站。见[回复控件](../Sources/TavernPocket/Views/ChatResponseControls.swift)、[消息菜单](../Sources/TavernPocket/Views/ChatMessageActions.swift)。

## 消息渲染边界

发送和存档保留业务原文与版本。成品展示先计算显示正则和主题投影，纯 Markdown 由原生块布局渲染，简单行内 HTML 可走原生样式快路径，完整文档和需要布局的 HTML 用逐消息 WebKit。原生分类和 WebKit 使用同一顶层围栏选择规则。

| 输入形态 | 开启 HTML 时的处理 |
| --- | --- |
| 完整 HTML 文档或独立 HTML 片段 | 真实 HTML 解析。完整文档保留头部、样式和正文结构。 |
| Markdown 中的裸 HTML 标签 | 按 Marked 结构区分真实标签和代码，真实混排保留 Markdown 的标题、列表、表格和引用链接。 |
| 顶层且闭合的 `html` 或 `htm` 围栏，内容以可识别标签开头 | 可与前后正文混排，在独立子文档中预览。 |
| 无语言围栏、缩进 HTML | 独立内容可预览，纯注释不计为其他正文。开启 Markdown 时，混排的无语言顶层围栏仅在以 doctype 或 `<html>` 开头并闭合时预览。关闭 Markdown 时沿用可验证的顶层 HTML 兼容路径。 |
| 引用和列表中的代码、行内代码、转义标签、未闭合围栏、其他语言围栏 | 按原有 Markdown 结构或原文处理。顶层使用 `text` 围栏可明确显示 HTML 源码。 |

聊天运行环境、HTML 和 Markdown 默认开启。HTML 关闭时含 HTML 的消息走可读文字，Markdown 关闭时普通 Markdown 标记保留为文字。完整版的 JS 开关默认开启，执行仍按当前消息的展开资格和来源授权确定。完整版的外部资源默认关闭，由独立许可控制。App Store 版渲染本地 Markdown、静态 HTML 和 CSS。高亮使用随包 highlight.js，适用于已知语言和受限大小的无语言代码，保留复制和选择。

`HelperBrowserView` 为文档建立受管原生宿主，注入主题、现有权限和内容就绪桥。混排预览采用 `srcdoc`，子文档逐层汇报当前可见内容和高度。明确启动、主导航失败或 WebKit 进程退出进入原生可选源码和重试。就绪观察在已启动 15 秒或仍在加载 45 秒后提示慢加载。该提示与失败原文都不提供缓存或已读的就绪证明。

见[HTML 分类](../Sources/TavernPocket/Services/MessageHTMLContent.swift)、[展示缓存](../Sources/TavernPocket/Services/MessagePresentationCache.swift)、[网页宿主](../Sources/TavernPocket/Views/HelperBrowserView.swift)、[渲染与脚本](RENDERING_AND_SCRIPTS.md)。

## 网页复用、脚本和状态标记

- **页内复用。** 已展开的网页由 `ChatMessageDocumentCache` 持有，单元格通过宿主租约接管。当前展示身份核对会话、消息、版本、实际显示源和策略，合法的同输出更新可复用网页。高度回执携带文档、宿主、布局键与测量代次。折叠、内容换版、失效策略及旧宿主拆卸按各自资格处理。原生 Markdown、高亮和图片走各自展示资源路径。
- **会话缓存。** 真实准备完成、首屏定位成功且当前可见布局确认后，才登记访问顺序。若自动准备消息当前走 HTML，还须验证对应网页已经就绪并完成恢复。离页前保存有界展示/高度快照，并停放符合条件的已就绪文档。返回时核对会话、展开、版本、最终源码、主题与权限，恢复快照和观测后以当前宿主测高。过期租约、前台资源变化、删除、恢复、内存压力和后台切换各走现行失效流程。
- **缓存预算。** 前台按完成准备后的最近访问保留 1...3 个聊天，默认 2，生产默认没有空闲 TTL。纯值全池估算上限 32 MiB，每聊天最多 4 项快照。展示和高度快照各最多 128 项、8 MiB；每聊天可停放最多 5 份合计 16 MiB 的消息源码。消息文档组占一个运行槽，与脚本来源共用每聊天最多五槽。每聊天资源 scope 配置 16 MiB 内存 HTTP 缓存。网页内存和 DOM 成本另计。见[会话缓存](CHAT_SESSION_CACHE.md#保留预算与过期)。
- **作者脚本。** 展开消息网页和按来源持有的脚本窗口遵循各自宿主和权限。可见聊天或生成租约可启动已启用、资源许可满足的来源；同来源窗口可接回已有执行文档。独立预设库在用户明确打开窗口时启动，使用单独缓存池。写入和事件按来源及消息版本验证，脚本正文和权限边界见[运行与资源](RUNTIME_RESOURCE_LOADING.md)、[MVU](MVU_VARIABLES.md)和[支持的作者接口](SUPPORTED_INTERFACES.md)。
- **红点、蓝点、生成指示。** 列表蓝点来自实际保留的快照、运行文档或待停放项；红点来自未读回复版本。读回执取当前存档中已就绪、已展示且真实可见的助手版本的交集。切走期间生成继续按原会话归属，列表独立显示生成进度。

## 维护入口与验证

| 发生变化 | 同步的位置 |
| --- | --- |
| 分页、定位、展开或消息动作 | 本文的页面与列表约束、[聊天兼容](CHAT_COMPATIBILITY.md) |
| HTML/Markdown、网页挂载或测高 | 本文的消息渲染边界、[渲染与脚本](RENDERING_AND_SCRIPTS.md)、[会话缓存](CHAT_SESSION_CACHE.md) |
| 输入、发送归属、收件、终结或恢复 | 本文的发送约束、[流式](STREAMING_AND_REASONING.md)及所涉协议、存储专题 |
| 来源或接口 | [开发文档](../DEVELOPMENT.md)、[来源表](UPSTREAM_SOURCE_MAP.md)、[接口清单](SUPPORTED_INTERFACES.md) |

更多场景见[验证方法](validation/README.md)。页面联调时关注连续加载多页后展开较高消息及异步改高；同条消息中的 Markdown 正文、顶层 HTML 预览与嵌套代码；发出消息后切聊天、返回和停止；带 HTML 的会话返回、邻近会话淘汰、前后台切换及红蓝状态。
