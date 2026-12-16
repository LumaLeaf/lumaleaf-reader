import 'dart:async';
import 'dart:isolate';

import 'package:quirewise_pdf/quirewise_pdf.dart';

enum _Operation {
  open,
  geometry,
  content,
  preferences,
  labels,
  outline,
  text,
  render,
  documentBytes,
}

typedef _Request = (int, _Operation, Object?);
typedef _Reply = (int, Object?);
typedef _Pixels = (
  int,
  int,
  TransferableTypedData,
  RasterDiagnostics?,
  int,
  bool,
);

// A RasterOperation owns FFI bindings that cannot cross isolate boundaries.
// Borrow its process-wide ID. The caller releases it after the reply.
class _WorkerOperation implements RasterOperation {
  _WorkerOperation(this.id);
  @override
  final int id;
  @override
  RasterOperationState get state => RasterOperation.stateById(id);
  @override
  int? get status => QuirewiseBindings.tryLoad()?.operationState(id)?.status;
  @override
  RasterCancelResult cancel() => RasterOperation.cancelById(id);
  @override
  int release() => RasterOperation.releaseById(id);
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
  int _id = 0;
  bool _open = false;
  bool _closing = false;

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
      worker._events.close();
      rethrow;
    }
  }

  void _onEvent(dynamic event) {
    if (event is SendPort) {
      _ready.complete(event);
    } else if (event is _Reply) {
      final (id, value) = event;
      final request = _requests.remove(id);
      if (value is EngineException) {
        request?.completeError(value);
      } else {
        request?.complete(value);
      }
    } else {
      _open = false;
      _closing = true;
      final error = EngineException(
        EngineErrorCode.canceled,
        event == null ? 'Document worker closed' : event.toString(),
      );
      if (!_ready.isCompleted) _ready.completeError(error);
      for (final request in _requests.values) {
        request.completeError(error);
      }
      _requests.clear();
      _events.close();
      _stopped.complete();
    }
  }

  Future<T> _call<T>(_Operation op, [Object? data]) async {
    if (_closing) throw StateError('Document worker closed');
    final request = Completer<Object?>();
    _requests[++_id] = request;
    _commands.send((_id, op, data));
    return await request.future as T;
  }

  @override
  bool get isOpen => _open;

  @override
  Future<DocumentInfo> open(String path, {String? password}) async {
    final info = await _call<DocumentInfo>(_Operation.open, (path, password));
    _open = !_closing;
    return info;
  }

  Future<List<PageInfo>> geometry(int start, int end) =>
      _call(_Operation.geometry, (start, end));

  @override
  Future<PageInfo> pageInfo(int page, {bool detectContent = false}) async {
    if (detectContent) return _call<PageInfo>(_Operation.content, page);
    return (await geometry(page, page + 1)).single;
  }

  @override
  Future<ViewerPreferences?> viewerPreferences() =>
      _call(_Operation.preferences);

  @override
  Future<PageLabels?> pageLabels() => _call(_Operation.labels);

  @override
  Future<List<OutlineEntry>> outline() => _call(_Operation.outline);

  @override
  Future<PageText> pageText(int page) => _call(_Operation.text, page);

  /// Native document arena only. Query on demand on the owning isolate.
  Future<int?> documentBytes() => _call(_Operation.documentBytes);

  @override
  Future<Raster> rasterize(
    RasterRequest request, {
    RasterOperation? operation,
  }) async {
    final (width, height, pixels, diagnostics, skipped, truncated) =
        await _call<_Pixels>(_Operation.render, (request, operation?.id));
    return Raster(
      width: width,
      height: height,
      rgba: pixels.materialize().asUint8List(),
      diagnostics: diagnostics,
      opsSkipped: skipped,
      truncated: truncated,
    );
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
  final source = QuirewiseDocumentSource(
    repairLevel: QuirewiseRepairLevel.rebuildIndex,
  );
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
            value = await source.open(path, password: password);
          case _Operation.geometry:
            final (start, end) = data as (int, int);
            value = <PageInfo>[
              for (var i = start; i < end; i++) await source.pageInfo(i),
            ];
          case _Operation.content:
            value = await source.pageInfo(data as int, detectContent: true);
          case _Operation.preferences:
            value = await source.viewerPreferences();
          case _Operation.labels:
            value = await source.pageLabels();
          case _Operation.outline:
            value = await source.outline();
          case _Operation.text:
            value = await source.pageText(data as int);
          case _Operation.documentBytes:
            value = source.documentBytes;
          case _Operation.render:
            final (request, operationId) = data as (RasterRequest, int?);
            final raster = await source.rasterize(
              request,
              operation: operationId == null
                  ? null
                  : _WorkerOperation(operationId),
            );
            value = (
              raster.width,
              raster.height,
              TransferableTypedData.fromList([raster.rgba]),
              raster.diagnostics,
              raster.opsSkipped,
              raster.truncated,
            );
        }
        replies.send((id, value));
      } catch (e) {
        replies.send((
          id,
          e is EngineException
              ? e
              : EngineException(EngineErrorCode.internal, e.toString()),
        ));
      }
    }
  } finally {
    inbox.close();
    await source.close();
  }
}
