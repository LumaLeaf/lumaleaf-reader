import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:engine_mock/engine_mock.dart';
import 'package:engine_quirewise/engine_quirewise.dart';
import 'package:flutter/foundation.dart';

/// 打开文档 → 取页面几何 → 光栅化成 `ui.Image`。
///
/// 只依赖 `engine_api`；真实实现与 Mock 由 [open] 时按 native 库是否可用选择。
class ReaderController extends ChangeNotifier {
  DocumentSource? _source;
  DocumentInfo? _info;
  PageInfo? _firstPage;
  String? _error;
  bool _busy = false;
  int _page = 0;
  double _zoom = 1.0;

  List<OutlineEntry> _outline = const [];
  ({int page, PdfRect rect})? _highlight;
  final _texts = <int, PageText>{};
  final _pageInfos = <int, PageInfo>{};
  int _scanPages = 0;
  int _scanTotal = 0;
  bool _searching = false;
  int _searchToken = 0;

  final _images = <String, ui.Image>{};
  final _pending = <String, Future<ui.Image?>>{};
  final _order = <String>[];
  static const _maxImages = 16;

  DocumentInfo? get info => _info;
  PageInfo? get firstPage => _firstPage;
  String? get error => _error;
  bool get busy => _busy;
  bool get hasDocument => _info != null;
  int get page => _page;
  int get pageCount => _info?.pageCount ?? 0;
  double get zoom => _zoom;
  bool get usingMock => _source is MockDocumentSource;
  List<OutlineEntry> get outline => _outline;
  int get infoCount => _pageInfos.length;

  PageInfo? cachedPageInfo(int page) => _pageInfos[page];
  ({int page, PdfRect rect})? get highlight => _highlight;
  int get scanPages => _scanPages;
  int get scanTotal => _scanTotal;
  bool get searching => _searching;

  Future<void> open(String path) async {
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      await _closeSource();
      final source = QuirewiseBindings.tryLoad() != null
          ? QuirewiseDocumentSource()
          : MockDocumentSource();
      final info = await source.open(path);
      final first = await source.pageInfo(0);
      _source = source;
      _info = info;
      _firstPage = first;
      _page = 0;
      _pageInfos[0] = first;
      _outline = const [];
      _texts.clear();
      _clearImages();
      unawaited(_loadOutline());
      unawaited(preloadPageInfos());
    } on EngineException catch (e) {
      _error = e.code == EngineErrorCode.locked ? '文档已加密，需要密码' : e.message;
      await _closeSource();
    } on QuirewiseLibraryMissing {
      _error = '找不到 quirewise.dll，请运行 tools/fetch_native.ps1';
    } catch (e) {
      _error = '$e';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<PageInfo> pageInfo(int page) async {
    final source = _source;
    if (source == null) throw StateError('no document');
    if (page == 0 && _firstPage != null) return _firstPage!;
    return source.pageInfo(page);
  }

  /// `widthPx` 是设备像素宽度；返回可直接绘制的图像。
  Future<ui.Image?> imageFor(int page, int widthPx) {
    final source = _source;
    if (source == null || _firstPage == null || widthPx <= 0) {
      return Future<ui.Image?>.value(null);
    }
    final key = '$page@$widthPx';
    final cached = _images[key];
    if (cached != null) return Future<ui.Image?>.value(cached);
    final pending = _pending[key];
    if (pending != null) return pending;

    final future = _render(source, page, widthPx, key);
    _pending[key] = future;
    return future;
  }

  Future<ui.Image?> _render(
    DocumentSource source,
    int page,
    int widthPx,
    String key,
  ) async {
    var heightPx = 0;
    var scale = 0.0;
    try {
      final info = await source.pageInfo(page);
      scale = widthPx / info.width;
      heightPx = (info.height * scale).round();
      final raster = await source.rasterize(
        RasterRequest(
          page: page,
          scale: scale,
          outWidth: widthPx,
          outHeight: heightPx,
        ),
      );
      final image = await _decode(raster.rgba, raster.width, raster.height);
      _images[key] = image;
      _order.add(key);
      _evict();
      return image;
    } catch (e) {
      _error = '渲染第 ${page + 1} 页失败：$e';
      notifyListeners();
      return null;
    } finally {
      _pending.remove(key);
    }
  }

  Future<ui.Image> _decode(Uint8List rgba, int width, int height) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  void _evict() {
    while (_order.length > _maxImages) {
      final key = _order.removeAt(0);
      _images.remove(key)?.dispose();
    }
  }

  void _clearImages() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _order.clear();
  }

  void setZoom(double value) {
    final next = value.clamp(0.25, 4.0);
    if ((next - _zoom).abs() < 0.001) return;
    _zoom = next;
    _clearImages();
    notifyListeners();
  }

  void setHighlight(int page, PdfRect? rect) {
    _highlight = rect == null ? null : (page: page, rect: rect);
    notifyListeners();
  }

  void setPage(int page) {
    if (page < 0 || page >= pageCount || page == _page) return;
    _page = page;
    notifyListeners();
  }

  void nextPage() => setPage(_page + 1);

  void previousPage() => setPage(_page - 1);

  Future<void> _loadOutline() async {
    final source = _source;
    if (source == null) return;
    try {
      final entries = await source.outline();
      _outline = entries;
      notifyListeners();
    } catch (_) {
      _outline = const [];
    }
  }

  /// 预取每页几何，供混合页面尺寸的滚动布局使用。
  Future<void> preloadPageInfos() async {
    final source = _source;
    if (source == null) return;
    for (var i = 0; i < pageCount; i++) {
      if (_pageInfos.containsKey(i)) continue;
      if (source != _source) return;
      try {
        _pageInfos[i] = await source.pageInfo(i);
      } catch (_) {
        return;
      }
      if (i % 24 == 0) notifyListeners();
    }
    notifyListeners();
  }

  Future<PageText> pageText(int page) async {
    final cached = _texts[page];
    if (cached != null) return cached;
    final source = _source;
    if (source == null) throw StateError('no document');
    final text = await source.pageText(page);
    _texts[page] = text;
    return text;
  }

  void cancelSearch() {
    _searchToken++;
    _searching = false;
    notifyListeners();
  }

  /// 逐页扫描文本。`maxHits` 防止大文档把内存吃穿。
  Future<List<SearchHit>> search(String query, {int maxHits = 300}) async {
    final q = query.trim().toLowerCase();
    final source = _source;
    if (q.isEmpty || source == null) return const [];

    final token = ++_searchToken;
    _searching = true;
    _scanPages = 0;
    _scanTotal = pageCount;
    notifyListeners();

    final hits = <SearchHit>[];
    try {
      for (var page = 0; page < pageCount; page++) {
        if (token != _searchToken) break;
        _scanPages = page + 1;
        notifyListeners();
        final text = await pageText(page);
        for (final line in _linesOf(text)) {
          final lower = line.value.toLowerCase();
          final at = lower.indexOf(q);
          if (at < 0) continue;
          hits.add(
            SearchHit(
              page: page,
              snippet: line.value,
              rect: _rectForMatch(line, at, q.length),
              runIndex: line.firstRun,
            ),
          );
          if (hits.length >= maxHits) break;
        }
        if (hits.length >= maxHits) break;
      }
    } finally {
      if (token == _searchToken) _searching = false;
      notifyListeners();
    }
    return hits;
  }

  static List<_TextLine> _linesOf(PageText text) {
    final lines = <int, _TextLine>{};
    for (var i = 0; i < text.runs.length; i++) {
      final run = text.runs[i];
      if (run.isImage || run.text.isEmpty) continue;
      final line = lines[run.lineId];
      if (line == null) {
        lines[run.lineId] = _TextLine(run.lineId, run.text, run.rect, i)
          ..runs.add(run);
      } else {
        line.text.write(run.text);
        line.rect = _union(line.rect, run.rect);
        line.runs.add(run);
      }
    }
    return lines.values.toList();
  }

  /// 只覆盖命中字符所在的 run（比整行 union 精确）。
  static PdfRect _rectForMatch(_TextLine line, int at, int length) {
    final end = at + length;
    var offset = 0;
    PdfRect? rect;
    for (final run in line.runs) {
      final runStart = offset;
      final runEnd = offset + run.text.length;
      offset = runEnd;
      if (runEnd <= at || runStart >= end) continue;
      rect = rect == null ? run.rect : _union(rect, run.rect);
    }
    return rect ?? line.rect;
  }

  static PdfRect _union(PdfRect a, PdfRect b) {
    final x0 = a.x0 < b.x0 ? a.x0 : b.x0;
    final y0 = a.y0 < b.y0 ? a.y0 : b.y0;
    final x1 = a.x1 > b.x1 ? a.x1 : b.x1;
    final y1 = a.y1 > b.y1 ? a.y1 : b.y1;
    return PdfRect(x0, y0, x1, y1);
  }

  Future<void> closeDocument() async {
    _error = null;
    await _closeSource();
    notifyListeners();
  }

  Future<void> _closeSource() async {
    final source = _source;
    _source = null;
    _info = null;
    _firstPage = null;
    _outline = const [];
    _pageInfos.clear();
    _highlight = null;
    _texts.clear();
    _searchToken++;
    _searching = false;
    _clearImages();
    if (source != null) await source.close();
  }

  @override
  void dispose() {
    _clearImages();
    unawaited(_closeSource());
    super.dispose();
  }
}

/// 供 UI 使用：当前平台是否为 Windows（用于提示 DLL 位置）。
bool get isWindows => Platform.isWindows;

class _TextLine {
  _TextLine(this.lineId, String text, this.rect, this.firstRun)
    : text = StringBuffer(text);

  final int lineId;
  final StringBuffer text;
  PdfRect rect;
  final int firstRun;
  final List<TextRun> runs = <TextRun>[];

  String get value => text.toString();
}
