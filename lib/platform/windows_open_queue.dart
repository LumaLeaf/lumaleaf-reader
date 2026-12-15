import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';

/// One handoff request from another process for this installation copy.
class ExternalOpenRequest {
  const ExternalOpenRequest({required this.id, required this.paths});

  final String id;
  final List<String> paths;
}

/// Stream of requests delivered by the primary process's runner. The
/// production implementation polls the native queue on a short local timer;
/// tests inject a fake stream.
abstract interface class WindowOpenQueueService {
  Stream<List<ExternalOpenRequest>> get requests;

  void start();

  void dispose();
}

/// Fixed, non-arbitrary method channel used by the Windows runner.
class WindowsOpenQueueService implements WindowOpenQueueService {
  WindowsOpenQueueService({
    MethodChannel? channel,
    this.pollInterval = const Duration(milliseconds: 250),
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'lumaleaf/window_open_queue';
  final MethodChannel _channel;
  final Duration pollInterval;
  final _requests = StreamController<List<ExternalOpenRequest>>.broadcast();
  final _seenIds = <String>{};
  final _seenOrder = ListQueue<String>();
  Timer? _timer;
  bool _started = false;
  bool _disposed = false;
  bool _polling = false;

  @override
  Stream<List<ExternalOpenRequest>> get requests => _requests.stream;

  @override
  void start() {
    if (_started || _disposed) return;
    _started = true;
    _timer = Timer.periodic(pollInterval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  Future<void> _poll() async {
    if (_polling || _disposed || !_started) return;
    _polling = true;
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'takePendingOpenRequests',
      );
      if (_disposed || raw == null) return;
      final batch = <ExternalOpenRequest>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final id = item['id'];
        final paths = item['paths'];
        if (id is! String || paths is! List) continue;
        if (!_seenIds.add(id)) continue;
        _seenOrder.addLast(id);
        if (_seenOrder.length > 64) {
          _seenIds.remove(_seenOrder.removeFirst());
        }
        batch.add(
          ExternalOpenRequest(
            id: id,
            paths: [
              for (final path in paths)
                if (path is String && path.isNotEmpty) path,
            ],
          ),
        );
      }
      if (batch.isNotEmpty && !_disposed) _requests.add(batch);
    } catch (_) {
      // The native channel may not be registered yet during startup; the next
      // poll retries. A failed poll never closes the request stream.
    } finally {
      _polling = false;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    unawaited(_requests.close());
  }
}
