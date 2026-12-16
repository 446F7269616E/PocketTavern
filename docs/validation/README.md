# 聊天验证方法

日常开发的构建范围见[开发文档](../../DEVELOPMENT.md)。以下列出回归用例和人工验收方法。记录结果时分别注明源码版本、构建版本、运行平台和实际覆盖的场景。

## 主机回归用例

[Swift Package](../../Package.swift) 复用应用的核心源码。[主机用例](../../Tests/CoreHarness/) 按以下边界组织。

| 入口 | 观察点 |
| --- | --- |
| [StreamingTests](../../Tests/CoreHarness/StreamingTests.swift) | 在 UTF-8 字符和 SSE 事件内部切分输入，比较正文与思考内容。检查截断、终止后迟到的数据、停止时尚未发布的文本及并发请求隔离。 |
| [TranscriptPolicyTests](../../Tests/CoreHarness/TranscriptPolicyTests.swift) | 改变消息长度、历史窗口和有效视口，检查发送定位、手动阅读、分页与自动展开范围。 |
| [RenderingPolicyTests](../../Tests/CoreHarness/RenderingPolicyTests.swift) 与 [CodeHighlighterTests](../../Tests/CoreHarness/CodeHighlighterTests.swift) | 区分示例代码、HTML 预览和普通文本，比较高亮前后的原文。 |
| [WebKitRuntimeTests](../../Tests/CoreHarness/WebKitRuntimeTests.swift) | 使用离线文档比较脚本许可、主题切换、动态高度和浮窗状态。对照流式结束与一次性渲染的 DOM。 |

## 离线 WebKit 负载对照

`testOfflineRenderingWindowMatrix` 对每组输入创建一个 macOS WebKit 文档。分别用纯文本、Markdown 和交互 HTML 生成 20、100、500、1000 条消息，每种组合比较全量与最多 50 条两种模式，共 24 组。20 条的两种模式输入量相同，可作对照。

| CSV 字段 | 含义 |
| --- | --- |
| `kind`、`total` | 合成内容类型与设定的消息总数 |
| `mode`、`visible` | `all` 使用全部消息，`window50` 使用 `min(total, 50)` 条。这里记录传给文档的条数。 |
| `load_ms` | 从开始加载到满足用例就绪条件的毫秒数，不含创建 WebView 的时间 |
| `dom_nodes` | 主文档及可读取的嵌套 iframe 中的元素总数 |
| `navigations` | 顶层导航完成次数，预期为一次。交互 HTML 还需核对卡片数等于 `visible`。 |

同一内容类型和总量下，先核对输入条数、导航次数和元素数量，再比较耗时。记录进程预热条件，重复采样后比较分布。单页合成数据只反映 WebKit 文档负载，iOS 原生列表的首屏耗时、帧率、CPU 和内存需在目标设备上单独测量。

## iOS 人工验收

| 场景 | 操作与预期 |
| --- | --- |
| [阅读和发送](../CHAT_PAGE_IMPLEMENTATION.md) | 在空会话和长历史中分别发送短、长消息。观察回复入口，拖动历史并松手，确认新文本到达时保留阅读位置。显式返回最新后恢复跟随。分页与展开高消息后核对可见消息及行内位置。 |
| [流式与归档](../STREAMING_AND_REASONING.md) | 用可控 HTTP 响应模拟慢速、截断、延迟结束和失败。交替停止、重试、重生成和切换会话，核对最终文本、状态及归档所属会话和回复版本。 |
| [自适应布局](../ADAPTIVE_LAYOUT.md) | 切换软硬键盘、横竖屏、动态字号和减少动态效果，核对输入焦点、可见区域与滚动位置。 |
| [网页和脚本](../RENDERING_AND_SCRIPTS.md) | 按构建版本和权限组合检查动态 HTML、多图异步加载、焦点、浮窗与资源许可。滚离后返回、切换会话及撤销许可时，按[会话缓存规则](../CHAT_SESSION_CACHE.md)检查状态保留和释放。 |
| 长会话性能 | 固定设备、系统、版本与数据集，用 Instruments 记录首次打开、滚动、持续生成时的帧率、CPU 和内存峰值。结合 Safari Web Inspector 观察交互页面数量、重排和 WebContent 进程驻留情况。 |

公开反馈使用合成样例和汇总指标，省略个人会话、角色卡正文、凭据及本机路径。
