# 在 Windows 上构建阅读器

[English](DEVELOPMENT.md) · 简体中文 · [返回阅读器](README.zh-CN.md)

需要 x64 Windows、PowerShell 7、Git、Python 3、Flutter 3.41.8 和安装了「使用 C++ 的桌面开发」工作负载的 Visual Studio。`tools/preview.py` 使用 GitHub CLI。在仓库根目录运行以下命令。下载脚本根据 GitHub 发行页的摘要校验 DLL 与 `SHA256SUMS`，并在发布包含 `NOTICES.txt` 时一并校验。Dart 绑定、校验清单和原生文件共用 [native-version.txt](native-version.txt) 中的标签。

```powershell
./tools/fetch_native.ps1
flutter pub get
flutter analyze --no-fatal-infos
python tools/make_mixed_pdf.py --scan "$env:TEMP/reader-scan.pdf"
$env:QUIREWISE_DLL = (Resolve-Path third_party/quirewise/quirewise.dll).Path
$env:LUMALEAF_TEST_PDF = "$env:TEMP/reader-scan.pdf"
flutter test
flutter build windows --release --dart-define=LUMALEAF_PREVIEW=true
```

只接受已核对的原生校验清单布局：`native-v0.2.5` 和 `native-v0.2.6`（ABI 2）使用旧版两项清单，`native-v0.2.7` 和 `native-v0.2.8`（ABI 3）还会发布 `NOTICES.txt`。不在该表中的标签，或与对应版本所发布文件不一致的清单，会停止校验，等待确认布局后再处理。

Windows 构建会把上游的 `third_party/quirewise/NOTICES.txt` 原样复制为便携 ZIP 和安装包中的 `data/licenses/quirewise/NOTICES.txt`，与 `LICENSE`、`NOTICE`、`LICENSES/MIT.txt` 放在一起。该文件缺失、过期或被改动时，打包会停止。

## 页面如何呈现

[DocumentWorker](lib/reader/document_worker.dart) 在独立的 Dart isolate 中串行调用原生接口。[Quirewise PDF SDK 的 Dart 绑定](https://github.com/Quirewise/quirewise-pdf-sdk/tree/main/bindings/dart) 调用 C 接口处理请求。[PageRasterCache](lib/reader/page_raster_cache.dart) 按页码和宽度合并渲染任务，可见页面优先。

## 发行

[Windows 工作流](.github/workflows/preview.yml) 使用合成扫描件测试阅读器，验证安装、升级、修复、拒绝降级和卸载。定时构建只生成预览包，可同步已验证的原生依赖。

自动化流程仅接受阅读器和 Quirewise PDF Native 的 `0.2.x` 稳定版本。[版本检查脚本](tools/preview.py)分别校验阅读器本地版本、已发布版本、锁定的原生库和待接入的原生库；缺少声明时不会退回旧的校验清单布局。切换版本系列或接入新的原生布局需要单独更新规则。

准备发行草稿时，在 `pubspec.yaml` 中写入下一版本 `0.2.x`，从 `main` 手动运行工作流，填写相同的 `draft_version` 和中英文更新摘要。原生依赖必须已同步。在 GitHub Releases 复核 ZIP、安装包、更新清单、校验值和双语说明后，手动发布。单独推送标签不会发布阅读器。

发布后，通过 `latest.json` 验证两种下载，并同步更新阅读器与组织首页中英文版本的安装包和 ZIP 链接。
