import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/reader/document_session.dart';
import 'package:lumaleaf_reader/reader/printing/print_layout.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;

PrinterCapabilities _caps({
  double margin = 5,
  bool landscape = false,
  double paperWidth = 210,
  double paperHeight = 297,
  double dpi = 300,
  String version = 'v1',
}) {
  final width = landscape ? paperHeight : paperWidth;
  final height = landscape ? paperWidth : paperHeight;
  return PrinterCapabilities(
    printerId: 'p1',
    printerName: 'Test printer',
    configurationVersion: version,
    paperId: 'a4',
    paperName: 'A4',
    paperWidthMm: width,
    paperHeightMm: height,
    printableLeftMm: margin,
    printableTopMm: margin,
    printableWidthMm: width - margin * 2,
    printableHeightMm: height - margin * 2,
    dpiX: dpi,
    dpiY: dpi,
    landscape: landscape,
    paperOptions: const [
      PaperOption(id: 'a4', name: 'A4', widthMm: 210, heightMm: 297),
    ],
    duplexSupported: true,
    colorSupported: true,
  );
}

class _PageSource implements DocumentSource {
  _PageSource(
    this.pageCount, {
    this.failPage,
    this.permission = DocumentPrintPermission.unknown,
  });
  final DocumentPrintPermission permission;
  final int pageCount;
  final int? failPage;
  final asked = <int>[];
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
    asked.add(page);
    if (page == failPage) {
      throw EngineException(EngineErrorCode.format, 'broken page');
    }
    return page.isEven
        ? const PageInfo(index: 0, width: 595, height: 842, rotation: 0)
        : const PageInfo(index: 0, width: 842, height: 595, rotation: 0);
  }

  @override
  Future<Raster> rasterize(
    RasterRequest request, {
    RasterOperation? operation,
  }) async => Raster(
    width: request.outWidth,
    height: request.outHeight,
    rgba: Uint8List(request.outWidth * request.outHeight * 4),
  );

  @override
  Future<List<OutlineEntry>> outline() async => const [];

  @override
  Future<PageText> pageText(int page) async =>
      PageText(page: page, runs: const []);

  @override
  Future<void> close() async {
    _open = false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const engine = PrintLayoutEngine();
  const a4 = PageInfo(index: 0, width: 595.28, height: 841.89, rotation: 0);

  test(
    'P03 fit mode fills the printable area, centers and preserves aspect',
    () {
      final result = engine.layout(
        capabilities: _caps(),
        page: a4,
        mode: PrintScaleMode.fit,
        placementIndex: 0,
        documentPage: 16,
      );
      final layout = result.layout!;
      final expectedScale = 200 / 210;
      expect(layout.scale, closeTo(expectedScale, 1e-4));
      expect(layout.widthPt, closeTo(595.28 * expectedScale, 0.01));
      expect(layout.widthPt / layout.heightPt, closeTo(595.28 / 841.89, 1e-5));
      final printableTop = 5 * mmToPt;
      final printableHeight = 287 * mmToPt;
      expect(
        layout.topPt,
        closeTo(printableTop + (printableHeight - layout.heightPt) / 2, 0.01),
      );
      expect(layout.overflows, isFalse);
      expect(layout.placement.documentPage, 16);
      expect(layout.placement.widthPx, layout.placement.widthPx);
      expect(layout.pixelCount, greaterThan(0));
    },
  );

  test('actual size keeps 100% and reports all overflowing sides', () {
    final result = engine.layout(
      capabilities: _caps(),
      page: a4,
      mode: PrintScaleMode.actual,
      placementIndex: 0,
      documentPage: 0,
    );
    final layout = result.layout!;
    expect(layout.scale, 1);
    expect(layout.leftPt, closeTo(0, 0.01));
    expect(layout.topPt, closeTo(0, 0.01));
    expect(layout.overflowLeft, isTrue);
    expect(layout.overflowRight, isTrue);
    expect(layout.overflowTop, isTrue);
    expect(layout.overflowBottom, isTrue);
    expect(layout.overflowSides, ['左', '右', '上', '下']);
    expect(layout.placement.xPx, 0);
    expect(layout.placement.yPx, 0);
  });

  test('shrink only reduces pages that are too large', () {
    final a4Shrink = engine
        .layout(
          capabilities: _caps(),
          page: a4,
          mode: PrintScaleMode.shrink,
          placementIndex: 0,
          documentPage: 0,
        )
        .layout!;
    expect(a4Shrink.scale, closeTo(200 / 210, 1e-4));
    expect(a4Shrink.overflows, isFalse);

    const small = PageInfo(
      index: 0,
      width: 297.64,
      height: 419.53,
      rotation: 0,
    );
    final smallShrink = engine
        .layout(
          capabilities: _caps(),
          page: small,
          mode: PrintScaleMode.shrink,
          placementIndex: 0,
          documentPage: 0,
        )
        .layout!;
    expect(smallShrink.scale, 1);
    expect(smallShrink.overflows, isFalse);
    // Centered in the printable rectangle.
    expect(
      smallShrink.leftPt,
      closeTo(5 * mmToPt + (200 * mmToPt - small.width) / 2, 0.01),
    );
  });

  test(
    'landscape capabilities and landscape pages use the supplied geometry',
    () {
      const landscapePage = PageInfo(
        index: 0,
        width: 841.89,
        height: 595.28,
        rotation: 90,
      );
      final layout = engine
          .layout(
            capabilities: _caps(
              landscape: true,
              paperWidth: 210,
              paperHeight: 297,
            ),
            page: landscapePage,
            mode: PrintScaleMode.fit,
            placementIndex: 0,
            documentPage: 0,
          )
          .layout!;
      expect(layout.scale, closeTo(200 / 210, 1e-5));
      expect(layout.overflows, isFalse);
      expect(layout.widthPt, lessThan(841.89));
    },
  );

  test('600 dpi A4 exceeds the page budget and is not silently downscaled', () {
    final result = engine.layout(
      capabilities: _caps(dpi: 600),
      page: a4,
      mode: PrintScaleMode.fit,
      placementIndex: 0,
      documentPage: 0,
    );
    expect(result.isValid, isFalse);
    expect(result.error, contains('预算'));
    final tiny = PrintLayoutEngine(maxPagePixels: 1000, maxDimension: -1)
        .layout(
          capabilities: _caps(),
          page: a4,
          mode: PrintScaleMode.fit,
          placementIndex: 0,
          documentPage: 0,
        );
    expect(tiny.isValid, isFalse);
  });

  test('invalid capabilities or page geometry report an actionable error', () {
    final noArea = _caps(margin: 0);
    final invalidCaps = PrinterCapabilities(
      printerId: noArea.printerId,
      printerName: noArea.printerName,
      configurationVersion: noArea.configurationVersion,
      paperId: noArea.paperId,
      paperName: noArea.paperName,
      paperWidthMm: noArea.paperWidthMm,
      paperHeightMm: noArea.paperHeightMm,
      printableLeftMm: 0,
      printableTopMm: 0,
      printableWidthMm: 0,
      printableHeightMm: 0,
      dpiX: 300,
      dpiY: 300,
      landscape: false,
      paperOptions: noArea.paperOptions,
    );
    expect(
      engine
          .layout(
            capabilities: invalidCaps,
            page: a4,
            mode: PrintScaleMode.fit,
            placementIndex: 0,
            documentPage: 0,
          )
          .error,
      '打印机没有可用的可打印区域',
    );
    expect(
      engine
          .layout(
            capabilities: _caps(),
            page: const PageInfo(index: 0, width: 0, height: 10, rotation: 0),
            mode: PrintScaleMode.fit,
            placementIndex: 0,
            documentPage: 0,
          )
          .error,
      '页面尺寸无效',
    );
  });

  test(
    'plan is ordered, keeps copies out of page count and reads only selected pages',
    () async {
      final source = _PageSource(200);
      final session = await DocumentSession.open(source, 'x', id: 7);
      addTearDown(() async => session.release());
      source.asked.clear();
      final result = await buildPrintPlan(
        session: session,
        capabilities: _caps(),
        documentPages: const [16, 2, 4, 16],
        scaleMode: PrintScaleMode.fit,
        copies: 3,
        duplex: true,
        color: false,
      );
      expect(result.isValid, isTrue);
      final plan = result.plan!;
      expect(plan.placements.map((p) => p.documentPage), [2, 4, 16]);
      expect(plan.placements.map((p) => p.placementIndex), [0, 1, 2]);
      expect(plan.copies, 3);
      expect(plan.documentSessionId, 7);
      expect(plan.duplex, isTrue);
      expect(plan.color, isFalse);
      expect(plan.printPermissionKnown, isFalse);
      expect(source.asked, [2, 4, 16]);
    },
  );

  test('plan carries the document session print permission snapshot', () async {
    final source = _PageSource(3);
    final unknown = await DocumentSession.open(source, 'x', id: 11);
    addTearDown(() async => unknown.release());
    final unknownPlan = await buildPrintPlan(
      session: unknown,
      capabilities: _caps(),
      documentPages: const [0],
      scaleMode: PrintScaleMode.fit,
      copies: 1,
      duplex: false,
      color: false,
    );
    expect(unknownPlan.plan!.printPermissionKnown, isFalse);

    final knownSource = _PageSource(
      3,
      permission: DocumentPrintPermission.allowed,
    );
    final known = await DocumentSession.open(knownSource, 'x', id: 12);
    addTearDown(() async => known.release());
    final knownPlan = await buildPrintPlan(
      session: known,
      capabilities: _caps(),
      documentPages: const [0],
      scaleMode: PrintScaleMode.fit,
      copies: 1,
      duplex: false,
      color: false,
    );
    expect(knownPlan.plan!.printPermissionKnown, isTrue);
  });

  test(
    'plan build names the failing page and reports actual-size overflow',
    () async {
      final source = _PageSource(5, failPage: 3);
      final session = await DocumentSession.open(source, 'x', id: 8);
      addTearDown(() async => session.release());
      final failed = await buildPrintPlan(
        session: session,
        capabilities: _caps(),
        documentPages: const [2, 3],
        scaleMode: PrintScaleMode.fit,
        copies: 1,
        duplex: false,
        color: false,
      );
      expect(failed.isValid, isFalse);
      expect(failed.error, contains('第 4 页'));

      final workingSource = _PageSource(5);
      final working = await DocumentSession.open(workingSource, 'x', id: 9);
      addTearDown(() async => working.release());
      final overflow = await buildPrintPlan(
        session: working,
        capabilities: _caps(),
        documentPages: const [0, 2, 4],
        scaleMode: PrintScaleMode.actual,
        copies: 1,
        duplex: false,
        color: false,
      );
      expect(overflow.isValid, isTrue);
      expect(overflow.overflowPages, [0, 2, 4]);
    },
  );

  test(
    'plan build validates pages, copies and unsupported device options',
    () async {
      final source = _PageSource(5);
      final session = await DocumentSession.open(source, 'x', id: 10);
      addTearDown(() async => session.release());
      Future<PrintPlanBuildResult> build({
        List<int> pages = const [0],
        int copies = 1,
        bool duplex = false,
        bool color = false,
      }) => buildPrintPlan(
        session: session,
        capabilities: _caps(),
        documentPages: pages,
        scaleMode: PrintScaleMode.fit,
        copies: copies,
        duplex: duplex,
        color: color,
      );
      expect((await build(pages: const [])).isValid, isFalse);
      expect((await build(pages: const [5])).isValid, isFalse);
      expect((await build(copies: 0)).isValid, isFalse);
      expect((await build(copies: 100)).isValid, isFalse);
      final noDuplex = _caps();
      final unsupported = PrinterCapabilities(
        printerId: noDuplex.printerId,
        printerName: noDuplex.printerName,
        configurationVersion: noDuplex.configurationVersion,
        paperId: noDuplex.paperId,
        paperName: noDuplex.paperName,
        paperWidthMm: noDuplex.paperWidthMm,
        paperHeightMm: noDuplex.paperHeightMm,
        printableLeftMm: noDuplex.printableLeftMm,
        printableTopMm: noDuplex.printableTopMm,
        printableWidthMm: noDuplex.printableWidthMm,
        printableHeightMm: noDuplex.printableHeightMm,
        dpiX: noDuplex.dpiX,
        dpiY: noDuplex.dpiY,
        landscape: noDuplex.landscape,
        paperOptions: noDuplex.paperOptions,
        duplexSupported: false,
        colorSupported: false,
      );
      final unsupportedResult = await buildPrintPlan(
        session: session,
        capabilities: unsupported,
        documentPages: const [0],
        scaleMode: PrintScaleMode.fit,
        copies: 1,
        duplex: true,
        color: true,
        engine: engine,
      );
      expect(unsupportedResult.isValid, isFalse);
    },
  );
}
