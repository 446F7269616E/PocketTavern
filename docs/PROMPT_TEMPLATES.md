# 提示模板与变量宏

## 脚本注入的请求顺序（2026-11-22 当前）

原生聊天等待已注册的 `GENERATION_AFTER_COMMANDS` 监听器，再采集本聊天活动脚本文档的注入。Helper `generate` 则以 `GENERATION_REQUESTED` 监听后的 `injects` 及本聊天已登记的提示为输入。采集后的文字进入本轮模板 realm，使用同一次宏和模板结果进行世界书关键字扫描与深度插入。`position: none` 只可能在 `should_scan: true` 时参与扫描。历史占位项关闭时，历史内注入只有仍存在扫描消费方才需要渲染。脚本提示与其他扩展条目共用深度和角色排序，顺序值为 100。模板和筛选阶段的错误会中止准备。

世界书正文只在对应输出位置或显式宏被消费、条目已激活时执行一次普通和仅提示正则，随后再展开其宏和模板。聊天历史依旧按消息的存档楼层执行仅提示正则，历史内深度按实际发送历史计算。脚本注册、单轮消费和错误范围见[脚本契约](PLUGIN_COMPATIBILITY.md#脚本附加提示词2026-11-22-当前)。

## 脚本请求的预设快照（2026-11-18 当前）

Helper 普通生成在模板准备前解析 `preset_name`：缺省或 `in_use` 使用原运行上下文的预设，明确名称则捕获唯一匹配预设的提示、参数及模板变量快照。只改变本次准备输入，不切换全局预设，也不执行目标预设的脚本或正则；source/prompt 正则仍来自原运行上下文，保持各处理一次。

`max_chat_history` 接受非负整数或 `all`，先裁剪本次历史副本，再加入 `user_input`。该临时用户消息继续参与世界书匹配、历史深度、只读变量快照和后置提示组装，不归档。Raw 使用调用者完整的 role/content 数组，保持顺序及正文，并在末尾追加显式 `user_input`；不借普通生成通路重新渲染作者已经提供的完整消息。

`GENERATION_REQUESTED` 的配置修改在监听完成后进入同次准备；原生桥严格校验支持字段及类型，未知或未适配选项不会以默认值悄悄替代。请求身份保持不变，模板仍在本次请求的隔离 realm 中执行，既有错误、取消、预算和只读权限保持。参数范围见[脚本生成配置](PLUGIN_COMPATIBILITY.md#脚本生成配置与事件回填2026-11-18-当前)。

## 选择后执行与生成输入（2026-11-16 当前）

提示源先按启停和 generation trigger 筛选；禁用的历史/示例及 persona.position=9 不执行其模板。明确配置且有消费方的 New Chat/New Example 和 Character’s Note 走一次宏/模板，再按真实位置组装，不重复执行成品世界书。历史变量索引仍为原消息 index-1，只读作用域、包含和各项预算保持。

Helper generate 将 user_input 作为不归档的临时 user 消息，在组装前参与 source 正则、历史 prompt 正则、模板、世界书匹配和深度计划。request 正则宏按临时历史的末消息索引计算。generateRaw 沿用作者完整顺序。停止字符串只通过已实现的纯数据宏展开。启用顺序中缺失自定义定义时中止准备。见[提示完整性](CHAT_COMPATIBILITY.md#提示完整性与分层顺序2026-12-13)。

## EJS 客户端编译（2026-11-09）

`TavernPromptTemplates.js` 给 EJS 的 `escapeFunction` 使用普通函数表达式。EJS 3.1.10 在 `client: true` 时把该函数序列化到逻辑 OR 表达式右侧，未括起的箭头函数会生成非法 JavaScript，阻断发送前的模板准备。普通函数保持原有字符串转换语义，`async: true`、请求内编译缓存及错误传播保持。

核验依据：[EJS 3.1.10 编译器](https://github.com/mde/ejs/blob/v3.1.10/lib/ejs.js#L637)。第三方库文件未修改。

## 后台准备与正则（2026-11-07）

`TavernModels` 中参与后台准备/存档的纯 Sendable 值和解码入口显式标为 nonisolated，未修改字段或迁移默认值。`PromptBuilder` 为 actor，正常聊天和 Helper generate 从 UI 捕获不可变输入后异步组装。历史/世界书转换闭包为 Sendable 异步闭包，按原顺序调用本轮独立 `GenerationRegexProcessor.promptText`，保留 placement、prompt、depth、宏和停用规则语义；不复用 UI 的可变 JSC。模板 renderer 和向量检索沿用现有 actor；准备期间不发送网络请求，停止后取消准备并验证 operation UUID，不能迟到发送。模板、变量、来源、完整上下文及对外 Helper 参数范围不变。

更新日期：2026-11-10。本页记录通用数据和模板契约，不以导入资源名称、业务字段或按钮标题选择实现。

## 模块与请求边界

`PromptBuilder.messages` 是可抛错的异步准备阶段。普通发送的独立 UI 脚本初始化不作为全来源门禁；已注册处理器与当前写入完成后捕获本轮变量快照，未就绪来源的生命周期按 UUID/版本有界补投。EJS、世界书检索/展开、提示正则、变量宏及请求内固定快照保持必要准备，不能在正则结束后跳过这些阶段直接发送。迟到初始化不重跑已经捕获的请求模板或自动重发网络。正常生成及 Helper `generate` 都在网络请求前捕获变量、角色、预设和世界书快照；准备失败进入现有生成失败流程，不把未处理的模板代码发给模型。`generateRaw` 保持调用者提供完整消息的原有契约。

`Services/PromptTemplateRenderer.swift` 每次提示构建持有独立 actor 和 JavaScriptCore realm；世界书、历史、示例及其他提示源在当前请求内共享编译缓存，完成后释放。跨聊天/请求仅共享不可变库源码，不共享作者全局变量、JSValue 或可修改的库对象。`Services/PromptTemplateVariables.swift` 只捕获公开变量数据，不提供 AppStore、密钥、原生对象或持久写入通道；导入变量读取与浏览器桥共用 `Services/HelperImportedVariables.swift`。

## 模板语言与只读函数

使用 EJS 3.1.10 的原始编译器和 utils，固定来源为 [mde/ejs d3f807de](https://github.com/mde/ejs/tree/d3f807dea9ce904e20a47a661f2310ce9134dc2a)。支持 `<% %>` 语句、`<%= %>`/`<%- %>` 输出、空白控制、局部函数及异步 `await`。本机模块装配仅供编译器使用，不开放文件系统、网络、DOM、远程模块或磁盘 include；包含世界书使用 `getwi`。

宿主由本机 `PromptTemplateSession` 实现，变量读取、世界书解析、宏扫描、编译缓存与输出预算分别维护；公开函数名和数据形状保持兼容。当前设计与范围见[独立实现记录](compatibility/PROMPT_FORMAT_REWRITE.md)。

| 函数 | 当前契约 |
| --- | --- |
| `getvar(path, options)` | 默认按 global → initial → local → 当前消息浅覆盖；本宿主不生成扩展私有 InitialVariables，initial 为空。支持明确的 scope/defaults/clone/index/withMsg 等只读选项；不支持的选项报错。角色额外变量不擅自混入默认作用域。 |
| `getLocalVar`、`getGlobalVar`、`getMessageVar` | 分别读取聊天、全局、消息作用域；消息与当前回复页数据保持独立，显式空表不回退旧页。 |
| `getwi`、`getWorldInfo` | 按当前书或显式书名查标题、UID/正则，递归渲染包含内容；停用条目仍可显式读取，隐式跨书查找仅扫描已选中的书。全部已导入书可按显式名称读取，不改变提示注入开关。当前角色书优先，嵌套包含保留来源书身份。 |

世界书选择和注入策略保持原有规则，只有被选中的模板进入渲染；`getwi` 的显式包含是作者主动读取。已渲染世界书成品不在后续提示源阶段再次执行。宏和模板不会写回源 JSON。

## Helper 数据宏

本机字符扫描器处理 `get_*_variable`、`format_*_variable`、`format_*_variable_quoted`，其中 `*` 为 message/chat/character/preset/global。路径经 HTML 反转义，隐藏 `$` 前缀字段；get 对字符串保留原文、其他值输出 JSON，format 输出 YAML，quoted 为格式化字符串采用引号并保留多行缩进。YAML 使用同一随包 yaml 2.9.1 库。

数据宏可在关闭脚本时读取。包含 EJS 代码而脚本总开关关闭时明确报错，不执行作者代码。未知执行宏和其他模板扩展的写接口、事件钩子及私有全局不在支持范围。

## 性能与失败

当前请求内的编译 LRU 最多 128 条/2 MiB 源码；单模板最多 1 Mi 字符，编码输入最多 16 MiB。包含深度最多 16、调用最多 1,024、单批累计输出最多 4 Mi 字符；每字符串各类读取/格式化宏最多各 512 次；递归环、超限、缺失包含、语法及作者错误会中止准备。异步等待有 15 秒截止并支持取消；这不保证能抢占同步作者死循环，不能当成完整 CPU 执行超时。

实际条件注入、变量变更、长历史、重复请求、取消和远程资源行为留人工验收。
