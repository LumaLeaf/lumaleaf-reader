import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/reader/document_session.dart';
import 'package:lumaleaf_reader/reader/printing/print_preview_dialog.dart';
import 'package:lumaleaf_reader/reader/printing/simulated_print_service.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;

class _FakeSource implements DocumentSource {
  _FakeSource({
    this.pageCount = 5,
    this.permission = DocumentPrintPermission.allowed,
  });

  final DocumentPrintPermission permission;

  final int pageCount;
  int closeCalls = 0;
  int rasterCalls = 0;
  final requests = <RasterRequest>[];
  int? incompleteOnCall;
  final List<int> pageInfoRequests = [];
  final List<int> rasterRequests = [];
  bool _open = false;

  @override
  bool get isOpen => _open;

  @override
  Future<DocumentInfo> open(String path, {String? password}) async {
    _open = true;
    return DocumentInfo(
      path: path,
      pageCount: pageCount,
      security: DocumentSecurity(printPermission: permission),
    );
  }

  @override
  Future<ViewerPreferences?> viewerPreferences() async => null;

  @override
  Future<PageLabels?> pageLabels() async => null;

  @override
  Future<PageInfo> pageInfo(int page, {bool detectContent = false}) async {
    pageInfoRequests.add(page);
    return PageInfo(index: page, width: 595, height: 842, rotation: 0);
  }

  @override
  Future<Raster> rasterize(
    RasterRequest request, {
    RasterOperation? operation,
  }) async {
    rasterCalls++;
    requests.add(request);
    rasterRequests.add(request.page);
    return Raster(
      width: request.outWidth,
      height: request.outHeight,
      rgba: Uint8List(request.outWidth * request.outHeight * 4),
      diagnostics: RasterDiagnostics(
        missingWidgets: incompleteOnCall == rasterCalls ? 1 : 0,
        opsSkipped: 0,
        truncated: false,
        coverage: const RasterCoverage(
          operations: true,
          imageDecode: true,
          truncation: true,
          completeAccounting: true,
        ),
      ),
    );
  }

  @override
  Future<List<OutlineEntry>> outline() async => const [];

  @override
  Future<PageText> pageText(int page) async =>
      PageText(page: page, runs: const []);

  @override
  Future<void> close() async {
    closeCalls++;
    _open = false;
  }
}

SimulatedPrinter _printer({int dpi = 96}) => SimulatedPrinter(
  id: 'sim-a',
  name: '合成打印机 A',
  isDefault: true,
  duplexSupported: true,
  colorSupported: true,
  dpi: dpi.toDouble(),
);

SimulatedPrintService _service({
  int dpi = 96,
  Duration pageDelay = Duration.zero,
  int? failAtPlacement,
}) => SimulatedPrintService(
  printers: [_printer(dpi: dpi)],
  pageDelay: pageDelay,
  failAtPlacement: failAtPlacement,
);

class _ControlledPrintService implements PrintService {
  _ControlledPrintService(this.printers);

  final List<PrinterInfo> printers;
  final Map<String, List<Completer<PrinterCapabilities>>> _pending = {};
  final List<String> queries = [];
  int listCalls = 0;

  @override
  Future<List<PrinterInfo>> listPrinters() async {
    listCalls++;
    return printers;
  }

  @override
  Future<PrinterCapabilities> queryCapabilities(
    String printerId, {
    String? paperId,
    bool landscape = false,
    bool duplex = false,
    bool color = false,
  }) {
    queries.add(printerId);
    final completer = Completer<PrinterCapabilities>();
    _pending.putIfAbsent(printerId, () => []).add(completer);
    return completer.future;
  }

  void completeNext(String printerId, PrinterCapabilities capabilities) {
    final queue = _pending[printerId];
    if (queue == null || queue.isEmpty) {
      throw StateError('no pending query for $printerId');
    }
    queue.removeAt(0).complete(capabilities);
  }

  @override
  Future<PrintJob> startJob(PrintPlan plan) async {
    throw const PrintException('controlled service does not submit jobs');
  }
}

PrinterCapabilities _controlledCaps(
  String printerId, {
  required String paperName,
  required String version,
}) => PrinterCapabilities(
  printerId: printerId,
  printerName: printerId,
  configurationVersion: version,
  paperId: 'paper-$printerId',
  paperName: paperName,
  paperWidthMm: 210,
  paperHeightMm: 297,
  printableLeftMm: 5,
  printableTopMm: 5,
  printableWidthMm: 200,
  printableHeightMm: 287,
  dpiX: 96,
  dpiY: 96,
  landscape: false,
  paperOptions: [
    PaperOption(
      id: 'paper-$printerId',
      name: paperName,
      widthMm: 210,
      heightMm: 297,
      isDefault: true,
    ),
  ],
);

Future<void> _settle(WidgetTester tester, {int turns = 12}) async {
  for (var i = 0; i < turns; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<DocumentSession> _session(_FakeSource source, {int id = 1}) =>
    DocumentSession.open(source, 'x', id: id);

Future<void> _openDialog(
  WidgetTester tester, {
  required PrintService service,
  required DocumentSession session,
  int currentPage = 0,
  Size size = const Size(1280, 820),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: Center(
              child: ElevatedButton(
                key: const Key('open-dialog'),
                onPressed: () {
                  showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (dialogContext) => MediaQuery(
                      data: MediaQuery.of(
                        dialogContext,
                      ).copyWith(textScaler: TextScaler.linear(textScale)),
                      child: PrintPreviewDialog(
                        service: service,
                        session: session,
                        currentPage: currentPage,
                        colors: InkColors.light,
                      ),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open-dialog')));
  await tester.pump();
  await _settle(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('document denial overrides a ready printer', (tester) async {
    final source = _FakeSource(permission: DocumentPrintPermission.denied);
    final service = _service();
    final session = await tester.runAsync(() => _session(source));
    await _openDialog(tester, service: service, session: session!);
    expect(find.textContaining('此文档禁止打印'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('print-button')))
          .onPressed,
      isNull,
    );
    expect(service.startJobCalls, 0);
    expect(source.requests.single.purpose, RasterPurpose.legacy);
    await tester.tap(find.byKey(const Key('print-close-icon')));
    await _settle(tester);
  });

  testWidgets('restricted output caps the bitmap, not the paper geometry', (
    tester,
  ) async {
    final source = _FakeSource(
      pageCount: 1,
      permission: DocumentPrintPermission.reducedQuality,
    );
    final service = _service(dpi: 600);
    final session = await tester.runAsync(() => _session(source));
    await _openDialog(tester, service: service, session: session!);
    expect(find.textContaining('最高 150 dpi'), findsOneWidget);
    await tester.tap(find.byKey(const Key('print-button')));
    await _settle(tester, turns: 20);
    final job = service.jobs.single;
    expect(job.committed, isTrue);
    final target = job.plan.placements.single;
    expect(target.widthPx, greaterThan(4000));
    for (final request in source.requests) {
      expect(request.purpose, RasterPurpose.print);
      expect(request.outWidth, lessThanOrEqualTo(595 * 150 / 72));
      expect(request.outHeight, lessThanOrEqualTo(842 * 150 / 72));
    }
    expect(job.pages.single.widthPx, lessThanOrEqualTo(target.widthPx / 4 + 1));
    await tester.tap(find.byKey(const Key('print-close')));
    await _settle(tester);
  });

  testWidgets('output diagnostics can stop a job after a complete preview', (
    tester,
  ) async {
    final source = _FakeSource(pageCount: 1)..incompleteOnCall = 2;
    final service = _service();
    final session = await tester.runAsync(() => _session(source));
    await _openDialog(tester, service: service, session: session!);
    await tester.tap(find.byKey(const Key('print-button')));
    await _settle(tester, turns: 20);
    expect(service.jobs.single.pages, isEmpty);
    expect(service.jobs.single.committed, isFalse);
    expect(find.textContaining('可能缺少内容'), findsOneWidget);
    await tester.tap(find.byKey(const Key('print-close')));
    await _settle(tester);
  });

  testWidgets('no devices disables printing and still closes cleanly', (
    tester,
  ) async {
    final source = _FakeSource(pageCount: 2);
    final session =
        await tester.runAsync(() => _session(source)) as DocumentSession;
    final service = SimulatedPrintService(printers: const []);
    await _openDialog(tester, service: service, session: session);
    expect(find.text('没有可用的打印机'), findsWidgets);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('print-button')),
    );
    expect(button.onPressed, isNull);
    expect(service.jobs, isEmpty);
    await tester.tap(find.byKey(const Key('print-close-icon')));
    await _settle(tester);
    expect(source.closeCalls, 1);
  });

  testWidgets('unknown print permissions keep real output disabled', (
    tester,
  ) async {
    final source = _FakeSource(
      pageCount: 2,
      permission: DocumentPrintPermission.unknown,
    );
    final session =
        await tester.runAsync(() => _session(source)) as DocumentSession;
    final service = _service();
    await _openDialog(tester, service: service, session: session);
    expect(find.textContaining('无法确认此文档的打印权限'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('print-button')),
    );
    expect(button.onPressed, isNull);
    expect(service.jobs, isEmpty);
    expect(find.text('打印 2 页'), findsOneWidget);
    await tester.tap(find.byKey(const Key('print-close-icon')));
    await _settle(tester);
  });

  testWidgets(
    'P01 range modes, preview-only rendering and recovery from bad input',
    (tester) async {
      final source = _FakeSource(pageCount: 200);
      final session =
          await tester.runAsync(() => _session(source)) as DocumentSession;
      final service = _service();
      await _openDialog(
        tester,
        service: service,
        session: session,
        currentPage: 16,
      );

      expect(find.text('文档第 17 页 · 所选第 17 / 200 页'), findsOneWidget);
      expect(find.text('打印 200 页'), findsOneWidget);

      await tester.tap(find.byKey(const Key('print-range-current')));
      await _settle(tester, turns: 3);
      expect(find.text('打印 1 页'), findsOneWidget);
      expect(find.text('文档第 17 页 · 所选第 1 / 1 页'), findsOneWidget);

      await tester.tap(find.byKey(const Key('print-range-custom')));
      await _settle(tester, turns: 3);
      expect(find.byKey(const Key('print-custom-range')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('print-custom-range')),
        '3, 5-8, 8',
      );
      await _settle(tester);
      expect(find.text('打印 5 页'), findsOneWidget);
      expect(find.text('文档第 3 页 · 所选第 1 / 5 页'), findsOneWidget);
      expect(source.rasterRequests, contains(2));
      expect(source.rasterRequests.length, lessThan(20));
      expect(source.pageInfoRequests.length, lessThan(40));

      await tester.enterText(find.byKey(const Key('print-custom-range')), '0');
      await _settle(tester, turns: 4);
      expect(find.text('页码从 1 开始，不能为 0 或负数'), findsOneWidget);
      expect(find.text('文档第 3 页 · 未选择有效页面'), findsOneWidget);
      final disabled = tester.widget<FilledButton>(
        find.byKey(const Key('print-button')),
      );
      expect(disabled.onPressed, isNull);

      await tester.enterText(find.byKey(const Key('print-custom-range')), '2');
      await _settle(tester, turns: 4);
      expect(find.text('页码从 1 开始，不能为 0 或负数'), findsNothing);
      expect(find.text('打印 1 页'), findsOneWidget);
      expect(find.text('文档第 2 页 · 所选第 1 / 1 页'), findsOneWidget);
      expect(source.rasterRequests.length, lessThan(20));
      await tester.tap(find.byKey(const Key('print-cancel')));
      await _settle(tester);
      expect(service.jobs, isEmpty);
    },
  );

  testWidgets(
    'actual size warns, can switch to fit, and confirms overflow before submitting',
    (tester) async {
      final source = _FakeSource(pageCount: 1);
      final session =
          await tester.runAsync(() => _session(source)) as DocumentSession;
      final service = _service();
      await _openDialog(tester, service: service, session: session);

      await tester.tap(find.byKey(const Key('print-scale-actual')));
      await _settle(tester, turns: 4);
      expect(find.textContaining('按实际大小会超出可打印区域'), findsOneWidget);
      expect(find.text('改为适合'), findsOneWidget);
      expect(find.textContaining('超出部分将被裁切'), findsOneWidget);

      await tester.tap(find.byKey(const Key('print-button')));
      await _settle(tester);
      expect(find.text('实际大小会裁切部分页面'), findsOneWidget);
      expect(service.startJobCalls, 0);
      await tester.tap(find.byKey(const Key('print-overflow-back')));
      await _settle(tester);
      expect(find.text('实际大小会裁切部分页面'), findsNothing);
      expect(service.startJobCalls, 0);
      expect(find.byKey(const Key('print-button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('print-button')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('print-overflow-continue')));
      await _settle(tester, turns: 20);
      expect(service.startJobCalls, 1);
      expect(service.jobs.single.committed, isTrue);
      expect(find.textContaining('已提交到打印队列'), findsOneWidget);

      await tester.tap(find.byKey(const Key('print-close')));
      await _settle(tester);
      expect(source.closeCalls, 1);
    },
  );

  testWidgets(
    'double confirm submits once, copies stay in the plan and session closes on dialog close',
    (tester) async {
      final source = _FakeSource(pageCount: 3);
      final session =
          await tester.runAsync(() => _session(source)) as DocumentSession;
      final service = _service();
      await _openDialog(tester, service: service, session: session);
      await tester.tap(find.byKey(const Key('print-copies-increase')));
      await tester.tap(find.byKey(const Key('print-copies-increase')));
      await tester.pump();
      expect(find.text('3'), findsWidgets);

      final button = find.byKey(const Key('print-button'));
      await tester.tap(button);
      await tester.tap(button, warnIfMissed: false);
      await _settle(tester, turns: 20);

      expect(service.startJobCalls, 1);
      expect(service.jobs, hasLength(1));
      final job = service.jobs.single;
      expect(job.committed, isTrue);
      expect(job.plan.copies, 3);
      expect(job.pages, hasLength(3));
      expect(job.plan.placements.map((p) => p.documentPage), [0, 1, 2]);
      expect(find.textContaining('已提交到打印队列'), findsOneWidget);
      expect(find.textContaining('3 页，3 份'), findsOneWidget);
      expect(
        source.closeCalls,
        0,
        reason: 'dialog still holds the session lease',
      );

      await tester.tap(find.byKey(const Key('print-close')));
      await _settle(tester);
      expect(source.closeCalls, 1);
      expect(service.startJobCalls, 1);
    },
  );

  testWidgets(
    'P05 driver failure shows the submitted prefix and does not retry',
    (tester) async {
      final source = _FakeSource(pageCount: 3);
      final session =
          await tester.runAsync(() => _session(source)) as DocumentSession;
      final service = _service(failAtPlacement: 1);
      await _openDialog(tester, service: service, session: session);
      await tester.tap(find.byKey(const Key('print-button')));
      await _settle(tester, turns: 20);

      expect(service.startJobCalls, 1);
      expect(service.jobs.single.failed, isTrue);
      expect(find.textContaining('打印失败'), findsOneWidget);
      expect(find.textContaining('文档第 2 页'), findsOneWidget);
      expect(find.textContaining('已提交 1 / 3 页'), findsOneWidget);
      expect(find.byKey(const Key('print-close')), findsOneWidget);
      final retry = tester.widget<FilledButton>(
        find.byKey(const Key('print-close')),
      );
      expect(retry.onPressed, isNotNull);
      expect(find.byKey(const Key('print-button')), findsNothing);
      await tester.tap(find.byKey(const Key('print-close')));
      await _settle(tester);
    },
  );

  testWidgets(
    'P05 canceling while later pages are preparing stops the job and keeps the prefix',
    (tester) async {
      final source = _FakeSource(pageCount: 3);
      final session =
          await tester.runAsync(() => _session(source)) as DocumentSession;
      final service = _service(pageDelay: const Duration(milliseconds: 80));
      await _openDialog(tester, service: service, session: session);
      await tester.tap(find.byKey(const Key('print-button')));
      await tester.pump();

      var ready = false;
      for (var turn = 0; turn < 80; turn++) {
        await tester.pump(const Duration(milliseconds: 10));
        if (service.jobs.isNotEmpty &&
            service.jobs.single.pages.length == 1 &&
            find.byKey(const Key('print-cancel-job')).evaluate().isNotEmpty) {
          ready = true;
          break;
        }
      }
      expect(ready, isTrue, reason: 'the job should be between page 1 and 2');
      await tester.tap(find.byKey(const Key('print-cancel-job')));
      await tester.pump();
      for (var turn = 0; turn < 40; turn++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.textContaining('已取消打印').evaluate().isNotEmpty) break;
      }
      expect(service.startJobCalls, 1);
      expect(service.jobs.single.canceled, isTrue);
      expect(service.jobs.single.pages, hasLength(1));
      expect(find.textContaining('已取消打印'), findsOneWidget);
      expect(find.textContaining('已提交 1 / 3 页'), findsOneWidget);
      expect(find.byKey(const Key('print-button')), findsNothing);
      await tester.tap(find.byKey(const Key('print-close')));
      await _settle(tester);
      expect(service.startJobCalls, 1);
    },
  );

  testWidgets(
    'P04 stale capability results are ignored and unsupported options stay hidden',
    (tester) async {
      final source = _FakeSource(pageCount: 2);
      final session =
          await tester.runAsync(() => _session(source)) as DocumentSession;
      final service = _ControlledPrintService(const [
        PrinterInfo(id: 'device-a', name: '设备甲', isDefault: true),
        PrinterInfo(id: 'device-b', name: '设备乙'),
      ]);
      await _openDialog(tester, service: service, session: session);
      await _settle(tester, turns: 4);
      expect(service.listCalls, 1);
      expect(service.queries, ['device-a']);

      service.completeNext(
        'device-a',
        _controlledCaps('device-a', paperName: '甲纸-初始', version: 'a1'),
      );
      await _settle(tester, turns: 8);
      expect(find.text('甲纸-初始'), findsOneWidget);
      expect(find.byKey(const Key('print-duplex')), findsNothing);
      expect(find.byKey(const Key('print-color')), findsNothing);
      expect(find.text('当前版本未启用双面打印。'), findsOneWidget);
      expect(find.text('当前版本未启用彩色打印。'), findsOneWidget);

      Future<void> choosePrinter(String name) async {
        await tester.tap(find.byKey(const Key('print-printer')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text(name).last);
        await tester.pump();
      }

      await choosePrinter('设备乙');
      await _settle(tester, turns: 3);
      expect(service.queries, ['device-a', 'device-b']);
      await choosePrinter('设备甲');
      await _settle(tester, turns: 3);
      expect(service.queries, ['device-a', 'device-b', 'device-a']);

      // The slower response for device B must not populate the panel after
      // the user has already switched back to device A.
      service.completeNext(
        'device-b',
        _controlledCaps('device-b', paperName: '乙纸-过期', version: 'b1'),
      );
      await _settle(tester, turns: 5);
      expect(find.text('乙纸-过期'), findsNothing);
      expect(find.byKey(const Key('print-paper')), findsNothing);

      service.completeNext(
        'device-a',
        _controlledCaps('device-a', paperName: '甲纸-最新', version: 'a2'),
      );
      await _settle(tester, turns: 8);
      expect(find.text('甲纸-最新'), findsOneWidget);
      expect(find.text('乙纸-过期'), findsNothing);
      expect(find.byKey(const Key('print-paper')), findsOneWidget);
      await tester.tap(find.byKey(const Key('print-cancel')));
      await _settle(tester);
    },
  );

  testWidgets('narrow window and large text still show a usable dialog', (
    tester,
  ) async {
    final source = _FakeSource(pageCount: 2);
    final session =
        await tester.runAsync(() => _session(source)) as DocumentSession;
    final service = _service();
    await _openDialog(
      tester,
      service: service,
      session: session,
      size: const Size(720, 780),
      textScale: 1.8,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('print-button')), findsOneWidget);
    expect(find.byKey(const Key('print-printer')), findsOneWidget);
    expect(find.text('打印预览'), findsOneWidget);
    await tester.tap(find.byKey(const Key('print-button')));
    await _settle(tester, turns: 20);
    expect(service.jobs.single.committed, isTrue);
    await tester.tap(find.byKey(const Key('print-close')));
    await _settle(tester);
  });
}
