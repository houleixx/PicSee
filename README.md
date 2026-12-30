# PicSee

PicSee 是一个面向 macOS 的轻量级图片查看器，主打“Finder 双击即开、看完即退”。它支持滚轮缩放、键盘切图、OCR 选字复制、图片裁剪与标注，并同时兼容 Apple Silicon 与 Intel 芯片。

**[下载 PicSee（DMG）](https://picsee.pages.dev/download/PicSee.dmg)** · macOS 14 及以上 · [官网](https://picsee.pages.dev/) · [更新日志](CHANGELOG.md) · [历史版本](https://github.com/houleixx/PicSee/releases)

<p align="left">
  <img src="https://picsee.pages.dev/github-images/preview.png?v=0.2.127" alt="PicSee 看图窗口、右侧缩略图列表和底部工具栏" width="800">
</p>

### 核心功能

- **按 Finder 顺序翻图**　用方向键浏览同一文件夹的照片和视频，也可以用幻灯片自动播放照片。
- **按星级选片（0.3.1）**　在「设置 → 外观」打开「启用星级评分」，按 `1`–`5` 评分、`0` 清除。两种总览均可按星级筛选当前文件夹。评分只保存在本机，不修改原文件。 两种总览均支持 `⌘ A` 全选筛选结果、`⌘ 单击` 多选、`⇧ 单击` 连续选择；拖拽复制原始文件，按住 `⌘` 开始拖拽则移动。顶部问号可查看快捷键。Finder 拖拽复制的新文件不会自动继承评分；PicSee 内置复制到、移动到会同步评分。两种总览支持从空白处拖动框选和按名称、时间、大小、星级排序，默认跟随 Finder；独立窗口还支持文件名搜索和批量重命名；输入前缀时实时预览全部新文件名，按当前顺序编号，发现重名冲突时禁止确认。
- **图片总览**　默认隐藏右侧缩略图，点击底部九宫格可展开或收起三列缩略图，并记住上次状态。右键点击九宫格可切换「独立窗口」和「右侧列表」。使用右侧列表时，切图和缩放都保持窗口大小。独立窗口模式下，点击九宫格可打开、恢复或关闭总览窗口。
- **查看大图和长截图**　超大图片先显示预览，放大后按需加载细节。阅读长截图时，可选「适合宽度」，再将滚轮设为「上下滚动」。
- **提取文字**　直接拖选图片里的文字，按 `⌘C` 复制。文字识别在 Mac 本机完成。
- **查看剪贴板图片**　在看图窗口按 `⌘V` 打开临时图片。关闭或替换前，按 `⌘S` 另存为。
- **对照看图**　将参考图置顶，在其他窗口翻图。也可以开启单窗口模式，让新图片在当前窗口打开。

支持 [21 类图片、60 个扩展名](docs/settings.md#支持的图片格式)，包括 JPEG、PNG、HEIC、WebP、RAW、AVIF 和 PSD。部分专业格式依赖系统解码器或内嵌预览。

### 裁剪与标注

按 `⌘⇧A` 框选区域，或输入精确的像素宽高。添加箭头、文字或马赛克后，直接复制或另存为 PNG，原图保持不变。

<p align="left">
  <img src="https://picsee.pages.dev/github-images/preview-edit.png?v=0.2.126" alt="PicSee 裁剪选区和标注工具栏" width="800">
</p>

### 快速上手

1. 打开 DMG，将 PicSee 拖到「应用程序」。
2. 在 Finder 中右键点击图片，选择「打开方式 → PicSee」。
3. 按 `←` 或 `→` 翻图，用滚轮缩放，按 `Esc` 关闭普通看图窗口。

如需跟随 Finder 排序，请在系统询问时允许 PicSee 控制 Finder。无法读取排序时，PicSee 会按文件名浏览。

### 设置

看图时按 `⌘,` 打开「通用」，可以开启删除前确认，或选择是否记住上次保存的位置和格式。

<p align="left">
  <img src="https://picsee.pages.dev/github-images/preview-settings.png" alt="PicSee 通用设置，包含语言、Dock 图标、删除确认和文件保存" width="800">
</p>

<details>
<summary>设置为默认图片查看器</summary>

首次直接启动 PicSee 会进入「打开方式」，之后可从设置侧栏进入。勾选图片格式后点击「设为默认」。本次取消勾选且原由 PicSee 打开的格式会改用「预览」。

<p align="left">
  <img src="https://picsee.pages.dev/github-images/preview-default.png" alt="选择默认使用 PicSee 打开的图片格式" width="800">
</p>

</details>

<details>
<summary>常用快捷键</summary>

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

</details>

### 文档与反馈

PicSee 使用 Swift 6、AppKit 和 SwiftUI 开发，通过 ImageIO 解码图片。Apple Silicon 和 Intel Mac 共用一个安装包。

- **使用**　[看图指南](docs/user-guide.md) · [裁剪与标注](docs/user-guide.md#图片裁剪与标注) · [设置说明](docs/settings.md)
- **开发**　[技术概览](docs/development.md#技术概览) · [构建与测试](docs/development.md#构建与测试) · [打包与发布](docs/release.md)
- **反馈**　[问题反馈](https://picsee.pages.dev/feedback) · [GitHub Issues](https://github.com/houleixx/PicSee/issues)

[MIT 许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
