import 'dart:math' as math;
import 'dart:typed_data';

import 'package:quirewise_pdf/quirewise_pdf.dart';

/// 假文档源：不解析任何文件，按页数合成页面与文字条带。
///
/// 它存在的意义是让界面、滚动、缓存和性能脚手架在引擎就绪前就能跑起来，
/// 并且给出**确定可复现**的像素（golden 测试可用）。
class MockDocumentSource implements DocumentSource {
  MockDocumentSource({this.pageCount = 148, this.title = 'Mock Document.pdf'});

  final int pageCount;
  final String title;

  bool _open = false;

  @override
  bool get isOpen => _open;

  @override
  Future<DocumentInfo> open(String path, {String? password}) async {
    _open = true;
    return DocumentInfo(
      path: path,
      pageCount: pageCount,
      title: title,
      author: 'LumaLeaf',
    );
  }

  @override
  Future<ViewerPreferences?> viewerPreferences() async => null;

  @override
  Future<PageLabels?> pageLabels() async => null;

  @override
  Future<PageInfo> pageInfo(int page, {bool detectContent = false}) async {
    _ensureOpen();
    _ensureRange(page);
    // A4：595.28 × 841.89 pt
    return PageInfo(
      index: page,
      width: 595.28,
      height: 841.89,
      rotation: 0,
      hasText: detectContent ? true : null,
    );
  }

  @override
  Future<List<OutlineEntry>> outline() async {
    _ensureOpen();
    return const [
      OutlineEntry(title: '第一章 引言', pageIndex: 0, depth: 0),
      OutlineEntry(title: '1.1 背景', pageIndex: 2, depth: 1),
      OutlineEntry(title: '1.2 目标', pageIndex: 5, depth: 1),
      OutlineEntry(title: '第二章 方法', pageIndex: 10, depth: 0),
      OutlineEntry(title: '第三章 实验', pageIndex: 40, depth: 0),
      OutlineEntry(title: '附录 A 数据', pageIndex: 120, depth: 0),
    ];
  }

  @override
  Future<PageText> pageText(int page) async {
    _ensureOpen();
    _ensureRange(page);
    final runs = <TextRun>[];
    var y = 760.0;
    for (var i = 0; i < 24; i++) {
      runs.add(
        TextRun(
          rect: PdfRect(72, y - 14, 520, y),
          text: 'Mock 第 ${page + 1} 页 · 第 ${i + 1} 行 的示例文本',
          fontName: 'MockSerif',
          fontSize: 11,
          lineId: i,
        ),
      );
      y -= 25;
    }
    return PageText(page: page, runs: runs);
  }

  @override
  Future<Raster> rasterize(
    RasterRequest request, {
    RasterOperation? operation,
  }) async {
    _ensureOpen();
    _ensureRange(request.page);

    if (operation != null || request.hasRegion) {
      throw EngineException(EngineErrorCode.unsupported, '模拟文档不支持此渲染请求');
    }
    final w = request.outWidth;
    final h = request.outHeight;
    if (w <= 0 || h <= 0) {
      throw EngineException(EngineErrorCode.argument, '输出尺寸必须为正数');
    }
    if (w * h > 32768 * 32768) {
      throw EngineException(EngineErrorCode.limit, '输出像素超出预算');
    }

    final rgba = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255);
    _paintPage(rgba, w, h, request.page);
    return Raster(width: w, height: h, rgba: rgba);
  }

  @override
  Future<void> close() async => _open = false;

  void _paintPage(Uint8List rgba, int w, int h, int page) {
    final margin = (w * 0.09).round();
    final lineHeight = math.max(2, (h * 0.0075).round());
    final gap = math.max(3, (lineHeight * 1.9).round());

    // 标题块
    _fillRect(
      rgba,
      w,
      h,
      margin,
      (h * 0.08).round(),
      (w * 0.62).round(),
      lineHeight * 3,
      34,
    );
    // 正文条带
    var y = (h * 0.20).round();
    var row = 0;
    while (y + lineHeight < h - margin) {
      final ratio = row % 7 == 6
          ? 0.55
          : (0.72 + 0.26 * math.sin(row * 1.7).abs());
      _fillRect(
        rgba,
        w,
        h,
        margin,
        y,
        ((w - margin * 2) * ratio).round(),
        lineHeight,
        62,
      );
      y += gap;
      row++;
    }
    // 页码
    _fillRect(
      rgba,
      w,
      h,
      (w / 2 - w * 0.02).round(),
      (h * 0.94).round(),
      (w * 0.04).round(),
      lineHeight,
      90,
    );
    // 页眉
    _fillRect(
      rgba,
      w,
      h,
      margin,
      (h * 0.045).round(),
      (w * 0.22).round(),
      math.max(1, lineHeight ~/ 2),
      150,
    );
    // 让不同页有可见差异
    final accent = 120 + (page * 7) % 90;
    _fillRect(
      rgba,
      w,
      h,
      (w * 0.09).round(),
      (h * 0.115).round(),
      math.max(2, (w * 0.004).round()),
      math.max(2, (h * 0.006).round()),
      accent,
    );
  }

  void _fillRect(
    Uint8List rgba,
    int w,
    int h,
    int x,
    int y,
    int rw,
    int rh,
    int gray,
  ) {
    final x1 = x.clamp(0, w);
    final y1 = y.clamp(0, h);
    final x2 = (x + rw).clamp(0, w);
    final y2 = (y + rh).clamp(0, h);
    for (var yy = y1; yy < y2; yy++) {
      final rowStart = (yy * w + x1) * 4;
      final rowEnd = (yy * w + x2) * 4;
      for (var i = rowStart; i < rowEnd; i += 4) {
        rgba[i] = gray;
        rgba[i + 1] = gray;
        rgba[i + 2] = gray;
      }
    }
  }

  void _ensureOpen() {
    if (!_open) {
      throw EngineException(EngineErrorCode.argument, '文档尚未打开');
    }
  }

  void _ensureRange(int page) {
    if (page < 0 || page >= pageCount) {
      throw EngineException(
        EngineErrorCode.argument,
        '页码越界: $page',
        page: page,
      );
    }
  }
}
