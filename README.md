# PicSee

一款轻量的 macOS 图片查看器。在 Finder 中打开一张照片，就能按文件夹顺序浏览、复制图中文字，或直接裁剪和标注。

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

## 主要功能

- **浏览照片和视频**　同一文件夹里的照片和视频可以连续查看，也可以只播放照片幻灯片。
- **提取文字**　将光标移到图片中的文字上，拖选后按 `⌘C` 复制。
- **阅读长图**　选择「适合宽度」，将滚轮设为「上下滚动」，就能从头往下阅读。
- **对照看图**　并排打开多个窗口，或将参考图置顶。喜欢一次只看一张，也可以开启单窗口模式。
- **裁剪和标注**　按 `⌘⇧A` 框选区域，添加箭头、文字或马赛克，再复制或保存为 PNG。

<details>
<summary>查看裁剪与标注界面</summary>

<p align="center">
  <img src="Images/preview-edit.png" alt="在 PicSee 中裁剪并标注图片" width="800">
</p>

</details>

支持 JPEG、PNG、GIF、HEIC、WebP、RAW、AVIF、PSD 等格式。部分专业格式依赖 macOS 解码器或文件内嵌预览。[查看支持的图片格式](docs/settings.md#支持的图片格式)

## 设置

看图时按 `⌘,` 或在右键菜单中选择「设置…」，可以调整外观、浏览方式和窗口行为。

> 下图展示新版设置。剪贴板看图、删除前确认等新功能会随新版发布。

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

[查看全部设置](docs/settings.md) · [了解新版剪贴板看图与保存](docs/user-guide.md#从剪贴板打开图片)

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
| 打印图片 | `⌘P` |
| 移到废纸篓 / 撤销 | `⌘⌫` / `⌘Z` |
| 停止幻灯片、退出全屏或关闭当前窗口 | `Esc` |

## 文档与反馈

- [使用指南](docs/user-guide.md) · [设置说明](docs/settings.md)
- [本地开发与测试](docs/development.md) · [打包与发布](docs/release.md)
- [反馈问题](https://picsee.pages.dev/feedback) · [GitHub Issues](https://github.com/houleixx/PicSee/issues)

反馈时请附上 PicSee 版本、macOS 版本和复现步骤。如果只有部分图片打不开，也请注明文件格式。

[MIT 许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
