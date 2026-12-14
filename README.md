<p align="center"><img src="assets/reader.png" width="72" height="72" alt="LumaLeaf Reader"></p>

<h1 align="center">LumaLeaf Reader</h1>
<p align="center">A PDF reader for Windows that keeps your place as you zoom, switch tabs, and come back later.</p>
<p align="center"><strong><a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/latest">Download for Windows x64</a></strong> · <a href="https://github.com/LumaLeaf/lumaleaf-reader/releases">Release notes</a> · <a href="README.zh-CN.md">简体中文</a></p>

The Windows x64 release is a portable ZIP with a Simplified Chinese interface. It runs offline without an account. The executable is unsigned.

## Start reading

Extract the entire ZIP, open `lumaleaf_reader.exe`, and drag a PDF into the window. Keep the DLLs and the `data` folder alongside the executable.

- **Zoom in on a detail.** Hold `Ctrl` and scroll. The point under your cursor stays in place while the sharper image loads.
- **Move around a large scan.** Hold `Space` and drag, or press `H` to use the hand tool.
- **Read without the toolbar.** Press `F11` to enter focus mode. Press it again to return.

## Rendering

Quirewise renders PDF pages in C. The Dart and Flutter interface keeps the current page visible while the engine renders it at the new zoom level.

[Build and architecture](DEVELOPMENT.md) · [Reproduce the tests](PERFORMANCE.md) · [Privacy](PRIVACY.md) · [Report an issue](https://github.com/LumaLeaf/lumaleaf-reader/issues) · [Apache-2.0](LICENSE)
