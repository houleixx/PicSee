# PicSee

PicSee 是一个面向 macOS 的轻量级图片查看器，主打“Finder 双击即开、看完即退”。它支持滚轮缩放、键盘切图、OCR 选字复制、图片裁剪与标注，并同时兼容 Apple Silicon 与 Intel 芯片。

**[下载 PicSee（DMG）](https://picsee.pages.dev/download/PicSee.dmg)** · [官网](https://picsee.pages.dev/) · [GitHub Releases](https://github.com/houleixx/PicSee/releases/latest) · [更新日志](CHANGELOG.md)

适用于 macOS 14 及以上版本，支持 Apple Silicon 和 Intel Mac。

<p align="center">
  <img src="Images/preview.png" alt="PicSee 看图窗口和底部工具栏" width="800">
</p>

## 快速开始

1. 打开下载的 DMG，将 PicSee 拖到「应用程序」。
2. 在 Finder 中右键点击一张图片，选择「打开方式 → PicSee」。
3. 按 `←` 或 `→` 浏览同一文件夹，滚动鼠标滚轮或双指捏合缩放图片。

如果想让切图顺序跟随 Finder，可在系统询问时允许 PicSee 控制 Finder。无法读取排序时，PicSee 会按文件名浏览。

## 核心功能

- **跟着 Finder 翻图**　按熟悉的排序浏览照片和视频，或一键播放照片幻灯片。
- **大图看细节，长图顺着读**　超大静态图先显示预览，放大时按需绘制细节。长截图可适合窗口宽度，用滚轮上下阅读。
- **直接复制图片里的字**　拖选识别出的文字，按 `⌘C` 复制，再粘贴到文档里。
- **随手查看剪贴板**　在看图窗口按 `⌘V` 打开截图，按 `⌘S` 保存。临时图片关闭或替换后会丢失。
- **并排对照或单窗口浏览**　把参考图置顶，继续翻看其他图片。开启单窗口模式后，新打开的图片会复用同一窗口。

支持 **21 类图片、60 个扩展名**，包括 JPEG、PNG、HEIC、WebP、RAW、AVIF 和 PSD。部分专业格式依赖系统解码器或内嵌预览。[查看格式说明](docs/settings.md#支持的图片格式)

## 裁剪与标注

在看图窗口按 `⌘⇧A`，拖动框选区域，也可以输入精确的像素宽高。用箭头指明位置、加文字说明，或用马赛克遮挡隐私。完成后直接复制或另存为 PNG，保留原图。

<p align="center">
  <img src="Images/preview-edit.png" alt="PicSee 裁剪选区和标注工具栏" width="800">
</p>

[查看裁剪、标注与导出方法](docs/user-guide.md#图片裁剪与标注)

## 设置

看图时按 `⌘,` 或在右键菜单中选择「设置…」，可以调整外观、浏览方式和窗口行为。

首次直接启动会进入「打开方式」，之后进入「通用」。在「通用」中可以开启删除前确认，也可以选择是否记住上次保存的位置和格式。

<p align="center">
  <img src="Images/preview-settings.png" alt="PicSee 通用设置，包含语言、Dock 图标、删除确认和文件保存" width="700">
</p>

### 设置为默认图片查看器

进入「设置 → 打开方式」，勾选希望交给 PicSee 的格式，点击「设为默认」。本次取消勾选且原由 PicSee 打开的格式会改用「预览」。

<details>
<summary>查看打开方式界面</summary>

<p align="center">
  <img src="Images/preview-default.png" alt="选择默认使用 PicSee 打开的图片格式" width="700">
</p>

</details>

[查看全部设置](docs/settings.md) · [剪贴板看图与保存](docs/user-guide.md#从剪贴板打开图片)

## 常用快捷键

| 操作 | 快捷键 |
| --- | --- |
| 上一张 / 下一张 | `←` / `→` |
| 放大 / 缩小 | `⌘↑` / `⌘↓` |
| 向左 / 向右旋转 90° | `⌘←` / `⌘→` |
| 进入或退出全屏 | `F` |
| 置顶或取消置顶 | `⌃⌘T` |
| 复制选中文字 | `⌘C` |
| 裁剪与标注 | `⌘⇧A` |
| 打开剪贴板图片 / 保存临时图片 | `⌘V` / `⌘S` |
| 打印图片 | `⌘P` |
| 移到废纸篓 / 撤销 | `⌘⌫` / `⌘Z` |
| 停止幻灯片、退出全屏或关闭当前窗口 | `Esc` |

## 技术概览

PicSee 使用 Swift 6、AppKit 和 SwiftUI 开发，为 Apple Silicon 和 Intel 提供同一个通用安装包。图片解码使用 ImageIO，文字识别在 Mac 本机完成。

[了解图片加载、剪贴板与设置同步](docs/development.md#技术概览) · [构建与测试](docs/development.md#构建与测试) · [打包与发布](docs/release.md)

## 文档与反馈

- [使用指南](docs/user-guide.md) · [设置说明](docs/settings.md)
- [反馈问题](https://picsee.pages.dev/feedback) · [GitHub Issues](https://github.com/houleixx/PicSee/issues)

反馈时请附上 PicSee 版本、macOS 版本和复现步骤。如果只有部分图片打不开，也请注明文件格式。

[MIT 许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
