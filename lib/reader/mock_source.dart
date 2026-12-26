import 'dart:math' as math;
import 'dart:typed_data';

import 'package:quirewise_pdf/quirewise_pdf.dart';

import 'document_contract.dart';

/// 假文档源：不解析任何文件，按页数合成页面与文字条带。
///
/// 它只用于测试或明确选择模拟文档的场景；真实文档打开失败时不会回退到
/// 这里。像素是确定可复现的，便于界面、滚动、缓存和性能脚手架测试。
class MockDocumentSource implements DocumentSource {
  MockDocumentSource({this.pageCount = 148, this.title = 'Mock Document.pdf'});

  final int pageCount;
  final String title;

  bool _open = false;

  static const double _pageWidth = 595.28;
  static const double _pageHeight = 841.89;
  static const int _defaultMaxPixels = 4096 * 4096;

  @override
  bool get isOpen => _open;

  @override
  Future<DocumentInfo> open(String path, {String? password}) async {
    _open = true;
    return DocumentInfo(
      path: path,
      pageCount: pageCount,
      repairCount: 0,
      metadata: DocumentMetadata(
        infoState: MetadataInfoState.present,
        title: MetadataField(MetadataFieldState.present, title),
        author: const MetadataField(MetadataFieldState.present, 'LumaLeaf'),
        subject: const MetadataField(MetadataFieldState.absent, null),
        keywords: const MetadataField(MetadataFieldState.absent, null),
        creator: const MetadataField(MetadataFieldState.absent, null),
        producer: const MetadataField(MetadataFieldState.absent, null),
        created: const MetadataField(MetadataFieldState.absent, null),
        modified: const MetadataField(MetadataFieldState.absent, null),
      ),
      security: const SecurityInfo(
        encryption: DocumentEncryption.none,
        lockState: DocumentLockState.unlocked,
        printPermission: PrintPermission.allowed,
        session: DocumentSession.none,
      ),
    );
  }

  @override
  Future<ViewerPreferences> viewerPreferences() async {
    _ensureOpen();
    return const ViewerPreferences(
      hideToolbar: false,
      hideMenubar: false,
      hideWindowUi: false,
      fitWindow: false,
      displayDocTitle: false,
      direction: 0,
      printScalingNone: false,
    );
  }

  @override
  Future<PageLabels> pageLabels() async {
    _ensureOpen();
    return const PageLabels([]);
  }

  @override
  Future<PageGeometry> pageInfo(int page) async {
    _ensureOpen();
    _ensureRange(page);
    return PageGeometry(
      index: page,
      mediaBox: const PdfRect(0, 0, _pageWidth, _pageHeight),
      cropBox: const PdfRect(0, 0, _pageWidth, _pageHeight),
      hasCropBox: false,
      rotation: 0,
      width: _pageWidth,
      height: _pageHeight,
      userUnit: 1,
    );
  }

  @override
  Future<PageContentFlags> pageContentFlags(int page) async {
    _ensureOpen();
    _ensureRange(page);
    return const PageContentFlags(
      hasText: true,
      hasVisibleText: true,
      hasSearchableText: true,
      hasTransparency: false,
      unknownReason: 0,
    );
  }

  @override
  Future<List<OutlineEntry>> outline() async {
    _ensureOpen();
    return const [
      OutlineEntry(
        title: '第一章 引言',
        pageIndex: 0,
        depth: 0,
        hasDestination: true,
        hasXy: false,
        x: 0,
        y: 0,
      ),
      OutlineEntry(
        title: '1.1 背景',
        pageIndex: 2,
        depth: 1,
        hasDestination: true,
        hasXy: false,
        x: 0,
        y: 0,
      ),
      OutlineEntry(
        title: '1.2 目标',
        pageIndex: 5,
        depth: 1,
        hasDestination: true,
        hasXy: false,
        x: 0,
        y: 0,
      ),
      OutlineEntry(
        title: '第二章 方法',
        pageIndex: 10,
        depth: 0,
        hasDestination: true,
        hasXy: false,
        x: 0,
        y: 0,
      ),
      OutlineEntry(
        title: '第三章 实验',
        pageIndex: 40,
        depth: 0,
        hasDestination: true,
        hasXy: false,
        x: 0,
        y: 0,
      ),
      OutlineEntry(
        title: '附录 A 数据',
        pageIndex: 120,
        depth: 0,
        hasDestination: true,
        hasXy: false,
        x: 0,
        y: 0,
      ),
    ];
  }

  @override
  Future<List<SearchHit>> searchPage(
    int page,
    String query, {
    int maxHits = 300,
  }) async {
    _ensureOpen();
    _ensureRange(page);
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty || maxHits <= 0) return const [];
    final hits = <SearchHit>[];
    for (final line in _lines(page)) {
      final lower = line.text.toLowerCase();
      for (
        var at = lower.indexOf(needle);
        at >= 0 && hits.length < maxHits;
        at = lower.indexOf(needle, at + needle.length)
      ) {
        hits.add(SearchHit(page: page, snippet: line.text, rect: line.rect));
      }
      if (hits.length >= maxHits) break;
    }
    return hits;
  }

  @override
  Future<DocumentRaster> rasterize(int page, RasterRequest request) async {
    _ensureOpen();
    _ensureRange(page);

    if (request.operationId != 0 || request.region != null) {
      throw EngineException(EngineErrorCode.unsupported, '模拟文档不支持此渲染请求');
    }
    if (!request.scale.isFinite || request.scale <= 0) {
      throw EngineException(EngineErrorCode.argument, '缩放比例必须为正数');
    }
    var w = (_pageWidth * request.scale).ceil();
    var h = (_pageHeight * request.scale).ceil();
    if (w <= 0 || h <= 0) {
      throw EngineException(EngineErrorCode.argument, '输出尺寸必须为正数');
    }
    final budget = request.maxPixels == 0
        ? _defaultMaxPixels
        : request.maxPixels;
    if (budget < 0) {
      throw EngineException(EngineErrorCode.argument, '像素预算不能为负数');
    }
    var truncated = false;
    if (w * h > budget) {
      if (!request.allowTruncated || w > budget) {
        throw EngineException(EngineErrorCode.limit, '输出像素超出预算');
      }
      h = budget ~/ w;
      if (h < 1) {
        throw EngineException(EngineErrorCode.limit, '输出像素超出预算');
      }
      truncated = true;
    }

    final rgba = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255);
    _paintPage(rgba, w, h, page);
    return DocumentRaster(
      width: w,
      height: h,
      pixels: rgba,
      purpose: request.purpose,
      truncated: truncated,
      opsApplied: 1,
      opsSkipped: 0,
      coverage: 1 | 2 | 4 | 8,
      annotationsMissingAppearance: 0,
      widgetsMissingAppearance: 0,
      needsAppearances: false,
    );
  }

  @override
  RenderOperation? beginRender() => null;

  @override
  Future<void> close() async => _open = false;

  List<({String text, PdfRect rect})> _lines(int page) {
    final lines = <({String text, PdfRect rect})>[];
    var y = 760.0;
    for (var i = 0; i < 24; i++) {
      lines.add((
        text: 'Mock 第 ${page + 1} 页 · 第 ${i + 1} 行 的示例文本',
        rect: PdfRect(72, y - 14, 520, y),
      ));
      y -= 25;
    }
    return lines;
  }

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
