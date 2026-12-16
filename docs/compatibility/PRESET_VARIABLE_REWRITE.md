# 预设与导入变量兼容层重构记录

日期：2026-11-11。范围仅为 `HelperPresetAdapter.swift`、`HelperImportedVariables.swift`、`TavernHelperBridge+Presets.swift`。

## 依据与结构

重写依据[接口清单](../SUPPORTED_INTERFACES.md)、[变量契约](../MVU_VARIABLES.md)、`ImportedPreset`／`GenerationParameters`／`PresetGenerationParameter`、`JSONValue` 和桥接调用方建立本机数据转换结构。重写期间未访问或下载上游实现做逐句转写。已有接口名称、格式字段、固定提示身份和历史功能行为作为兼容输入保留。开发人员接触过此前实现，历史来源与许可边界见[上游来源表](../UPSTREAM_SOURCE_MAP.md)及[许可证审视](../release/LICENSING_REVIEW.md)。

设置转换改为单份 `settingFields` 字段描述表。每项同时声明 Helper 键、Host 键、原始存储通道、缺省值和校验规则；`SettingField.read/write` 根据存储通道处理，五个原生生成参数仍使用既有参数写入器维护原始别名。图片策略和角色名称前缀是明确的结构编码项。

提示词转换使用 `PromptRecord`、`PromptOrder`、`PromptCatalog` 三层值模型：单项负责可写字段，顺序对象负责原始分组及元数据，目录负责稳定身份、首项选择、used/unused、旧格式隐含槽及批量替换。Host 修改先经过原始字段校验和启停协调，再投影到 Helper 格式，最终对原预设应用同一替换入口，保留系统／占位提示项保护和原始未知字段。

导入变量使用 `StoredTable.absent/present` 区分缺省与已有空表。对象、旧键值二元组及非对象值归一为读取表；只有真正缺省且启用旧角色路径时才回退。无有效变量对象的已存在容器返回显式空表。解析不修改原始 JSON。

桥接通过 `PresetOperation` 识别三项既有操作；目标解析、render 校验、内容转换和持久化各自独立。所有写入仍同步完成，保存失败恢复原预设并向调用方返回实际错误；成功后失效现有展示／外观缓存。

## 逐符号覆盖

| 旧符号／职责 | 新符号 | 保持的契约 |
| --- | --- | --- |
| `supportedSettings`、`hostSettings`、`settings`、`validateSetting` | `SettingStorage`、`SettingRule`、`SettingField`、`settingFields` | 23 项完整 Helper 设置；Host 别名；原生五项消费；其余类型校验后保存；不暴露连接信息 |
| `systemIDs`、`placeholderIDs` | `PromptKind` | 固定系统／占位／普通身份分类；对应可写内容与位置边界 |
| `Definition`、`definitions` | `PromptRecord`、`PromptCatalog.init/legacyRecords` | 同 ID 首项、数字标识归一、无标识稳定回退；旧预设保留卡／人设卡／世界书／历史隐含槽 |
| `prompt`、`replacingPrompt` | `PromptRecord.helperValue/replacing/empty` | 启停、名称、角色、内容、位置及 extra；保留源节点未解释字段和显式删除 |
| `selectedOrder`、`replacingOrder` | `PromptOrder.init/replacing` | flat／100001／100000／首个有效组优先级；保留其他组及所选组、条目未知元数据 |
| `value` | `value`、`PromptCatalog.projection` | settings/prompts/prompts_unused/extensions 完整结构；本机启停覆盖优先 |
| `replacing` | `replacing`、`PromptCatalog.replacing` | 同值原样返回；未知原始字段；普通项增删；保护既有系统／占位项；无效源行拒绝安全修改 |
| `hostValue` | `hostValue`、字段描述表及目录投影 | 当前预设名只读；Host 设置白名单；统一 100001 公开顺序投影 |
| `replacingHost` | `replacingHost`、`replacingHostPrompts`、`validateHostPrompt` | 补丁键／重复／基线校验；双启停入口一致性；类别与覆盖策略保护；最终对原预设应用替换 |
| `validateExtensions` | `validateExtensions` | regex_scripts、tavern_helper scripts/variables/variales 经原专用通道修改；其他扩展字段保留新增／修改／删除 |
| `merging`、`mergingRows` | 保留本机三方合并器 | 不冲突递归合并、稳定身份行合并、删除与创建冲突、顺序冲突及重复标识拒绝 |
| `HelperImportedVariables.read` | `read`、`StoredTable` | 缺省回退、空表优先、二元组最后同键优先、无效记录跳过、旧角色变量路径 |
| `callPresetContent` | `PresetOperation`、`callPresetContent`、`loadedPreset`、`validatePresetRenderOption` | 当前捕获预设身份、in_use/current/当前名称、render 三值、preset UUID＋baseline |
| `persistPreset` | `persistPreset` | 同值幂等、真实落盘、错误回滚、错误状态与缓存失效 |

公开接口、权限、字段集合、依赖版本及导入格式范围保持不变。
