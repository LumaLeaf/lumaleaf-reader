import 'dart:io';

import 'package:quirewise_pdf/quirewise_pdf.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/document_worker.dart';
import 'package:lumaleaf_reader/reader/reader_controller.dart';

void main() {
  final fixture = File('testdata/mixed-sizes.pdf').absolute.path;
  final native = Platform.environment.containsKey('QUIREWISE_DLL');
  test(
    'SDK snapshot, region and print diagnostics cross the worker boundary',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      final info = await worker.open(fixture);
      expect(info.encrypted, isFalse);
      expect(info.security.printPermission, DocumentPrintPermission.allowed);
      expect((await worker.pageInfo(0)).hasText, isNull);
      expect((await worker.pageInfo(0, detectContent: true)).hasText, isFalse);
      expect((await worker.pageLabels())?.labelFor(1), '2');
      expect((await worker.viewerPreferences())?.printScalingNone, isFalse);
      const request = RasterRequest(
        page: 0,
        x: 40,
        y: 730,
        width: 100,
        height: 32,
        scale: 1,
        outWidth: 0,
        outHeight: 0,
        purpose: RasterPurpose.print,
      );
      final operation = RasterOperation.begin();
      try {
        operation.cancel();
        await expectLater(
          worker.rasterize(request, operation: operation),
          throwsA(
            isA<EngineException>().having(
              (e) => e.code,
              'code',
              EngineErrorCode.canceled,
            ),
          ),
        );
      } finally {
        expect(operation.release(), 0);
      }
      final next = RasterOperation.begin();
      try {
        final raster = await worker.rasterize(request, operation: next);
        expect(next.state, RasterOperationState.completed);
        expect((raster.width, raster.height), (100, 32));
        expect(raster.diagnostics?.completeness, RasterCompleteness.complete);
        expect(raster.rgba.first, greaterThan(raster.rgba[1]));
      } finally {
        expect(next.release(), 0);
      }
      final partial = await worker.rasterize(
        const RasterRequest(
          page: 1,
          scale: 1,
          outWidth: 0,
          outHeight: 0,
          maxPixels: 842 * 8,
          allowTruncated: true,
          purpose: RasterPurpose.print,
        ),
      );
      expect(partial.truncated, isTrue);
      expect(partial.isComplete, isFalse);
    },
    skip: !native,
  );
  test(
    'background document owns its handle, streams geometry and returns complete RGBA',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      expect((await worker.open(fixture)).pageCount, 3);
      expect(worker.isOpen, isTrue);
      final geometry = await worker.geometry(0, 3);
      expect(geometry.map((page) => page.width), [595, 842, 1191]);
      final render = worker.rasterize(
        const RasterRequest(page: 0, scale: 1, outWidth: 595, outHeight: 842),
      );
      final text = worker.pageText(1);
      final outline = worker.outline();
      final sheet = await render;
      expect(sheet.rgba.length, 595 * 842 * 4);
      expect((await text).page, 1);
      expect(await outline, isEmpty);
      await worker.close();
      expect(worker.isOpen, isFalse);
      await expectLater(worker.pageInfo(0), throwsStateError);
    },
    skip: !native,
  );
  test(
    'failed opens release resources and a cancelled open cannot replace a newer one',
    () async {
      final reader = ReaderController();
      addTearDown(reader.dispose);
      await reader.open('$fixture.missing');
      expect(reader.hasDocument, isFalse);
      expect(reader.error, isNotNull);
      final first = reader.open('$fixture.missing');
      final second = reader.open(fixture);
      await Future.wait([first, second]);
      expect(reader.error, isNull);
      expect(reader.pageCount, 3);
      expect(reader.usingMock, isFalse);
      await reader.closeDocument();
      expect(reader.hasDocument, isFalse);
      final opening = reader.open(fixture);
      await reader.closeDocument();
      await opening;
      expect(reader.hasDocument, isFalse);
      expect(reader.busy, isFalse);
    },
    skip: !native,
  );

  final scan = Platform.environment['LUMALEAF_TEST_PDF'];
  test('vector fixture reuses the warmed document arena', () async {
    final worker = await DocumentWorker.start();
    addTearDown(worker.close);
    expect(await worker.documentBytes(), isNull);
    await worker.open(fixture);
    final page = await worker.pageInfo(0);
    final request = RasterRequest(
      page: 0,
      scale: 640 / page.width,
      outWidth: 640,
      outHeight: (640 * page.height / page.width).ceil(),
    );
    await worker.rasterize(request);
    final warm = await worker.documentBytes();
    if (QuirewiseBindings.tryLoad()!.supportsDocumentBytes) {
      expect(warm, greaterThanOrEqualTo(File(fixture).lengthSync()));
    } else {
      expect(warm, isNull);
    }
    for (var i = 0; i < 10; i++) {
      await worker.rasterize(request);
    }
    final after = await worker.documentBytes();
    debugPrint('Document arena after warm-up and 10 repeats: $warm -> $after');
    expect(after, warm);
  }, skip: !native);
  test(
    'the reader can render uncached scan pages after moving and deleting an open copy',
    () async {
      final dir = Directory.systemTemp.createTempSync('lumaleaf-snapshot-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final copy = File(scan!).copySync('${dir.path}/扫描本副本.pdf');
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      final doc = await worker.open(copy.path);
      expect(doc.repairCount, 0);
      final renamed = copy.renameSync('${dir.path}/改名后的扫描本.pdf');
      expect(renamed.existsSync(), isTrue);
      renamed.deleteSync();
      expect(renamed.existsSync(), isFalse);
      expect(worker.isOpen, isTrue);
      for (final index in [0, doc.pageCount ~/ 2, doc.pageCount - 1]) {
        final page = await worker.pageInfo(index);
        final raster = await worker.rasterize(
          RasterRequest(
            page: index,
            scale: 640 / page.width,
            outWidth: 640,
            outHeight: (640 * page.height / page.width).ceil(),
          ),
        );
        expect(raster.width, closeTo(640, 1));
        expect(raster.rgba.length, raster.width * raster.height * 4);
      }
    },
    skip:
        !native ||
        scan == null ||
        QuirewiseBindings.tryLoad()?.supportsRepair != true,
  );
  test(
    'every page of the external scan produces a complete raster',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      final document = await worker.open(scan!);
      expect(document.pageCount, greaterThan(0));
      const width = 640;
      for (var i = 0; i < document.pageCount; i++) {
        final geometry = await worker.pageInfo(i);
        final scale = width / geometry.width;
        final height = (geometry.height * scale).ceil();
        final image = await worker.rasterize(
          RasterRequest(
            page: i,
            scale: scale,
            outWidth: width,
            outHeight: height,
          ),
        );
        expect(
          image.width,
          closeTo(width, 1),
          reason: 'Width on page ${i + 1}',
        );
        expect(
          image.height,
          closeTo(height, 1),
          reason: 'Height on page ${i + 1}',
        );
        expect(image.rgba.length, image.width * image.height * 4);
      }
      debugPrint('Rendered ${document.pageCount} scan pages at $width px');
    },
    skip: !native || scan == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
