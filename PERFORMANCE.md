# Measuring PDF rendering

English · [简体中文](PERFORMANCE.zh-CN.md) · [Reader](README.md)

Follow the [build guide](DEVELOPMENT.md) to fetch the native library. Generate a 24-page scan locally. The [probe](tools/check_document_bytes.py) warms up page 1, renders it another 50 times at 640 pixels wide and fails if the document arena grows.

```powershell
python tools/make_mixed_pdf.py --scan "$env:TEMP/reader-scan.pdf"
python tools/check_document_bytes.py third_party/quirewise/quirewise.dll "$env:TEMP/reader-scan.pdf" --page 1 --width 640 --repeat 50 --check
```

This measures the native document arena. Flutter image caches, total process memory and time to first visible page are separate measurements. The [engine test](https://github.com/Quirewise/quirewise-pdf-sdk/tree/main/bindings/dart#build-and-verify) also measures warm render time.

For comparisons, keep the machine, power mode, sample and viewport fixed. Include the Reader commit, native tag, OS, CPU, RAM and raw output. Record first open separately from repeated zooms.
