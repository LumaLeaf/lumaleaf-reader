import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:quirewise_pdf/quirewise_pdf.dart';
import 'package:flutter/foundation.dart';

import 'document_worker.dart';
import 'mock_source.dart';
import 'page_raster_cache.dart';

/// 打开文档 → 取页面几何 → 光栅化成 `ui.Image`。
///
/// [open] 根据动态库是否可用选择文档源。
class ReaderController extends ChangeNotifier {
  static const missingMessage = '找不到该文件。它可能已被移动或删除。';
  static const notAFileMessage = '所选项目不是可读取的文件。';
  static const permissionMessage = '没有权限读取该文件。请检查权限后再试。';
  static const unreadableMessage = '无法读取该文件。请检查它是否仍然可用。';
  static const lockedMessage = '文档已加密，需要密码。';
  static const corruptMessage = '无法打开此文档。文件可能已损坏或不是有效的 PDF。';
  static const genericMessage = '无法打开此文档。请检查文件后再试。';

  bool _disposed = false;
  int _revision = 0;
  void _changed() {
    if (!_disposed) super.notifyListeners();
  }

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

  late final _cache = PageRasterCache(
    render: _render,
    onError: (page, error) {
      _error = '渲染第 ${page + 1} 页失败：$error';
      _changed();
    },
  );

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
    if (_disposed) return;
    final revision = ++_revision;
    _busy = true;
    _error = null;
    _changed();

    try {
      await _closeSource();
      if (revision != _revision) return;
      final problem = await _probeFile(path);
      if (revision != _revision) return;
      if (problem != null) {
        _error = problem;
        return;
      }
      final DocumentSource source = QuirewiseBindings.tryLoad() != null
          ? await DocumentWorker.start()
          : MockDocumentSource();
      if (revision != _revision) {
        await source.close();
        return;
      }
      _source = source;
      final info = await source.open(path);
      if (revision != _revision) return;
      final first = await source.pageInfo(0);
      if (revision != _revision) return;
      _info = info;
      _firstPage = first;
      _page = 0;
      _pageInfos[0] = first;
      _outline = const [];
      _texts.clear();
      _cache.clear();
      unawaited(_loadOutline());
      unawaited(preloadPageInfos());
    } on EngineException catch (e) {
      if (revision != _revision) return;
      _error = switch (e.code) {
        EngineErrorCode.locked => lockedMessage,
        EngineErrorCode.format || EngineErrorCode.truncated => corruptMessage,
        EngineErrorCode.io => unreadableMessage,
        EngineErrorCode.unsupported => '此文档包含当前无法支持的内容。',
        EngineErrorCode.limit => '此文档超出当前可处理的范围。',
        _ => genericMessage,
      };
      await _closeSource();
    } catch (_) {
      if (revision != _revision) return;
      _error = genericMessage;
      await _closeSource();
    } finally {
      if (revision == _revision) {
        _busy = false;
        _changed();
      }
    }
  }

  /// Resolves the path before handing it to the native source. This runs
  /// asynchronously so a slow disk or network path never blocks the first
  /// frame, and it keeps full paths out of the user-facing error text.
  Future<String?> _probeFile(String path) async {
    try {
      final type = await FileSystemEntity.type(path);
      if (type == FileSystemEntityType.notFound) return missingMessage;
      if (type != FileSystemEntityType.file) return notAFileMessage;
      final handle = await File(path).open(mode: FileMode.read);
      await handle.close();
      return null;
    } on FileSystemException catch (error) {
      final code = error.osError?.errorCode;
      if (code == 2 || code == 3) return missingMessage;
      if (code == 5) return permissionMessage;
      return unreadableMessage;
    } on ArgumentError {
      return notAFileMessage;
    } catch (_) {
      return unreadableMessage;
    }
  }

  Future<PageInfo> pageInfo(int page) async {
    final source = _source;
    if (source == null) throw StateError('no document');
    final cached = _pageInfos[page];
    if (cached != null) return cached;
    return source.pageInfo(page);
  }

  /// Cache handles are borrowed. Clone before holding one across frames.
  ui.Image? cachedImage(int page, int widthPx, {bool preview = false}) =>
      _cache.lookup((page: page, width: widthPx), preview: preview);

  Future<ui.Image?> imageFor(int page, int widthPx, {bool thumbnail = false}) {
    if (_source == null || page < 0 || page >= pageCount || widthPx <= 0) {
      return Future.value(null);
    }
    return _cache.request((page: page, width: widthPx), thumbnail: thumbnail);
  }

  void releaseImageRequest(int page, int widthPx) =>
      _cache.release((page: page, width: widthPx));

  void prefetch(List<RasterKey> pages) => _cache.prefetch(pages);

  Future<ui.Image> _render(RasterKey key) async {
    final source = _source!;
    final info = _pageInfos[key.page] ?? await source.pageInfo(key.page);
    final scale = key.width / info.width;
    final raster = await source.rasterize(
      RasterRequest(
        page: key.page,
        scale: scale,
        outWidth: key.width,
        outHeight: (info.height * scale).round().clamp(1, 8192),
      ),
    );
    final buffer = await ui.ImmutableBuffer.fromUint8List(raster.rgba);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: raster.width,
      height: raster.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  void setZoom(double value) {
    final next = value.clamp(0.25, 4.0);
    if ((next - _zoom).abs() < 0.001) return;
    _zoom = next;
    _cache.clear();
    _changed();
  }

  void setHighlight(int page, PdfRect? rect) {
    _highlight = rect == null ? null : (page: page, rect: rect);
    _changed();
  }

  void setPage(int page) {
    if (page < 0 || page >= pageCount || page == _page) return;
    _page = page;
    _changed();
  }

  void nextPage() => setPage(_page + 1);

  void previousPage() => setPage(_page - 1);

  Future<void> _loadOutline() async {
    final source = _source;
    if (source == null) return;
    try {
      final entries = await source.outline();
      if (_source != source) return;
      _outline = entries;
      _changed();
    } catch (_) {
      if (_source == source) _outline = const [];
    }
  }

  /// 预取每页几何，供混合页面尺寸的滚动布局使用。
  Future<void> preloadPageInfos() async {
    final source = _source;
    if (source == null) return;
    for (var start = 1; start < pageCount; start += 32) {
      final end = (start + 32).clamp(0, pageCount);
      try {
        final batch = source is DocumentWorker
            ? await source.geometry(start, end)
            : [for (var i = start; i < end; i++) await source.pageInfo(i)];
        if (source != _source) return;
        for (final info in batch) {
          _pageInfos[info.index] = info;
        }
      } catch (_) {
        return;
      }
      _changed();
    }
  }

  Future<PageText> pageText(int page) async {
    final cached = _texts[page];
    if (cached != null) return cached;
    final source = _source;
    if (source == null) throw StateError('no document');
    final text = await source.pageText(page);
    if (source != _source) return text;
    if (_texts.length >= 128) _texts.remove(_texts.keys.first);
    _texts[page] = text;
    return text;
  }

  void cancelSearch() {
    _searchToken++;
    _searching = false;
    _changed();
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
    _changed();

    final hits = <SearchHit>[];
    final slice = Stopwatch()..start();
    try {
      for (var page = 0; page < pageCount; page++) {
        if (token != _searchToken) break;
        // Native and cached reads may only yield microtasks. Give keyboard
        // events and progress animation a chance to run between batches.
        if (slice.elapsedMilliseconds >= 12) {
          _changed();
          await Future<void>.delayed(Duration.zero);
          if (token != _searchToken) break;
          slice.reset();
        }
        final text = await pageText(page);
        if (token != _searchToken) break;
        _scanPages = page + 1;
        for (final line in _linesOf(text)) {
          final lower = line.value.toLowerCase();
          for (
            int at = lower.indexOf(q);
            at >= 0;
            at = lower.indexOf(q, at + q.length)
          ) {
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
        if (hits.length >= maxHits) break;
      }
    } finally {
      if (token == _searchToken) _searching = false;
      _changed();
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
    _revision++;
    _busy = false;
    _error = null;
    await _closeSource();
    _changed();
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
    _cache.clear();
    if (source != null) await source.close();
  }

  @override
  void dispose() {
    _disposed = true;
    _revision++;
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
