import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
import 'package:lumaleaf_reader/reader/document_worker.dart';
import 'package:lumaleaf_reader/reader/printing/print_layout.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

/// Real ABI 3 library checks for the print path. The synthetic permission
/// fixtures are the upstream 0.66.0 fixtures (200 x 300 pt pages).
PrinterCapabilities _caps({double dpi = 600}) {
  const margin = 5.0;
  return PrinterCapabilities(
    printerId: 'native-print',
    printerName: 'Native print test',
    configurationVersion: 'v1',
    paperId: 'a4',
    paperName: 'A4',
    paperWidthMm: 210,
    paperHeightMm: 297,
    printableLeftMm: margin,
    printableTopMm: margin,
    printableWidthMm: 210 - margin * 2,
    printableHeightMm: 297 - margin * 2,
    dpiX: dpi,
    dpiY: dpi,
    landscape: false,
    paperOptions: const [
      PaperOption(id: 'a4', name: 'A4', widthMm: 210, heightMm: 297),
    ],
    duplexSupported: true,
    colorSupported: true,
  );
}

String _fixture(String name) => File('testdata/quirewise/$name').absolute.path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final native = Platform.environment.containsKey('QUIREWISE_DLL');

  test(
    'reduced-quality print output stays at or below 150 dpi with the real engine',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      final info = await worker.open(
        _fixture('permissions-print-reduced.pdf'),
        password: 'user',
      );
      expect(info.security.printPermission, PrintPermission.reducedQuality);
      final page = await worker.pageInfo(0);
      final caps = _caps(dpi: 600);
      final layout = const PrintLayoutEngine()
          .layout(
            capabilities: caps,
            page: page,
            mode: PrintScaleMode.fit,
            placementIndex: 0,
            documentPage: 0,
            rasterDpi: restrictedPrintDpi,
          )
          .layout!;
      final placement = layout.placement;
      expect(
        placement.rasterWidth,
        lessThanOrEqualTo(page.width * 150 / 72),
      );
      expect(
        placement.rasterHeight,
        lessThanOrEqualTo(page.height * 150 / 72),
      );
      final scale = printRasterScale(placement, page);
      expect(scale * PrintPolicy.pointsPerInch, lessThanOrEqualTo(150 + 1e-9));

      final raster = await worker.rasterize(
        0,
        RasterRequest(
          purpose: RasterPurpose.print,
          scale: scale,
          maxPixels: defaultMaxPagePixels,
        ),
      );
      expect(raster.purpose, RasterPurpose.print);
      expect(raster.isComplete, isTrue);
      expect(raster.width, (page.width * scale).ceil());
      expect(raster.height, (page.height * scale).ceil());
      expect(raster.width, lessThanOrEqualTo(placement.rasterWidth));
      expect(raster.height, lessThanOrEqualTo(placement.rasterHeight));
      expect(
        raster.width / page.width * PrintPolicy.pointsPerInch,
        lessThanOrEqualTo(150 + 1e-9),
      );
      expect(
        raster.height / page.height * PrintPolicy.pointsPerInch,
        lessThanOrEqualTo(150 + 1e-9),
      );
      expect(
        raster.width * caps.dpiX / placement.widthPx,
        lessThanOrEqualTo(150 + 1e-6),
      );

      // The library accepts the exact 150 dpi boundary. Its ceil-sized bitmap
      // is slightly above 150 dpi, which is why the reader plans a floor-sized
      // raster box (above) instead of asking for the raw boundary.
      final exact = await worker.rasterize(
        0,
        RasterRequest(
          purpose: RasterPurpose.print,
          scale: PrintPolicy.reducedQualityMaxScale,
        ),
      );
      expect(exact.purpose, RasterPurpose.print);
      expect(
        exact.width,
        (page.width * PrintPolicy.reducedQualityMaxScale).ceil(),
      );

      // Anything above the ceiling is rejected before the native call.
      await expectLater(
        worker.rasterize(
          0,
          RasterRequest(
            purpose: RasterPurpose.print,
            scale: PrintPolicy.reducedQualityMaxScale + 0.01,
          ),
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.code,
            'code',
            EngineErrorCode.limit,
          ),
        ),
      );

      // VIEW is never restricted by the reduced-quality print ceiling.
      final view = await worker.rasterize(
        0,
        RasterRequest(
          purpose: RasterPurpose.view,
          scale: PrintPolicy.reducedQualityMaxScale + 0.5,
        ),
      );
      expect(view.purpose, RasterPurpose.view);
      expect(view.isComplete, isTrue);
      expect(view.width, greaterThan(exact.width));
    },
    skip: !native,
  );

  test(
    'denied documents refuse PRINT while allowed documents may print above 150 dpi',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);

      final denied = await worker.open(
        _fixture('permissions-print-denied.pdf'),
        password: 'user',
      );
      expect(denied.security.printPermission, PrintPermission.denied);
      final view = await worker.rasterize(
        0,
        RasterRequest(purpose: RasterPurpose.view, scale: 0.5),
      );
      expect(view.purpose, RasterPurpose.view);
      expect(view.isComplete, isTrue);
      await expectLater(
        worker.rasterize(
          0,
          RasterRequest(purpose: RasterPurpose.print, scale: 0.5),
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.code,
            'code',
            EngineErrorCode.locked,
          ),
        ),
      );
      await expectLater(
        worker.rasterize(
          0,
          RasterRequest(
            purpose: RasterPurpose.print,
            scale: PrintPolicy.reducedQualityMaxScale,
          ),
        ),
        throwsA(isA<EngineException>()),
      );

      final allowed = await worker.open(
        _fixture('permissions-print-allowed.pdf'),
        password: 'user',
      );
      expect(allowed.security.printPermission, PrintPermission.allowed);
      const highScale = 200 / PrintPolicy.pointsPerInch;
      final print = await worker.rasterize(
        0,
        RasterRequest(purpose: RasterPurpose.print, scale: highScale),
      );
      expect(print.purpose, RasterPurpose.print);
      expect(print.isComplete, isTrue);
      expect(
        print.width / 200 * PrintPolicy.pointsPerInch,
        greaterThan(150),
      );
    },
    skip: !native,
  );
}
