# 用户资源与系统存储管理

更新日期：2026-12-16。

面向用户的独立存储文档为[简体中文](zh-Hans/DataStorage.md)和[English](en/DataStorage.md)，覆盖公开用户目录、私有状态、JSON/图片格式、系统文件保护、备份及删除；本文件保留实现契约。

## 模块目录

| 模块 | 职责 |
| --- | --- |
| `Services/AppResourcePaths.swift` | Documents/TavernPocket 用户文件与 Application Support/TavernPocket 私有文件的统一根目录 |
| `Services/StatePersistence.swift` | 旧整库迁移、逐项权威文件、私有索引、串行写入、文件协调与事务恢复 |
| `Services/RecycleBin.swift`、`Views/RecycleBinView.swift` | 回收站分类、文稿定位、容量统计和逐项恢复/清空入口 |
| `Services/AppStore.swift`、`AppStore+Chat.swift` | 资源删除同步、原聊天生成取消、变量/输入/脚本及缓存清理 |
| `Services/PluginResourcePersistence.swift`、`PluginManager.swift` | 独立插件记录、私有索引、旧库/原始包迁移和外部删除合并 |
| `Services/ChatDraftNotebookPersistence.swift` | 草稿逐项协调读写、外部修改冲突校验 |
| `Services/ChatBackgroundStore.swift` | 背景图迁移、读取协调、派生图缓存与缺失回退 |
| `Services/GenerationBackgroundExecution.swift`、`AppStore+BackgroundGeneration.swift`、`AppStore+GenerationVariables.swift` | 逐操作恢复文件、按聊天临时变量、旧档解码迁移与独立清理 |
| `Views/CharacterListView.swift` | 对应聊天文件实际磁盘占用 |
| `Info.plist` | `UIFileSharingEnabled`、`LSSupportsOpeningDocumentsInPlace` |

## 文件与身份

用户资源位于 `Documents/TavernPocket`。`Chats`、`Characters`、`Presets`、`World Books`、`Personas` 和 `Themes` 分别保存独立 JSON，文件以可读名称及原资源 UUID 命名，内容使用版本 1 包装。聊天文件保留完整消息、回复版本、收藏、未读及 Helper 数据，不裁剪原文或为迁移重建 UUID。`Drafts/<UUID>.json` 保存全局草稿；`Plugins` 保存逐插件记录，原始文件包位于 `PluginSnapshots`；背景图片位于 `Backgrounds`。

`Character Drafts` 保存处于编辑中的角色卡。完成后以相同 UUID 移入 `Characters`，用户仍需显式创建新会话。编辑与删除检测同一资源的外部改动。`Drafts` 中的草稿文件兼容没有标题和置顶字段的旧记录，标题与置顶更新沿用原 UUID 和文件路径。逐消息生成日志默认仅存在当前进程内，用户主动导出的 JSON 独立保存。

私有 `state.json` 使用版本 1 索引包装，保存应用偏好、连接设置、选中项与资源索引。原始导入设置可能包含未知敏感字段，继续私有保存；API 密钥位于既有 Private 目录，后台回复恢复记录位于 GenerationRecovery，两者不公开到 Documents。

临时生成变量在 `state.json` 的 `pendingHelperGenerationVariables` 按聊天 UUID 分别保存，保留 operation/message/variant 身份；旧 `helperGenerationVariables` 单条字段仅用于解码迁移。后台恢复文件为 `GenerationRecovery/<operation UUID>.json`，允许多聊天记录并存，旧 `InterruptedGeneration.json` 继续可读。保存、恢复及清除均核对原操作，不覆盖其他聊天；删除目标聊天同步过滤临时变量及其恢复记录。进程内聊天的配置选择与连接绿灯不作为新持久字段保存。

`ComposerDrafts.json` 和 `plugins-index.json` 同属 Application Support 私有目录。`Private` 及 `GenerationRecovery` 排除系统备份；其余 Documents/Application Support 内容可按系统设置进入备份。专用密钥为 UTF-8 文件，使用目录/文件访问权限及首次解锁后可用的系统文件保护，不调用 Keychain。普通 JSON、原始包和图片没有额外应用层加密，导入文件自带凭据不享有专用密钥目录的排除备份规则。WebKit 使用 nonpersistent data store；数据流与外部接收方见双语隐私政策，不能将“本地存储”扩写为“只可能访问模型”。

App 只登记系统公开文件共享能力，不使用私有存储设置接口。Apple 说明公开 Documents 后，系统“文件”与 Storage Settings UI 可以展示用户文件并逐项移除；具体层级、排序和系统统计刷新由 iOS 管理。

## 整库备份与导入

「设置 → 数据管理」导出标准 ZIP。输入草稿和草稿本提交后，主状态通过 `StatePersistence.enqueueSave` 提交给串行 writer，界面异步等待。AppBackup 在后台协调读取用户目录，将版本头、长度、JSON 清单、文件原文及 SHA-256 流式送入 BackupZIP。系统 zlib 以 Deflate 压缩为单个 `PocketTavern.ptbackup` 条目，按大小选用 ZIP64。导出阶段展示进度和取消，完成后由 `UIDocumentPickerViewController(forExporting:asCopy:)` 打开系统保存界面。选择器结束或导出失败后清理临时文件。生成、下载或恢复期间暂停整库操作。

两版都接受应用导出的 ZIP 和旧版 `.ptbackup`。ZIP 入口限定为应用写出的单条目布局，核对固定名称、头部、中央目录、文件长度及 CRC32，解压到私有临时文件，再复用内层 SHA-256 与资源校验。ZIP 文件名不参与解压路径计算。插件 ZIP 继续走独立导入流程。

备份包括公开资源目录、两类草稿、插件和快照、背景、回收站、私有状态和插件索引，完整版另保存两项调试显示偏好。只允许列出的私有文件。排除专用凭据、生成恢复目录、运行日志和缓存。导入资料内的原始字段按原文保留。应用接受条款的记录留在设备上。

用户确认替换后，先在临时目录解包，拒绝越界路径、重复文件、错误长度、无效校验值和无法读取的主索引。新 writer 复用主资源解码和身份检查，另读取输入草稿、草稿本和插件记录。清除临时生成变量，重置外部资源决定。切换前暂停写入与运行任务，BackupInstallation 协调移动两棵目录，重命名暂存目录提交。启动时先回滚未提交替换或完成已提交清理，再初始化资料读取。导入成功后重建索引所有者、草稿、插件和视图，清除原密钥、模型与语音许可和插件执行授权。

共享目录根部的其他独立文件和目录、资源目录内单独存放的本应用 ZIP 备份及 `.ptbackup` 文件均保留在本机，导出时不递归打包已有备份。切换前先复制到待安装目录，复制失败即停止替换。

人工验收覆盖大库导出进度与取消、系统保存位置、ZIP 和旧备份的跨版本导入、同名文件与回复版本、草稿和回收站恢复、异常中断和空间不足、无效备份保留原库、重新配置密钥与授权、两类日志的筛选和多选。自动验证限于构建。

## 迁移和写入

串行 writer 按资源类型和 UUID 保留最近成功读取或提交的模型值，复用值类型的写时复制存储。常规保存时，模型值与上次提交相同且有对应索引记录的资源沿用原路径和散列。发生变化时才编码文稿并计算一次新散列。每次保存仍检查文件缺失，替换前核验磁盘原件，指定资源的显式冲突检查独立执行。回收站需要完整文稿，单独编码选中的资源。

事务提交成功后才替换已提交值，单聊天摘要写入只同步该会话。删除全部资料时同时清空记录和模型值。生成归档完成后，若终态事件期间 AppState 没有变化，可省去重复保存。文件容量未变化时不重新发布列表容量。

聊天文稿的可选 `listPreview` 保存最近一条可见消息的显示摘要或占位类型。旧档缺少此字段时，列表暂用“消息”，空聊天仍显示“开始聊天”。进入该会话后按当前显示规则补齐。常规消息操作、后台归档和恢复把摘要写在原聊天事务内，保留消息原文及时间排序。

仅因进入聊天而发生的摘要变化，由 `StatePersistence.enqueuePreviewSave` 交给同一串行写入队列。按资源索引和文件散列校验当前磁盘文稿，核对角色、末条可见消息、活动版本、内容和深度后，只改该文稿的摘要和私有索引。已删除的会话跳过，外部改动冲突保留原文件。清除全部资料前等待队列排空。摘要更新不提交会话选择或重编码整库。

旧版整库先解码为原 AppState，再写入独立文件及私有索引。主状态 writer 在同一串行队列持有索引及删除记录；同步事务和生成前异步保存共用该队列，避免旧快照晚写。队列封装是 `StatePersistence` 的 Sendable 同步依据，调用方不访问其可变索引。

协调写入同时覆盖用户资源根目录和私有状态文件，并使用系统返回的 URL。资源写入前将原文件暂存到私有事务目录；索引原子提交 transaction UUID 后才清理备份。中断事务下次读取/写入时核对提交 ID，回滚未提交内容。文件损坏、UUID/格式不符或外部内容冲突均保留文件并报告错误；文件尺寸统计失败不把已经提交的写入误报为失败。

插件先保存独立记录再原子替换私有索引；旧记录在提交后清理。保存前在同一目录协调期内合并磁盘删除与外改，避免陈旧运行状态覆盖用户文件。草稿编辑核对原值，外删不重建、外改不覆盖；新建条目采用新 UUID。

新导入的预设保存由原导入名与规范化 JSON 计算的内容指纹。同一来源再次导入时保留原 UUID、手动提示开关、本地编辑和关联。内容有差异的同名导入分配新 UUID 和独立显示名。旧资源首次遇到原名称及原始 JSON 精确相同的导入时补记指纹。历史上已被覆盖的版本可从原文件重新导入。手动提示开关及脚本预设保存经同一资源事务校验原文件，保存失败恢复内存状态。

## 系统删除与接口交互

主资源在启动、回前台及每次持久化前核对文件存在性。缺失资源形成当前 writer 的删除记录，过滤已排队的旧快照。系统“文件”或储存空间直接移除的文件以磁盘状态为准。外部删除角色卡会清理关联聊天的运行状态、变量、开关和选择。应用外直接删除聊天文件不进入应用回收站，检测到删除后清除对应的输入草稿。

回前台先处理删除，再激活聊天文档和来源运行面。删除预设等资源时撤销旧脚本宿主并清理展示缓存；删除插件记录时移除相应原始包并停止旧运行上下文。外删背景图后重新读取并使用颜色回退。后台恢复记录只对仍存在的原聊天/目标消息恢复，并按操作 UUID 去重；目标已删除时清除恢复记录。

“恢复默认设置”保留聊天、库、草稿、回收站及凭据；“删除全部数据”暂停相关 writer，把专有 Documents 和 Application Support 目录一起暂存并移除，再重置内存索引。

## 回收站（2026-11-25）

应用内显式删除聊天、角色卡、角色草稿、预设、独立世界书、人设卡、草稿本条目、插件和当前背景图片时，写入 `Documents/TavernPocket/Recycle Bin/<类型>/<UUID>/`。`info.json` 存标题和移动时间，`resource.json` 或 `resource.jpg` 存实际文稿，插件原始包一同保留。回收站无过期或自动清理规则。API 连接与其凭据、消息级删除和脚本移除沿用各自的设置/记录操作。

主资源及背景的移动、恢复在同一文件事务中提交活动索引和回收站文稿，使用原 UUID，防止覆盖活动文件。同名条目按库使用唯一显示名。移除角色卡及其聊天是同一操作，但按类型分别显示。恢复聊天时，如果角色卡也在回收站，会同时恢复对应的角色卡。结束被移出聊天的生成和宿主，保留完整的已保存会话和私有输入草稿。清空时同时清除这些聊天的私有输入草稿。草稿本沿用逐项文件协调和原 UUID。插件先保存记录与原始包，再提交活动库索引，失败保留可用副本。

## 空间口径和验证

聊天行显示对应聊天 JSON 的 `totalFileAllocatedSize`，依次回退至 `fileAllocatedSize`、`fileSize`；不把共享角色卡、插件和私有设置重复计入每条聊天。新建、保存和前台同步后更新尺寸，流式正文未归档前不计入聊天文件。

回收站页面汇总回收文件分配尺寸，插件原始包计入。Documents 继续以开放就地访问和文件共享公开，iOS 会将回收站文件计入 Pocket Tavern 的“文稿与数据”，文件的系统层级、分项和刷新时机由 iOS 决定。

按项目约定只进行 Xcode 构建，不运行应用、模拟器、自动测试、作者脚本或模型 API。系统存储布局、外部删除和真机后台时长留人工验收。

## 官方依据

- [Apple iOS Storage Best Practices](https://developer.apple.com/videos/play/tech-talks/204/)：公开 Documents、系统存储逐项删除及私有目录选择。
- [UIFileSharingEnabled](https://developer.apple.com/documentation/bundleresources/information-property-list/uifilesharingenabled) 与 [LSSupportsOpeningDocumentsInPlace](https://developer.apple.com/documentation/bundleresources/information-property-list/lssupportsopeningdocumentsinplace)。
- [NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator)：协调访问和回调 URL。
