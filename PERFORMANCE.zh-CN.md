# 测量 PDF 渲染

[English](PERFORMANCE.md) · 简体中文 · [返回阅读器](README.zh-CN.md)

按[构建指南](DEVELOPMENT.zh-CN.md)获取动态库，在本机生成 24 页合成扫描件。[测试脚本](tools/check_document_bytes.py)先预热第一页，再以 640 像素宽度渲染 50 次。文档内存池增长时测试失败。

```powershell
python tools/make_mixed_pdf.py --scan "$env:TEMP/reader-scan.pdf"
python tools/check_document_bytes.py third_party/quirewise/quirewise.dll "$env:TEMP/reader-scan.pdf" --page 1 --width 640 --repeat 50 --check
```

该测试只测原生文档内存池。Flutter 图像缓存、进程总内存和首屏显示时间需分别测量。[引擎测试](https://github.com/Quirewise/quirewise-pdf-sdk/blob/main/bindings/dart/README.zh-CN.md)还会统计预热后的渲染耗时。

对比时请固定设备、电源模式、样本和窗口尺寸，注明阅读器提交、原生库标签、系统、处理器、内存和原始输出。首次打开与重复缩放分别记录。
