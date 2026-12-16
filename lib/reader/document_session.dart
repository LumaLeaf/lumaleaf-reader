import 'dart:async';

import 'package:quirewise_pdf/quirewise_pdf.dart';

import 'document_worker.dart';
import 'mock_source.dart';

/// An opened PDF snapshot. The controller keeps one current session; printing
/// and preview code can acquire additional leases so a reload never releases a
/// snapshot that a print job still reads.
class DocumentSession {
  DocumentSession._(this.id, this._source, this.info, this._firstPage)
    : _pageInfos = {0: _firstPage};

  /// Opens [path] on [source]. On failure the source is closed and the error is
  /// rethrown; the caller never receives a half-open session.
  static Future<DocumentSession> open(
    DocumentSource source,
    String path, {
    required int id,
  }) async {
    try {
      final info = await source.open(path);
      final first = await source.pageInfo(0);
      return DocumentSession._(id, source, info, first);
    } catch (_) {
      await source.close();
      rethrow;
    }
  }

  final int id;
  final DocumentSource _source;
  final DocumentInfo info;
  final PageInfo _firstPage;
  DocumentPrintPermission get printPermission => info.security.printPermission;
  bool get canPrint =>
      printPermission == DocumentPrintPermission.allowed ||
      printPermission == DocumentPrintPermission.reducedQuality;

  RasterOperation? beginRender() {
    _ensureOpen();
    if (_source is! DocumentWorker) return null;
    final bindings = QuirewiseBindings.tryLoad();
    if (bindings == null || !bindings.supportsCancel) return null;
    return RasterOperation.begin(bindings: bindings);
  }

  final Map<int, PageInfo> _pageInfos;
  int _leases = 1; // one lease belongs to the controller while it is current
  bool _closing = false;
  Future<void>? _closeFuture;

  String get path => info.path;
  int get pageCount => info.pageCount;
  PageInfo get firstPage => _firstPage;
  bool get usingMock => _source is MockDocumentSource;
  bool get isOpen => !_closing && _source.isOpen;
  int get infoCount => _pageInfos.length;
  int get leaseCount => _leases;

  PageInfo? cachedPageInfo(int page) => _pageInfos[page];

  Future<PageInfo> pageInfo(int page, {bool detectContent = false}) async {
    _ensureOpen();
    if (detectContent) return _source.pageInfo(page, detectContent: true);
    final cached = _pageInfos[page];
    if (cached != null) return cached;
    final info = await _source.pageInfo(page);
    if (!_closing) _pageInfos[page] = info;
    return info;
  }

  Future<List<PageInfo>> geometry(int start, int end) async {
    _ensureOpen();
    if (_source is DocumentWorker) {
      final batch = await _source.geometry(start, end);
      if (!_closing) {
        for (final page in batch) {
          _pageInfos[page.index] = page;
        }
      }
      return batch;
    }
    return [for (var i = start; i < end; i++) await pageInfo(i)];
  }

  Future<List<OutlineEntry>> outline() {
    _ensureOpen();
    return _source.outline();
  }

  Future<PageText> pageText(int page) {
    _ensureOpen();
    return _source.pageText(page);
  }

  Future<ViewerPreferences?> viewerPreferences() {
    _ensureOpen();
    return _source.viewerPreferences();
  }

  Future<PageLabels?> pageLabels() {
    _ensureOpen();
    return _source.pageLabels();
  }

  Future<Raster> rasterize(
    RasterRequest request, {
    RasterOperation? operation,
  }) {
    _ensureOpen();
    return _source.rasterize(request, operation: operation);
  }

  /// Renders a display image at the requested [width]. Print jobs use
  /// [rasterize] with a print purpose and explicit pixel budget instead.
  Future<Raster> rasterPage(int page, {required int width}) async {
    _ensureOpen();
    final geometry = await pageInfo(page);
    final scale = width / geometry.width;
    return _source.rasterize(
      RasterRequest(
        page: page,
        scale: scale,
        outWidth: width,
        outHeight: (geometry.height * scale).round().clamp(1, 8192),
      ),
    );
  }

  /// Adds a lease. Throws if the session is already closing.
  void acquire() {
    if (_closing) throw StateError('Document session is closed');
    _leases++;
  }

  /// Drops a lease. When the last lease is gone the source is closed once;
  /// repeated releases are harmless.
  Future<void> release() {
    if (_leases > 0) _leases--;
    if (_leases > 0) return Future<void>.value();
    return _closeOnce();
  }

  Future<void> _closeOnce() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    _closing = true;
    final closing = _source.close().catchError((_) {});
    _closeFuture = closing;
    return closing;
  }

  Future<void> get closed => _closeFuture ?? Future<void>.value();

  void _ensureOpen() {
    if (_closing || !_source.isOpen) {
      throw StateError('Document session is closed');
    }
  }
}
