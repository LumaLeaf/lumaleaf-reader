<p align="center"><img src="assets/reader.png" width="72" height="72" alt="LumaLeaf Reader"></p>

<h1 align="center">LumaLeaf Reader</h1>
<p align="center">一款为 Windows 设计的 PDF 阅读器。放大细节、切换标签或重新打开文档，都能接着上次的位置读下去。</p>
<p align="center"><strong><a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/latest">下载 Windows x64 版</a></strong> · <a href="https://github.com/LumaLeaf/lumaleaf-reader/releases">发行说明</a> · <a href="README.md">English</a></p>

Windows x64 正式版提供便携 ZIP，界面为简体中文。无需账号，可离线阅读。程序尚未签名。

## 开始阅读

完整解压 ZIP，打开 `lumaleaf_reader.exe`，将 PDF 拖入窗口。请保留程序同目录下的 DLL 和 `data` 文件夹。

- **放大细节。** 按住 `Ctrl` 滚动鼠标滚轮。清晰画面加载期间，指针下的内容保持原位。
- **浏览大幅扫描页。** 按住空格键拖动画面，或按 `H` 切换到手型工具。
- **隐藏工具栏。** 按 `F11` 进入专注模式，再按一次即可返回。

## 页面渲染

Quirewise 用 C 实现 PDF 页面渲染。缩放时，Dart 和 Flutter 界面保留当前画面，等引擎完成新尺寸的渲染后再替换。

[构建与架构](DEVELOPMENT.zh-CN.md) · [复现性能测试](PERFORMANCE.zh-CN.md) · [隐私说明](PRIVACY.zh-CN.md) · [反馈问题](https://github.com/LumaLeaf/lumaleaf-reader/issues) · [Apache-2.0](LICENSE)
