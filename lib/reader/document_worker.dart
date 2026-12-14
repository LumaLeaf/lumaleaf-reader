import 'dart:async';
import 'dart:isolate';

import 'package:engine_quirewise/engine_quirewise.dart';

enum _Operation { open, geometry, outline, text, render, documentBytes }

typedef _Request = (int, _Operation, Object?);
typedef _Reply = (int, Object?);
typedef _Pixels = (int, int, TransferableTypedData);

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
  Future<PageInfo> pageInfo(int page) async =>
      (await geometry(page, page + 1)).single;

  @override
  Future<List<OutlineEntry>> outline() => _call(_Operation.outline);

  @override
  Future<PageText> pageText(int page) => _call(_Operation.text, page);

  /// Native document arena only. Query on demand on the owning isolate.
  Future<int?> documentBytes() => _call(_Operation.documentBytes);

  @override
  Future<Raster> rasterize(RasterRequest request) async {
    final (width, height, pixels) = await _call<_Pixels>(
      _Operation.render,
      request,
    );
    return Raster(
      width: width,
      height: height,
      rgba: pixels.materialize().asUint8List(),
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
          case _Operation.outline:
            value = await source.outline();
          case _Operation.text:
            value = await source.pageText(data as int);
          case _Operation.documentBytes:
            value = source.documentBytes;
          case _Operation.render:
            final raster = await source.rasterize(data as RasterRequest);
            value = (
              raster.width,
              raster.height,
              TransferableTypedData.fromList([raster.rgba]),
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
