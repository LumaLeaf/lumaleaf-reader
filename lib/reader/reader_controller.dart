import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;

import 'document_session.dart';
import 'document_worker.dart';
import 'file_version.dart';
import 'mock_source.dart';
import 'page_raster_cache.dart';

typedef DocumentSourceFactory = Future<DocumentSource> Function();

/// Open a document → read its geometry → rasterize to `ui.Image`.
///
/// The controller owns the current [DocumentSession]. Reload opens a candidate
/// session first and replaces the display only after it succeeds; a session
/// acquired for printing stays readable even after it stops being current.
class ReaderController extends ChangeNotifier {
  ReaderController({
    DocumentSourceFactory? sourceFactory,
    FileVersionService? fileVersions,
    this.probeThrottle = const Duration(milliseconds: 1500),
  }) : _sourceFactory = sourceFactory ?? _defaultSourceFactory,
       _fileVersions = fileVersions ?? const LocalFileVersionService();

  static Future<DocumentSource> _defaultSourceFactory() async {
    if (QuirewiseBindings.tryLoad() != null) {
      return DocumentWorker.start();
    }
    return MockDocumentSource();
  }

  static const missingMessage = '找不到该文件。它可能已被移动或删除。';
  static const notAFileMessage = '所选项目不是可读取的文件。';
  static const permissionMessage = '没有权限读取该文件。请检查权限后再试。';
  static const unreadableMessage = '无法读取该文件。请检查它是否仍然可用。';
  static const lockedMessage = '文档已加密，需要密码。';
  static const corruptMessage = '无法打开此文档。文件可能已损坏或不是有效的 PDF。';
  static const genericMessage = '无法打开此文档。请检查文件后再试。';

  final DocumentSourceFactory _sourceFactory;
  final FileVersionService _fileVersions;
  final Duration probeThrottle;

  bool _disposed = false;
  int _revision = 0;
  void _changed() {
    if (!_disposed) super.notifyListeners();
  }

  DocumentSession? _session;
  PageRasterCache? _pageCache;
  int _nextSessionId = 0;
  String? _error;
  bool _busy = false;
  int _page = 0;
  double _zoom = 1.0;

  List<OutlineEntry> _outline = const [];
  ({int page, PdfRect rect})? _highlight;
  final _texts = <int, PageText>{};
  int _scanPages = 0;
  int _scanTotal = 0;
  bool _searching = false;
  int _searchToken = 0;

  ExternalFileState _externalState = ExternalFileState.unknown;
  bool _externalNoticeVisible = false;
  FileVersion? _baseline;
  FileVersion? _observed;
  FileVersion? _acknowledged;
  bool _dismissedMissing = false;
  DateTime? _lastProbeAt;
  int _probeGeneration = 0;
  bool _probing = false;
  int _reloadToken = 0;
  bool _reloading = false;
  bool _reloadFailed = false;
  String? _reloadError;

  DocumentInfo? get info => _session?.info;
  PageInfo? get firstPage => _session?.firstPage;
  String? get error => _error;
  bool get busy => _busy;
  bool get hasDocument => _session != null;
  int get page => _page;
  int get pageCount => _session?.pageCount ?? 0;
  double get zoom => _zoom;
  bool get usingMock => _session?.usingMock ?? false;
  List<OutlineEntry> get outline => _outline;
  int get infoCount => _session?.infoCount ?? 0;
  int get sessionId => _session?.id ?? 0;

  ExternalFileState get externalState => _externalState;
  bool get externalNoticeVisible => _externalNoticeVisible;
  bool get reloading => _reloading;
  bool get reloadFailed => _reloadFailed;
  String? get reloadError => _reloadError;

  PageInfo? cachedPageInfo(int page) => _session?.cachedPageInfo(page);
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

    // A new document replaces the old snapshot immediately. A print lease on
    // the old session keeps its native handle alive until it is released.
    final previous = _detachCurrent();
    if (previous != null) unawaited(previous.release());

    DocumentSession? candidate;
    try {
      final problem = await _probeFile(path);
      if (revision != _revision) return;
      if (problem != null) {
        _error = problem;
        return;
      }
      final source = await _sourceFactory();
      if (revision != _revision) {
        await source.close();
        return;
      }
      candidate = await DocumentSession.open(
        source,
        path,
        id: ++_nextSessionId,
      );
      if (revision != _revision || _disposed) {
        await candidate.release();
        return;
      }
      final installed = candidate;
      candidate = null;
      _installSession(installed);
      unawaited(_loadOutline(installed));
      unawaited(preloadPageInfos());
    } on EngineException catch (e) {
      if (revision != _revision) return;
      _error = _engineMessage(e);
    } catch (_) {
      if (revision != _revision) return;
      _error = genericMessage;
    } finally {
      if (candidate != null) unawaited(candidate.release());
      if (revision == _revision) {
        _busy = false;
        _changed();
      }
    }
  }

  /// Tries a new snapshot for the same path. The current session is never
  /// replaced until the candidate opens and renders its first page. On failure
  /// the previous snapshot, page, outline and caches remain untouched.
  Future<bool> reload() async {
    if (_disposed || _reloading) return false;
    final current = _session;
    if (current == null) return false;
    final path = current.path;
    final token = ++_reloadToken;
    _reloading = true;
    _reloadFailed = false;
    _reloadError = null;
    _changed();
    DocumentSession? candidate;
    try {
      final problem = await _probeFile(path);
      if (problem != null) throw _ReloadProblem(problem);
      final source = await _sourceFactory();
      if (_disposed || token != _reloadToken || _session != current) {
        await source.close();
        return false;
      }
      candidate = await DocumentSession.open(
        source,
        path,
        id: ++_nextSessionId,
      );
      if (_disposed || token != _reloadToken || _session != current) {
        await candidate.release();
        return false;
      }
      final replacement = candidate;
      candidate = null;
      final oldPage = _page;
      _installSession(replacement, page: oldPage);
      unawaited(current.release());
      unawaited(_loadOutline(replacement));
      unawaited(preloadPageInfos());
      return true;
    } on EngineException catch (e) {
      if (!_disposed && token == _reloadToken && _session == current) {
        _setReloadFailure(_engineMessage(e));
      }
      return false;
    } on _ReloadProblem catch (e) {
      if (!_disposed && token == _reloadToken && _session == current) {
        _setReloadFailure(e.message);
      }
      return false;
    } catch (_) {
      if (!_disposed && token == _reloadToken && _session == current) {
        _setReloadFailure(genericMessage);
      }
      return false;
    } finally {
      if (candidate != null) unawaited(candidate.release());
      if (!_disposed && token == _reloadToken) {
        _reloading = false;
        _changed();
      }
    }
  }

  void _setReloadFailure(String message) {
    _reloadFailed = true;
    _reloadError = message;
    _externalNoticeVisible = true;
  }

  static String _engineMessage(EngineException e) => switch (e.code) {
    EngineErrorCode.locked => lockedMessage,
    EngineErrorCode.format || EngineErrorCode.truncated => corruptMessage,
    EngineErrorCode.io => unreadableMessage,
    EngineErrorCode.unsupported => '此文档包含当前无法支持的内容。',
    EngineErrorCode.limit => '此文档超出当前可处理的范围。',
    _ => genericMessage,
  };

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

  PageRasterCache _newCache(DocumentSession session) => PageRasterCache(
    render: (key) => _render(session, key),
    onError: (page, error) {
      if (_session != session) return;
      _error = '渲染第 ${page + 1} 页失败：$error';
      _changed();
    },
  );

  void _installSession(DocumentSession session, {int? page}) {
    _pageCache?.clear();
    _probeGeneration++;
    _probing = false;
    _session = session;
    _pageCache = _newCache(session);
    final count = session.pageCount;
    _page = count <= 0 ? 0 : (page ?? 0).clamp(0, count - 1);
    _outline = const [];
    _highlight = null;
    _texts.clear();
    _searchToken++;
    _searching = false;
    _scanPages = 0;
    _scanTotal = 0;
    _error = null;
    _reloadFailed = false;
    _reloadError = null;
    _externalState = ExternalFileState.unknown;
    _externalNoticeVisible = false;
    _baseline = null;
    _observed = null;
    _acknowledged = null;
    _dismissedMissing = false;
    _lastProbeAt = null;
    unawaited(probeExternalFile(force: true));
    _changed();
  }

  /// Detaches the current session and clears every derived cache. The caller
  /// decides whether to release the old session (print leases may keep it).
  DocumentSession? _detachCurrent() {
    final session = _session;
    if (session == null) return null;
    _session = null;
    _pageCache?.clear();
    _pageCache = null;
    _page = 0;
    _outline = const [];
    _highlight = null;
    _texts.clear();
    _searchToken++;
    _searching = false;
    _scanPages = 0;
    _scanTotal = 0;
    _probeGeneration++;
    _probing = false;
    _externalState = ExternalFileState.unknown;
    _externalNoticeVisible = false;
    _baseline = null;
    _observed = null;
    _acknowledged = null;
    _dismissedMissing = false;
    _lastProbeAt = null;
    return session;
  }

  /// Acquires a lease on the current snapshot for print preview/printing.
  /// The caller must call [DocumentSession.release] when it is done, including
  /// on cancellation and failure paths. Returns null when no document is open.
  DocumentSession? acquireSession() {
    final session = _session;
    if (session == null || _disposed) return null;
    try {
      session.acquire();
      return session;
    } on StateError {
      return null;
    }
  }

  /// Compares the current disk file with the snapshot's baseline. Probes are
  /// asynchronous, throttled and run only on explicit foreground/selection
  /// events; slow storage never blocks reading or UI input.
  Future<void> probeExternalFile({bool force = false}) async {
    final session = _session;
    if (session == null || _disposed) return;
    final now = DateTime.now();
    if (!force && _probing) return;
    final last = _lastProbeAt;
    if (!force && last != null && now.difference(last) < probeThrottle) {
      return;
    }
    _probing = true;
    _lastProbeAt = now;
    final generation = ++_probeGeneration;
    FileProbe probe;
    try {
      // A hung or offline path leaves the probe pending; it holds no reader
      // lock and any later foreground/selection probe supersedes it.
      probe = await _fileVersions.probe(session.path);
    } catch (_) {
      probe = const FileProbe.unknown();
    }
    if (generation != _probeGeneration) return;
    _probing = false;
    if (_disposed || _session != session) return;
    _applyProbe(probe);
    _changed();
  }

  void _applyProbe(FileProbe probe) {
    switch (probe.kind) {
      case FileProbeKind.available:
        final version = probe.version;
        if (version == null) {
          _observed = null;
          _externalState = ExternalFileState.unknown;
          _externalNoticeVisible = false;
          return;
        }
        _observed = version;
        _dismissedMissing = false;
        final baseline = _baseline;
        if (baseline == null) {
          _baseline = version;
          _externalState = ExternalFileState.unchanged;
          _externalNoticeVisible = false;
          return;
        }
        if (baseline.matches(version)) {
          _externalState = ExternalFileState.unchanged;
          _externalNoticeVisible = false;
          return;
        }
        _externalState = ExternalFileState.modified;
        _externalNoticeVisible = !(_acknowledged?.matches(version) ?? false);
      case FileProbeKind.missing:
        _observed = null;
        _externalState = ExternalFileState.missing;
        _externalNoticeVisible = !_dismissedMissing;
      case FileProbeKind.unreadable:
        _observed = null;
        _externalState = ExternalFileState.unreadable;
        _externalNoticeVisible = false;
      case FileProbeKind.unknown:
        _observed = null;
        _externalState = ExternalFileState.unknown;
        _externalNoticeVisible = false;
    }
  }

  /// "Keep the current version" hides the notice for the observed disk version
  /// and clears a reload failure message; a later different version prompts
  /// again.
  void dismissExternalNotice() {
    if (!_externalNoticeVisible && !_reloadFailed) return;
    if (_externalState == ExternalFileState.modified) {
      _acknowledged = _observed;
    } else if (_externalState == ExternalFileState.missing) {
      _dismissedMissing = true;
    }
    _externalNoticeVisible = false;
    _reloadFailed = false;
    _reloadError = null;
    _changed();
  }

  Future<PageInfo> pageInfo(int page) async {
    final session = _session;
    if (session == null) throw StateError('no document');
    return session.pageInfo(page);
  }

  /// Cache handles are borrowed. Clone before holding one across frames.
  ui.Image? cachedImage(int page, int widthPx, {bool preview = false}) {
    final cache = _pageCache;
    if (cache == null) return null;
    return cache.lookup((page: page, width: widthPx), preview: preview);
  }

  Future<ui.Image?> imageFor(int page, int widthPx, {bool thumbnail = false}) {
    final cache = _pageCache;
    if (cache == null ||
        _session == null ||
        page < 0 ||
        page >= pageCount ||
        widthPx <= 0) {
      return Future.value(null);
    }
    return cache.request((page: page, width: widthPx), thumbnail: thumbnail);
  }

  void releaseImageRequest(int page, int widthPx) =>
      _pageCache?.release((page: page, width: widthPx));

  void prefetch(List<RasterKey> pages) => _pageCache?.prefetch(pages);

  Future<ui.Image> _render(DocumentSession session, RasterKey key) async {
    final info = await session.pageInfo(key.page);
    final scale = key.width / info.width;
    final raster = await session.rasterize(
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
    _pageCache?.clear();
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

  Future<void> _loadOutline(DocumentSession session) async {
    try {
      final entries = await session.outline();
      if (_session != session) return;
      _outline = entries;
      _changed();
    } catch (_) {
      if (_session == session) _outline = const [];
    }
  }

  /// Prefetch page geometry for mixed-size scrolling. Each batch checks that
  /// the same session is still current before publishing its results.
  Future<void> preloadPageInfos() async {
    final session = _session;
    if (session == null) return;
    final count = session.pageCount;
    for (var start = 1; start < count; start += 32) {
      final end = (start + 32).clamp(0, count);
      try {
        await session.geometry(start, end);
        if (_session != session) return;
      } catch (_) {
        return;
      }
      _changed();
    }
  }

  Future<PageText> pageText(int page) async {
    final cached = _texts[page];
    if (cached != null) return cached;
    final session = _session;
    if (session == null) throw StateError('no document');
    final text = await session.pageText(page);
    if (_session != session) return text;
    if (_texts.length >= 128) _texts.remove(_texts.keys.first);
    _texts[page] = text;
    return text;
  }

  void cancelSearch() {
    _searchToken++;
    _searching = false;
    _changed();
  }

  /// Scans text page by page. Search work belongs to the captured session, so
  /// a reload or close cancels it without publishing into the new snapshot.
  Future<List<SearchHit>> search(String query, {int maxHits = 300}) async {
    final q = query.trim().toLowerCase();
    final session = _session;
    if (q.isEmpty || session == null) return const [];

    final token = ++_searchToken;
    _searching = true;
    _scanPages = 0;
    _scanTotal = session.pageCount;
    _changed();

    final hits = <SearchHit>[];
    final slice = Stopwatch()..start();
    try {
      for (var page = 0; page < session.pageCount; page++) {
        if (token != _searchToken) break;
        if (slice.elapsedMilliseconds >= 12) {
          _changed();
          await Future<void>.delayed(Duration.zero);
          if (token != _searchToken) break;
          slice.reset();
        }
        final text = await session.pageText(page);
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

  /// Covers only the runs containing the matched characters.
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
    _reloadToken++;
    _reloading = false;
    _reloadFailed = false;
    _reloadError = null;
    _busy = false;
    _error = null;
    final old = _detachCurrent();
    if (old != null) unawaited(old.release());
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _revision++;
    _reloadToken++;
    final old = _detachCurrent();
    if (old != null) unawaited(old.release());
    super.dispose();
  }
}

class _ReloadProblem implements Exception {
  const _ReloadProblem(this.message);
  final String message;
}

/// Exposed for UI code that needs the current platform.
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
