# PicSee 开发指南

[返回 PicSee 首页](../README.md)

## 技术概览

- **窗口与画布**　[WindowManager](../Sources/PicSee/App/WindowManager.swift) 决定新建或复用窗口。[ImageViewerViewModel](../Sources/PicSee/Viewer/ImageViewerViewModel.swift) 管理当前图片和浏览状态，[ImageCanvasView](../Sources/PicSee/Viewer/ImageCanvasView.swift) 处理缩放、平移与选字。超大静态图先显示预览，再按可见区域绘制细节，具体阈值见[性能与回归检查](#性能与回归检查)。
- **剪贴板**　[ClipboardImage](../Sources/PicSee/Viewer/ClipboardImage.swift) 读取图片数据并通过 ImageIO 解码。每次粘贴都有独立的内存标识，不参与文件夹翻页或移到废纸篓。保存成功后，[SavePreferences](../Sources/PicSee/App/SavePreferences.swift) 按用户偏好记录目录和格式。
- **设置同步**　[SettingsWindowController](../Sources/PicSee/App/SettingsWindowController.swift) 管理设置窗口和分页。[ViewerPreferences](../Sources/PicSee/App/ViewerPreferences.swift) 从 UserDefaults 读取偏好，收到本地或跨进程通知后刷新。移动设置项时沿用原有存储键。新增选项需同时检查默认值、写回和恢复默认设置，并在[偏好测试](../Tests/PicSeeTests/ViewerPreferencesTests.swift)中验证重启后的行为。

## 运行环境

- macOS 14 及以上
- Xcode Command Line Tools 或完整 Xcode
- Swift 6

## 项目结构

```text
Sources/PicSee/App/         应用生命周期、窗口管理、打开图片路由
Sources/PicSee/Navigation/  同目录图片导航
Sources/PicSee/Viewer/      图片显示、缩放、OCR 选字、键盘交互
Scripts/                    本地构建脚本（app / dmg）
Tests/PicSeeTests/          单元测试与 OCR 回归测试
```

## 构建与测试

```bash
swift test
PICSEE_SKIP_LOCAL_INSTALL=1 Scripts/build-app.sh
```

默认使用临时签名，产物位于 `build/PicSee.app`。省略 `PICSEE_SKIP_LOCAL_INSTALL=1` 会同时安装至 `/Applications/PicSee.app`，需要目标目录写入权限。指定版本号和构建号的示例如下。

```bash
PICSEE_SKIP_LOCAL_INSTALL=1 PICSEE_VERSION=0.2.120 PICSEE_BUILD_NUMBER=120 Scripts/build-app.sh
```

分组运行 Swift 测试：

```bash
bash Scripts/test-swift.sh logic
bash Scripts/test-swift.sh ui
bash Scripts/test-swift.sh all
```

`logic` 包括加载状态、导航、编辑模型、更新回滚及文件操作回归；`ui` 包括真实窗口、呈现层、OCR、Core Image、剪贴板、Finder 脚本和跨进程／系统文件类型注册验证，需要正常的 macOS 桌面会话。桌面测试按独立进程运行 Swift Testing 套件，避免不同套件争抢应用焦点。分组定义位于 `Scripts/test-swift.sh`，也可传入 SwiftPM 的过滤和构建选项。

发布工作流调用 `.github/workflows/check.yml`，先检查逻辑测试、本地化、网站语言和 DMG 脚本，再构建、验证和发布安装包。

## 性能与回归检查

最长边超过 8192 像素或总像素超过 6400 万的单帧静态图片（包括 JPG、PNG 等）先在后台解码最长边 2048 像素的预览，适合窗口时不创建原图大小的显示位图。放大后按可见区域分块绘制原图细节，避免单个超大 GPU 纹理造成白屏或显示异常；恢复适合窗口及切图时异步释放细节缓存。原始像素尺寸和 EXIF 方向仍用于缩放、裁剪和导出，100% 可到达原始像素比例。首次放大仍可能产生较高的源图解码内存，具体开销取决于系统解码器和图片格式。

超大图片按 EXIF 方向生成正向全分辨率位图时，优先保留原图的 RGB 色彩配置。超大图片 OCR 使用已校正方向的预览，极小文字的识别精度可能降低；裁剪使用源图像素，缩小导出按目标尺寸解码，整图输出仍受下述内存预算限制。没有达到超大图阈值的较大静态 8 位 RGB PNG 沿用窗口预览优化；其余普通图片以及动画保持原有加载路径。

超大图的复现方法、性能数据与验证范围见[验证记录](verification/2026-10-12-large-image-display.md)。

正式应用在后台串行加载和验证图片，目录扫描与 Finder 排序不会阻塞看图主线程。快速连续翻页按需查找相邻项目，沿用上次请求的位置，以最新请求为准，迟到的加载结果不会覆盖当前图片；外部打开失败保留原图、缩放、旋转和编辑状态。幻灯片在新图片加载完成后才开始下一个完整间隔。

首次打开图片不预取。手动翻页成功后，只预取浏览方向的下一张，并缓存刚看过的图片；停止翻页后不会继续扫描加载。预取使用独立的串行解码器，切到正在预取的图片时复用同一次加载，反向翻页不会等待无关预取。每个窗口最多缓存两张额外图片，预算为物理内存的十六分之一、最多 128 MiB，按解码像素和文件大小估算；动画和超预算图片跳过预取。外部打开、删除和恢复图片会清空缓存，文件修改或删除后不会复用缓存内容。

所有窗口合计的相邻图片缓存预算为单窗口的两倍，最多 256 MiB，超出时优先淘汰最近最少使用的图片。此预算不含当前显示的图片和解码中的临时内存。系统发出内存压力警告时，PicSee 会清空相邻图片缓存、暂停预取并异步释放超大图细节缓存。压力恢复正常后，后续手动翻页可重新预取。

文件大小、图片尺寸与图片参数随图片加载取得一次，缩放、平移及语言切换不会重复读取文件。重新打开当前图片时，若文件的修改时间、大小或文件编号有变化，会尝试重新加载。截图编辑中保留当前画面，加载失败时保留上次成功打开的图片。透明像素检查在加载阶段完成；OCR 在图片稳定约 120 毫秒后启动，快速翻页会取消尚未开始的识别。

截图编辑未旋转的图片复用原始像素，马赛克底图首次绘制时才生成。每次完整位图渲染限制为物理内存的八分之一，最多 512 MiB；超过限制会提示减小输出尺寸。坐标、裁剪和原图尺寸导出的像素规则不变。

## 打包与发布

参阅[打包与发布指南](release.md)和[本地化指南](localization.md)。
