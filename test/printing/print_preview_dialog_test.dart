import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
import 'package:lumaleaf_reader/reader/document_session.dart';
import 'package:lumaleaf_reader/reader/printing/print_preview_dialog.dart';
import 'package:lumaleaf_reader/reader/printing/simulated_print_service.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;
import 'package:quirewise_pdf/quirewise_pdf.dart' as sdk show DocumentSession;

class _RecordingOperation implements RenderOperation {
  _RecordingOperation(this.id);

  @override
  final int id;
  int cancelCalls = 0;
  int releaseCalls = 0;

  @override
  ({OperationState state, int status})? get state => null;

  @override
  int cancel() {
    cancelCalls++;
    return CancelResult.accepted;
  }

  @override
  int release() {
    releaseCalls++;
    return ReleaseResult.done;
  }
}

class _FakeSource implements DocumentSource {
  _FakeSource({
    this.pageCount = 5,
    this.permission = PrintPermission.allowed,
    this.pageWidth = 595,
    this.pageHeight = 842,
  });

  final PrintPermission permission;

  final int pageCount;
  final double pageWidth;
  final double pageHeight;
  int closeCalls = 0;
  int rasterCalls = 0;
  final requests = <RasterRequest>[];
  int? incompleteOnCall;
  int? truncatedOnCall;
  int? skippedOnCall;
  int? missingCoverageOnCall;
  int? failRasterOnCall;
  int? needsAppearancesOnCall;
  Completer<void>? rasterGate;
  final List<int> pageInfoRequests = [];
  final List<int> rasterRequests = [];
  final operations = <_RecordingOperation>[];
  final _operationsById = <int, _RecordingOperation>{};
  int _nextOperationId = 0;
  bool _open = false;

  @override
  bool get isOpen => _open;

  @override
  Future<DocumentInfo> open(String path, {String? password}) async {
    _open = true;
    return DocumentInfo(
      path: path,
      pageCount: pageCount,
      repairCount: 0,
      metadata: DocumentMetadata.unavailable,
      security: SecurityInfo(
        encryption: DocumentEncryption.none,
        lockState: DocumentLockState.unlocked,
        printPermission: permission,
        session: sdk.DocumentSession.none,
      ),
    );
  }

  @override
  Future<ViewerPreferences> viewerPreferences() async => const ViewerPreferences(
    hideToolbar: false,
    hideMenubar: false,
    hideWindowUi: false,
    fitWindow: false,
    displayDocTitle: false,
    direction: 0,
    printScalingNone: false,
  );

  @override
  Future<PageLabels> pageLabels() async => const PageLabels([]);

  @override
  Future<PageGeometry> pageInfo(int page) async {
    pageInfoRequests.add(page);
    return PageGeometry(
      index: page,
      mediaBox: PdfRect(0, 0, pageWidth, pageHeight),
      cropBox: PdfRect(0, 0, pageWidth, pageHeight),
      hasCropBox: false,
      rotation: 0,
      width: pageWidth,
      height: pageHeight,
      userUnit: 1,
    );
  }

  @override
  Future<PageContentFlags> pageContentFlags(int page) async =>
      const PageContentFlags(
        hasText: true,
        hasVisibleText: true,
        hasSearchableText: true,
        hasTransparency: false,
        unknownReason: 0,
      );

  @override
  Future<DocumentRaster> rasterize(int page, RasterRequest request) async {
    rasterCalls++;
    requests.add(request);
    rasterRequests.add(page);
    final operation = _operationsById[request.operationId];
    final gate = rasterGate;
    if (gate != null) await gate.future;
    if (operation != null && operation.cancelCalls > 0) {
      throw EngineException(EngineErrorCode.canceled, 'cancelled');
    }
    if (failRasterOnCall == rasterCalls) {
      throw EngineException(EngineErrorCode.format, 'broken raster');
    }
    final width = (pageWidth * request.scale).ceil();
    final height = (pageHeight * request.scale).ceil();
    return DocumentRaster(
      width: width,
      height: height,
      pixels: Uint8List(width * height * 4),
      purpose: request.purpose,
      truncated: truncatedOnCall == rasterCalls,
      opsApplied: 1,
      opsSkipped: skippedOnCall == rasterCalls ? 1 : 0,
      coverage: missingCoverageOnCall == rasterCalls ? 0 : 1 | 2 | 4 | 8,
      annotationsMissingAppearance: 0,
      widgetsMissingAppearance: incompleteOnCall == rasterCalls ? 1 : 0,
      needsAppearances: needsAppearancesOnCall == rasterCalls,
    );
  }

  @override
  RenderOperation? beginRender() {
    final operation = _RecordingOperation(++_nextOperationId);
    operations.add(operation);
    _operationsById[operation.id] = operation;
    return operation;
  }

  @override
  Future<List<OutlineEntry>> outline() async => const [];

  @override
  Future<List<SearchHit>> searchPage(
    int page,
    String query, {
    int maxHits = 300,
  }) async => const [];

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
    final source = _FakeSource(permission: PrintPermission.denied);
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
    // A denied document may still preview, but only through VIEW; a PRINT
    // request would be refused by the engine and is never attempted here.
    expect(source.requests.single.purpose, RasterPurpose.view);
    expect(
      source.requests.any((request) => request.purpose == RasterPurpose.print),
      isFalse,
    );
    expect(source.operations.single.releaseCalls, 1);
    await tester.tap(find.byKey(const Key('print-close-icon')));
    await _settle(tester);
    expect(source.operations.every((op) => op.releaseCalls == 1), isTrue);
  });

  testWidgets('restricted output caps the bitmap, not the paper geometry', (
    tester,
  ) async {
    final source = _FakeSource(
      pageCount: 1,
      permission: PrintPermission.reducedQuality,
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
    expect(target.rasterWidth, lessThanOrEqualTo(595 * 150 / 72));
    expect(target.rasterHeight, lessThanOrEqualTo(842 * 150 / 72));
    expect(source.requests.length, greaterThanOrEqualTo(2));
    for (final request in source.requests) {
      expect(request.purpose, RasterPurpose.print);
      expect(
        request.scale * PrintPolicy.pointsPerInch,
        lessThanOrEqualTo(150 + 1e-9),
      );
      expect(
        request.scale,
        lessThanOrEqualTo(PrintPolicy.reducedQualityMaxScale),
      );
      expect(request.maxPixels, greaterThan(0));
    }
    final pageData = job.pages.single;
    expect(pageData.widthPx, lessThanOrEqualTo(595 * 150 / 72));
    expect(pageData.heightPx, lessThanOrEqualTo(842 * 150 / 72));
    expect(pageData.widthPx / 595 * 72, lessThanOrEqualTo(150 + 1e-9));
    expect(pageData.heightPx / 842 * 72, lessThanOrEqualTo(150 + 1e-9));
    expect(pageData.widthPx, lessThanOrEqualTo(target.widthPx / 4 + 1));
    expect(pageData.rgba.length, pageData.widthPx * pageData.heightPx * 4);
    expect(source.operations.every((op) => op.releaseCalls == 1), isTrue);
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
      permission: PrintPermission.unknown,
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
    expect(
      source.requests.every((request) => request.purpose == RasterPurpose.view),
      isTrue,
    );
    expect(
      source.requests.any((request) => request.purpose == RasterPurpose.print),
      isFalse,
    );
    await tester.tap(find.byKey(const Key('print-close-icon')));
    await _settle(tester);
    expect(source.operations.every((op) => op.releaseCalls == 1), isTrue);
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

  testWidgets(
    'reduced-quality preview and output stay at or below 150 dpi for a small page',
    (tester) async {
      final source = _FakeSource(
        pageCount: 1,
        permission: PrintPermission.reducedQuality,
        pageWidth: 200,
        pageHeight: 100,
      );
      final service = _service(dpi: 600);
      final session = await tester.runAsync(() => _session(source));
      await _openDialog(tester, service: service, session: session!);
      expect(source.requests, isNotEmpty);
      for (final request in source.requests) {
        expect(request.purpose, RasterPurpose.print);
        expect(
          request.scale * PrintPolicy.pointsPerInch,
          lessThanOrEqualTo(150 + 1e-9),
          reason: 'preview PRINT must stay under the 150 dpi ceiling',
        );
      }
      await tester.tap(find.byKey(const Key('print-button')));
      await _settle(tester, turns: 20);
      final job = service.jobs.single;
      expect(job.committed, isTrue);
      expect(source.requests.length, greaterThanOrEqualTo(2));
      for (final request in source.requests) {
        expect(request.purpose, RasterPurpose.print);
        expect(
          request.scale * PrintPolicy.pointsPerInch,
          lessThanOrEqualTo(150 + 1e-9),
        );
      }
      final pageData = job.pages.single;
      expect(pageData.widthPx, lessThanOrEqualTo(200 * 150 / 72));
      expect(pageData.heightPx, lessThanOrEqualTo(100 * 150 / 72));
      expect(pageData.widthPx / 200 * 72, lessThanOrEqualTo(150 + 1e-9));
      expect(pageData.heightPx / 100 * 72, lessThanOrEqualTo(150 + 1e-9));
      await tester.tap(find.byKey(const Key('print-close')));
      await _settle(tester);
    },
  );

  testWidgets('preview must be complete before real output is enabled', (
    tester,
  ) async {
    for (final broken in [1, 2, 3, 4]) {
      final source = _FakeSource(pageCount: 1);
      switch (broken) {
        case 1:
          source.truncatedOnCall = 1;
        case 2:
          source.skippedOnCall = 1;
        case 3:
          source.missingCoverageOnCall = 1;
        case 4:
          source.needsAppearancesOnCall = 1;
      }
      final service = _service();
      final session = await tester.runAsync(() => _session(source));
      await _openDialog(tester, service: service, session: session!);
      expect(
        find.textContaining('本页可能缺少内容'),
        findsOneWidget,
        reason: 'diagnostic case $broken',
      );
      final button = tester.widget<FilledButton>(
        find.byKey(const Key('print-button')),
      );
      expect(button.onPressed, isNull, reason: 'diagnostic case $broken');
      expect(service.startJobCalls, 0);
      await tester.tap(find.byKey(const Key('print-close-icon')));
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
      await _settle(tester, turns: 3);
    }
  });

  testWidgets('a failed preview releases its render operation', (tester) async {
    final source = _FakeSource(pageCount: 1)..failRasterOnCall = 1;
    final service = _service();
    final session = await tester.runAsync(() => _session(source));
    await _openDialog(tester, service: service, session: session!);
    expect(find.textContaining('无法生成第 1 页预览'), findsOneWidget);
    expect(source.operations, hasLength(1));
    expect(source.operations.single.releaseCalls, 1);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('print-button')),
    );
    expect(button.onPressed, isNull);
    await tester.tap(find.byKey(const Key('print-close-icon')));
    await _settle(tester);
  });

  testWidgets(
    'closing during an in-flight preview cancels and releases the operation',
    (tester) async {
      final gate = Completer<void>();
      final source = _FakeSource(pageCount: 1)..rasterGate = gate;
      final service = _service();
      final session = await tester.runAsync(() => _session(source));
      await _openDialog(tester, service: service, session: session!);
      expect(source.operations, hasLength(1));
      expect(source.operations.single.releaseCalls, 0);
      await tester.tap(find.byKey(const Key('print-close-icon')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(source.operations.single.cancelCalls, greaterThanOrEqualTo(1));
      gate.complete();
      await _settle(tester);
      expect(source.operations.single.releaseCalls, 1);
      expect(source.closeCalls, 1);
    },
  );
}
