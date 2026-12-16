# 浏览器兼容桥重实现记录

重写基线为 2026-11-11。

## 范围与依据

重写以[接口清单](../SUPPORTED_INTERFACES.md)、[变量契约](../MVU_VARIABLES.md)、聊天契约及本机模型为依据。重写期间未读取、下载或逐行翻译外部项目实现文件。此前实现的来源见[上游来源表](../UPSTREAM_SOURCE_MAP.md)及 Git 历史。开发人员接触过此前实现，许可边界见[许可证审视](../release/LICENSING_REVIEW.md)。

核对的通用平台资料：[Apple WKScriptMessageHandlerWithReply](https://developer.apple.com/documentation/webkit/wkscriptmessagehandlerwithreply)明确网页消息与原生回执通道；[MDN Object.assign](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Object/assign)明确对象字段浅覆盖。本机已有带回执 RPC 与 JSON 传输继续采用该边界，变量跨作用域汇总仍使用浅覆盖。

## 已替换的实现

| 文件/模块 | 新结构 | 保持的契约 |
| --- | --- | --- |
| `Resources/TavernHelperBridge.js` / `messageAccess` | 按范围读取、身份捕获与有序写入口分离；CRUD 和旧单条写入共用该入口 | 负索引、倒序范围、末索引宏、角色/隐藏筛选、swipe 投影、UUID/版本及数据基线捕获；插入锚点、删除目标、旋转顺序身份 |
| 同文件 / `variableScopes` | 解析为 option/key/snapshot 三项描述，读投影与写身份捕获分离；显式工作栈合并对象，数组整体替换 | chat/global/character/message/preset/script/extension；latest 读取跳过隐藏项而写入指向末项；异步 updater 固定原消息/版本/预设，公开 void 保存与内部回执保持 |
| `Services/TavernHelperBridge.swift` / `HelperMessageEdit`、`MessageEdits`、`HelperMessageStructure` | 先校验成 active/pages 编辑计划；按真实目标汇总字段，再应用；结构编辑独立计算新消息序列 | 同消息多行后值覆盖；普通 message/data 优先；swipe 长度与页选择、extra.reasoning、创建/插入/删除/旋转；生成期间仅允许变量变化 |
| `Models/ChatMessageVariant.swift` | 消息到回复值的统一构造、同步页快照与页安装 | 原消息/回复 UUID、变量、extra、思考、时间、生成状态/错误和逐回复模型名独立保留；读取当前页以原生字段为准 |
| `Services/TavernHelperBridge.swift` / `HelperWorldbookProjection` | 由同一本机条目和当前覆盖状态分别生成 modern、legacy、native 三种表示 | 字段名、关键词、位置/逻辑映射、概率、递归/计时设置、旧版扁平字段；native 表示保留未知原始字段；只读目录仍不受启用开关限制 |
| 同文件 / `HelperGenerationRequest`、`HelperGenerationStreamProjection` | 参数解析与原生请求分离；正文/思考双通道游标生成事件交付项 | 普通/原始生成、历史上限、用户输入、生成 ID、UTF-16 增量、真实流事件；已有不支持选项继续明确拒绝 |
| `Models/TavernModels.swift` / `TavernScript.flattened` | 显式栈按原顺序遍历 folder/script，父层启用状态随节点传递 | 原始节点保留、原 ID 优先、缺失 ID 的现有确定性种子、树路径与本机显示名称 |
| `Services/PluginAdapter.swift` / `scripts(from:)` | 顶层节点判别与声明式包装路径选择 | 数组、单脚本/目录、scripts、tavern_helper、extensions 包装优先级与识别条件；只解析数据，不执行资产 |
| `Resources/TavernHelperBridge.js` / 宿主字段与目录 | 别名字段表、索引工厂、迭代结构相等、字段 getter/方法注册器、独立上下文快照组装 | `SillyTavern` 根字段、`getContext` 字段、同一可变聊天/设置引用、别名冲突检查、真实原生保存入口 |
| 同文件 / `promptDirectory`、`promptMethods` | 按数组引用、行引用及稳定字段变化失效的目录；方法注册与本机预设字段分离 | 查询/顺序/启用筛选/增删、dummy 100001、serviceSettings、保存与呈现通知；重复 ID 仍取首项，直接作者改动可刷新目录 |

变量删除沿用 MIT 许可的 lodash 进行路径分词。对象合并、作用域解析、字段删除与浅覆盖均在本机模块完成。

## 明确保留的本机实现

- 本机调度与存储层保留原生权限、原聊天/原消息/原回复验证、保存回滚、变量三方冲突合并、临时生成变量记录、开场白联动和事件派发。这些实现依赖 AppState、UUID、Swift 持久化和本机生成所有者。
- 浏览器跨 frame 写队列、pendingScopes、快照 epoch/revision、按单消息同步、作者未保存字段保护、in-flight 保存、对象引用原位更新与保存后 rebase 保持。它们维护本应用 WebKit 文档和原生状态之间的生命周期；全量与流增量继续共用既有约束，避免损失先前性能/恢复改动。
- DOM 输入代理、测高、就绪、资源许可、窗口与日志/按钮回执、共享全局 RPC 生命周期保持；不涉及本次需替换的消息/变量/预设字段转换。
- 公开函数名、字段名、iframe 名称、模块路径和事件常量值是导入脚本的兼容契约。2026-12-02 按本机规则重建事件表，保留全部键、字符串值与既有事件派发顺序。两个常量对象继续供按键读取；本机真实事件由自身生命周期派发。详见[接口清单](../SUPPORTED_INTERFACES.md#附录声明的-tavern_events-常量键)。
- 预设读写与变量导入见[预设与导入变量](PRESET_VARIABLE_REWRITE.md)，提示组装与模板执行见[提示词、模板与 PNG](PROMPT_FORMAT_REWRITE.md)。桥代码替换保留随包第三方库、下载或导入的作者 bundle 及其许可证。
