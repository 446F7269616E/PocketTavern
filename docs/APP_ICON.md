# 应用图标：奶油像素啤酒杯

应用图标采用像素啤酒杯。前景来自本项目生成的图稿，透明背景由图像编辑工具提取，系统外观由 Icon Composer 合成。

## 资源与分层

- 正式资源：`Sources/TavernPocket/Resources/AppIcon.icon/`，由 Icon Composer 27.1 创建并保存。
- 前景：`Assets/pixel-beer-foreground.png`，1254 × 1254、有透明 alpha；原图用内置 image_gen 做背景提取，杯柄内镂空同样透明。
- 背景：Icon Composer 定义的满版不透明纯白色，RGB 255/255/255（#FFFFFF）；深色为系统 `system-dark`。背景不烘焙到前景素材。
- Mono 背景由系统管理。前景采用原图的自动灰度映射，保留泡沫、酒液、杯缘的层次，供 ClearLight/ClearDark/TintedLight/TintedDark 共用；不制作伪透明静态替代图。
- 分组 `Pixel Beer — Liquid Glass`：缩放 80%，位移 0/0；相对原始素材留出系统遮罩安全空间。图标画布为 1024 × 1024，外部形状与圆角由系统生成。
- 所有外观共享玻璃效果：自动高光、折射强度 15% / 高度 8%、透光 12%、Neutral 阴影 22%，关闭模糊，保持像素阶梯清楚。动态效果来自系统，不在 PNG 中预绘。

## 工程接入

`TavernPocket.xcodeproj` 使用 Apple 声明的文件类型 `folder.iconcomposer.icon`，将 AppIcon.icon 加入应用 Resources。完整版和商店版统一继承 `Config/App.xcconfig` 的 `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`。最低系统为 iOS 18。Xcode 的资源编译器生成旧系统位图及 iPhone/iPad 图标声明。

后续编辑应打开该 .icon，保留透明前景和 Mono 自动映射；不要用带圆角的预览 PNG 替换正式源资源。修改后同步本文和 DEVELOPMENT.md。

## 官方工具预览与复现

在仓库根目录导出默认外观。其他外观可将 Default 换为 Dark、ClearLight、ClearDark、TintedLight 或 TintedDark。

```sh
output=$(mktemp -d)
xcode="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables"
"$xcode/ictool" \
  "$PWD/Sources/TavernPocket/Resources/AppIcon.icon" \
  --export-image --output-file "$output/default.png" \
  --platform iOS --rendition Default --width 1024 --height 1024 --scale 1 --design-generation 27
```

## 构建与人工验收

使用 Xcode 的 Product → Build 或按[双版本构建说明](release/PUBLIC_RELEASE_CHECKLIST.md#对应源码与发行构建)编译。资源编译需要可用的 Xcode 系统服务。保留 AppIcon 和 Swift 宏设置。不同壁纸下的透明、着色、深浅外观、小尺寸识别度与 iOS 18 回退效果由人工检查。

## 官方依据

- [Apple App icons HIG](https://developer.apple.com/design/human-interface-guidelines/app-icons/)
- [Icon Composer](https://developer.apple.com/icon-composer/)
- [Creating your app icon using Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
- [WWDC26 Icon Composer Group Lab](https://developer.apple.com/videos/play/wwdc2026/8012/)：27 的新高光、折射、Mono 透明/着色共用及 Xcode 资源接入方式。
