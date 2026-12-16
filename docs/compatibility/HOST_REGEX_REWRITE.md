# 宿主、正则与 Slash 兼容实现记录

2026-11-22 更新。世界书条目发送执行普通与仅提示规则的合并顺序，普通历史继续依 source/prompt 分阶段。原生手动正文编辑消费 `runOnEdit`，`/send` 消费 placement 3。模式扫描接受 `d`、`v`、`y`，是否可编译由当前 JavaScript 引擎决定。Escaped 查找宏转义兼容字符类与相邻反向引用，依据 [MDN RegExp.escape](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/RegExp/escape)。实现未引入上游代码或依赖。

重写基线为 2026-11-11。对外 API 名称、路径、常量及数据字段沿用[接口清单](../SUPPORTED_INTERFACES.md)，算法依据本地调用关系与运行时标准重新组织。重写期间没有读取、下载或逐行转写上游实现。开发人员接触过此前实现，旧正则、Popup 和插件桥的来源仍按[上游来源表](../UPSTREAM_SOURCE_MAP.md)及[许可证审视](../release/LICENSING_REVIEW.md)记录。

## 范围与文件分类

| 文件 | 替换范围 | 保留的 App 层 | 分类 |
| --- | --- | --- | --- |
| `Resources/TavernRegexEngine.js` | literal/flags 字符扫描、宏扫描及转义、阶段选择、捕获替换、编译缓存 | 公开 `__tpRegexEngine.transform/expand/parse` 形状 | 整体新实现；不再使用旧解析器表达式；验证/回退结果由扫描状态和字符集合保持 |
| `Resources/TavernHostModules.js` | 声明式模块登记、值/转发/实时字段分列、源码生成器 | 虚拟路径及显式导出名称 | 整体新实现；只生成绑定本机上下文的模块 |
| `Resources/TavernHostData.js` | 字段路径投影、角色目录快照、共享 Getter 描述符安装 | 原生快照、保存工作副本和原生 `loadWorldInfo` 请求 | 整体新实现；字段名和权限契约保持 |
| `Resources/TavernPopup.js` | 集中配置归一化、输入与按钮规则表、类型配置表、完成结果快照、旧入口映射表 | 自有 dialog DOM/样式、DOM 原节点移动、脚本来源归属、原生单选呈现、Promise 会话、关闭否决、销毁及聚焦调度 | 部分新实现；保留部分不是上游整份 Popup 的再次移植，历史来源仍按原记录复核 |
| `Services/HelperSlashPipeline.swift` | String.Index 游标、管道分段、命令头与命名参数解析、引号/转义解码、整数范围扫描 | 当前聊天/消息/回复验证、取消、composer、send/trigger、事件与落盘调度 | 解析层新实现，App 执行层保留 |
| `Services/NativePluginRuntime.swift` | 内嵌 JS 的同步状态协调、Map 事件订阅、命令登记/解析、内置命令表、Getter 别名、上下文及生命周期分发 | Swift JSContext 生命周期、插件/会话身份、原生消息转换、成功写回和失败丢弃 | JS 兼容桥新实现；Swift 原生执行/事务保留 |
| `Services/AppStore+Scripts.swift` | `/cut` 范围改由共享字符扫描解析 | 原生分页/开场白、删除事务回滚、事件、来源缓存及脚本管理 | 范围解析新实现，其余为本机调度保留 |

上述替换保留第三方原库、依赖版本、主许可和随包协议。

## 正则阶段契约

消息 WebKit、原生 JavaScriptCore 与生成派生链装载同一[正则引擎](../../Sources/TavernPocket/Resources/TavernRegexEngine.js)。`parse` 接受纯 pattern 或 `/pattern/flags`，返回 RegExp 或 null。空串和构造失败返回 null。字符扫描独立跟踪转义和字符类，识别最后一个类外未转义斜线，只取紧随其后的连续 ASCII 字母。候选 flags 集合为 `dgimsuvyxXUAJ`。遇到未知或重复 flags（如 `/abc/notflags`、`/abc/gg`）时，以整段原文编译普通 pattern。候选集合内但运行时不支持的 flags 返回 null。`//` 按原文编译。

规则仍按给定顺序应用。placement、markdownOnly/promptOnly、runOnEdit、minDepth/maxDepth 与当前阶段共同决定准入；普通、显示和提示阶段不混用。findRegex 的宏模式保留不替换、直接替换及正则转义替换三个值；未知 find 宏保留原 token，并使该规则跳过。替换支持 `$0`、数字捕获、`$<name>`、`{{match}}`、逐捕获 trimStrings 和最后的已知宏展开。捕获计数剔除 replace 回调附带的 offset、原文及命名组对象，越界捕获返回空串。普通 `$&` 等 token 继续作为普通文本。

编译结果按最近访问维护最多 256 个条目，每次使用清零 lastIndex。单条非法规则或替换异常保留该阶段输入，后续规则仍可处理。

## 宿主与 Popup 契约

模块登记区分别保存常量值、调用转发目标及实时字段来源；生成器只输出登记项。`/script.js` 的 name1/name2/this_chid/characters 继续响应 `tp-runtime-context-updated`，chat/settings 别名继续持有原有工作对象。未知模块和导出仍由模块链接报告错误。原生世界书请求、角色字段覆盖禁止项、当前角色限制、语言来源及目录惰性复制保持。

Popup 的公开常量、构造参数、options 键集合、四种可用类型、自定义按钮/输入、旧 callPopup 类型及返回值保持。配置校验在创建 DOM 之前完成；完成快照先写入实例，供 onClosing 读取。falsy 关闭否决清除候选结果并保留原 show Promise；允许关闭后继续经过本机动画/回调/销毁链。来源切换仅挂起原生 dialog 模态状态，保留原 DOM、会话和作者事件。该本机调度没有作为借用逻辑再次重写。

Popup 未提供 `Popup.hide` 实例方法。

## Slash 与原生插件契约

WebKit 管道仍限制 1 MiB/64 段，双引号和转义中的竖线保留，未闭合引号及闭包拒绝；只解析参数前缀里的 `key=value`，键小写且重复拒绝。参数文本仅解码既有竖线、反斜线及双引号转义。`/cut` 独立读取有符号十进制整数和可选范围分隔符，继续支持负索引、闭区间及 lastMessageId 替换。

原生插件继续每插件/聊天持有同步 JSContext，未开放浏览器/网络能力，Promise 回调拒绝。事件队列用条目记录 once，在调用前移除；分发使用订阅快照与原有事件常量。命令登记保留 name/callback/aliases/defaultValue；参数由单双引号词元扫描得到，未采用旧 token/命令头解析正则。echo/getvar/setvar/send 由显式处理器表执行。上下文只暴露本机字段和已登记原生成员；Helper 仍限当前聊天变量。

## 规范依据

独立设计使用 [RegExp 构造器](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/RegExp/RegExp)、[String.replace 回调参数](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/String/replace)和 [HTML dialog 标准](https://html.spec.whatwg.org/multipage/interactive-elements.html#the-dialog-element)核对运行时原语。接口范围取自项目现行 `SUPPORTED_INTERFACES.md` 及真实装载/调用位置，未新增第三方依赖。

源码改写保留既有第三方许可记录。历史提交及保留片段的来源义务仍需按实际分发内容审视。
