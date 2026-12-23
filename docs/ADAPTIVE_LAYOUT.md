# iPad 与 iPhone Duo 自适应界面

更新日期：2026-12-15。界面按当前窗口、size class 和系统栏位置布局。最低系统仍为 iOS/iPadOS 18，当前工程使用 Xcode 27.2 SDK 编译。

## 导航与状态

应用连接场景时使用 `UISceneConfiguration(name: nil, sessionRole: session.role)` 创建独立配置，避免把已有会话的代理交回 SwiftUI。常规 iPhone 和 iPad 直接使用系统默认配置。Duo 主窗口仅设置方向代理，窗口与视图树继续由 SwiftUI 的 `WindowGroup` 创建。[Apple 应用及场景代理接入示例](https://developer.apple.com/documentation/swiftui/uiapplicationdelegateadaptor)

`RootView` 的四个目的地共用一个 `TabView`。`tabBarOnly` 将标签的位置交给系统，iPad 的聊天列表独占导航侧栏，Duo 可在侧边呈现标签和工具。紧凑宽度保留根页空白处横滑切换标签。

`CharacterListView` 使用单个 `NavigationSplitView`，宽屏允许并列显示聊天列表和详情，紧凑宽度由系统折叠。侧栏选中 UUID 与首选紧凑列作为当前导航状态保存；每次新启动均从空选择和聊天列表开始，常规宽度显示列表及未选详情，不从存档目标自动进入任何聊天。用户显式选中后，展开/收合保持同一详情。系统按当前窗口决定两列平铺、覆盖或折叠。

创建聊天、分支、选择同角色其他聊天和删除回调沿用真实 UUID；聊天内部的新建/切换通过 `onConversationSelected` 回到侧栏的同一选择通道。搜索过滤、返回列表不清除有效会话身份，删除只清除实际删除的当前 ID。`ChatView` 的身份只随会话变化；尺寸变化本身不重置草稿、消息、展开集合或请求。

聊天列表使用通栏 plain 样式并保留分栏选择，导入和新建操作分居左右。展开到常规宽度时同步列表高亮，保留系统返回时选定的紧凑列。删除当前聊天后恢复列表。有可用会话但未选中时，详情显示选择提示和新建按钮。无会话时显示空态。

系统标签位于顶部时，`ChatView` 把会话标题、角色名与头像放在详情快捷区顶部，其他布局使用导航栏中央标题项。导航栏中央标题两侧各留 8 点，长标题可收紧字距并缩至 85%，保留菜单箭头。返回、分栏按钮与左右快捷工具由系统排列。iOS 26 起，左右快捷工具分别通过 [sharedBackgroundVisibility(.hidden)](https://developer.apple.com/documentation/swiftui/toolbarcontent/sharedbackgroundvisibility(_:)) 退出共享背景分组，由 `ChatShortcutButtonStyle` 提供直径 44 点、图标居中的独立圆形玻璃按钮。iOS 27 起 `ToolbarOverflowMenu` 将更多操作与空间不足时收起的工具放进同一菜单，旧系统保留独立菜单。[Apple 工具栏指南](https://developer.apple.com/design/human-interface-guidelines/toolbars) · [iPhone Duo 工具栏](https://developer.apple.com/videos/play/tech-talks/111462/)

两种标题布局共用会话管理菜单。「更多」和快捷工具设置共用[分组清单](NAVIGATION_AND_SETTINGS.md#更多菜单与快捷工具)。快捷区的预设、API 连接和角色资源与消息共用可读宽度。模型按钮打开连接面板。聊天底色和壁纸延伸至系统栏下方，快捷区材质只向顶部扩展，输入区底色只向底部扩展。两侧的非对称安全区由系统保留，Duo 竖向工具栏下方显示连续的聊天背景。[Apple 背景与安全区](https://developer.apple.com/documentation/swiftui/adding-a-background-to-your-view)

## 阅读、输入与 HTML

聊天正文和输入区共用最大 860 点的居中内容列，窄窗自然填满；背景及系统栏仍铺满当前窗口。输入框在垂直紧凑环境最多三行，其余环境最多六行。实际点击范围和 composer 坐标仍来自原生视图到所属 UIWindow 的转换，不以物理屏幕推导。

`ChatTranscriptView` 观察完整 `geometry.size`；原生列表使用实际 table bounds 同步布局宽度与视口高度。`HelperBrowserView.Coordinator.composerValue` 在消息文档中优先使用该聊天视口，在脚本/其他宿主使用实际 WebView 或所属窗口；没有 `UIScreen.main` 回退。HTML 的 viewport-height 变量、缓存测量 key 和高度代次因此跟随窗口、键盘与侧栏变化，不将消息自身高度反馈为视口。

调整宽高只更新几何、输入代理和测量，不成为作者源码重载条件；原文、版本、权限策略或真实上下文改变仍按既有生命周期重新加载。作者自己的固定像素或不响应 resize 的布局无法仅靠宿主保证适配，实际第三方页面仍需人工确认。

## 工程与窗口范围

`Config/App.xcconfig` 为 iPhone 声明竖屏，为 iPad 声明四个方向。iOS 27.1 起，`TavernAppDelegate` 仅向 iPhone Duo 的应用窗口注册 `DuoSceneDelegate`，场景支持竖屏及左右横屏。机型标识 `iPhone19,4` 取自 Xcode 27.2 的 iPhone Duo 设备资料。真机取 `uname` 的 machine，模拟环境取 `SIMULATOR_MODEL_IDENTIFIER`。新增 Duo 机型时需同步标识。外屏采用场景方向，内屏由系统管理旋转，窗口布局继续使用 size class 和安全区域。[Apple 场景方向](https://developer.apple.com/documentation/uikit/uiwindowscenedelegate/supportedinterfaceorientations(for:)) · [iPhone Duo 内外屏](https://developer.apple.com/videos/play/tech-talks/111461/)

当前 AppStore、composer 和脚本运行选择共享一个前台状态，故 scene manifest 明确只支持一个本应用窗口。工程关闭自动 scene manifest 生成，以免构建过程用默认 true 覆盖显式声明；构建后核对最终 Info.plist，而非只看源文件。它仍支持与其他应用并排、多任务窗口缩放和内外屏切换；没有在本次适配中承诺两个独立 Pocket Tavern 窗口同时操作不同聊天。

## 依据与检查范围

实现核对了本机 iOS 27.1 SwiftUI 公开声明，并参考 [Apple：Prepare your app for iPhone Duo](https://developer.apple.com/videos/play/tech-talks/111461/) 的 size class、当前窗口、安全区域和原生导航建议，以及 [TN3154：NavigationSplitView](https://developer.apple.com/documentation/technotes/tn3154-adopting-swiftui-navigation-split-view) 和 [Apple scene 配置说明](https://developer.apple.com/documentation/uikit/specifying-the-scenes-your-app-supports)。未采用自定义系统栏位置或绕过安全区域的控件，因此不需要自行推断折痕/摄像头区域。

日常仅做应用构建检查，运行与交互由人工验收。人工验收覆盖 iPad 横竖屏、左右分窗与连续缩放，Duo 合拢/展开/旋转时的已选聊天与草稿，键盘和脚本输入代理，HTML 表单/测高、阅读位置、双语和辅助字号。
