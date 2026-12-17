# FastPull Meme

[English](README.md)

一个常驻 macOS 菜单栏的 Google 图片搜索工具。需要 macOS 14 或更高版本。

<img src="docs/search.png" width="640" alt="FastPull Meme 黑白搜索框和预填的 meme 后缀">

## 直接下载

**[下载 FastPull Meme 1.9.2](https://github.com/Whyyyn/fastpullmeme/releases/download/v1.9.2/FastPull-Meme-1.9.2-macOS-universal.zip)** · [更新说明和 SHA-256 校验值](https://github.com/Whyyyn/fastpullmeme/releases/tag/v1.9.2)

支持运行 macOS 14 或更高版本的 Apple 芯片和 Intel Mac。无需安装 Xcode 或命令行工具，也无需 API 密钥。

1. 解压下载的 ZIP，将 **FastPull Meme** 拖入「应用程序」并打开。
2. 此版本使用本地临时签名，未经 Apple 公证。如果 macOS 提示无法验证开发者，请先确认下载来源可信。尝试打开后，前往「系统设置 → 隐私与安全性」，找到该应用，点击「仍要打开」并确认。详见 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。
3. 按 **⌃⌥M** 开始搜索。从菜单栏图标打开 **Settings…** 可切换 Classic Paint 和 Wojak。

## 从源码构建

请先安装近期版本的 Xcode 或 Apple 命令行工具。

```sh
git clone https://github.com/Whyyyn/fastpullmeme.git
cd fastpullmeme
./build.sh
open "dist/FastPull Meme.app"
```

运行 `./build.sh --release` 可在 `dist/` 目录生成通用版 ZIP 和 SHA-256 校验文件。

## 使用方法

1. 打开 `dist/FastPull Meme.app`，首次启动会自动弹出搜索框。
2. 在其他应用里按 **⌃⌥M**，输入 `what is bro cooking` 或任意关键词。光标位于可编辑的 ` meme` 后缀之前。
3. 停止输入后自动搜索。按 **Return** 可立即提交，第一张结果到达后自动全屏。也可以点击图片，或用 **↑ ↓** 选择后按 **Return**。再按一次 **Return**，图片会保持比例放大至适合屏幕。全屏时会为按钮和状态栏留出空间，避免遮挡图片边缘。
4. 鼠标悬停即可选中图片，按空格放大预览，再按空格或 Esc 返回。搜索结果和预览都可以直接拖到其他应用。悬停时和预览中会显示当前像素尺寸。拖动时搜索窗会暂时隐藏，拖放成功后关闭，取消后恢复。导出的是开始拖动时已加载的最清晰版本，格式为静态 PNG。需要原图时，请等尺寸更新后再拖。
5. 拖动顶部标题栏或 Wojak 的额头可以移动搜索窗口或空格预览窗口。拖动图片可以复制到其他应用。
6. 按 **Esc** 或 **⌃⌥M** 关闭，返回原本的应用。

从菜单栏选择 **Settings…**，或在搜索框按 **⌘,**，可切换默认的 **Classic Paint** 和 **Wojak** 两种样式。选中 [Wojak](docs/wojak.png) 后，嘴巴会随搜索结果和空格预览展开，下巴会轻轻回弹。按住搜索框上方的脸部即可拖动窗口。应用会记住你的选择。

在 Wojak 模式下进入全屏时，镜头会冲进他的嘴里，图片从选中的位置或空格预览中飞出。Classic Paint 保留居中放大效果。打开 macOS 辅助功能中的「减弱动态效果」可以关闭全屏缩放和下巴回弹动画。

若系统快捷键冲突，可从菜单栏的图片图标打开搜索。菜单里还可以开启 **Open at Login**。Mac 锁屏和系统安全界面由 macOS 接管。

渐进式 JPEG 可以在下载完成前显示最多两次完整画面的预览。其他格式会尽量同时加载较小版本和原图。应用会对比缩略图和高清图的构图，防止裁切过的高清图替换完整画面。

应用按 Google 图片的顺序逐张显示结果。应用会提前查找前两张结果和选中或悬停图片的原图。尺寸旁的“Loading…”表示仍在查找大图。应用会比对 Google 和来源网页提供的不同尺寸图片，也会检查 Reddit 公开嵌入页及 Instagram 公开媒体链接。选中图片时，应用会尝试直接复用内置 Google 图片页面已加载的预览。它会读取内嵌图片或截取图片区域，和缩略图比对后保存在内存里。更清晰的原图加载完成后会替换预览。来源网页一旦提供图片地址，就可以开始下载并比对，无需等整个网页加载完。打开全屏时会复用已有进度。全屏会从选中结果的 Google 图片详情和来源网页查找更大的同一张图，并尽可能用完整原图替换裁切过的缩略图。简化版 Google 图片结果中的跳转链接也会解析到来源。找不到适合铺满屏幕的版本时，会显示现有分辨率，来源访问失败时也会显示原因。遇到 Google 同意页、验证页或无法读取结果的页面时，搜索窗口内会显示 Google 网页。搜索需要可访问 Google 的网络。同一运行期间，最近一小时的重复搜索可以直接显示缓存结果。已加载的大图也会复用。

## GIPHY 动图

在搜索框按 **⌘2** 切换到 GIPHY，自动去掉末尾的 ` meme`。按 **⌘1** 切回 Google。关闭后下次默认使用 Google。

- **网页模式**无需密钥，可以在搜索框内浏览 GIPHY，点击动图后用 GIPHY 播放器全屏打开，按 Esc 关闭。拖放行为由网页决定。
- **原生模式**需要在 [GIPHY 开发者控制台](https://developers.giphy.com/dashboard/) 获取 API 密钥。点击菜单栏图标，选择 **GIPHY API Key…**，即可在 macOS 钥匙串中保存或移除密钥。环境变量 `GIPHY_API_KEY` 优先于钥匙串中的密钥。
- 原生模式最多显示六张动图，支持方向键、回车全屏、再次回车放大。拖动时提供已加载的 GIF 数据和原图链接。部分应用只接收链接。运行 `./Tests/run.sh` 可以离线测试。

## 隐私和许可

暂停输入时，应用会将当前关键词发送到所选的搜索服务。GIPHY 网页及播放器使用非持久化存储。原生模式直接请求 GIPHY，动图仅用于当前搜索，不保存到磁盘。

在 Google 模式下，预加载可能会在点击前访问第三方来源网页和图片服务器。直接下载使用独立的临时会话，不使用 Cookie 或已保存的凭据。内嵌的 Google 网页使用 WebKit 的持久化存储。拖动图片会生成临时 PNG 文件，应用会安排在一小时后清理。

源代码采用 [MIT 许可证](LICENSE)。搜索结果中的图片归各自的权利人所有。Powered by GIPHY 标识归 GIPHY 所有，依据 [GIPHY API 条款](https://support.giphy.com/hc/en-us/articles/360028134111-GIPHY-API-Terms-of-Service) 使用。
