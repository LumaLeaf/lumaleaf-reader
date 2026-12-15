import 'dart:async';

import '../../platform/printing/print_contract.dart';

class SimulatedPrinter {
  const SimulatedPrinter({
    required this.id,
    required this.name,
    this.isDefault = false,
    this.papers = defaultPapers,
    this.duplexSupported = false,
    this.colorSupported = false,
    this.marginMm = 5,
    this.dpi = 300,
    this.printPermissionKnown = true,
  });

  static const defaultPapers = [
    PaperOption(
      id: 'a4',
      name: 'A4',
      widthMm: 210,
      heightMm: 297,
      isDefault: true,
    ),
    PaperOption(id: 'a5', name: 'A5', widthMm: 148, heightMm: 210),
    PaperOption(id: 'letter', name: 'Letter', widthMm: 215.9, heightMm: 279.4),
  ];

  final String id;
  final String name;
  final bool isDefault;
  final List<PaperOption> papers;
  final bool duplexSupported;
  final bool colorSupported;
  final double marginMm;
  final double dpi;
  final bool printPermissionKnown;
}

/// Deterministic in-process print backend used by P01–P08 and UI tests. It
/// never creates a printer job; `printPermissionKnown` can still be false to
/// exercise the same gating as a real device when permissions are unknown.
class SimulatedPrintService implements PrintService {
  SimulatedPrintService({
    List<SimulatedPrinter>? printers,
    this.pageDelay = Duration.zero,
    this.failAtPlacement,
    this.failOnCommit = false,
  }) : printers =
           printers ??
           const [
             SimulatedPrinter(
               id: 'sim-a',
               name: '合成打印机 A',
               isDefault: true,
               duplexSupported: true,
               colorSupported: true,
             ),
           ];

  final List<SimulatedPrinter> printers;
  Duration pageDelay;

  /// Zero-based plan placement that fails during `addPage`, if any.
  int? failAtPlacement;
  bool failOnCommit;

  final List<SimulatedPrintJob> jobs = [];
  final _versions = <String, String>{};
  int _versionCounter = 0;
  int startJobCalls = 0;

  @override
  Future<List<PrinterInfo>> listPrinters() async => [
    for (final printer in printers)
      PrinterInfo(
        id: printer.id,
        name: printer.name,
        isDefault: printer.isDefault,
        isSimulated: true,
      ),
  ];

  SimulatedPrinter? _printer(String id) {
    for (final printer in printers) {
      if (printer.id == id) return printer;
    }
    return null;
  }

  @override
  Future<PrinterCapabilities> queryCapabilities(
    String printerId, {
    String? paperId,
    bool landscape = false,
    bool duplex = false,
    bool color = false,
  }) async {
    final printer = _printer(printerId);
    if (printer == null) {
      throw const PrintException('未找到所选打印机');
    }
    final papers = printer.papers;
    if (papers.isEmpty) {
      throw const PrintException('此打印机没有可用纸张');
    }
    PaperOption paper = papers.first;
    if (paperId != null) {
      paper = papers.firstWhere(
        (option) => option.id == paperId,
        orElse: () => papers.firstWhere(
          (option) => option.isDefault,
          orElse: () => papers.first,
        ),
      );
    } else {
      paper = papers.firstWhere(
        (option) => option.isDefault,
        orElse: () => papers.first,
      );
    }
    final widthMm = landscape ? paper.heightMm : paper.widthMm;
    final heightMm = landscape ? paper.widthMm : paper.heightMm;
    final margin = printer.marginMm;
    if (widthMm <= margin * 2 || heightMm <= margin * 2) {
      throw const PrintException('此纸张的可打印区域无效');
    }
    final version = 'sim-${printer.id}-${++_versionCounter}';
    _versions[printerId] = version;
    return PrinterCapabilities(
      printerId: printer.id,
      printerName: printer.name,
      configurationVersion: version,
      paperId: paper.id,
      paperName: paper.name,
      paperWidthMm: widthMm,
      paperHeightMm: heightMm,
      printableLeftMm: margin,
      printableTopMm: margin,
      printableWidthMm: widthMm - margin * 2,
      printableHeightMm: heightMm - margin * 2,
      dpiX: printer.dpi,
      dpiY: printer.dpi,
      landscape: landscape,
      paperOptions: papers,
      duplexSupported: printer.duplexSupported,
      colorSupported: printer.colorSupported,
      duplex: duplex && printer.duplexSupported,
      color: color && printer.colorSupported,
      printPermissionKnown: printer.printPermissionKnown,
    );
  }

  @override
  Future<PrintJob> startJob(PrintPlan plan) async {
    startJobCalls++;
    final printer = _printer(plan.printerId);
    if (printer == null) {
      throw const PrintException('未找到所选打印机');
    }
    if (_versions[plan.printerId] != plan.configurationVersion) {
      throw const PrintException('打印设置已变化，请重新预览');
    }
    if (plan.placements.isEmpty) {
      throw const PrintException('请至少选择一页');
    }
    if (plan.copies < 1 || plan.copies > 99) {
      throw const PrintException('份数必须在 1 至 99 之间');
    }
    if (plan.duplex && !printer.duplexSupported) {
      throw const PrintException('此打印机不支持双面打印');
    }
    if (plan.color && !printer.colorSupported) {
      throw const PrintException('此打印机不支持彩色打印');
    }
    for (var i = 0; i < plan.placements.length; i++) {
      if (plan.placements[i].placementIndex != i) {
        throw const PrintException('页序无效，请重新生成打印计划');
      }
    }
    final job = SimulatedPrintJob(this, plan);
    jobs.add(job);
    return job;
  }
}

class SimulatedPrintJob implements PrintJob {
  SimulatedPrintJob(this.service, this.plan);

  final SimulatedPrintService service;
  final PrintPlan plan;
  final _events = StreamController<PrintEvent>.broadcast();
  final List<PrintPageData> _pages = [];
  bool _canceled = false;
  bool _failed = false;
  bool _committed = false;
  bool _disposed = false;

  @override
  Stream<PrintEvent> get events => _events.stream;

  List<PrintPageData> get pages => List.unmodifiable(_pages);
  bool get canceled => _canceled;
  bool get failed => _failed;
  bool get committed => _committed;

  int get _total => plan.placements.length;

  void _emit(PrintEventKind kind, {String? message, PrintPagePlacement? at}) {
    if (_events.isClosed) return;
    _events.add(
      PrintEvent(
        kind: kind,
        placementIndex: at?.placementIndex,
        documentPage: at?.documentPage,
        submittedCount: _pages.length,
        totalCount: _total,
        message: message,
      ),
    );
  }

  void _ensureWritable() {
    if (_disposed) throw const PrintException('打印作业已释放');
    if (_canceled) throw const PrintException('打印已取消');
    if (_failed) throw const PrintException('打印失败');
    if (_committed) throw const PrintException('打印作业已提交');
  }

  @override
  Future<void> addPage(PrintPageData page) async {
    _ensureWritable();
    final index = page.placementIndex;
    if (index < 0 || index >= _total || index != _pages.length) {
      _failed = true;
      _emit(PrintEventKind.failed, message: '页序与打印计划不一致');
      throw const PrintException('页序与打印计划不一致');
    }
    final placement = plan.placements[index];
    if (page.widthPx != placement.widthPx ||
        page.heightPx != placement.heightPx ||
        page.rgba.length != page.widthPx * page.heightPx * 4) {
      _failed = true;
      _emit(
        PrintEventKind.failed,
        message: '第 ${placement.documentPage + 1} 页的位图尺寸无效',
        at: placement,
      );
      throw PrintException('第 ${placement.documentPage + 1} 页的位图尺寸无效');
    }
    if (service.pageDelay.inMicroseconds > 0) {
      await Future<void>.delayed(service.pageDelay);
      _ensureWritable();
    }
    if (service.failAtPlacement == index) {
      _failed = true;
      _emit(
        PrintEventKind.failed,
        message: '模拟驱动失败（文档第 ${placement.documentPage + 1} 页）',
        at: placement,
      );
      throw PrintException('模拟驱动失败（文档第 ${placement.documentPage + 1} 页）');
    }
    _pages.add(page);
    _emit(PrintEventKind.prepared, at: placement);
  }

  @override
  Future<void> commit() async {
    if (_disposed) throw const PrintException('打印作业已释放');
    if (_failed) throw const PrintException('打印失败');
    if (_canceled) throw const PrintException('打印已取消');
    if (_committed) return;
    if (_pages.length != _total) {
      _failed = true;
      _emit(PrintEventKind.failed, message: '打印页不完整');
      throw const PrintException('打印页不完整');
    }
    if (service.failOnCommit) {
      _failed = true;
      _emit(PrintEventKind.failed, message: '打印队列拒绝了作业');
      throw const PrintException('打印队列拒绝了作业');
    }
    _committed = true;
    _emit(PrintEventKind.submitted);
  }

  @override
  Future<void> cancel() async {
    if (_disposed) return;
    if (_canceled || _committed || _failed) return;
    _canceled = true;
    _emit(PrintEventKind.canceled, message: '已取消打印');
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    if (!_committed && !_canceled && !_failed) {
      await cancel();
    }
    _disposed = true;
    await _events.close();
  }
}
