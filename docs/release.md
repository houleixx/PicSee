# 打包与发布

[返回 PicSee 首页](../README.md)

构建环境见[开发指南](development.md)。下文以 0.2.119 为例，请使用实际构建版本。

## 生成 DMG 安装包

安装包使用紧凑的拖拽安装窗口：左侧 PicSee、右侧 Applications，中间为三个浅灰色圆角箭头，底部显示安装说明。窗口布局与 Retina 背景由打包脚本自动生成，本地构建与 GitHub Actions 使用同一份配置。

需要 Python 3.10 或更高版本；首次构建会在 `build/dmg-tools` 创建隔离环境，安装 `Scripts/dmg-requirements.txt` 中固定版本的 dmgbuild 及依赖。后续构建复用此环境，不修改系统 Python。布局参数位于 `Scripts/dmg-settings.py`，背景绘制位于 `Scripts/dmg-background.swift`。

生成 DMG：

```bash
PICSEE_SKIP_LOCAL_INSTALL=1 Scripts/build-dmg.sh
```

构建完成后会得到：

- DMG: `build/dmg/PicSee-0.2.119.dmg`

同样可以指定版本号：

```bash
PICSEE_VERSION=0.2.119 PICSEE_SKIP_LOCAL_INSTALL=1 Scripts/build-dmg.sh
```

可运行 `bash Tests/build-dmg-tests.sh` 检查打包参数传递，运行 `bash Tests/verify-dmg.sh build/dmg/PicSee-0.2.119.dmg` 挂载并验证实际安装包的应用签名、应用内容与构建产物一致、Applications 链接、背景和图标布局。GitHub Actions 会在公证前执行安装包验证。

## GitHub Actions 自动打包 DMG 并发布 Release

仓库内已经包含工作流：

- Workflow: `.github/workflows/release.yml`

这个工作流会在 **推送版本标签** 时自动：

1. 检出代码
2. 构建 Universal 2 的 `PicSee.app`
3. 打包生成 `dmg`
4. 创建对应的 GitHub Release
5. 把 `dmg` 作为 Release 附件上传

### 发布版本标签

发布前确认测试通过、更新日志与目标版本一致。将待发布提交推送至 master，再为该提交创建并推送未使用过的 `v主版本.次版本.修订号` 标签。工作流会生成对应版本的 Release 和 `PicSee-版本号.dmg` 附件。

## 签名与公证

配置 Developer ID 证书后，工作流会签名并提交 Apple 公证。未配置证书时使用临时签名，跳过公证。以下配置项保存在 GitHub Actions Secrets 中。

- `MACOS_CERTIFICATE_BASE64`
- `MACOS_CERTIFICATE_PASSWORD`
- `KEYCHAIN_PASSWORD`
- `APPLE_ID`
- `APPLE_TEAM_ID`
- `APPLE_APP_PASSWORD`

## 应用内更新

应用退出前会验证下载响应和长度、DMG、应用标识及版本，检查新应用与当前应用属于同一 Developer ID 团队，并通过系统签名与 Gatekeeper 验证，再准备同目录的替换副本。替换或启动失败时恢复旧应用，不移除 quarantine 属性。

Ad-hoc 签名的构建仍可手动安装；应用内自动替换要求当前版本和更新均具有可验证的 Developer ID 身份。安装状态和日志保存在应用所在目录的 `.PicSee-update-status` 与 `.PicSee-update.log`；失败会在下次启动提示。后台安装会等待请求更新的进程退出，避免使用固定延迟猜测退出时间。
