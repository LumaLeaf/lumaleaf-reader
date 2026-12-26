import 'dart:async';

import 'package:quirewise_pdf/quirewise_pdf.dart';

import 'document_contract.dart';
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
  final PageGeometry _firstPage;
  PrintPermission get printPermission => info.security.printPermission;
  bool get canPrint =>
      printPermission == PrintPermission.allowed ||
      printPermission == PrintPermission.reducedQuality;

  RenderOperation? beginRender() {
    _ensureOpen();
    return _source.beginRender();
  }

  final Map<int, PageGeometry> _pageInfos;
  int _leases = 1; // one lease belongs to the controller while it is current
  bool _closing = false;
  Future<void>? _closeFuture;

  String get path => info.path;
  int get pageCount => info.pageCount;
  PageGeometry get firstPage => _firstPage;
  bool get usingMock => _source is MockDocumentSource;
  bool get isOpen => !_closing && _source.isOpen;
  int get infoCount => _pageInfos.length;
  int get leaseCount => _leases;

  PageGeometry? cachedPageInfo(int page) => _pageInfos[page];

  Future<PageGeometry> pageInfo(int page) async {
    _ensureOpen();
    final cached = _pageInfos[page];
    if (cached != null) return cached;
    final info = await _source.pageInfo(page);
    if (!_closing) _pageInfos[page] = info;
    return info;
  }

  Future<PageContentFlags> pageContentFlags(int page) {
    _ensureOpen();
    return _source.pageContentFlags(page);
  }

  Future<List<PageGeometry>> geometry(int start, int end) async {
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

  Future<List<SearchHit>> searchPage(
    int page,
    String query, {
    int maxHits = 300,
  }) {
    _ensureOpen();
    return _source.searchPage(page, query, maxHits: maxHits);
  }

  Future<ViewerPreferences> viewerPreferences() {
    _ensureOpen();
    return _source.viewerPreferences();
  }

  Future<PageLabels> pageLabels() {
    _ensureOpen();
    return _source.pageLabels();
  }

  Future<DocumentRaster> rasterize(
    int page,
    RasterRequest request, {
    RenderOperation? operation,
  }) {
    _ensureOpen();
    final effective = operation == null
        ? request
        : RasterRequest(
            purpose: request.purpose,
            scale: request.scale,
            maxPixels: request.maxPixels,
            region: request.region,
            allowTruncated: request.allowTruncated,
            operationId: operation.id,
          );
    return _source.rasterize(page, effective);
  }

  /// Renders a display image at the requested [width]. Print jobs use
  /// [rasterize] with a print purpose and explicit pixel budget instead.
  Future<DocumentRaster> rasterPage(int page, {required int width}) async {
    _ensureOpen();
    final geometry = await pageInfo(page);
    return _source.rasterize(
      page,
      RasterRequest(scale: width / geometry.width),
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
