# 原生渲染与脚本接口

本页维护消息解析、网页就绪、脚本宿主和输入桥。按任务阅读[预览边界](#markdown-与-html-预览的边界2026-12-01)、[权限清单](#插件权限清单2026-11-29)、[文档高度](#html-高度与历史阅读)或[脚本接口](#脚本接口与运行范围)。

[聊天页面](CHAT_PAGE_IMPLEMENTATION.md)负责列表与阅读位置，[会话缓存](CHAT_SESSION_CACHE.md)负责跨页面认领与释放，[运行与资源](RUNTIME_RESOURCE_LOADING.md)负责外部资源许可、调度和缓存。

## 层次与入口

| 层 | 模块 | 职责 |
| --- | --- | --- |
| App 设置 | `Models/TavernHelperModels.swift`、`Views/TavernHelperSettingsView.swift` | AppRuntimeSettingsView；HTML、脚本、资源和历史加载窗口；模型回复自动展开 2...5，默认 2，用户/系统不占名额 |
| 显示折叠 | `Models/ChatTranscriptRenderWindow.swift`、`Views/ChatMessageDocumentCache.swift`、`ChatTranscriptView.swift` | 模型 UUID 窗口、页面内展开状态与网页生命周期；不参与消息数据筛选 |
| 脚本目录 | `Services/AppStore+Scripts.swift`、`Views/ScriptRunnerView.swift` | 全局/预设/插件脚本管理、角色卡目录与二级脚本页、覆盖开关/导入/运行/软删除恢复 |
| 接口桥 | `Services/TavernHelperBridge.swift` | 原生会话/变量/生成/世界书等能力的适配边界 |
| 原生输入桥 | `Models/ChatComposerState.swift`、`Views/HelperBrowserView.swift` | 独立草稿/焦点/真实输入几何、脚本原生发送与生命周期 |
| 浏览器 | `Views/HelperBrowserView.swift` | 系统 WKWebView 提供真实 HTML/CSS/DOM/JavaScript；生命周期与消息高度 |
| 消息布局协调 | `Views/ChatTranscriptLayoutContext.swift`、`ChatTranscriptList.swift` | 会话内 HTML 高度缓存、滑动期间延迟改高、阅读锚保护 |
| JS 表面 | `Resources/TavernHelperBridge.js` | TavernHelper 与全局函数、事件、同步读取快照和异步原生调用 |
| 原生消息 | `Services/MessagePresentationCache.swift` | 有界缓存显示正则、AttributedString 和 HTML 判定；普通消息保持 SwiftUI Text |
| HTML 文档 | `Services/MessageHTMLContent.swift` | 识别完整文档、独立 HTML 围栏、片段与 Markdown 混排，保留作者页面结构 |
| 头像 | `Services/AvatarThumbnailStore.swift` | ImageIO actor 下采样、有限缓存，保留原卡 PNG |

不模拟整套 SillyTavern DOM、内部模块和服务器。数据、网络、存储与列表由 Swift 管理；确实需要浏览器的消息/脚本才进入 WebKit。缺少的宿主接口明确报错，不伪造上游版本或把下载成功等同于完整兼容。

## 构建版本（2026-11-29）

完整版保留下方脚本宿主与外部资源授权能力。App Store 版用同一渲染代码展示本地 Markdown、静态 HTML 和 CSS，在 WKWebView 的网页偏好与 CSP 中关闭作者代码及远程嵌入资源，并停用脚本桥的数据与操作入口。用户主动点开的普通网页链接交由系统浏览器。已有存档通过共用数据模型读取。参见[双构建](../DEVELOPMENT.md#构建版本与功能差异)。

## 插件权限清单（2026-11-29）

| 能力 | 实际边界 |
| --- | --- |
| 安装型插件执行 | 启用前显示对应插件的应用内数据和运行范围。授权保存在 App 私有偏好中，绑定插件 ID、下载版本及可执行内容。可编辑的插件文件中的 `enabled` 无权授权。更新、改变脚本正文、停用或删除会使现有运行失效。单个插件脚本停用或移除后，旧页面的桥接调用同样失效。仅声明正则的数据包走原启用流程。 |
| 原生数据插件 | JavaScriptCore 使用单插件、单会话上下文。允许当前聊天、变量、角色上下文、插件自身设置、事件和自定义 Slash。未注册文件读取、设备数据、凭据、原生对象及网络接口。 |
| 浏览器插件 | WebKit 仅向受管页面接入本应用开放的聊天、预设、角色、世界书及变量。沿用现有界面、按键、浮窗、事件、Slash 和本应用数据写入。原生桥仅处理其已注册操作。独立存储的模型与语音凭据、系统相册、通讯录、Keychain 和任意磁盘路径不加入桥或数据快照。 |
| WebKit 设备与导航 | 宿主拒绝摄像头、麦克风及运动/方向权限，过滤 `file:` 和自定义 URL 方案。iOS 18.4 及以后拒绝网页文件选择，原生的用户文件导入入口独立。浏览器页面缓存为非持久化。 |
| 模型与外部资源 | 内置模型请求核验用户选定连接的接收方授权。已有的外部资源总开关仍约束资源加载和受管 HTTP(S) 请求。应用文件分享由系统分享面板承接。合并在一个 WebKit 文档中的脚本沿用同一个网页权限环境。 |
| 适用范围 | 此逐插件确认覆盖已安装条目。角色卡、设置、预设的内嵌脚本、可执行 HTML 和 EJS 各有既有宿主路径。现版的共用文档与外部资源许可不能按单个浏览器脚本区分每次出站共享。 |

## HTML、Markdown 与 JS 独立开关（2026-10-30 当前）

“设置 → 聊天与脚本 → 交互内容”保留“启用聊天运行环境”，开启后显示“渲染 HTML”“渲染 Markdown”“运行 JS 脚本”三个独立开关。消息显示区移除旧 HTML 与“其他消息也显示 HTML 代码块”开关；显示数量和自动展开数量不再被运行环境总开关禁用。

HTML 开启时，所有角色的消息均可显示 HTML 文档和片段。HTML 围栏及缩进代码块的兼容规则见[当前 Markdown 策略](#markdown-嵌套结构与代码高亮2026-11-27-当前)。HTML 关闭时不创建消息网页，包含原始 HTML 的消息显示可读源码，避免 Markdown 丢弃标签及脚本正文。Markdown 关闭时原生消息不解析 Markdown，HTML 混排使用随包 Marked lexer 仅保留真实 HTML、将其余 Markdown 标记作为原文；独立 HTML 文档的 DOM/CSS 不改写。流式及思考仍沿用原先纯文本显示。

JS 开关接入原有 runScripts 消费端：消息作者脚本、按需脚本宿主/悬浮窗/按钮、Helper 原生桥和 EJS 模板执行；已开始的模型请求沿用捕获的配置。消息脚本继续受模型/显示正则来源与展开资格限制，HTML 覆盖全部消息不额外扩大脚本权限。HTML 关闭不禁止独立脚本窗口；JS 关闭不禁止静态 HTML/Markdown。内置解析、测量脚本不是作者执行许可；原生插件和正则仍按各自既有开关。外部资源的独立许可保持。

兼容：保留既有 renderHTML（包括 false）；新 renderMarkdown 缺省 true；javaScriptEnabled 独立持久化新的执行开关，旧已废弃的 runScripts 自动启动字段继续忽略，缺省沿用当前版本允许执行。renderHTMLCodeBlocks 旧值不再读取或写出，统一归属 HTML 开关。关闭总开关只停用有效策略，不重置三个选择；保存失败沿用 AppStore 回滚。已移除设置读写中强制 runScripts=true 的分支。

维护范围：Markdown 策略进入原生展示缓存、会话纯值缓存、网页身份/就绪交接、网页保留资格及高度缓存；旧页不能在关闭/切换策略后凭旧身份继续复用或回填高度。源消息、版本、变量、Prompt 与自动展开 N 的数据边界不变。

## Markdown 与 HTML 预览的边界（2026-12-01）

先按 Marked 的结构划分消息，再确定哪个块交给 WebKit。渲染 HTML 开启时，正确闭合且以 HTML 标签开头的顶层 `html` 或 `htm` 围栏可以和正文混排。未标语言的顶层围栏在混排中以 `<!doctype html>` 或 `<html>` 开头时可预览。独立发送的未标语言片段及缩进 HTML 保留已有预览能力，前后纯注释仍视为独立。关闭 Markdown 时，已闭合的未标语言顶层 HTML 片段沿用既有兼容路径。

引用、列表等容器中的围栏、行内代码、转义标签、未闭合的围栏和明确标注其他语言的代码保留各自的 Markdown 语义。用 `text` 围栏可以在顶层展示 HTML 源码。普通 Markdown 继续原生排版，混排保留标题、列表、表格和引用式链接。可预览围栏使用独立网页加载 HTML 和 CSS，脚本和外部资源遵循现有权限。原文和消息版本保持原存档值。

## 多行 HTML 与内嵌网页启动（2026-12-01）

识别独立完整 HTML 围栏时忽略围栏前后纯注释。关闭 Markdown 时，列表和引用内的多行真实 HTML 使用 Marked 去前缀后的区间映射到原文。只有可核对的标签区间进入渲染，代码与普通文字仍原样，映射不确定时保留整块原文。

消息初始化覆盖顶层文档和受管 srcdoc 子文档。内嵌文档的失败记录同时绑定实际子文档和原生文档代次。父层检查当前可见的受管子文档，明确失败时沿用 `messageRenderFailed` 及原文重试入口。正常慢加载仍等待实际内容和测高。

## HTML 分类与失败回执（2026-11-30）

顶层 HTML 文档直接交给 WebKit 的 HTML 解析器。其余候选先用随包 Marked 识别真实标签及 Markdown 代码边界。原生分类器失败时，将候选交给 WebKit 再解析。独立 HTML 预览按原有条件解包，关闭 Markdown 后继续按块级语法保护其余代码边界。非模型消息经显示正则取得脚本资格时，仍须确认转换结果为 HTML。

候选标签覆盖 `ins`、`del`、`slot`、`search` 等 HTML 元素及更多合法的自定义标签。Marked 的原始 HTML 节点会跳过注释及属性值中的标签文字。完整文档的宿主元数据及样式写入实际的头部，即使作者省略 `<head>` 也先于正文初始化。

混排转换或渲染初始化抛错时，主文档通过内部 `messageRenderFailed` 回执进入原生可选原文与重试界面。主导航已完成但缺少当前文档的内置渲染入口时，也进入同一回退。`html` 或 `body` 自身有实际尺寸和绘制内容时可参与就绪判定。真实渲染与测高才确认就绪、读回执与网页缓存资格。归档后仍在等待 HTML 时，流式文字层提供等待状态和重试按钮，原有成品交接继续等待测高。

## 关闭 Markdown 时的代码边界（2026-11-30）

HTML 混排在关闭 Markdown 时仍使用块级解析结果识别真实标签。列表或引用内的围栏及缩进代码保持原文，包括结束围栏比起始围栏长的写法。遇到无法精确对应原文位置的嵌套块时保留整块原文。独立顶层 HTML 预览继续受对应渲染开关控制。

## Markdown 嵌套结构与代码高亮（2026-11-27 当前）

`MessageHTMLContent` 对含候选标签的混排消息使用随包 Marked lexer。列表、引用、多重围栏、缩进代码和行内代码均按 Markdown 节点识别。纯 Markdown 使用原生块级排版，真实 HTML 混排使用 WebKit 的同一 Markdown 解析器。具体预览条件见[当前边界](#markdown-与-html-预览的边界2026-12-01)。

原生沿用等宽字体、折行、选择和复制。原生与 WebKit 均用随包 highlight.js 处理已知语言标签和 8 KiB 以内的无语言代码块。未知语言、大段代码或检测无匹配时保留源码。高亮适配深浅色，仅处理文本。流式增量继续显示实时文本，归档后才应用完整格式。依据 [CommonMark 围栏规则](https://spec.commonmark.org/0.31.2/#fenced-code-blocks)、[Marked lexer](https://marked.js.org/using_pro#lexer)及 [highlight.js Core API](https://highlightjs.readthedocs.io/en/latest/api.html)。

## Markdown 与行内 HTML 混排（2026-11-22）

启用 Markdown 时，能被原生行内 HTML 解析器接受的混排内容也会检查结构。标题（含 Setext 下划线标题）、引用等语法经 Foundation 识别后继续走既有混排 Markdown 通道。纯行内 HTML 继续使用原生快路径，完整 HTML 文档、非 HTML 代码围栏和关闭 Markdown 的内容沿用原策略。修复集中于消息分类，保留 WebKit 布局、原生表格和流式正文渲染。新增混排、纯行内 HTML 和关闭 Markdown 的回归用例，只编译用例，视觉效果留待实际验收。依据 [CommonMark 块级和行内规则](https://spec.commonmark.org/0.31.2/#blocks-and-inlines)。

## 大型 HTML 的原生准备（2026-11-09）

`MessagePresentationCache` 已确定交由 WebKit 展示的 HTML 不再构造和染色未使用的原生 AttributedString；纯文字、原生 inline HTML 和关闭 HTML 后的源码显示仍走各自原生路径。显示正则已确认 HTML 时复用识别结果，避免再次全文扫描。缓存键继续包含渲染策略，切换设置会重新生成投影。

## 消息与开场白 HTML

`MessageHTMLContent` 统一 Marked 顶层预览选择，原生分类和 WebKit 共享该规则。合格的独立 HTML 围栏直接解包，合格的混排预览通过 `srcdoc` 加载。具体条件见[现行预览边界](#markdown-与-html-预览的边界2026-12-01)。运行与资源使用聊天当前设置。

首条开场白和普通回复共用显示正则、HTML 判定和渲染路径。完整 HTML 文档、独立 HTML/HTM 围栏与纯片段通过 WebKit 的 `loadHTMLString` 解析，保留 head/body、样式与解析期脚本。Markdown 混排先用 bundled marked 转换，HTML 围栏与转换后的文档通过真实 `srcdoc` 子文档解析，不使用 `innerHTML` 后重建脚本的方式。

页面初始化兼容 document.readyState、DOMContentLoaded 和 didFinish 恢复调用，启动幂等；桥接 ready 或扩展事件失败不能阻塞显示。WebView 重新绑定会话/消息上下文时重新订阅并重载，文档标识隔离过期回调。同轮版本切换额外验证 messageVariantID，排队的消息变量写入同时携带消息与版本 UUID，避免旧页面或旧快照写入新版本。高度通过布局/DOM/资源变化更新，嵌套文档向父级回传尺寸。默认文字与链接使用系统颜色，作者 HTML/CSS 继续生效。

关闭脚本仍保留静态 HTML/CSS 显示；运行脚本和外部资源分别受原生开关及页面策略控制。开场白切换创建新的消息身份，避免重用旧消息的运行上下文。

## HTML/JS 按需区域滚动与就绪恢复（2026-10-30 当前）

`ChatTranscriptTextScrollBoundary` 只管理原生只读文字及包装层，发现和命中祖先补查均在 WebKit/原生编辑器边界停止；普通文字纵拖仍交给聊天列表，保留选字、复制和原生横表。

消息网页使用 `Views/MessageHTMLWebView.swift`。WebKit 根 scroll/pan 保持启用，其自有轴仲裁器只检查实际命中的公开 UIScrollView 祖先：可沿本次拖动方向消费滚动的内层区域继续使用浏览器滚动；无内层范围、内容太短或已到该方向边缘时，内层 pan 失败并由外层列表接收。横纵独立判断，不替换系统手势 delegate，不取消作者触摸，不在每次 layout 扫描全树。它不依赖 WebKit 私有类名；真实 DOM/控件在系统中的命中和拖动行为由人工检查。

默认网页根部不单独移动。作者在顶层 html/body 明确设置 overflow 且实际形成可滚动布局时，桥接按文档身份和当前测量代次报告内部 `messageRootScroll` 横/纵许可，原生分别允许对应轴；该报告不是对外 Helper API。文档失效重置许可，过期报告不能回填。固定高度或裁剪面板按可见盒测高，只有未裁剪的溢出参与外层高度，不再把内层全部 scrollHeight 扩为整条消息。作者 height/overflow 源码保持，不将普通文字或整块混排消息改成独立滚动容器。

ready 仍使用实际内容、子页和测量代次确认。受管子页只有在真实 window load 已结束、受管后代已就绪/为空且自身没有可视输出时，才报告带 documentID 与 document 实例的空文档状态，防止 style/script/隐藏依赖片段永久阻塞可视父内容。父内容检测忽略空 iframe 及其无绘制包装盒，顶层不能靠空占位提前 ready；空子页继续观察，迟到真实 DOM 仍走正常测高/ready。双帧检查的 finally 清除本次 latch，布局检查异常可由既有 load/DOM/resize 事件重试，不增加常驻轮询。

引用染色先探测可能的引号字符，无候选时不执行逐文字节点样式查询；有引号时保持原跨节点范围和作者颜色优先规则。保留各作者 frame 的库与 realm、正常渲染、超时恢复和已加载文档复用，不因滚动重载或重跑作者脚本。

## HTML 高度与历史阅读

2026-10-19：原生测量上下文增加递增代次，`height` / `contentReady` 同时验证文档与代次；宽度/主题变化取消旧排队测量并请求当前布局确认。非滑动时的多个 WebKit 回包也在同一主线程周期合并，保留同 owner/布局键已收到的 ready 确认。所有原生消息内容的实际行高变化均触发一次布局协调，等待表布局完成后恢复阅读锚。

消息根 WebView 默认随原生列表定位并关闭捏合；当前 HTML/JS 区域仲裁只按真实可消费范围放行内层滚动，作者明确根 overflow 则按文档与代次分别许可横纵轴（见顶部当前契约）。`messageFocus` 仅报告真实 HTML 编辑控件的矩形，坐标包含同源 iframe、visual viewport 与布局代次；外层列表按真实可见区做必要的最小移动，键盘高度不写死。手动拖动或显式工具暂停此轮焦点自动定位，失焦或新聚焦后才恢复，避免与历史阅读抢位置。跨域 iframe 内部编辑控件无法读取，仍属兼容边界。

`HelperMessageView` 不再在每次单元格重建时无条件回到 100pt。会话内 `ChatTranscriptLayoutContext` 保存最多 128 项、8 MiB 的已确认测量，键包含会话/消息/版本、实际渲染源码、主题、系统字号/颜色、脚本/外部资源策略及列表宽度/窗口高度。相同布局沿用已排版高度；不同尺寸的旧测量仅作临时估值，收到当前文档 ready 后才确认新键。缓存不保存 WebView 或阻止真实内容收起，切换会话/释放列表时清理。

每个消息实例独立持有初始高度，缓存写入本身不更新显示。拖动和惯性期间按消息仅保留最新待提交测量，滚动结束后无动画应用；实例消失只取消自己排队的更新，不删除可复用高度。显式工具中断当前滚动后可立即提交并跳转。原生列表在已知 HTML 改高前保护用户确认的消息 UUID 与行内偏移，真实单元格高度改变后恢复该锚；被动布局和系统临时钳制偏移不能覆盖它。仅按住尚未拖动时也不采集被动补偿后的偏移，普通点按不必等待滚动结束回调。

JS 的内容 ready 在两帧布局后先同步测量，等待原生接收高度，再通知 ready；嵌套消息文档先设置实际 iframe 高度并通知父文档重测。原生 ready 即使高度与种子相同也写入确认缓存；若高度尚在滑动队列中，取消文档超时看护但延后对外 ready，实际提交后才允许归档气泡交接。尺寸/主题身份变化会在两帧后递归刷新受管子文档并强制确认当前测量，同高也能确认新键，不把旧宽度的测量直接认作新布局。重载、释放和过期文档回调仍按 documentID 隔离，不增加布局轮询，也不改变作者的脚本、表单或折叠行为。

失败切换为可选原文也会预先通知列表保护阅读锚。外部图片、字体和作者脚本仍可在 ready 后改变布局，由后续测高处理；不等待所有外部资源、不永久锁定最大高度。

## 消息 HTML 的加载、失败与恢复（2026-11-07 当前）

慢加载会结束整页首屏遮罩并呈现仍在加载的消息列表，允许查看其他消息和手动重试；该动作只放开进入界面，不伪造消息 ready，也不提前完成流式成品交接。数据模型的纯值解析/存档编码显式去除 UI actor 隔离，存档字段与迁移规则保持。

展开期缓存继续持有同一消息文档，普通滚动、cell 交接、窗口尺寸变化不重新初始化作者页面。实际源码、版本或渲染策略失效以及用户明确点击重新加载才开始新的消息文档。

`HelperBrowserView.Coordinator` 的 15 秒（桥已 ready）/45 秒（仍解析或 WebKit 加载）观察期限只报告“仍在加载”，保留真实 WebView/DOM 和原测高/ready 流程，不按时间推定失败、不显示失败原文、不提前确认 ready。主导航或内置混排解析明确失败时进入原生可读回退。迟到的真实 ready 仍须按文档、attachment 和测量代次确认后恢复。

消息的 WebKit 内容进程退出时停止订阅并显示原生可读回退，不自动重载消息，也不再往 WebKit 填入整份转义源码重建降级页。用户明确点击“重新加载 HTML”才释放该缓存文档并重新执行；源/版本/策略真实变更继续正常失效。此策略避免进程退出后多个长消息自动同时重新加载；不能据静态代码断定所有进程退出均由内存造成。独立脚本窗口的恢复流程不变。

显示资格由[消息展开窗口](#模型回复自动展开2026-10-28-当前)管理。滑动冲突处理见[区域滚动](#htmljs-按需区域滚动与就绪恢复2026-10-30-当前)。

## HTML 与资源加载恢复（2026-10-25）

消息 HTML 的就绪包含解析、作者初始化、受管子页和实际尺寸。慢加载期间保留 WebView 与非零视口，可见子页参与父文档的等待，作者隐藏的片段在显示后由尺寸和 DOM 观察处理。实际失败提供可读原文，迟到的有效就绪回执仍能恢复当前页面。

消息兜底提供“重新加载 HTML”，仅重置所属会话/消息/版本的文档与测量所有者；旧加载回调不能作用于新实例。悬浮窗等待/出错时提供“重新加载”，先刷新已经适配的设置与写队列，保存失败保留页面。新文档清理所属来源旧诊断，真实运行和保存错误不会因为部分 DOM 可见就被清掉。悬浮窗等待提示延后至 12 秒，提示不停止作者页面继续初始化。

资源 Element 的真实 `load/error` 与脚本异常分开：独立只读观察器按 frame+元素身份合批报告在途、完成、失败、长等待和清理，PerformanceObserver 补充已结束资源记录；同 URL/initiator 与 DOM 优先去重。约 15 秒长等待允许后续完成恢复，移除或 frame 退出发送 cleared；状态数量和 UI 更新均有界，具体参数见资源契约。资源提示不阻断就绪，不将普通 DOM/HTTP 诊断写为作者异常；替代 CDN 若为其他元素，不凭猜测认定等价。真实 JS Error 和未处理 Promise 拒绝继续独立报告。

## 展开期显示与实时数据分层（2026-10-28 当前）

自动最新 N 模型（默认 2）与手动历史具有明确展开生命周期：未展开时不构建消息网页或排版富文本，完成后保留视觉投影与文档，普通滚动/变量更新/追加聊天不重复跑正则、Markdown或作者初始化。移出自动范围且未手动选中的模型释放并折叠；手动历史保留至离页，重进恢复仅自动 N；用户/系统仍完整。

显示投影初次捕获 depth/lastmessageid，后续实时数据变化通过 Helper 数据/事件同步，不能通过改显示源来重跑页面。实际原文、版本、正则配置/开关、身份宏、主题或 HTML策略改变仍重新验证。缓存强持有活跃投影，不因全局 NSCache 逐出而丢失；小字段 hash 仅降低成本，相等仍比较完整来源和主题。旧原生宿主在撤权后不允许创建未缓存替代页。

聊天来源由可见/生成 owner 自动执行已启用且资源许可满足的脚本，原生窗口仅在显式入口呈现；独立预设库仍按显式入口启动。显式按钮租约只装载本来源，仍等真实宿主/模块/处理器，再单次执行并保存；普通发送的非阻塞来源启动另见本文自动处理契约。资源许可等待不算加载超时、不自动授权。窗口自动入口只认可当前角色的窗口能力，没有则收藏；真实可见窗口/dialog/定位证据优先，随后是可见窗口动作、普通前端与后台库，普通 body 不算窗口。首次选择与发现重选共用顺序，用户手选或已有有效呈现后不抢选，手动工具/管理入口保留。窗口内执行目录只列当前文档实际装载模块，完整脚本数据目录不受裁剪。

## 模型回复自动展开（2026-10-28 当前）

[消息窗口设置与计数](CHAT_PAGE_IMPLEMENTATION.md#进入聊天分页与滚动)决定自动展开资格。

折叠模型条目的图标、展开文字、收藏与描边跟随 theme.accent；底色基于实际 assistantBubbleColor 或系统角色气泡混合轻量主题色，适配深浅色与增强对比度。折叠正文仍不做正则/Markdown/HTML 准备。

## 对话条目加载一致性（2026-10-28）

设置及默认最新 2 条、既有计数/存档不变。首屏的准备正文和等待身份必须来自 `EntryState` 持有的同一份预算内归档快照；不得一边等待旧内容、一边从实时 archive 取新正文挂载，避免新 ready 被丢弃后永久等待。候选集合与实际展开资格一致，生成行沿用实时放行。

资格/宽度/就绪在 GeometryReader 外显式观察并生成轻量行输入，历史展开触发新快照；返回页在 activate 后计算准备集合，变化回调不消费隐藏时捕获的空集合。原生和 HTML 的就绪身份同时包含原文、回复版本及显示/策略身份，不因不同原文具有相同正则输出而漏回执。仅回收或重新绑定对应文档所有者，完整会话和脚本读取不变。

## 消息完整渲染与显示折叠（当前）

- `ChatMessageExpansionWindow` 分别接收模型顺序 UUID 和非模型 UUID。新生成在 preparing 阶段立即占用一个名额，旧消息随即收起；重新生成沿用原消息 UUID，占一个名额并撤销旧版本网页。归档后继续使用同一行身份和原有成品 ready 交接，不因流式完成再次展开旧消息。
- `ChatMessageExpansionSession` 是页面内唯一展开状态源，显示单元格与 `ChatMessageDocumentCache` 共用。手动展开不写入 AppState、message extra 或磁盘；手动历史模型集合追加，不能替换自动最新 N，跨生成保持；离页清空手动记录，重进按设置自动展开最新 N 条模型，非模型始终完整。
- 收起是纯显示操作，不修改原文、版本、变量、`helperHidden` 或消息顺序。模型上下文、正则 source/display/prompt 阶段、世界书扫描、脚本的全量消息读取、搜索、复制和导出继续走完整会话；它与脚本接口的隐藏消息操作无关。
- 收起释放该消息文档；离页先撤销展示/原生调用资格，再将合格 ready 文档转存，未完成或失败文档释放。重新进入按聊天、页面代次、内容/版本/策略和缓存租约认领，旧宿主不能回填、抢绑或清理新布局。仍展开的交互页可跨单元格复用，缓存不会反过来强制展开旧回复。设置、来源或版本变化继续使旧缓存失效。
- 所有模型回复（包括无角色聊天）按[现行预览边界](#markdown-与-html-预览的边界2026-12-01)识别完整 HTML、独立预览及混排内容。纯 Markdown 继续原生块级排版。网页和原生分类共用 `MessageRenderingPolicy`，运行环境、HTML、脚本和外部资源各按现有开关生效。

原生引号颜色现在只修改匹配范围与原始 AttributedString run 的交集，修复一个 run 覆盖整段文字导致整段变色的问题。支持成对 ASCII 单双引号、全角 ＂/＇、“”、‘’、「」、『』，可跨行；ASCII 单引号避开常见英文缩写。未闭合引号不染余文，代码或作者显式颜色优先。纯 inline `<q>` 继续保留语义；复杂 HTML/Markdown 的 q 与引用色由真实 WebKit 主题变量处理，不改写作者 DOM。

旧档的 `renderDepth` 和 `runMessageScripts` 只用于兼容解码。折叠行按动作需要读取完整内容。

## 滑动期间保持完整展开（当前）

- 滑动、离屏、单元格复用和测高不改变展开资格。
- 移交宿主时保留原视口，在实际入窗布局后才设置新尺寸；移出窗口先暂停尺寸提交，旧宿主或临时布局的回包不得写入高度。
- `ChatMessageViewportState` 区分完整尺寸与挂载状态。网页保留最后确认高度，重新出现时优先同步采用该高度；浏览器视口也按该高度布局，不跟随单元格临时占位高度，不依赖历史测量缓存是否被逐出或源码是否超过8MiB缓存预算。重挂载使用新测量代次隔离旧回包，然后在有效视口确认；不会重载 HTML 或重跑作者脚本。作者真正修改 DOM 或点击页面自身折叠控件产生的正常尺寸变化继续生效，不采用最大高度锁定。
- 加载中的消息离屏不因等待后台布局而被误判失败，回到有效宿主后继续确认。原生 Markdown 已加载图片也按本次展开消息/版本保留，复用时直接显示已加载图片，避免图片短暂退回文字占位造成行高收缩；不同版本不串用，消息折叠或退出页面时清理对应资源。
- 原文、消息版本、变量、模型上下文、正则与 Helper 读取继续使用完整会话，展开状态不写入持久数据。普通历史高度缓存仍有界，打开的网页/图片只按当前展开资格保留。

## 进入聊天的完整加载与网页保持（当前）

- 准备行使用与正式列表相同的消息组件和实际内容宽度。准备范围见[聊天页面](CHAT_PAGE_IMPLEMENTATION.md#进入聊天分页与滚动)。
- 页面持有 `ChatTranscriptLayoutContext`，准备和列表共用同一网页及已确认高度。`ChatMessageDocumentCache` 从网页创建起持续强持有，取用不移出，适用于交互网页和关闭脚本的静态 HTML；加载完成后按展开资格保留 DOM、输入、脚本状态与测量；收起释放，离页将合格 ready 文档转入有界前台缓存。旧滚动宿主移除时清除其手势状态并提交待处理高度，不让已完成网页一直等待旧宿主的拖动结束。明确修改正文/版本、HTML或脚本/资源策略、实际显示源码变化，以及 WebKit 进程退出仍按既有失效/恢复契约处理。
- `HelperMessageBrowserView` 给每个单元格独立的原生容器，使用挂载身份转交唯一网页。迟到卸载只清理自身容器，不能拔走已移交页面或清空新宿主回调。列表控制器销毁也不销毁页面所有者的准备结果。
- WebKit `ready` 后才下发当前测量代次，避免在空白导航上丢失刷新。宿主换手或滚动回来后先沿用已确认高度和就绪/失败状态，再于实际布局下确认尺寸，以新代次隔离旧宿主回包，不重载作者页面。看护按初始化/导航阶段采用可恢复软兜底，离屏时不误报；保留活文档接收迟到 ready，只有用户明确重载才重跑作者代码。
- 进入准备按消息 UUID、版本和原文确认，丢弃旧内容的迟到就绪；准备中删除或替换消息会更新等待集合。最新 N 条计算、历史按需展开、离页清除手动记录由消息展开状态管理。折叠仍只属于显示，不裁剪上下文、正则、脚本快照或导出。

## 聊天脚本自动处理与可见性（2026-11-10 当前）

正常聊天即持有启用来源的后台运行文档，生成操作保留独立租约至归档事件与写入完成；脚本按钮不再是启动处理器的唯一入口。来源窗口复用同一执行所有者，后台作者 UI 不呈现。原聊天来源目录、脚本变量准入和默认数据由每桥独立 RuntimeScriptProjectionCache 按 conversation.character 投影，切换选中的其他聊天不更换旧会话后台身份；显式按钮/窗口启动仍严格验证当前选中上下文，预设切换校验保持。生成入口同步只登记租约并捕获原聊天来源，WebKit/大快照准备放入独立 Task；取得来源文档后先同步快照，已就绪并注册的监听器及写入按真实结果等待，不以所有模块/jQuery 异步 ready 阻塞发送。未就绪 frame 以消息 UUID/版本保存最多 200 条生命周期，同轮累计 stream 合并，注册/ready 后串行补投；startup 完成前保留租约。初始化错误只去重记录来源日志，当前监听器/写入错误 flush 后消费，不污染下次发送。

页面展示与缓存认领受聊天及页面代次约束。准备行、慢加载放行与失败原文不提供真实 ready。列表只用真实可见消息、当前版本/原文与 ready 交集发送读回执；缓存与未读圆点分别表示实际保留数据和未读助手回复。详见 [缓存](CHAT_SESSION_CACHE.md)及[聊天状态](CHAT_COMPATIBILITY.md)。

## 同来源脚本的单选窗口（2026-11-08 当前）

`ScriptRuntimePage` 继续区分执行集合与呈现集合：执行当前来源的全部启用配套模块，但 `TavernScriptOverlay.presentationIDs()` 只接受原生选中的脚本 ID。移除旧的“同来源即全量显示”扩权，iframe clip、父文档节点 suppress、几何/命中及 Popup 均受同一单选集合约束。来源归属、真实窗口发现和候选目录不裁剪，因此配套设置界面仍可从左侧菜单切换；同来源切换不重建文档或丢弃作者控件状态。

`ScriptRuntimePage.runtimeError` 只取当前脚本错误及当前来源的宿主错误，不把其他配套脚本错误回退显示到当前页。完整错误字典和日志保留，切到出错脚本仍显示其错误；来源未知的加载/进程错误不隐藏。真实资源进度保留依赖请求、失败和长等待，未扩大网络、Helper、私有模块或跨域权限。

日志归属与 UI 归属分离：`report` 用 `requestOwned` 显式发送已验证的回调登记身份或 frame 固有身份；顶层全局异常使用原始 stack/filename 匹配当前连接脚本的稳定 sourceURL 或唯一登记模块来源，不能证明时传 null 归宿主。`emitLocal` 在 await 前捕获登记来源，并在拒绝后保留它。`currentOwner/documentOwner` 的普通 UI 行为不改；未知/不支持模块仍报告真实错误，不伪造成功、版本或接口。

诊断只保留结构与散列。部分辅助资源仍依赖未实现的上游模块并保留真实错误，未知来源错误可能继续出现在宿主页，不能以主窗可用宣称全部扩展兼容。

## 脚本依赖与嵌套前端（2026-11-07 当前）

允许脚本的 WebKit 文档在作者代码前加载 Vue 3.5.44 官方 `vue.global.prod.js`，包含模板编译器，提供真实 `Vue` 全局对象。它与其他随包库一起由 `HelperBrowserView.scriptLibraries` 注入主文档及子文档；脚本关闭时不注入，不改变远程资源许可或原生桥来源校验。固定官方 npm 包经过完整性校验，原文件与独立 MIT 全文随包保留；不内置作者的框架、模板或页面。参见 [Vue 官方全局构建说明](https://vuejs.org/guide/quick-start.html#using-the-global-build)。

`getLorebookSettings()` 返回原生设置及待保存补丁的克隆普通对象，缺失属性为 undefined，兼容通用克隆、Lodash merge/isEqual、Promise 和 JSON 探测。修改快照本身不写盘，显式 `setLorebookSettings()` 仍拒绝未知字段、非法类型及范围；本节取代下文旧的“读取未知字段报错”说明，不扩大原生世界书检索算法支持范围。

可信作者前端在 `document.open/write` 前可能已挂载自有 Helper 包装函数。重建文档的启动注入使用当前 WebView 的 WeakSet 记录原生函数身份：复制的原生函数更新为子文档自己的上下文，作者明确替换的函数保留。仅限有真实脚本来源的嵌套前端，顶层宿主、受管脚本模块及消息上下文保持原生初始化规则；`TavernHelper` 命名空间仍提供原生实现。跨域页面不因此获得桥权限，未新增轮询、私有宿主 DOM 或作者资源特判。

可见脚本窗口通过 `ScriptOverlayWebView.setScriptWindowPresentation` 启用原生 WebKit 滚动，使嵌套 CSS overflow 面板能接收触摸拖动；退出可见呈现则恢复后台宿主禁滚。状态校正在呈现身份未改变的重复绑定中也执行。布局、滚动范围与按钮状态继续由作者的真实 DOM/CSS 决定，不改写或缩放其页面，不对特定内容添加高度/滚动特判。

虚拟文档宿主没有 ST Web 服务器。`TavernResourceNetworking.js` 对该 origin 的非代理 fetch 请求立即以 TypeError 拒绝，使服务端能力探测能执行作者自己的 catch/回退，而非等待不存在的主机；使用真实 Request 保持参数校验和预先取消的 signal 原因。显式 `/proxy/<HTTP(S) URL>` 的原生传输、真实外部 URL 的浏览器传输及资源许可不变；未实现端点不返回虚构版本或成功数据。

来源监听器在同源作者 iframe 的 load 回调前后记录 Document、documentElement 及 src/srcdoc。只有回调自身同步替换了文档，后续同一替换文档的原生 load 才会跳过该初始化器；同步重入也受限。这样慢资源完成后不会再次 document.open/write 清除动态控件。普通监听器、真正导航产生的新文档/根、地址属性变化、作者显式 dispatchEvent 和受管模块初始化均保留，不匹配资源 URL、名称或页面选择器。监听器移除、once、AbortSignal 和来源释放仍沿既有生命周期。

App 保留自有 Helper 版本身份。外部库可能显示最低版本提示，外部字体和媒体受网络可用性影响。

## 通用依赖与宿主数据（2026-10-27 当前）

脚本文档在作者代码前加载正版 Zod 4.4.3 和 yaml 2.9.1，提供完整 `z` 与 `YAML`，与既有 jQuery/Lodash 一同由可信同源子 frame 复用顶层对象。下载作者指定的 MVU、schema 或其他远端模块仍遵守已有外部资源许可；随包基础库不表示随包安装了这些作者扩展。

`TavernScriptHost.js` 仅在实际脚本运行面建立隐藏只读 `#tavern_helper div[data-script-id]` 目录，按本父文档实际装载模块的身份和顺序更新，启用但未打开的其他来源不冒充运行实例，内容不变不重写 DOM；其本身不执行脚本或增加实例。`#extensions_settings2` 是作者真实控件的本地挂载区，随文档释放；不提供整套 ST 设置页或任意私有 DOM。此窄宿主契约允许通用单例选择与真实设置面板创建，不识别特定扩展或资源名称。

`TavernHostData.js` 为 `SillyTavern` 和 `getContext()` 提供当前角色 `getCharacterCardFields`、只读 `loadWorldInfo`、`getCurrentLocale`，并统一 characters/characterId/chatCompletionSettings 别名。角色目录只在显式读取当前卡 data 时克隆全文；其他角色全文和群聊不伪造。世界书返回原格式 entries 字典并保留未知字段，叠加真实条目启用/模式覆盖，缺失返回 null；不增加写入世界书、工具调用、请求头或私有请求钩子。提示阶段 EJS、变量宏及边界见 [模板契约](PROMPT_TEMPLATES.md)。

## 角色脚本按钮与浮窗

2026-10-19：浮窗命中区绑定原生布局代次，旧视口回包不再按新 bounds 拉伸。JS 将 iframe 的边框/缩放/偏移换算到主文档，原生按 visual viewport 的平移与比例还原；滚动面板的空白区域也接收滚动，原生输入和已呈现 sheet 不被全窗口长按手势夺取。取消每层输入几何更新时重复派发子 iframe resize，保留事件驱动的局部重测。

`AppStore.composerScriptActions` 从本次聊天的可运行脚本目录读取静态和动态按钮。角色卡操作排在前面，来自全局设置、当前预设和已启用插件的 Helper 脚本保留来源顺序。每个操作按来源限定的脚本 ID 和按钮名定位，不同脚本的同名操作各自派发。脚本管理列表和悬浮窗快捷工具仍按各自的来源规则筛选。

`ChatScriptActionBar` 位于输入框上方。前两个操作直接并排显示，只有一个时占满宽度。第三项起放入右侧「更多」系统弹出菜单，保留脚本来源和操作顺序。打开菜单时输入栏高度不变。常显操作和「更多」与顶部正则、脚本、世界书共用 `chatCapsuleControls()`，由系统提供浅色与暗色外观的胶囊背景。MVU 的两个常用操作见[回复归档与输入框操作](MVU_VARIABLES.md#回复归档与输入框操作)。

聊天脚本读取的 `SillyTavern.getContext().chatId` 与 `getCurrentChatId()` 使用相同的聊天 UUID，单人会话的 `groupId` 为 `null`。输入框布局可能早于 WebKit 创建 `document.body`，此时只保存最新脚本目录。正文节点就绪后依次挂载 iframe，挂载成功才登记，断开的 frame 在下一次同步重建。

单个透明 WKWebView 为每个脚本提供全尺寸 iframe；脚本在自身 body 或 parent.document.body 创建的真实 DOM 可显示状态栏和交互控件。`Resources/TavernScriptOverlay.js` 分离可见区域和交互区域，以变化观察、24ms 合批及有界矩形列表上报；原生 ScriptOverlayWebView 只在交互区域命中，空白与只读状态文字不挡聊天手势。iframe 按绘制区域裁剪，避免透明全屏 iframe 互相遮挡。视口/键盘变化触发布局更新，停用、切换会话、删除与页面释放会清除观察者、候选、按钮与命中区域。

## 工具栏悬浮窗与预设独立环境（当前）

当前 `ScriptFloatingWindowButton` 打开共享 `ScriptRuntimePage`，与脚本管理的“打开运行界面”一致，默认选择角色卡来源并可切换预设来源。前台和后台复用 `tp-overlay-open` 打开机制。原生 ready 前保留指定脚本请求，实际文档就绪后串行投递；JS 按来源/token 等待异步模块、监听或 DOM 创建，再完成打开。若只有明确窗口打开动作，使用与原生筛选同一 `ScriptFloatingWindowAction` 名称规则，等待模块完成和对应 listener 注册，每次请求最多派发一次；不点击删除、发送、清空等其他动作，也不等待作者的 Popup 关闭 Promise。停用、源码替换、离页清理等待请求。

2026-10-21：修复作者经 `parent.document` 创建浮窗后丢失脚本来源的问题。DOM realm 之外，运行层以独立弱引用元数据记录创建、插入、片段、innerHTML、明确同步调用来源、模块 sourceURL 和 currentScript；作者函数注册的父文档事件/计时器保留来源，once、AbortSignal、移除监听和停用释放对应记录。父 Popup 接收 HTML 字符串时复用同一调用来源。原生透明输入锚点自身仍不参与绘制，作者加在锚点下的真实控件可显示和命中。

文档就绪后重新同步 `ScriptOverlayWebView.interactionLayoutRevision` 并触发一次重测，Popup 打开后的 DOM/open 变化继续更新 iframe 裁剪与命中，不扩大整页拦截或持续轮询。动态报告仍按 runtime/document/script ID 保存临时发现集合，文档释放清理；混合后台的父文档窗口必须确认归属，前台单来源文档使用前述来源兜底。隐藏且仍挂载的窗口可恢复，作者已删除的自定义 DOM 不通过克隆伪造恢复。

`PresetScriptOverlay` 与聊天使用同一 WebKit 文档持有和原生弹窗通道，但 `HelperRuntimeContext.presetID` 和快照 session key 独立。无需新建聊天；快照提供当前预设、其脚本、动态按钮、主题和精确全局/预设/脚本/extension 变量。消息、角色、输入框及生成能力明确不可用，切换预设立即使旧调用失效。预设环境不监听原生 composer，也不向当前选中聊天发送写入。手动脚本与聊天宿主沿用既有生命周期规则。

原版接口适配以固定 [SillyTavern popup.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/popup.js) 与 [st-context.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/st-context.js) 为依据：`SillyTavern.getContext()` 提供 `Popup`、`callGenericPopup`、`POPUP_TYPE`、`POPUP_RESULT`。本地模块映射覆盖 `/scripts/popup.js`、`/scripts/st-context.js`、`/script.js` 的已实现导出；不改写任意远程导入或私有宿主模块。`TavernPopup.js` 实现 TEXT/CONFIRM/INPUT/DISPLAY、Promise 与关闭结果、原 DOM/jQuery 节点、生命周期回调、自定义按钮，以及 customInputs 的 checkbox/text/textarea/number。自定义控件保留真实编辑状态，并在 onClosing 前生成 `inputResults:Map`；支持 disabled、autofocus、rows 和数字边界。CROP、双 Escape 强制关闭和未知选项明确报错。

脚本桥提供 `getScriptId/getScriptButtons/getButtonEvent/eventOn` 与按钮增改、变量作用域等接口。宿主内置 jQuery/Popup/桥接层；作者卡片脚本为导入资产，作者远程加载的库仍属于其外部依赖。

2026-10-21：补齐旧版 `callPopup`，依据同一固定 [script.js 实现与按钮返回值](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/script.js#L8356)。仅接受显式 text/char_not_selected/confirm/new_chat/input 类型；非输入确认返回 true，取消返回 false，输入确认返回字符串并保留空串。通过 context 和 `/script.js` 导出；原版 `/scripts/popup.js` 不增加此旧符号。继续复用原 DOM 和来源化 Popup，不模拟整套旧版 dialogue_popup 页面或隐式全局 type 状态；其他类型明确报错。

## 原生脚本弹窗、页面保持与外部许可（当前）

消息 Markdown/HTML 混排可包含多层 `about:srcdoc`。原导航保护把内层首次加载也当作自身跳转取消，造成脚本生成页面空白；现在明确允许受管子文档初始化，根文档后续替换和表单默认导航仍受保护。`/setinput` 仅写独立 composer；填字、焦点、键盘和外部许可变化不成为网页缓存失效条件。作者主动删除 DOM 或消息原文/版本变化不属于此保留范围。

内嵌 HTML 就绪按实际子文档逐层汇报：每个受管 iframe 校验当前 document 对象及原生 documentID，父层等待可见子层真实 ready，先提交当前高度再交接原生占位。只有脚本、样式或输入代理的空 body 不能宣称加载完成，后续 DOM/尺寸变化会重新尝试；真实原生失败回退保持，慢加载不按时限伪造失败或 ready。作者脚本通过 srcdoc 原生解析执行，保留 DOMContentLoaded 生命周期，不使用缩放隐藏内容，也不靠调整固定 100px 初值代替后续测高。[HTML iframe 规范](https://html.spec.whatwg.org/multipage/iframe-embed-object.html) 是独立 srcdoc 文档解析的依据。

原生输入代理支持属性赋值、原生 textarea setter 后的 input/change、jQuery 事件和发送按钮，跨同源受管 iframe 按顺序刷新待写草稿后再发送。`/send 内容 | /trigger` 由共享 `HelperSlashPipeline` 解析：`/send` 只追加一条用户消息，`/trigger` 基于已有历史开始普通生成，`await=true` 等到生成结束；空输入的 context.generate 同样继续已有历史，不复制消息或覆盖上一条回复。引号/转义内的管道保留为文字，未知选项、闭包和群组目标明确报错。语义依据固定 [SillyTavern slash-commands.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/slash-commands.js)。完整 STscript 仍未实现。

角色卡接口身份补齐：作者通过 `parent.$` 插入的同源 srcdoc 前端，按受管 DOM 的创建归属继承脚本 ID，而不重新执行原脚本模块。父文档公开 Helper 调用在已有来源证据或隔离前台来源内解析脚本身份；监听器登记时捕获身份，脚本变量、按钮及共享库发布使用同一身份，避免前端可见却报“当前不是脚本环境”。原生侧继续验证脚本属于当前运行集合，消息/版本/预设 UUID、脚本总开关及 凭据隔离保留；不向任意跨域网页下发原生权限。

公开宿主模块集中在 `TavernHostModules.js`，映射 `/scripts/st-context.js`、`/scripts/extensions.js`、`/script.js`、`/scripts/slash-commands.js`、`/scripts/power-user.js`、`/scripts/openai.js` 的已实现导出；Popup 独立映射。模块绑定实际上下文、设置、变量保存、事件与原生生成，不伪造任意缺失函数。`TavernPocket.supports/getCapabilities` 可查询当前接口与运行面能力；未知模块/导出保留导入错误。`generate/generateRaw` 的 `should_stream` 使用真实网络流，按 generation_id 发送正文/思考的累计与增量事件，结束返回完整正文；不自动写聊天历史。工具调用、任意私有宿主模块及所有未来扩展未宣称兼容。

前台身份和来源从 document start 注入，ready 后自动投递来源化打开请求，兼容作者异步创建 DOM 或等待脚本按钮才打开窗口。受限动作词汇同时支持“设置”“配置”“状态栏”等及其装饰符号，不自动触发任意其他按钮。普通文档流的前端根、dialog 与定位浮窗均可被发现。原生 sheet 使用普通整页 WebKit 命中；选中 iframe 按实际可见区域裁剪，空的全屏 iframe 不盖住父文档开关和文本框，未选中 iframe 保持布局而只隐藏绘制/命中。表单默认导航及 javascript URL 字符串返回值受到页面保持保护，作者事件继续执行。页面提供加载/尚未显示窗口状态，并显示当前来源经过脱敏、限长的运行或保存错误；已绘制界面的错误放在底部，不替换作者控件。真实页面和设置/消息联动仍留人工检查。

## HTML 写入输入框后的页面保持（当前）

赋值表达式可能返回字符串，浏览器可以用该值替换当前文档。相关规则见 [MDN 对 javascript: URL 的说明](https://developer.mozilla.org/en-US/docs/Web/URI/Reference/Schemes/javascript#description)。

- 消息根文档每次原生加载仅允许一次初始化导航，ready 后明确关闭入口。之后脚本的 `location`、reload 和本地空白/数据导航不能替换当前消息；真正原文、版本或策略变化仍由原生重新加载并重置入口。Markdown 的受管 srcdoc 首次初始化允许，之后自身导航替换受保护，父文档创建或更新子文档继续有效，外链仍需符合外部许可。
- 消息及受管子文档取消表单默认导航但保留作者 submit 监听。`javascript:` 链接在正常作者 click 处理后执行原表达式并丢弃返回值，避免“赋值成功后字符串替换页面”；普通按钮、点击处理、输入与焦点事件不被全局吞掉。直接 `form.submit()` 仍由原生导航策略拦截。
- 原生输入 draft/focus 仍只更新独立 `ChatComposerState`，不修改消息原文、版本、展开集合或网页缓存。

人工检查范围：原生输入赋值（直接赋值、jQuery `.val().trigger('input')`、Pocket composer）、`javascript:` 赋值链接、表单按钮、同一 HTML 连续填入及键盘变化后仍能再次交互；真实角色卡的作者主动清空/关闭行为不等同于宿主文档导航。

## 原生输入锚点

`ChatComposerState` 仅由可见聊天的独立输入视图读写，保存当前会话 ID、草稿、焦点、发送状态和 window/global 几何；草稿持久策略由原生输入状态负责，不进入 HelperSnapshotSession，不因打字编码整段历史。浏览器 Coordinator 在允许脚本的聊天绑定页面订阅该轻量通道，将真实原生输入/表单/发送按钮矩形换算为 WebView CSS 坐标；24ms 合批、相同状态不发送，页面释放取消订阅与任务。

按 [SillyTavern 06bde939 的 public/index.html](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/index.html) 核对 `#form_sheld > #send_form > #nonQRFormItems` 以及 `#send_textarea/#leftSendForm/#rightSendForm/#send_but`。这些是脚本放置状态栏及定位原生输入的最小锚点；textarea 的 DOM value 与 jQuery.val 写入、input/change、focus/blur 和发送 click/submit 连接当前会话的原生输入。草稿写入 16ms 合批，发送排在待写草稿之后；原生打字回传 input，焦点离开回传 change。锚点自身透明、不进入 overlay 绘制/交互矩形、不拦原生输入和发送，作者添加的真实子控件仍可显示与点击。几何变化才派发 resize/布局事件，不按每次按键重测全部浮窗。

输入锚点存在于当前聊天的消息 WebView（含 srcdoc）、统一脚本 WebView 及受管理 iframe、绑定同一聊天的独立脚本页；原生输入轻量更新同步这些局部代理，支持脚本自己的 document 与 parent.document 查询。已关闭或切换的聊天保留不可用代理，写入/发送仍在原生侧拒绝，不会转发到另一个聊天。不模拟 `document.activeElement`、完整工具栏、附件或原版设置 DOM，不把脚本 CSS 改写当作修改原生输入布局。会话/文档身份校验及恢复期间的调用拒绝，避免旧脚本写入另一个聊天。

- Pocket 自有 `TavernPocket.composer.getState/setText/focus/send` 提供明确的原生异步输入契约。`SillyTavern.getContext().generate('normal',{})` 仅适配有文字草稿的普通原生生成，Promise 等待生成结束；quiet/regenerate/swipe/dryRun/非空 GenerateOptions 明确报错。`stopGeneration()` 在本机通过异步桥返回 Promise<boolean>（原版函数是同步 boolean，调用方需 await）；activate/deactivateSendButtons、完整工具栏、附件与完整 STScript 仍未实现。所有写入在原生侧验证当前会话及脚本开关，未把旧页写入路由到新聊天。

## 外部请求与导出

外部资源开关、授权撤销和缓存策略见[运行与资源](RUNTIME_RESOURCE_LOADING.md#外部资源的单一授权)。网页请求由以下两条路径处理。

外部资源分为浏览器原生加载和显式资源代理两条路径。普通 `<script>`、样式、图片、iframe、模块和 fetch 继续由 WebKit 加载并遵守其 CORS、混合内容和远端嵌入限制。作者明确使用虚拟宿主的 `fetch('/proxy/<绝对 HTTP(S) URL>')` 时，由 `TavernResourceNetworking.js` 识别该公开入口，经 `HelperBrowserView` 校验权限后交给独立的 `HelperResourceNetworking`。支持原始 URL 及整体 encodeURIComponent 的目标地址；其他主机的同名路径、任意失败请求、相对后端 API 均不自动改写。入口依据固定 [SillyTavern server-main.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/src/server-main.js) 与 [corsProxy.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/src/middleware/corsProxy.js)，这是客户端兼容通道，不创建整套酒馆服务器。

`TavernPocket.fetchResource(url, init)` 是 App 自有的显式资源接口，`getCapabilities()` 提供 `resourceFetch` 与当前 `externalResourcesAllowed`；能力存在不代表已取得许可。两种入口共用原生脚本开关、消息策略、全局资源授权和当前文档身份校验。只接受外部 HTTP(S) URL，不接受地址内嵌用户名/密码。不会自动读取 App API 配置、私有密钥、原生 Cookie 或凭据。使用独立临时 URLSession，剔除 Cookie、Origin、Host、CSRF 与连接/转发头；跨源重定向移除 Authorization，保留调用方显式提供的普通头。原生 URLSession 继续遵守系统 ATS，未新增原生 HTTP 全局例外。

代理接收浏览器 `Request/init`，保留方法、请求头、二进制请求体、HTTP 状态及可见响应头；返回真实 `Response`，可用 text/json/blob/arrayBuffer 和 clone。`AbortSignal` 取消原生任务，follow/error/manual 重定向分别跟随、拒绝或返回空的 opaqueredirect 响应，处理依据 [Fetch 重定向响应规范](https://fetch.spec.whatwg.org/#concept-filtered-response-opaque-redirect)。不伪装成功状态；删除 Cookie 响应头和解压后过期的编码/长度头。原生读取响应时逐块检查 16 MiB 上限，请求体上限 4 MiB；每文档最多 4 个并发、64 个在途/等待请求，超限明确拒绝，普通批量请求排队。代理在完整响应收集后交付，不提供 SSE、渐进下载、XMLHttpRequest、浏览器缓存或 Cookie 会话代理。

页面退出、文档重载、用户取消及撤销外部资源授权会清理在途/等待请求；过期文档的结果不交给新页面。浏览器 wrapper 只接管明确代理路径，作者对 fetch 的其他包装仍可组合，pagehide 时只恢复本模块仍持有的包装。原生传输不咨询预设内容和 App 状态；视图只负责权限与生命周期，浏览器层只负责协议封装。

`TavernResourceObserver.js` 在所有 frame 的 document start 独立注入，不依赖 `window.top`、父页面访问或完整 Helper 桥。其能力限于真实 CSP 阻拦和非致命资源状态报告，CSP 每 frame 去重并限 32 项；原生仍验证 WebView/documentID 和当前许可后决定是否提示。作者的 sandbox 属性保持原样；隔离/跨域网页不能凭资源报告回执取得消息、变量、设置或原生网络权限，受管宿主来源以 frame 的 securityOrigin 单独验证。资源许可不会补出未实现的 `/api/...` 服务端、私有宿主 DOM 或模块，相关依赖仍需分别适配。

### 文件导出

网页导出由 `TavernResourceExport.js` 和 `HelperResourceExporter` 独立承载，覆盖本地 Blob/data 链接、脱离 DOM 的 download 点击、跨 iframe Blob、点击后立即 revoke、window.open，以及 WebKit download 属性/附件响应/不可显示 MIME。文件进入系统共享菜单，可保存到文件或分享；普通网页链接仍交系统浏览器。原生导航参考 [shouldPerformDownload](https://developer.apple.com/documentation/webkit/wknavigationaction/shouldperformdownload) 与 [WKDownloadDelegate](https://developer.apple.com/documentation/webkit/wkdownloaddelegate)。

本地数据按块写临时文件，文件名净化，单文件最多 64 MiB；超限、失效文档和导出失败明确记录原因，任务与临时文件随结束/失败/页面失效清理，正在系统共享的文件由共享完成回调清理。远程下载遵守外部资源开关，未模拟私有服务端导出 API。消息 CSP 同时允许本地产生的 Blob/data 样式、字体、连接及受脚本开关控制的 worker，避免本地页面资源被当作外部联网拦截。

## 最新模型消息读取与事件（当前）

`HelperSnapshotSession` 独立订阅所属 `GenerationStreamSession`，每 80ms 合批从该操作的真实 receivedText 投影最新正文/思考，设置/历史基础快照不按每个 token 重建。关闭流式时不投影部分内容。此投影只供读取，不写入 AppState 或磁盘，也不允许用未归档的消息身份覆盖其他楼层。

普通回复的临时楼层 UUID 与归档消息一致；重生成保留旧楼层 UUID，临时及最终活跃版本使用同一操作 UUID。快照同步更新消息范围、message 变量投影及 lastmessageid。归档与生命周期事件在同步插件处理后立即刷新已有宿主，无须等待被 sheet 遮住的聊天视图重配；JS 先同步全部受管 iframe，再按队列发出累计正文 `STREAM_TOKEN_RECEIVED(text)`，正文或思考 revision 变化都触发，不制造逐 token 数量承诺。依据固定 [ST StreamingProcessor](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/script.js)。

原生回复归档的接收/更新事件后发送一次 `CHARACTER_MESSAGE_RENDERED(id,normal|swipe)`，原生发送及 `/send` 的 `MESSAGE_SENT(id)` 后发送 `USER_MESSAGE_RENDERED(id)`；与同一固定 [ST 终结顺序](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/script.js#L3799) 及用户发送顺序对应。它们表示消息已经进入原生展示通道，不表示作者 HTML/iframe 已就绪，不随流式每批重复发送。只有用户真正发送/回复落档才触发，静态构建不证明真实状态栏监听与写入完成。

## 变量与共享运行库

变量的作用域、初始化、持久化和回执见 [MVU 变量](MVU_VARIABLES.md)。脚本世界中的同步遵循以下约束。

- `getAllVariables` 使用上游的浅覆盖次序，仅消息 iframe 合并到当前楼层，后台脚本不再错误合并全部消息。插入/合并变量时数组按上游整体替换；pending 值在同一 WebView 内共享，消息写入仍固定消息/版本 UUID。`registerVariableSchema` 按作用域类型登记，尚未驱动原生变量编辑器，也不宣称原生 schema 校验。
- 本 WebView 的事件直接传递原参数引用，跨 WebView 经原生通道串行回传修改后的 JSON 参数；分发前等待已排队变量写入。文档身份隔离自发事件，避免原生回传造成重复分发。JSON 不能传递任意原型、DOM、闭包或循环对象。
- `initializeGlobal`、公开初始化事件和 `waitGlobalInitialized` 共享实际已加载库；不同 WebView 之间只导出可序列化数据及已登记方法。远程方法在原库所在文档执行，保留变量写入顺序；可由 Helper 变量作用域精确表达的 MVU 同步读取/替换留在调用 iframe，保留当前消息身份。脚本停用、替换和文档失效撤销导出，库未加载时不伪造 `Mvu` 或内置替代引擎。MVU 就绪判断检查已登记的全局和当前消息的变量数据。
- `SillyTavern.chat/name1/name2/extensionSettings/saveChat/saveSettingsDebounced` 及相应 context 字段映射真实快照。2026-10-24：`saveChat` 经 `saveHostChat` 原子保存现有消息的 mes/message、role/is_user、is_system 隐藏、name、data/variables、extra、swipes/swipe_info 与选页；按消息、活跃版本、全部版本 UUID 和字段基线一次校验后保存，兼容首楼备选开场白投影。同宿主保持稳定消息工作对象，保存期间的快照和回执不覆盖后续编辑。增删/重排使用 Helper 消息接口，生成中只接受纯变量更新。所有读写绑定所属聊天，独立预设无聊天能力；API 密钥不投影。扩展设置也按字段基线保存，拒绝旧快照覆盖其他修改。
- `getLorebookSettings/setLorebookSettings` 支持已核对的 13 个设置字段和实际选中的全局世界书，先验证字段/类型/整数范围/库存在性，再一次保存到当前运行设置并回读；不改角色或预设源 JSON。这条配置通道使 MVU 首次加载初始变量后能继续注册事件。当前生成器实际消费扫描深度、大小写与全词匹配；递归、预算、分组评分等其他字段真实保存，但对应算法尚未全量实现。读取缺失字段返回 undefined；保存未知字段仍明确报错，不假造生效结果。

- 共享快照携带 `runtimeSnapshotID/runtimeRevision`；同一快照生命周期拒绝旧代次回包。所有同源 iframe 先同步快照，再按顺序等待原生消息/生成事件的异步监听器，避免 MVU 相邻事件同时读改写。
- 变量 pending 键固定消息 UUID+回复版本 UUID，预设变量固定 preset UUID；所有受管 iframe 共用写队列。消息读取和 `getContext().chat` 同时投影待保存数据，插删消息或切换回复后不把缓存套到其他楼层。
- 快照读取先用本机保存值，再恢复导入预设的 `extensions.tavern_helper.variables`、全局设置变量，以及旧版角色卡 `TavernHelper_characterScriptVariables` 的 entries 表形态。空的本机变量表是有效覆盖，不回退到导入初值。
- 消息变量与 Helper 消息 API 使用同一开场白/活跃回复投影，写入后同步版本数据。生成期间允许开场白初始化的 `setChatMessages(...swipes_data...)` 纯变量补丁。成功归档后的单条正文更新受[接收事件与回复身份](MVU_VARIABLES.md#回复归档与输入框操作)约束。
- `chatMetadata/chat_metadata` 使用实际的 `{variables:聊天变量}` 包装；`saveMetadata/saveMetadataDebounced` 经同一变量队列和基线保存，不把克隆对象的本地改动误当已落盘。`/script.js` 与 `/scripts/extensions.js` 分别提供匹配的公开导出；其他 metadata 字段明确未适配。
- Helper 消息设置、创建、删除、移动共享有序写队列，异步目标捕获消息 UUID；原生消息及 Slash 删除/切页写盘失败回滚，成功后才分发事件。浮窗完成/切源时也刷新 metadata 延迟写入，实际绑定消息/版本和 MVU 变量的数据范围保持不变。
- 直接变量、host chat 变量及预设变量的保存完成后才回复成功；磁盘失败回滚所涉及的聊天/作用域并返回错误。跨 WebView 的 MVU `isDuringExtraAnalysis` 不再把普通全局变量猜成库内部状态；实际库同页保留真实方法，无法同步读取的远程状态明确报未适配。

作者加载的真实 MVU、schema 库及其他外部依赖仍遵守外部资源开关和网络可用性。原生层只适配已核实的公开接口，不提供完整 SillyTavern 服务端或任意插件私有 API。

## 预设前端读写（当前）

`HelperPresetAdapter` 提供 `settings/prompts/prompts_unused/extensions` 投影。`getPreset('in_use'|当前名称)` 同步读取，`replacePreset/updatePresetWith/setPreset` 经原生桥写回当前已加载的预设，聊天入口及独立预设页共用；其他未加载名称明确报错。本机使用自动保存，不区分上游临时 in_use 与已保存同名副本。

2026-10-23：同时支持公开 `SillyTavern.getContext().chatCompletionSettings` 和 `/scripts/openai.js` 的 `oai_settings`、已适配 PromptManager 数据方法。工作副本为同一宿主内稳定共享对象，原生快照更新不会覆盖尚未保存的编辑。`saveSettings/saveSettingsDebounced` 提交发生变化的键，桥接 `saveHostPresetSettings` 先将原版字段名转换到同一预设模型，再写入真实存档；不需要开发者模式。投影不提供 API 连接、密钥或模型选择。接口依据固定 [SillyTavern st-context.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/st-context.js)、[openai.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/openai.js) 及 [PromptManager.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/PromptManager.js)。这是固定源码的兼容目标，并非声称设备装有该版本的原版酒馆。

可修改提示项的启停、名称、content、role、position、extra、顺序及 used/unused 状态，可删除普通提示项。新增自定义提示项需要开启「允许创建自定义内容」。既有系统/占位项须保留，空列表和无效/重复 ID 明确拒绝。temperature、top_p、max_completion_tokens、frequency_penalty、presence_penalty 五项会被原生生成器消费；其他声明内设置经类型校验真实保存，但本次不增加尚未实现的多模态、工具或高级采样算法。非执行型 extensions 元数据可保存；嵌入脚本、正则、Helper 变量使用各自专用接口，避免改变运行身份。写回保留未知源字段和其他 prompt_order 组，先物化本机启停覆盖；旧格式在修改提示项时转换，保留角色、人设卡及聊天历史的隐式位置。

2026-10-24：原版提示项 `enabled` 变化同步到其对应 `prompt_order`，避免旧顺序开关覆盖新设置；作者同时显式修改两处且互相矛盾时拒绝。异步修改捕获 preset UUID 与基线，保存时验证仍是原预设；稳定 `id/identifier/character_id` 的对象数组按行及字段三方合并，允许不同提示项并发编辑，重叠字段冲突或不明确的结构修改拒绝，其余数组仍整体比较。等值比较使用内置 lodash 的深比较，不受 Swift 字典编码顺序影响。写盘成功才返回成功，失败回滚；保存中的预设键不被快照提前覆写，回执按“提交值→最新工作值→保存值”更新基线，保留保存途中产生的新编辑，包括快速改回旧值。真实设置变更后在写队列外派发 `SETTINGS_UPDATED`，Helper 和原版设置入口共用该规则。扩展设置的删除与显式 null 分别编码并真实保存，失败也回滚。作者 HTML/JS/CSS 控件和事件继续由 WebKit 执行。依赖为 App 内置桥接层、jQuery/lodash/WebKit、用户导入脚本；作者远程依赖仍遵守外部资源许可。固定源码接口核对与原生构建不等于真实卡运行验收，不宣称完整原版 DOM、任意私有模块或全部 PromptManager 编辑器兼容。

连续保存的差异在共享写队列真正执行时计算，使用前次回执更新后的基线，避免同一页面连续改开关/输入文本与自身前一次保存产生冲突。关闭作者脚本的只读 HTML 不加载 lodash，桥接对 JSON 快照使用独立深比较，仍可完成消息就绪与渲染。

## 脚本接口与运行范围

已实现的脚本入口、字段、事件与运行面见[接口清单](SUPPORTED_INTERFACES.md)。

- HTML、CSS、JavaScript、iframe、浏览器定时器与网络由系统 WebKit 提供，受 App 资源开关与页面策略约束。内置 jQuery、lodash、marked，许可见 Resources/THIRD_PARTY_NOTICES.txt。
- 聊天消息读取和普通消息增删改、当前消息 ID、隐藏状态、data/extra 通过绑定原会话的桥处理。swipe 页与原生回复版本共用存储，支持 swipe_id、swipes、swipes_data、swipes_info。首楼按原卡 first_mes + alternate_greetings 的源顺序（含重复项）投影，修复 HTML 按钮 setChatMessages([{message_id:0,swipe_id:n}]) 被拒绝的问题。切换后更新正文、独立变量和思考，并使旧版本 HTML 写入失效。
- 变量按聊天、消息、角色、预设、全局、脚本、扩展隔离；消息写入用 UUID 定位，避免删除/插入后楼层索引变化误写。同步 getter 使用当前快照，异步调用由 Swift 持久化。
- 消息事件与已实现的自定义事件在当前会话内分发；原生监听与页面关闭绑定，后台和手动实例不同时运行。跨独立 WKWebView 不共享任意函数对象；initializeGlobal/waitGlobalInitialized 仅在同一 WebView 的 iframe 间共享函数，并通过 TavernPocket.sharedGlobals 标明此范围。脚本按钮 get/replace/update/append 接原生菜单，动态按钮只在运行期按会话保存。
- 原生聊天支持默认流式和默认收起的思考入口（见 [流式与思考](STREAMING_AND_REASONING.md)）；实时阶段使用 SwiftUI Text 直接显示实际收件。完成、停止、失败或长度截断后，冻结的完整正文执行一次 source 正则并归档，再按显示正则及 Markdown/HTML 设置渲染，保留中断状态；思考始终原生显示。extra.reasoning 映射原生字段，生命周期事件仍可读取。
- 当前连接的脚本文本生成、真实流式生成与常用 Slash 命令委托原生服务，App 私有密钥不传入网页快照。工具调用、完整 STscript 与任意扩展链仍需独立适配，当前事件与参数范围见本文首节。
- 角色名称/头像 ID 列表、按需 getCharacter、角色世界书绑定、当前聊天世界书（当前无独立绑定，返回 null）、有效扁平脚本树、预设名称、世界书及正则的只读查询只覆盖代码明确实现的函数。getCharWorldbookNames 的 additional 当前为空；没有伪造尚不存在的绑定。getTavernRegexes 修复角色/预设来源筛选，并对未适配的其他来源查询明确报错。库编辑、复杂绑定、提示词注入、宏注册、原版网页设置面板和其他扩展专属 API 不宣称完整支持。

## 性能契约与验证

共享会话派生快照；避免每个气泡、每次输入草稿都重做完整会话编码或重复正则/Markdown。后台脚本集中管理，按稳定 ID 增删；HTML 可见范围及缓存均有边界。世界书与预设条目的启用状态从已解析条目和覆盖表读取，避免在每个条目中重新解析全表。
