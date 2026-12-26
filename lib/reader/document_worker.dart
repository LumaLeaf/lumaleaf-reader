import 'dart:async';
import 'dart:isolate';

import 'package:quirewise_pdf/quirewise_pdf.dart';

import 'document_contract.dart';

enum _Operation {
  open,
  geometry,
  content,
  preferences,
  labels,
  outline,
  search,
  render,
  documentBytes,
}

typedef _Request = (int, _Operation, Object?);
typedef _Reply = (int, Object?);
typedef _Pixels = ({
  int width,
  int height,
  TransferableTypedData pixels,
  RasterPurpose purpose,
  bool truncated,
  int opsApplied,
  int opsSkipped,
  int coverage,
  int annotationsMissingAppearance,
  int widgetsMissingAppearance,
  bool needsAppearances,
});

class _StartupFailure {
  const _StartupFailure(this.error);
  final EngineException error;
}

final class _WrappedOperation implements RenderOperation {
  _WrappedOperation(this._inner);

  final RasterOperation _inner;

  @override
  int get id => _inner.id;

  @override
  ({OperationState state, int status})? get state => _inner.state();

  @override
  int cancel() => _inner.cancel();

  @override
  int release() => _inner.release();
}

/// The entire lifetime of a native document stays on one isolate. A single
/// serial inbox also keeps search and rendering from racing on its handle.
class DocumentWorker implements DocumentSource {
  DocumentWorker._();

  final _events = ReceivePort();
  final _ready = Completer<SendPort>();
  final _stopped = Completer<void>();
  final _requests = <int, Completer<Object?>>{};
  late final SendPort _commands;
  QuirewiseNative? _operationNative;
  int _id = 0;
  bool _open = false;
  bool _closing = false;
  bool _eventsClosed = false;

  static Future<DocumentWorker> start() async {
    final worker = DocumentWorker._();
    worker._events.listen(worker._onEvent);
    try {
      final port = worker._events.sendPort;
      await Isolate.spawn(
        _serve,
        port,
        onError: port,
        onExit: port,
        debugName: 'LumaLeaf PDF',
      );
      worker._commands = await worker._ready.future;
      return worker;
    } catch (_) {
      if (!worker._eventsClosed) {
        worker._eventsClosed = true;
        worker._events.close();
      }
      rethrow;
    }
  }

  void _onEvent(dynamic event) {
    if (event is SendPort) {
      if (!_ready.isCompleted) _ready.complete(event);
    } else if (event is _Reply) {
      final (id, value) = event;
      final request = _requests.remove(id);
      if (value is EngineException) {
        request?.completeError(value);
      } else {
        request?.complete(value);
      }
    } else if (event is _StartupFailure) {
      _fail(event.error);
    } else {
      final detail = event is List && event.isNotEmpty
          ? event.first.toString()
          : event == null
          ? 'Document worker closed'
          : event.toString();
      _fail(EngineException(EngineErrorCode.internal, detail));
    }
  }

  void _fail(EngineException error) {
    _open = false;
    _closing = true;
    if (!_ready.isCompleted) _ready.completeError(error);
    for (final request in _requests.values) {
      if (!request.isCompleted) request.completeError(error);
    }
    _requests.clear();
    if (!_eventsClosed) {
      _eventsClosed = true;
      _events.close();
    }
    if (!_stopped.isCompleted) _stopped.complete();
  }

  Future<T> _call<T>(_Operation op, [Object? data]) async {
    if (_closing) throw StateError('Document worker closed');
    final request = Completer<Object?>();
    final id = ++_id;
    _requests[id] = request;
    try {
      _commands.send((id, op, data));
    } catch (error) {
      _requests.remove(id);
      throw EngineException(EngineErrorCode.internal, error.toString());
    }
    return await request.future as T;
  }

  @override
  bool get isOpen => _open;

  @override
  Future<DocumentInfo> open(String path, {String? password}) async {
    final DocumentInfo info;
    try {
      info = await _call<DocumentInfo>(_Operation.open, (path, password));
    } catch (_) {
      _open = false;
      rethrow;
    }
    _open = !_closing;
    return info;
  }

  Future<List<PageGeometry>> geometry(int start, int end) =>
      _call(_Operation.geometry, (start, end));

  @override
  Future<PageGeometry> pageInfo(int page) async =>
      (await geometry(page, page + 1)).single;

  @override
  Future<PageContentFlags> pageContentFlags(int page) =>
      _call(_Operation.content, page);

  @override
  Future<ViewerPreferences> viewerPreferences() =>
      _call(_Operation.preferences);

  @override
  Future<PageLabels> pageLabels() => _call(_Operation.labels);

  @override
  Future<List<OutlineEntry>> outline() => _call(_Operation.outline);

  @override
  Future<List<SearchHit>> searchPage(
    int page,
    String query, {
    int maxHits = 300,
  }) => _call(_Operation.search, (page, query, maxHits));

  /// Native document arena only. Query on demand on the owning isolate.
  Future<int> documentBytes() async =>
      (await _call<int?>(_Operation.documentBytes))!;

  @override
  Future<DocumentRaster> rasterize(int page, RasterRequest request) async {
    final result = await _call<_Pixels>(_Operation.render, (page, request));
    return DocumentRaster(
      width: result.width,
      height: result.height,
      pixels: result.pixels.materialize().asUint8List(),
      purpose: result.purpose,
      truncated: result.truncated,
      opsApplied: result.opsApplied,
      opsSkipped: result.opsSkipped,
      coverage: result.coverage,
      annotationsMissingAppearance: result.annotationsMissingAppearance,
      widgetsMissingAppearance: result.widgetsMissingAppearance,
      needsAppearances: result.needsAppearances,
    );
  }

  @override
  RenderOperation? beginRender() {
    if (_closing || !_open) return null;
    try {
      final native = _operationNative ??= QuirewiseNative.load();
      return _WrappedOperation(RasterOperation.begin(native));
    } on QuirewiseStatusException catch (error) {
      throw mapNativeError(error);
    } on QuirewiseException catch (error) {
      throw mapNativeLoadError(error);
    }
  }

  @override
  Future<void> close() {
    if (!_closing) {
      _closing = true;
      _open = false;
      _commands.send(null);
    }
    return _stopped.future;
  }
}

Future<void> _serve(SendPort replies) async {
  final inbox = ReceivePort();
  final QuirewiseNative native;
  try {
    native = QuirewiseNative.load();
  } on QuirewiseException catch (error) {
    replies.send(_StartupFailure(mapNativeLoadError(error)));
    inbox.close();
    return;
  } catch (error) {
    replies.send(_StartupFailure(mapNativeLoadError(error)));
    inbox.close();
    return;
  }

  QuirewiseDocument? document;
  replies.send(inbox.sendPort);
  try {
    await for (final message in inbox) {
      if (message == null) break;
      final (id, op, data) = message as _Request;
      try {
        final Object? value;
        switch (op) {
          case _Operation.open:
            final (path, password) = data as (String, String?);
            document?.close();
            document = null;
            final opened = QuirewiseDocument.open(
              path,
              password: password,
              repairLevel: RepairLevel.rebuildIndex,
              native: native,
            );
            try {
              final lock = opened.lockState;
              if (lock != DocumentLockState.unlocked) {
                throw EngineException(
                  lock == DocumentLockState.wrongPassword
                      ? EngineErrorCode.wrongPassword
                      : EngineErrorCode.locked,
                  lock == DocumentLockState.wrongPassword
                      ? '文档密码错误。'
                      : '文档已加密，需要密码。',
                );
              }
              final info = DocumentInfo(
                path: path,
                pageCount: opened.pageCount,
                repairCount: opened.repairCount,
                metadata: opened.metadata,
                security: opened.securityInfo,
              );
              document = opened;
              value = info;
            } catch (_) {
              opened.close();
              rethrow;
            }
          case _Operation.geometry:
            final (start, end) = data as (int, int);
            final opened = _require(document);
            value = <PageGeometry>[
              for (var i = start; i < end; i++) opened.pageGeometry(i),
            ];
          case _Operation.content:
            value = _require(document).pageContentFlags(data as int);
          case _Operation.preferences:
            value = _require(document).viewPreferences;
          case _Operation.labels:
            value = _require(document).pageLabels;
          case _Operation.outline:
            value = _require(document).outline;
          case _Operation.search:
            final (page, query, maxHits) = data as (int, String, int);
            value = _searchPage(
              _require(document),
              page,
              query,
              maxHits: maxHits,
            );
          case _Operation.render:
            final (page, request) = data as (int, RasterRequest);
            final raster = _require(document).raster(page, request: request);
            value = (
              width: raster.width,
              height: raster.height,
              pixels: TransferableTypedData.fromList([raster.pixels]),
              purpose: raster.purpose,
              truncated: raster.truncated,
              opsApplied: raster.opsApplied,
              opsSkipped: raster.opsSkipped,
              coverage: raster.coverage,
              annotationsMissingAppearance: raster.annotationsMissingAppearance,
              widgetsMissingAppearance: raster.widgetsMissingAppearance,
              needsAppearances: raster.needsAppearances,
            );
          case _Operation.documentBytes:
            value = _require(document).documentBytes;
        }
        replies.send((id, value));
      } catch (error) {
        final page = switch (data) {
          (int page, _) when op == _Operation.render => page,
          int page
              when op == _Operation.content ||
                  op == _Operation.search ||
                  op == _Operation.geometry =>
            page,
          _ => null,
        };
        replies.send((id, mapNativeError(error, page: page)));
      }
    }
  } finally {
    inbox.close();
    document?.close();
  }
}

QuirewiseDocument _require(QuirewiseDocument? document) {
  if (document == null) throw StateError('Document is not open');
  return document;
}

List<SearchHit> _searchPage(
  QuirewiseDocument document,
  int page,
  String query, {
  required int maxHits,
}) {
  if (query.isEmpty || maxHits <= 0) return const [];
  final snapshot = document.textSnapshot(page);
  try {
    final hits = <SearchHit>[];
    final source = snapshot.sourceText;
    var from = 0;
    while (hits.length < maxHits) {
      final result = snapshot.search(query, fromNormU16: from);
      if (!result.found) break;
      final selection = snapshot.selectNormalized(
        result.normStartU16,
        result.normEndU16,
      );
      try {
        final (logicalStart, logicalEnd) = snapshot.normalizedRangeToLogical(
          result.normStartU16,
          result.normEndU16,
        );
        final rect = _selectionBounds(selection.quads);
        if (rect != null) {
          hits.add(
            SearchHit(
              page: page,
              snippet: _snippetAt(source, logicalStart, logicalEnd),
              rect: rect,
            ),
          );
        }
      } finally {
        selection.close();
      }
      if (result.normEndU16 <= from) break;
      from = result.normEndU16;
    }
    return hits;
  } finally {
    snapshot.close();
  }
}

PdfRect? _selectionBounds(List<PdfQuad> quads) {
  if (quads.isEmpty) return null;
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  for (final quad in quads) {
    final bounds = quad.bounds;
    if (bounds.x0 < minX) minX = bounds.x0;
    if (bounds.y0 < minY) minY = bounds.y0;
    if (bounds.x1 > maxX) maxX = bounds.x1;
    if (bounds.y1 > maxY) maxY = bounds.y1;
  }
  return PdfRect(minX, minY, maxX, maxY);
}

String _snippetAt(String source, int start, int end) {
  var from = start.clamp(0, source.length);
  var to = end.clamp(from, source.length);
  while (from > 0 && source.codeUnitAt(from - 1) != 0x0A) {
    from--;
  }
  while (to < source.length && source.codeUnitAt(to) != 0x0A) {
    to++;
  }
  return source.substring(from, to);
}
