<p align="center"><img src="assets/reader.png" width="72" height="72" alt="LumaLeaf Reader"></p>

<h1 align="center">LumaLeaf Reader</h1>
<p align="center">A PDF reader for Windows that keeps your place as you zoom, switch tabs, and come back later.</p>
<p align="center"><strong><a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/download/v0.2.4/lumaleaf-reader-v0.2.4-win-x64-setup.exe">Install for Windows x64</a></strong> · <a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/download/v0.2.4/lumaleaf-reader-v0.2.4-win-x64.zip">Portable ZIP</a> · <a href="https://github.com/LumaLeaf/lumaleaf-reader/releases/latest">Release notes</a> · <a href="README.zh-CN.md">简体中文</a></p>

Reader runs offline without an account. The interface is in Simplified Chinese. Version 0.2.4 is unsigned, so Windows may show a publisher warning.

## Start reading

Run the installer for your Windows account. No administrator rights are needed. You can add Reader to the PDF **Open with** menu without changing your default app. To make Reader the default, open **Settings → Apps → Default apps** in Windows and search for `.pdf`.

For portable use, extract the entire ZIP into a new folder and run `lumaleaf_reader.exe`. Keep the DLLs and the `data` folder alongside it.

Drag one or more PDFs into the window. Each document opens in its own tab.

- **Zoom in on a detail.** Hold `Ctrl` and scroll. The point under your cursor stays in place while the sharper image loads.
- **Move around a large scan.** Hold `Space` and drag, or press `H` to use the hand tool.
- **Read without the toolbar.** Press `F11` to enter focus mode. Press it again to return.
- **Reopen a tab.** Press `Ctrl+Shift+T` to bring back the last tab you closed.
- **Print selected pages.** Press `Ctrl+P` to preview a page range. Reader checks the document’s print permissions before sending pages to the printer.

## Updates

Open **软件更新** (Software updates) in Settings and choose **检查更新** (Check for updates). Checks are manual by default. You can opt into daily or weekly checks. Reader verifies the download before you run the installer or save a portable ZIP.

Coming from v0.2.0? Close Reader and use either download above. Your reading history and bookmarks stay in your [Windows profile](PRIVACY.md).

## Rendering

Quirewise renders PDF pages in C. The Dart and Flutter interface keeps the current page visible while the engine renders it at the new zoom level.

[Build and architecture](DEVELOPMENT.md) · [Reproduce the tests](PERFORMANCE.md) · [Privacy](PRIVACY.md) · [Report an issue](https://github.com/LumaLeaf/lumaleaf-reader/issues) · [Apache-2.0](LICENSE)
