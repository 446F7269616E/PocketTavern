# 变更记录 / Changelog

## [1.0.1](https://github.com/446F7269616E/PocketTavern/releases/tag/v1.0.1) · 2026-12-20

- 完整版修复部分聊天脚本未加载、MVU 变量未初始化或回复后未自动更新的问题。兼容旧版角色卡的脚本配置。
- 完整版在输入框上方直接显示前两个扩展操作，其余操作可从「更多」菜单选择。按钮沿用顶部资源按钮的深浅色样式。
- 聊天右侧快捷工具与「更多」菜单分开显示。更新中英文产品文档。

### English

- Fixed chat scripts failing to load and MVU variables failing to initialize or update after replies in the full edition. Added support for older character script settings.
- The full edition shows the first two extension actions above the composer and puts the rest in **More**. Buttons match the resource controls in light and dark modes.
- Separated the chat shortcut from the **More** menu in the navigation bar. Updated the English and Simplified Chinese guides.

## [1.0.0](https://github.com/446F7269616E/PocketTavern/releases/tag/v1.0.0) · 2026-12-17

- 在“数据管理”中[导出和导入整库 ZIP 备份](docs/zh-Hans/DataStorage.md)。运行日志和生成日志支持单条或多选导出。
- 聊天列表可按标题、角色名和最后一条可见消息的预览搜索。调整聊天导航、快捷工具与分屏布局。
- 支持本机检查手动模型配置。已保存的模型密钥默认遮挡。开发者模式增加长文本编辑入口。
- 改进批量响应分片和脚本事件交付，减少流式显示和保存资料时的重复工作。

### English

- [Export and import full ZIP backups](docs/en/DataStorage.md) in Data Management. Export individual or selected runtime and generation logs.
- Search chats by title, character name, or the last visible message preview. Updated chat navigation, shortcuts, and split layouts.
- Check manual model settings locally. Saved model keys are masked by default. Developer Mode adds a long-text editor.
- Improved handling of batched response chunks and script events, with less repeated work during streaming and saves.

## 早期版本 / Earlier releases · 2026-12-12

- 首次提供完整版和商店版未签名 IPA。首次启动可阅读双语条款与隐私政策，通过“聊天入门”配置连接和导入资料。
- 支持流式回复、多版本回复、消息收藏与分支、草稿本、后台接收、回收站和语音朗读。完整版另支持交互脚本和插件。模型和远程语音分别授权。

### English summary

- First unsigned IPAs for both editions. First launch includes bilingual terms and privacy information, followed by Chat Setup for connections and imports.
- Introduced streaming, reply versions, favorites, branches, Draft Notebook, background reception, the Recycle Bin, and speech. The full edition adds interactive scripts and plugins. Models and remote speech use separate permissions.
