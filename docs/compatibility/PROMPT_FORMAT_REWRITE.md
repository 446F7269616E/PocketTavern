# 提示词、模板与 PNG 兼容实现记录

2026-12-13 更新提示词组装规则。独立实现基线为 2026-11-11。范围为 `PromptBuilder.swift`、`TavernPromptTemplates.js`、`PNGCardMetadataExtractor.swift`，另复核预设投影、Helper 普通输入和协议编码边界。

## 当前实现

| 范围 | 独立设计 | 保留的契约 |
| --- | --- | --- |
| 提示源 | 本机标识目录与内容表分离，旧顺序使用显式优先级选择器 | 原始预设未知字段、启停覆盖、100001/100000/首个分组优先级、角色覆盖及模板只执行一次 |
| 消息插入 | 按指定深度降序遍历，插入位置限制在历史范围内，同一深度先按 order 升序再按角色组装 | 同一 order 内依次为 assistant、user、system，同角色预设排在扩展之前。显式 utility 不占历史深度，Character’s Note 按导入 depth/role 注入 |
| 基础宏 | 扫描双花括号及 ASCII 标识符，最多四轮展开 | 大小写无关、未知/执行宏原样保留、嵌套数据宏、char/user 覆盖及循环有界 |
| 世界书选择 | 显式 `WorldInfoCandidate` 保存条目、来源书、扫描深度与激活模式 | 本机向量、常驻/关键词、原始顺序、概率和选择性规则、来源书模板身份、停用条目的显式读取 |
| 模板请求 | `PromptTemplateSession` 分离变量读取器、包含解析器、宏扫描及输出预算；编译程序使用独立有界缓存 | getvar/getwi/别名、显式消息/回复页、缺省与空表、只读快照、递归检测、无网络/磁盘 include、原有上限与异步错误 |
| 变量宏 | 字符扫描识别命令/作用域/路径，JSON 读取与 YAML 格式化独立分派 | HTML 路径反转义、递归隐藏 `$` 字段、get/format/quoted、换行缩进和每类 512 次上限 |
| PNG 角色元数据 | `PNGMetadataChunks` 基于 PNG 长度/类型/载荷/CRC 槽位读块；签名与剩余长度校验独立 | 首个 ccv3 优先于首个 chara、Latin-1 tEXt、Base64 JSON、必须 IEND、错误不回退到低优先级损坏资料 |

EJS、lodash、YAML 沿用原随包库及其许可。重写范围限于应用宿主与数据转换。设计依据包括 [EJS 客户端编译接口](https://ejs.co/#docs)、[ECMAScript 字符串与对象语义](https://tc39.es/ecma262/multipage/text-processing.html)、[W3C PNG tEXt](https://www.w3.org/TR/png-3/#11tEXt)及仓库既有兼容契约，没有获取上游应用实现作逐句转写。

`SillyTavernImporter` 的本机格式分类、`PromptTemplateVariables` 的隔离快照、原生外观与 `NativeWorldInfoRetriever` 的系统检索属于应用自己的数据与平台实现。协议字段和 CSS 变量作为兼容输入保留。开发人员接触过此前实现，来源及许可边界见[许可证审视](../release/LICENSING_REVIEW.md)。

2026-11-16 依据 [ST Prompt Manager](https://docs.sillytavern.app/usage/prompts/prompt-manager/)、[角色设计](https://docs.sillytavern.app/usage/core-concepts/characterdesign/)、[World Info](https://docs.sillytavern.app/usage/core-concepts/worldinfo/)与公开预设数据键独立修正层次、示例和 utility，未获取上游应用实现。保留非空原文和混合示例 fallback，缺失启用定义时报错。仅补充顺序实际引用的八类动态 marker。

2026-12-13 对照历史版本 `2f5ef54` 和固定版运行顺序，修复 `826a410` 中跨顺序、跨深度合并提示的问题。原文空白、动态标记和示例解析继续沿用后续改进。[上游引用记录](../UPSTREAM_SOURCE_MAP.md)
