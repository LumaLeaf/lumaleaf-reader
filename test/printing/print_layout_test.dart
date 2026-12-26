import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
import 'package:lumaleaf_reader/reader/document_session.dart';
import 'package:lumaleaf_reader/reader/printing/print_layout.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;
import 'package:quirewise_pdf/quirewise_pdf.dart' as sdk show DocumentSession;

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
    this.permission = PrintPermission.unknown,
  });
  final PrintPermission permission;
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
    asked.add(page);
    if (page == failPage) {
      throw EngineException(EngineErrorCode.format, 'broken page');
    }
    return page.isEven
        ? PageGeometry(
            index: page,
            mediaBox: const PdfRect(0, 0, 595, 842),
            cropBox: const PdfRect(0, 0, 595, 842),
            hasCropBox: false,
            rotation: 0,
            width: 595,
            height: 842,
            userUnit: 1,
          )
        : PageGeometry(
            index: page,
            mediaBox: const PdfRect(0, 0, 595, 842),
            cropBox: const PdfRect(0, 0, 595, 842),
            hasCropBox: false,
            rotation: 90,
            width: 842,
            height: 595,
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
    final geometry = await pageInfo(page);
    final width = (geometry.width * request.scale).ceil();
    final height = (geometry.height * request.scale).ceil();
    return DocumentRaster(
      width: width,
      height: height,
      pixels: Uint8List(width * height * 4),
      purpose: request.purpose,
      truncated: false,
      opsApplied: 1,
      opsSkipped: 0,
      coverage: 1 | 2 | 4 | 8,
      annotationsMissingAppearance: 0,
      widgetsMissingAppearance: 0,
      needsAppearances: false,
    );
  }

  @override
  RenderOperation? beginRender() => null;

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
    _open = false;
  }
}

double _effectivePrintDpi(
  PrintPagePlacement placement,
  PrinterCapabilities caps,
) =>
    placement.rasterWidth * caps.dpiX / placement.widthPx;

double _sourceRasterDpi(PrintPagePlacement placement, PageGeometry page) =>
    placement.rasterWidth / page.width * PrintPolicy.pointsPerInch;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const engine = PrintLayoutEngine();
  const a4 = PageGeometry(
    index: 0,
    mediaBox: PdfRect(0, 0, 595.28, 841.89),
    cropBox: PdfRect(0, 0, 595.28, 841.89),
    hasCropBox: false,
    rotation: 0,
    width: 595.28,
    height: 841.89,
    userUnit: 1,
  );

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

    const small = PageGeometry(
      index: 0,
      mediaBox: PdfRect(0, 0, 297.64, 419.53),
      cropBox: PdfRect(0, 0, 297.64, 419.53),
      hasCropBox: false,
      rotation: 0,
      width: 297.64,
      height: 419.53,
      userUnit: 1,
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
      const landscapePage = PageGeometry(
        index: 0,
        mediaBox: PdfRect(0, 0, 595.28, 841.89),
        cropBox: PdfRect(0, 0, 595.28, 841.89),
        hasCropBox: false,
        rotation: 90,
        width: 841.89,
        height: 595.28,
        userUnit: 1,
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
            page: const PageGeometry(
              index: 0,
              mediaBox: PdfRect(0, 0, 0, 10),
              cropBox: PdfRect(0, 0, 0, 10),
              hasCropBox: false,
              rotation: 0,
              width: 0,
              height: 10,
              userUnit: 1,
            ),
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
      permission: PrintPermission.allowed,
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

  test(
    'reduced-quality plans keep source and physical print dpi at or below 150',
    () async {
      for (final dpi in [96.0, 300.0, 600.0]) {
        for (final mode in PrintScaleMode.values) {
          for (final pages in const [
            [0],
            [0, 1],
          ]) {
            final source = _PageSource(
              2,
              permission: PrintPermission.reducedQuality,
            );
            final session = await DocumentSession.open(source, 'x', id: 20);
            try {
              final built = await buildPrintPlan(
                session: session,
                capabilities: _caps(dpi: dpi),
                documentPages: pages,
                scaleMode: mode,
                copies: 1,
                duplex: false,
                color: false,
              );
              expect(
                built.isValid,
                isTrue,
                reason: 'dpi=$dpi mode=$mode pages=$pages',
              );
              final plan = built.plan!;
              expect(plan.printPermissionKnown, isTrue);
              final caps = _caps(dpi: dpi);
              for (final placement in plan.placements) {
                final page = await session.pageInfo(placement.documentPage);
                final sourceDpi = _sourceRasterDpi(placement, page);
                final printDpi = _effectivePrintDpi(placement, caps);
                expect(
                  sourceDpi,
                  lessThanOrEqualTo(150.0 + 1e-6),
                  reason: 'sampling dpi dpi=$dpi mode=$mode',
                );
                expect(
                  printDpi,
                  lessThanOrEqualTo(150.0 + 1e-6),
                  reason: 'effective dpi dpi=$dpi mode=$mode',
                );
                final scale = printRasterScale(placement, page);
                expect(
                  scale * PrintPolicy.pointsPerInch,
                  lessThanOrEqualTo(150.0 + 1e-9),
                  reason: 'ABI 3 raster request scale dpi=$dpi mode=$mode',
                );
                expect(
                  (page.width * scale).ceil(),
                  lessThanOrEqualTo(placement.rasterWidth),
                );
                expect(
                  (page.height * scale).ceil(),
                  lessThanOrEqualTo(placement.rasterHeight),
                );
              }
            } finally {
              await session.release();
            }
          }
        }
      }
    },
  );

  test(
    'print raster scale fills the planned raster box without rounding past it',
    () {
      final layout = engine
          .layout(
            capabilities: _caps(),
            page: a4,
            mode: PrintScaleMode.fit,
            placementIndex: 0,
            documentPage: 0,
            rasterDpi: restrictedPrintDpi,
          )
          .layout!;
      final placement = layout.placement;
      final scale = printRasterScale(placement, a4);
      final width = (a4.width * scale).ceil();
      final height = (a4.height * scale).ceil();
      expect(width, lessThanOrEqualTo(placement.rasterWidth));
      expect(height, lessThanOrEqualTo(placement.rasterHeight));
      expect(
        width == placement.rasterWidth || height == placement.rasterHeight,
        isTrue,
      );
      expect(scale * PrintPolicy.pointsPerInch, lessThanOrEqualTo(150.0));
      expect(
        width / a4.width * PrintPolicy.pointsPerInch,
        lessThanOrEqualTo(150.0),
      );
      expect(
        height / a4.height * PrintPolicy.pointsPerInch,
        lessThanOrEqualTo(150.0),
      );
    },
  );

  test('reduced-quality PRINT preview scale is capped but VIEW is not', () {
    const small = PageGeometry(
      index: 0,
      mediaBox: PdfRect(0, 0, 200, 100),
      cropBox: PdfRect(0, 0, 200, 100),
      hasCropBox: false,
      rotation: 0,
      width: 200,
      height: 100,
      userUnit: 1,
    );
    // A raster box large enough that the preview box would otherwise ask for
    // 960 / 200 = 4.8 px per point (345.6 dpi).
    const placement = PrintPagePlacement(
      placementIndex: 0,
      documentPage: 0,
      xPx: 0,
      yPx: 0,
      widthPx: 1000,
      heightPx: 500,
      rasterWidth: 2000,
      rasterHeight: 1000,
    );
    double pick(RasterPurpose purpose, PrintPermission permission) =>
        previewRasterScale(
          page: small,
          placement: placement,
          desiredWidth: 960,
          desiredHeight: 480,
          purpose: purpose,
          permission: permission,
        );

    final reducedPrint = pick(
      RasterPurpose.print,
      PrintPermission.reducedQuality,
    );
    expect(
      reducedPrint,
      closeTo(PrintPolicy.reducedQualityMaxScale, 1e-12),
    );
    expect(reducedPrint * PrintPolicy.pointsPerInch, closeTo(150, 1e-9));
    expect((small.width * reducedPrint).ceil(), 417);
    expect((small.height * reducedPrint).ceil(), 209);
    // VIEW is never restricted by the reduced-quality print ceiling.
    expect(pick(RasterPurpose.view, PrintPermission.reducedQuality), 4.8);
    // Explicitly allowed PRINT is not subject to the reduced-quality ceiling.
    expect(pick(RasterPurpose.print, PrintPermission.allowed), 4.8);
    // The planned placement still bounds the preview to its raster box.
    const tight = PrintPagePlacement(
      placementIndex: 0,
      documentPage: 0,
      xPx: 0,
      yPx: 0,
      widthPx: 1000,
      heightPx: 500,
      rasterWidth: 300,
      rasterHeight: 150,
    );
    final bounded = previewRasterScale(
      page: small,
      placement: tight,
      desiredWidth: 960,
      desiredHeight: 480,
      purpose: RasterPurpose.print,
      permission: PrintPermission.allowed,
    );
    expect(bounded, closeTo(1.5, 1e-12));
    expect((small.width * bounded).ceil(), lessThanOrEqualTo(300));
    expect((small.height * bounded).ceil(), lessThanOrEqualTo(150));
  });
}
