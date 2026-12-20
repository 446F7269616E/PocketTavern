# SillyTavern 格式兼容与模型契约

本页维护导入时的字段解释、身份和旧档兼容。运行时选取策略见[聊天与提示词](CHAT_COMPATIBILITY.md)，上游仓库及固定版本见[来源表](UPSTREAM_SOURCE_MAP.md)。

## 文件与字段

| 官方入口 | 已核对的规则 | 本地入口 |
| --- | --- | --- |
| [PromptManager.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/PromptManager.js) | `prompts` 定义与 `prompt_order` 中 `identifier` 关联，启用状态来自顺序项；marker 表示运行时数据插槽。旧 `main_prompt`/`nsfw_prompt`/`jailbreak_prompt` 对应固定 identifier。prompt-only 导出也可采用扁平顺序数组。 | `ImportedPreset.promptItems`、`PresetPromptItem` |
| [openai.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/openai.js) | Chat Completion 全局顺序的 dummy ID 为 100001。 | `ImportedPreset.promptOrderGroupIndex` 只在 order 为数组的组中优先选 100001，再选 100000，最后选首个有效组 |
| [world-info.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/world-info.js) | 独立世界书 `entries` 为 uid 字典；嵌入书为数组。`keys/key`、`secondary_keys/keysecondary`、`insertion_order/order`、`enabled/!disable` 对应同一行为。Character Book 的 `extensions.position` 优先于 before/after 字符串。 | `WorldBookEntry.parseEntries(in:)` |
| [characters.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/src/endpoints/characters.js) | 角色书位于 `data.character_book`；case-sensitive、scan depth、role、probability 等附加行为保存在条目 extensions。 | `ImportedCharacter.worldBookEntries` |
| [personas.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/public/scripts/personas.js) | settings 的 `power_user.personas` 为头像标识到名字的映射；`persona_descriptions` 存描述等数据。官方 backup 包含 personas、persona_descriptions、default_persona；`/persona-get` 返回单个人设卡对象。backup 不携带头像文件。 | `PlayerPersona.imported(from:)`、`SillyTavernSettings.playerPersonas` |
| [character-card-parser.js](https://github.com/SillyTavern/SillyTavern/blob/06bde939fb1e9c4c8d8641d810f0a916b5bce127/src/character-card-parser.js) | PNG tEXt 中存 Base64 UTF-8 JSON，关键字不区分大小写；ccv3 优先 chara，同关键字取首次出现。 | `PNGCardMetadataExtractor`、导入后保留原 PNG 作为 avatarData |

## 角色卡脚本与变量

`HelperExtensionTable` 按原始路径读取角色卡 `extensions.tavern_helper` 的对象或键值对数组。重复键取最后一个有效二元组，显式空脚本数组优先于 `TavernHelper_scripts`。脚本目录、来源编辑和新增内容判断共用路径解析，变量面板与 Helper 共用初值来源。旧卡不需要重新导入，编辑单个脚本时保留容器形状及未知字段。

## 预设与世界书开关

- 仅含 `main_prompt`、`system_prompt`、`nsfw_prompt`、`jailbreak_prompt` 或 `post_history_instructions` 字符串的旧预设可直接导入。角色卡、世界书及人设卡仍按各自结构优先识别。
- 发送、原生编辑和 Helper 读写共用顺序组选择。跳过缺失、null 或非数组的 `order`，保留其原始分组。现代预设的显式空数组表示没有选中项，扁平顺序按原顺序处理。
- 预设内嵌正则读取 `extensions.regex_scripts`，规则源开关为 `disabled`；导入保留 raw，不把管理分组或本机覆盖写回预设。聊天正则目录和运行均只使用当前预设。`EmbeddedRegexProjection` 让运行、开关和原生内容编辑使用一致的来源 ID；不增加存档字段，旧 `preset:<UUID>:<源ID或索引>` 覆盖继续生效。上游格式及宿主许可边界见 [正则与性能](CHAT_COMPATIBILITY.md#正则与性能)。
- `ImportedPreset.promptItems` 只返回所选顺序引用的项目，包括关闭的项目。没有有效顺序结构时按 prompts 数组顺序投影；有效空顺序保持为空。未加入顺序的定义不会被偷偷启用。
- `PresetPromptItem.id` 使用稳定 identifier。缺少 identifier 时按源索引生成 `prompt-N`。原始 role、marker、注入位置、深度、顺序均可读取。
- 用户开关分别保存在 `promptEnabledOverrides` 和 `worldBookEntryOverrides`；世界书三态另存 `worldBookEntryModeOverrides`，不改写 raw；helper 合并源状态与覆盖值，恢复源值时删除多余覆盖。旧 `worldBookEnabled` 仅保留编码兼容，解码后为 true，不再作为整本角色书的运行门槛。
- `WorldBookActivationMode` 映射上游 constant/normal/vectorized，常驻优先；独立书向量字段为 `vectorized`，Character Book 为 `extensions.vectorized`，`enabled`/`!disable` 与三态无关。嵌入卡的 `extensions.position` 优先，缺省位置与上游 `convertCharacterBook` 一致：仅 before_char 在前，其余在后。相关本机检索契约和语言限制见 [聊天与世界书](CHAT_COMPATIBILITY.md)。
- `WorldBookEntry.id` 优先 uid/id，回退字典 key 或数组 index；异常重复 ID 使用稳定后缀避免界面身份冲突。解析只投影内容，关键词触发、概率与插入行为由提示词服务负责。
- 未被原生提示词服务解释的扩展字段继续保存在 raw；解析成功不表示所有上游高级运行机制都已实现。

## 人设卡导入

- 全量 settings 从 `power_user` 读取；兼容顶层 personas/persona_descriptions 的官方备份，支持 persona 包装对象、`persona_description`、以及 `/persona-get` 的 name/description/position/depth/role 等单对象。
- 仅有 name/description 的 JSON 与最小 V1 角色卡存在歧义：文件名含 `persona` 或“人设”时识别人设卡，否则保留角色卡识别。使用 type=persona 或 persona 包装也可消除歧义。
- 原头像标识保存在 `sourceIdentifier`。相同来源头像生成稳定 UUID；备份默认项和 settings.user_avatar 用于选择。没有图片文件的备份显示界面占位图；avatar_data/avatarData 或 image data URL 可携带图片。
- `SillyTavernSettings.selectedPersonaID` 为 UUID；上层若合并同名记录并保留旧 UUID，应先通过 sourceIdentifier/name 找到持久化记录，再选择对应 ID。

## 存档兼容

2026-10-18 开场白兼容：AppState.greetingResetCharacterIDs 为可选 Set<UUID>，缺失/nil/空集均关闭全部角色的历史清理。开关只存本机偏好，不改角色 raw；同卡重新导入保留原UUID，因此保留设置。删除角色移除对应UUID，恢复默认设置清空该集合，全部删除仍以新AppState重建。

2026-10-18 消息收藏：界面名称改为“收藏消息”及星形符号，继续复用 ChatMessage.pinnedAt / isPinned 与 ChatQuickTool.pinned 的已存档身份，不迁移或丢失已有收藏。会话列表置顶仍为独立功能。

2026-10-18 消息分支：复用现有 Conversation、ChatMessage 与 ChatMessageVariant 格式，不增加必需存档字段。新会话复制到指定消息为止的历史和创建时的聊天变量，为会话、消息与回复版本重新分配 UUID；源消息当前变量先同步到其复制版本。原聊天、全局/角色/脚本变量及草稿保持各自原生命周期。

2026-10-17 草稿/开发者模式/错误：AppState.developerMode 可选，旧档缺失按关闭；输入草稿另存 ComposerDrafts.json，不把逐键更新写入 AppState。ChatMessage 与 ChatMessageVariant 新增可选 generationError，旧档为 nil，普通插件重建/Helper 回复版本保留；人工编辑清除旧错误。恢复默认设置关闭开发者模式但保留草稿及聊天，全部删除清理草稿文件。来源编辑保持 UUID、关联与运行开关覆盖，不把编辑器草稿当作原始数据提前保存。

2026-10-17 开发者编辑：`AppState.developerMode` 可选字段，旧档缺失/false 均为只读，恢复默认偏好清除该选项。开发者模式通过准确源 UUID/脚本管理 ID 与原始 JSON 路径编辑，保存时核验源快照和恢复代号，不改变角色/预设/插件 UUID、来源、头像或独立开关覆盖。原始 JSON 的保留契约适用于导入与运行；用户显式编辑的节点写回源，未知兄弟字段保持。没有显式 ID 的脚本在首次编辑时写入原生成 ID，防止正文变化使变量/开关身份漂移。JSON 校验或写盘失败保留原存档/内存与编辑草稿。

2026-10-17 消息动作与快捷工具：ChatMessage 新增可选 pinnedAt，缺失为未置顶；置顶为整条消息级状态，切换回复版本不改变它。原生插件重建保留此字段。AppState 的可选 chatTools 缺失或工具字符串未知时，leading 回退 latest，trailing 回退 automatic；旧档明确保存 pinned 或其他工具时保留。编辑捕获消息与 activeVariantID，仅修改原文并同步当前版本，删除同样校验原版本；同会话生成期间禁止编辑/删除，保留请求快照一致性。

历史深度迁移曾使用 renderDepthPolicyVersion 将默认 12 改为 3；现行消息显示已改为 automaticExpandedMessageCount，2...5、默认 2，只计模型回复。旧 renderDepth/runMessageScripts 不参与现行策略，原始数据保留。

2026-10-17 相册背景：AppState 新增可选 `chatBackground`，旧档缺失为 nil；只保存 UUID 与模糊度，不保存相册标识或原始照片。图片文件独立位于 App 专有 Backgrounds 目录；丢失时回退主题底色，不破坏存档。恢复与隐私契约见[主题背景与恢复](APPEARANCE_AND_RECOVERY.md)。分块输出缓冲仅在内存；输入草稿由独立 ComposerDrafts.json 保存，不增加主聊天存档的逐键写入。

2026-10-17 主题：AppState 新增可选 chatAppearance、importedTheme，缺失时默认系统样式并继承已有 settings.power_user 的可识别颜色。独立主题 JSON 保留 raw；本机颜色覆盖与导入源分离。颜色读取 hex / RGB(A) / 百分比 RGB 与常用色名，数值夹取有效区间；字号 12–36、额外行距 0–16。显式 theme、power_user 及 extensions.theme/tavern_helper.theme 可参与预设展示设置，未识别 CSS 保留给 WebKit，不注入 API 请求。

2026-10-17 条目命名：Conversation 新增 usesDefaultTitle，旧档缺失时仅在默认名称且没有用户消息时为 true；显式 false 保留手动命名。显示名称避重不修改 UUID、角色关联、原始 JSON 或脚本身份。卡、预设、世界书仍按同名重新导入更新；人设卡仍按来源/名字原规则合并。插件包本机名称独立于 manifest，按 ID 更新时保留。

2026-10-17 世界书迁移：新增 `ImportedCharacter.worldBookEntryModeOverrides`，旧档缺失按空字典解码，保留源三态和源启用状态；来自更高版本但本机不认识的模式字符串覆盖被忽略，退回源状态，不导致整个存档加载失败。源 JSON 保持原样。源启用状态以顶层 enabled 优先，其次 extensions.enabled，再取顶层/扩展 disable 的反值；显式 enabled=false 不被 extensions.disable=false 覆盖。旧 `worldBookEnabled=false` 不再阻止整本角色书，原有单条覆盖保持。重新导入保留角色 UUID、启用覆盖和模式覆盖。向量缓存只在内存，不写存档，不修改原卡/书内容。

2026-10-17：Conversation.isPinned 缺失按 false 解码；ChatMessage.variants/selectedVariantIndex 缺失按 nil 保持旧单版本消息。版本持久化正文、思考、生成状态、时间及消息变量，原生插件重建保留这些字段。旧 APIProfile.isEnabled=false 与 reasoning 覆盖在加载后统一迁移为可选连接及自动思考行为，保留字段以兼容旧存档编码，不再作为运行门槛。

ChatMessage 新增可选 reasoning 与 generationState（completed/stopped/failed）；APIProfile 新增可选 reasoning 参数和绑定模型 ID 的 modelThinking 能力。旧档缺少字段仍按 nil 解码；思考展示无需存档开关。脚本 extra.reasoning 读写投影到原生字段，新增数据不重复存储；普通插件消息重建保留这些字段。流式临时 GenerationDraft 不写入存档，停止/中断后已有部分内容才归档。

AppState.theme 保存主题色，旧档缺少该字段时使用蓝色。移除“默认身份”设置界面，但保留 userName 存储与旧档宏展开行为；人设卡的选择与导入保持独立。Conversation.selectedGreetingID 为可选字段，旧档缺失时解码为 nil，再以匹配的首条内容推断显示；不重写原角色卡的开场白字段。

2026-10-16 新增可选 runtimeSettings、正则/脚本开关覆盖、可恢复移除 ID、分作用域 helperVariables；缺失字段按旧档兼容默认值解码。消息 data/extra/hidden 为可选字段。旧默认助手入口不再展示，原生运行设置迁移时保留明确的渲染/脚本偏好，不再沿用旧占位插件的 enabled 门槛；旧脚本变量保留旧键并复制到来源命名空间。

AppState、ImportedPreset、ImportedCharacter 与 Conversation 自定义解码：旧存档缺少新增字段时补充默认值，旧角色卡头像默认 nil，世界书总开关默认 true，开关覆盖默认空。旧 settings 人设卡可迁入 AppState；新存档显式 selectedPersonaID=null 保留玩家的取消选择。消息等必要字段无法解码时由持久化层保留原存档并提示。派生字段 `Conversation.listPreview` 可选，缺失或解码失败时按无摘要处理，进入会话后由原始消息和当前显示正则重建。详见[会话预览](CHAT_PAGE_IMPLEMENTATION.md#聊天列表预览)。

JSONValue 的整数读取使用精确安全转换；过大或非整数的值不再触发 Int 转换崩溃。未知 JSON 字段保持原树，运行状态独立存储。

脚本树展开保留上游提供的非空 ID；缺失 ID 时按 scope、完整树索引路径、name 与 content 的长度前缀编码生成 SHA-256 标识。同一树的重复投影保持身份稳定，同内容的不同路径脚本拥有独立身份。Conversation 的兼容解码覆盖原有字段及后续可选字段；unreadAssistantReplyIDs 缺失为空，不将旧回复标为未读。缓存数量配置保存在运行偏好中，缺失/异常归一化至 1...3、默认 2；不改变消息格式。AppState 初始空会话仍保留。
