<p align="center"><img src="assets/reader.png" width="72" height="72" alt="LumaLeaf Reader"></p>

<h1 align="center">LumaLeaf Reader</h1>
<p align="center">一款为 Windows 设计的 PDF 阅读器。放大细节、切换标签或重新打开文档，都能接着上次的位置读下去。</p>
<p align="center"><strong><a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/download/v0.2.5/lumaleaf-reader-v0.2.5-win-x64-setup.exe">下载 Windows x64 安装版</a></strong> · <a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/download/v0.2.5/lumaleaf-reader-v0.2.5-win-x64.zip">便携 ZIP</a> · <a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/latest">发行说明</a> · <a href="README.md">English</a></p>

阅读器采用简体中文界面，无需账号，可离线阅读。v0.2.5 尚未签名，Windows 可能提示无法验证发布者。

## 开始阅读

运行安装程序即可为当前 Windows 用户安装，无需管理员权限。可选择将阅读器加入 PDF 的「打开方式」菜单，保留原来的默认应用。如需设为默认阅读器，在 Windows「设置 → 应用 → 默认应用」中搜索 `.pdf`，再选择 LumaLeaf Reader。

如需便携使用，将 ZIP 完整解压到新目录，打开 `lumaleaf_reader.exe`。请保留程序同目录下的 DLL 和 `data` 文件夹。

将一份或多份 PDF 拖入窗口，每份文档都会在单独的标签页中打开。

- **放大细节。** 按住 `Ctrl` 滚动鼠标滚轮。清晰画面加载期间，指针下的内容保持原位。
- **浏览大幅扫描页。** 按住空格键拖动画面，或按 `H` 切换到手型工具。
- **隐藏工具栏。** 按 `F11` 进入专注模式，再按一次即可返回。
- **恢复标签页。** 按 `Ctrl+Shift+T` 重新打开刚刚关闭的标签页。
- **打印选定页面。** 按 `Ctrl+P` 预览选定的页码范围。阅读器会在提交打印前检查文档的打印权限。

## 软件更新

在设置中打开「软件更新」，点击「检查更新」。默认仅手动检查，也可选择每天或每周检查。下载校验通过后，你可以运行安装程序或另存便携 ZIP。

从 v0.2.0 升级时，先关闭阅读器，再使用上方任一下载。阅读记录和书签保存在同一份 [Windows 用户配置](PRIVACY.zh-CN.md)中。

## 页面渲染

Quirewise 用 C 实现 PDF 页面渲染。缩放时，Dart 和 Flutter 界面保留当前画面，等引擎完成新尺寸的渲染后再替换。

[构建与架构](DEVELOPMENT.zh-CN.md) · [复现性能测试](PERFORMANCE.zh-CN.md) · [隐私说明](PRIVACY.zh-CN.md) · [反馈问题](https://github.com/LumaLeaf/lumaleaf-reader/issues) · [Apache-2.0](LICENSE)
