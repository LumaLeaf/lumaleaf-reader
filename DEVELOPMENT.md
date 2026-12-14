# Building Reader on Windows

English · [简体中文](DEVELOPMENT.zh-CN.md) · [Reader](README.md)

Use x64 Windows, PowerShell 7, Git, Python 3, Flutter 3.41.8 and Visual Studio with Desktop development with C++. Run from the repository root. The download script checks the DLL against the GitHub release digest. The Dart binding and DLL share the tag in [native-version.txt](native-version.txt).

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

## How a page reaches the screen

[DocumentWorker](lib/reader/document_worker.dart) serializes native calls on a Dart isolate. [Quirewise PDF SDK for Dart](https://github.com/Quirewise/quirewise-pdf-sdk/tree/main/bindings/dart) passes requests to Quirewise through C bindings. [PageRasterCache](lib/reader/page_raster_cache.dart) shares render jobs by page and width. Visible pages take priority over background work.

## Releases

The [Windows workflow](.github/workflows/preview.yml) tests the reader with a generated scan and exercises install, upgrade, repair, downgrade rejection and removal. Scheduled builds only produce previews and can update the tested native pin.

Automation accepts only stable `0.2.x` versions of Reader and Quirewise PDF Native. The [version checks](tools/preview.py) validate the local version, published Reader release, pinned native library and incoming native release independently. A series change requires an explicit policy update.

For a release draft, set the next `0.2.x` version in `pubspec.yaml`, then run the workflow on `main` with `draft_version` set to the same version and both release summaries filled in. The native pin must be current. Review the ZIP, installer, manifest, checksums and both languages in GitHub Releases before manually publishing. A tag push alone cannot publish Reader.

After publication, verify both downloads through `latest.json` and update the installer and ZIP links in both languages on the Reader and organization homepages.
