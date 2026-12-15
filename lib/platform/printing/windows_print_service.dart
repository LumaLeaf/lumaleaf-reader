import 'dart:async';

import 'package:flutter/services.dart';

import 'print_contract.dart';

/// Native Windows printer enumeration and confirmed printable geometry.
///
/// Real output stays disabled until the SDK can establish print permissions;
/// [startJob] is deliberately refused rather than risking unverified output.
class WindowsPrintService implements PrintService {
  WindowsPrintService({
    MethodChannel? channel,
    this.pollInterval = const Duration(milliseconds: 50),
    this.operationTimeout = const Duration(seconds: 120),
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'lumaleaf/windows_printing';
  final MethodChannel _channel;
  final Duration pollInterval;
  final Duration operationTimeout;

  @override
  Future<List<PrinterInfo>> listPrinters() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('listPrinters');
      if (raw is! List) {
        throw const PrintException('打印机列表格式无效。');
      }
      final printers = <PrinterInfo>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final id = item['id'];
        final name = item['name'];
        if (id is! String || name is! String || id.isEmpty) continue;
        printers.add(
          PrinterInfo(
            id: id,
            name: name,
            isDefault: item['isDefault'] == true,
            isSimulated: false,
          ),
        );
      }
      return printers;
    } on PrintException {
      rethrow;
    } on PlatformException {
      throw const PrintException('无法读取打印机列表。');
    } on MissingPluginException {
      throw const PrintException('无法读取打印机列表。');
    }
  }

  @override
  Future<PrinterCapabilities> queryCapabilities(
    String printerId, {
    String? paperId,
    bool landscape = false,
    bool duplex = false,
    bool color = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('queryCapabilities', {
        'printerId': printerId,
        'paperId': paperId,
        'landscape': landscape,
        'duplex': duplex,
        'color': color,
      });
      if (raw is! Map) {
        throw const PrintException('打印机设置格式无效。');
      }
      return _decodeCapabilities(raw, printerId);
    } on PrintException {
      rethrow;
    } on PlatformException {
      throw const PrintException('无法读取打印机设置。');
    } on MissingPluginException {
      throw const PrintException('无法读取打印机设置。');
    }
  }

  @override
  Future<PrintJob> startJob(PrintPlan plan) async {
    if (!plan.printPermissionKnown) {
      throw const PrintException('当前无法确认此文档的打印权限，已停用真实输出。');
    }
    if (plan.placements.isEmpty) {
      throw const PrintException('请至少选择一页');
    }
    if (plan.copies < 1 || plan.copies > 99) {
      throw const PrintException('份数必须在 1 至 99 之间');
    }
    final String jobId;
    try {
      final raw = await _channel.invokeMethod<dynamic>('startJob', {
        'printerId': plan.printerId,
        'configurationVersion': plan.configurationVersion,
        'title': plan.title,
        'copies': plan.copies,
        'printPermissionKnown': plan.printPermissionKnown,
        'placements': [
          for (final placement in plan.placements)
            {
              'placementIndex': placement.placementIndex,
              'xPx': placement.xPx,
              'yPx': placement.yPx,
              'widthPx': placement.widthPx,
              'heightPx': placement.heightPx,
            },
        ],
      });
      if (raw is! String || raw.isEmpty) {
        throw const PrintException('无法开始打印作业。');
      }
      jobId = raw;
    } on PrintException {
      rethrow;
    } on PlatformException catch (error) {
      throw PrintException(_startError(error));
    } on MissingPluginException {
      throw const PrintException('无法开始打印作业。');
    }
    final job = WindowsPrintJob._(
      plan,
      jobId,
      _channel,
      pollInterval: pollInterval,
      operationTimeout: operationTimeout,
    );
    try {
      await job._waitUntilReady();
    } catch (_) {
      await job.dispose();
      rethrow;
    }
    job._startPolling();
    return job;
  }

  String _startError(PlatformException error) {
    switch (error.code) {
      case 'print_permission':
        return '当前无法确认此文档的打印权限，已停用真实输出。';
      case 'print_config':
        return '打印设置已变化，请重新预览';
      case 'print_busy':
        return '已有过多打印作业，请稍后重试';
      case 'print_test_device':
        return '此打印设备不支持测试输出。';
      default:
        return '无法开始打印作业。';
    }
  }

  PrinterCapabilities _decodeCapabilities(
    Map<dynamic, dynamic> map,
    String requestedId,
  ) {
    final id = map['printerId'];
    final name = map['printerName'];
    final version = map['configurationVersion'];
    final paperId = map['paperId'];
    final paperName = map['paperName'];
    if (id is! String ||
        name is! String ||
        version is! String ||
        paperId is! String ||
        paperName is! String) {
      throw const PrintException('打印机设置格式无效。');
    }
    final paperOptions = <PaperOption>[];
    final rawPapers = map['paperOptions'];
    if (rawPapers is List) {
      for (final item in rawPapers) {
        if (item is! Map) continue;
        final optionId = item['id'];
        final optionName = item['name'];
        if (optionId is! String || optionName is! String) continue;
        paperOptions.add(
          PaperOption(
            id: optionId,
            name: optionName,
            widthMm: _number(item['widthMm']),
            heightMm: _number(item['heightMm']),
            isDefault: item['isDefault'] == true,
          ),
        );
      }
    }
    return PrinterCapabilities(
      printerId: id.isEmpty ? requestedId : id,
      printerName: name,
      configurationVersion: version,
      paperId: paperId,
      paperName: paperName,
      paperWidthMm: _number(map['paperWidthMm']),
      paperHeightMm: _number(map['paperHeightMm']),
      printableLeftMm: _number(map['printableLeftMm']),
      printableTopMm: _number(map['printableTopMm']),
      printableWidthMm: _number(map['printableWidthMm']),
      printableHeightMm: _number(map['printableHeightMm']),
      dpiX: _number(map['dpiX']),
      dpiY: _number(map['dpiY']),
      landscape: map['landscape'] == true,
      paperOptions: List.unmodifiable(paperOptions),
      duplexSupported: map['duplexSupported'] == true,
      colorSupported: map['colorSupported'] == true,
      duplex: map['duplex'] == true,
      color: map['color'] == true,
      printPermissionKnown: map['printPermissionKnown'] == true,
    );
  }

  double _number(dynamic value) {
    if (value is num) return value.toDouble();
    throw const PrintException('打印机设置格式无效。');
  }
}

class _NativeJobStatus {
  const _NativeJobStatus({
    required this.state,
    required this.placementsSubmitted,
    required this.printedPages,
    required this.lastPlacement,
    required this.failedPlacement,
    required this.cancelRequested,
    required this.error,
  });

  final String state;
  final int placementsSubmitted;
  final int printedPages;
  final int lastPlacement;
  final int failedPlacement;
  final bool cancelRequested;
  final String? error;

  bool get terminal =>
      state == 'committed' || state == 'canceled' || state == 'failed';

  factory _NativeJobStatus.fromMap(Map<dynamic, dynamic> map) {
    final state = map['state'];
    if (state is! String) throw const PrintException('打印状态格式无效。');
    int number(dynamic value) {
      if (value is num) return value.toInt();
      throw const PrintException('打印状态格式无效。');
    }

    final error = map['error'];
    return _NativeJobStatus(
      state: state,
      placementsSubmitted: number(map['placementsSubmitted']),
      printedPages: number(map['printedPages']),
      lastPlacement: number(map['lastPlacement']),
      failedPlacement: number(map['failedPlacement']),
      cancelRequested: map['cancelRequested'] == true,
      error: error is String && error.isNotEmpty ? error : null,
    );
  }
}

/// One Windows spooler job. All blocking driver work happens on a native
/// worker thread; this wrapper polls status and never blocks the UI isolate on
/// channel I/O. Pages are sent one at a time in plan order.
class WindowsPrintJob implements PrintJob {
  WindowsPrintJob._(
    this.plan,
    this._jobId,
    this._channel, {
    required this.pollInterval,
    required this.operationTimeout,
  });

  final PrintPlan plan;
  final String _jobId;
  final MethodChannel _channel;
  final Duration pollInterval;
  final Duration operationTimeout;
  final _events = StreamController<PrintEvent>.broadcast();

  Timer? _timer;
  Future<_NativeJobStatus>? _inflight;
  int _prepared = 0;
  int _nextPlacement = 0;
  bool _started = false;
  bool _disposed = false;
  bool _committed = false;
  bool _canceled = false;
  bool _failed = false;
  bool _terminalReported = false;

  @override
  Stream<PrintEvent> get events => _events.stream;

  void _emit(PrintEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _startPolling() {
    if (_started || _disposed) return;
    _started = true;
    _timer = Timer.periodic(pollInterval, (_) {
      unawaited(_backgroundPoll());
    });
  }

  Future<void> _backgroundPoll() async {
    try {
      final status = await _poll();
      if (!_disposed) _applyStatus(status);
    } catch (_) {
      // A transient poll error must not close the event stream or hide the
      // job; the next tick retries. Terminal failures arrive in status.
    }
  }

  Future<_NativeJobStatus> _poll() {
    final existing = _inflight;
    if (existing != null) return existing;
    final future = _fetchStatus().whenComplete(() {
      _inflight = null;
    });
    _inflight = future;
    return future;
  }

  Future<_NativeJobStatus> _fetchStatus() async {
    final raw = await _channel.invokeMethod<dynamic>('jobStatus', {
      'jobId': _jobId,
    });
    if (raw is! Map) throw const PrintException('打印状态格式无效。');
    return _NativeJobStatus.fromMap(raw);
  }

  Future<void> _waitUntilReady() async {
    final deadline = DateTime.now().add(operationTimeout);
    while (!_disposed) {
      final status = await _poll();
      _applyStatus(status);
      if (status.state == 'ready') return;
      if (status.state == 'failed') {
        throw PrintException(_failureMessage(status));
      }
      if (status.state == 'canceled') {
        throw const PrintException('打印已取消');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw const PrintException('打印设备长时间未响应。');
      }
      await Future<void>.delayed(pollInterval);
    }
    throw const PrintException('打印作业已释放');
  }

  void _applyStatus(_NativeJobStatus status) {
    final total = plan.placements.length;
    while (_prepared < status.placementsSubmitted &&
        _prepared < total &&
        _prepared < plan.placements.length) {
      final placement = plan.placements[_prepared];
      _prepared++;
      _emit(
        PrintEvent(
          kind: PrintEventKind.prepared,
          placementIndex: placement.placementIndex,
          documentPage: placement.documentPage,
          submittedCount: _prepared,
          totalCount: total,
        ),
      );
    }
    if (_terminalReported) {
      if (status.terminal) _stopTimer();
      return;
    }
    if (status.state == 'failed') {
      _failed = true;
      _terminalReported = true;
      final placement = _placementAt(status.failedPlacement);
      _emit(
        PrintEvent(
          kind: PrintEventKind.failed,
          placementIndex: placement?.placementIndex,
          documentPage: placement?.documentPage,
          submittedCount: status.placementsSubmitted,
          totalCount: total,
          message: _failureMessage(status),
        ),
      );
    } else if (status.state == 'canceled') {
      _canceled = true;
      _terminalReported = true;
      _emit(
        PrintEvent(
          kind: PrintEventKind.canceled,
          submittedCount: status.placementsSubmitted,
          totalCount: total,
          message: '已取消打印',
        ),
      );
    } else if (status.state == 'committed') {
      _committed = true;
      _terminalReported = true;
      _emit(
        PrintEvent(
          kind: PrintEventKind.submitted,
          submittedCount: total,
          totalCount: total,
        ),
      );
    }
    if (status.terminal) _stopTimer();
  }

  PrintPagePlacement? _placementAt(int index) {
    if (index < 0 || index >= plan.placements.length) return null;
    return plan.placements[index];
  }

  String _failureMessage(_NativeJobStatus status) {
    final placement = _placementAt(status.failedPlacement);
    if (placement != null) {
      return '第 ${placement.documentPage + 1} 页打印失败';
    }
    final error = status.error ?? '';
    if (error.startsWith('device_unavailable')) return '打印设备不可用';
    if (error.startsWith('start_doc_failed')) return '无法开始打印作业';
    if (error.startsWith('end_doc_failed')) return '未能完成打印作业';
    if (error.startsWith('cancel_failed')) return '取消打印失败';
    return '打印失败';
  }

  void _ensureWritable() {
    if (_disposed) throw const PrintException('打印作业已释放');
    if (_canceled) throw const PrintException('打印已取消');
    if (_failed) throw const PrintException('打印失败');
    if (_committed) throw const PrintException('打印作业已提交');
  }

  void _markFailed(String message, [PrintPagePlacement? placement]) {
    if (_disposed) return;
    _failed = true;
    _terminalReported = true;
    _stopTimer();
    _emit(
      PrintEvent(
        kind: PrintEventKind.failed,
        placementIndex: placement?.placementIndex,
        documentPage: placement?.documentPage,
        submittedCount: _prepared,
        totalCount: plan.placements.length,
        message: message,
      ),
    );
  }

  Future<void> _invokeJob(String method, Map<String, Object?> arguments) async {
    try {
      await _channel.invokeMethod<dynamic>(method, arguments);
    } on PlatformException catch (error) {
      if (error.code == 'print_job_missing') {
        throw const PrintException('打印作业已释放');
      }
      throw const PrintException('打印操作失败');
    } on MissingPluginException {
      throw const PrintException('打印操作失败');
    }
  }

  @override
  Future<void> addPage(PrintPageData page) async {
    _ensureWritable();
    final index = page.placementIndex;
    if (index < 0 || index >= plan.placements.length) {
      _markFailed('页序与打印计划不一致');
      throw const PrintException('页序与打印计划不一致');
    }
    final placement = plan.placements[index];
    if (index != _nextPlacement) {
      const message = '页序与打印计划不一致';
      _markFailed(message, placement);
      throw const PrintException(message);
    }
    if (page.widthPx != placement.widthPx ||
        page.heightPx != placement.heightPx ||
        page.rgba.length != page.widthPx * page.heightPx * 4) {
      final message = '第 ${placement.documentPage + 1} 页的位图尺寸无效';
      _markFailed(message, placement);
      throw PrintException(message);
    }
    try {
      await _channel.invokeMethod<dynamic>('addPage', {
        'jobId': _jobId,
        'placementIndex': index,
        'widthPx': page.widthPx,
        'heightPx': page.heightPx,
        'rgba': page.rgba,
      });
    } on PlatformException {
      final message = '第 ${placement.documentPage + 1} 页准备失败';
      _markFailed(message, placement);
      throw PrintException(message);
    } on MissingPluginException {
      final message = '第 ${placement.documentPage + 1} 页准备失败';
      _markFailed(message, placement);
      throw PrintException(message);
    }
    final deadline = DateTime.now().add(operationTimeout);
    while (!_disposed) {
      final status = await _poll();
      _applyStatus(status);
      if (status.state == 'failed') {
        throw PrintException(_failureMessage(status));
      }
      if (status.state == 'canceled' || status.cancelRequested) {
        throw const PrintException('打印已取消');
      }
      if (status.state == 'committed') {
        throw const PrintException('打印作业已提交');
      }
      if (status.placementsSubmitted > index) {
        _nextPlacement = index + 1;
        return;
      }
      if (DateTime.now().isAfter(deadline)) {
        final message = '第 ${placement.documentPage + 1} 页准备超时';
        _markFailed(message, placement);
        throw PrintException(message);
      }
      await Future<void>.delayed(pollInterval);
    }
    throw const PrintException('打印作业已释放');
  }

  @override
  Future<void> commit() async {
    if (_disposed) throw const PrintException('打印作业已释放');
    if (_failed) throw const PrintException('打印失败');
    if (_canceled) throw const PrintException('打印已取消');
    if (_committed) return;
    await _invokeJob('commitJob', {'jobId': _jobId});
    final deadline = DateTime.now().add(operationTimeout);
    while (!_disposed) {
      final status = await _poll();
      _applyStatus(status);
      if (status.state == 'committed') {
        _committed = true;
        return;
      }
      if (status.state == 'failed') {
        throw PrintException(_failureMessage(status));
      }
      if (status.state == 'canceled') {
        throw const PrintException('打印已取消');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw const PrintException('提交打印超时。');
      }
      await Future<void>.delayed(pollInterval);
    }
    throw const PrintException('打印作业已释放');
  }

  @override
  Future<void> cancel() async {
    if (_disposed || _committed || _failed || _canceled) return;
    try {
      await _channel.invokeMethod<dynamic>('cancelJob', {'jobId': _jobId});
    } on PlatformException {
      // Dispose will make a final attempt; cancellation stays best-effort.
    } on MissingPluginException {
      // The job cannot be reached; dispose still clears local resources.
    }
    try {
      final status = await _poll();
      if (!_disposed) _applyStatus(status);
    } catch (_) {
      // The status poll is retried by the timer.
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stopTimer();
    try {
      await _channel.invokeMethod<dynamic>('cancelJob', {'jobId': _jobId});
    } catch (_) {}
    try {
      await _channel.invokeMethod<dynamic>('disposeJob', {'jobId': _jobId});
    } catch (_) {}
    await _events.close();
  }
}
