import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
import 'package:lumaleaf_reader/reader/document_worker.dart';
import 'package:lumaleaf_reader/reader/reader_controller.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

void main() {
  final fixture = File('testdata/mixed-sizes.pdf').absolute.path;
  final native = Platform.environment.containsKey('QUIREWISE_DLL');
  final scan = Platform.environment['LUMALEAF_TEST_PDF'];
  String upstream(String name) =>
      File('testdata/quirewise/$name').absolute.path;

  test('raster diagnostics fail closed without complete accounting', () {
    DocumentRaster raster({
      bool truncated = false,
      int opsSkipped = 0,
      int coverage = 15,
      int missing = 0,
      int missingWidgets = 0,
      bool needsAppearances = false,
    }) => DocumentRaster(
      width: 1,
      height: 1,
      pixels: Uint8List.fromList([0, 0, 0, 255]),
      purpose: RasterPurpose.view,
      truncated: truncated,
      opsApplied: 1,
      opsSkipped: opsSkipped,
      coverage: coverage,
      annotationsMissingAppearance: missing,
      widgetsMissingAppearance: missingWidgets,
      needsAppearances: needsAppearances,
    );

    expect(raster().completeness, RasterCompleteness.complete);
    expect(raster(truncated: true).completeness, RasterCompleteness.incomplete);
    expect(raster(opsSkipped: 1).completeness, RasterCompleteness.incomplete);
    expect(raster(missing: 1).completeness, RasterCompleteness.incomplete);
    expect(
      raster(missingWidgets: 1).completeness,
      RasterCompleteness.incomplete,
    );
    expect(raster(coverage: 7).completeness, RasterCompleteness.unknown);
    expect(
      raster(needsAppearances: true).completeness,
      RasterCompleteness.unknown,
    );
    expect(
      () => DocumentRaster(
        width: 2,
        height: 2,
        pixels: Uint8List(4),
        purpose: RasterPurpose.view,
        truncated: false,
        opsApplied: 0,
        opsSkipped: 0,
        coverage: 0,
        annotationsMissingAppearance: 0,
        widgetsMissingAppearance: 0,
        needsAppearances: false,
      ),
      throwsA(isA<AssertionError>()),
    );
  });

  test('a missing native library is reported and never mocked', () async {
    if (native) return;
    final reader = ReaderController();
    addTearDown(reader.dispose);
    await reader.open(fixture);
    expect(reader.hasDocument, isFalse);
    expect(reader.usingMock, isFalse);
    expect(reader.error, ReaderController.engineMissingMessage);
  });

  test(
    'SDK snapshot, region and print diagnostics cross the worker boundary',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      final info = await worker.open(fixture);
      expect(info.encrypted, isFalse);
      expect(info.security.printPermission, PrintPermission.allowed);
      expect((await worker.pageInfo(0)).rotation, 0);
      expect((await worker.pageContentFlags(0)).hasText, isFalse);
      expect((await worker.pageLabels()).labelFor(1), '2');
      expect((await worker.viewerPreferences()).printScalingNone, isFalse);

      RasterRequest request(int operationId) => RasterRequest(
        purpose: RasterPurpose.print,
        scale: 1,
        region: const PdfRect(40, 730, 140, 762),
        operationId: operationId,
      );
      final operation = worker.beginRender()!;
      try {
        expect(operation.cancel(), CancelResult.accepted);
        await expectLater(
          worker.rasterize(0, request(operation.id)),
          throwsA(
            isA<EngineException>()
                .having((e) => e.code, 'code', EngineErrorCode.canceled)
                .having((e) => e.status, 'status', QwvStatus.cancelled),
          ),
        );
      } finally {
        expect(operation.release(), ReleaseResult.done);
      }

      final next = worker.beginRender()!;
      try {
        final raster = await worker.rasterize(0, request(next.id));
        expect(next.state?.state, OperationState.completed);
        expect((raster.width, raster.height), (100, 32));
        expect(raster.purpose, RasterPurpose.print);
        expect(raster.completeness, RasterCompleteness.complete);
        expect(raster.pixels.length, 100 * 32 * 4);
        expect(raster.pixels.first, greaterThan(raster.pixels[1]));
      } finally {
        expect(next.release(), ReleaseResult.done);
      }

      final partial = await worker.rasterize(
        1,
        const RasterRequest(
          purpose: RasterPurpose.print,
          scale: 1,
          maxPixels: 842 * 8,
          allowTruncated: true,
        ),
      );
      expect(partial.width, 842);
      expect(partial.height, lessThanOrEqualTo(8));
      expect(partial.truncated, isTrue);
      expect(partial.completeness, RasterCompleteness.incomplete);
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
      final render = worker.rasterize(0, const RasterRequest(scale: 1));
      final search = worker.searchPage(1, 'missing');
      final outline = worker.outline();
      final sheet = await render;
      expect(sheet.width, 595);
      expect(sheet.height, 842);
      expect(sheet.pixels.length, 595 * 842 * 4);
      expect(await search, isEmpty);
      expect(await outline, isEmpty);
      await worker.close();
      expect(worker.isOpen, isFalse);
      await expectLater(worker.pageInfo(0), throwsStateError);
    },
    skip: !native,
  );

  test(
    'geometry, labels, preferences and outline cross the worker unchanged',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);

      final geometryDoc = await worker.open(
        upstream('geometry-labels-prefs.pdf'),
      );
      expect(geometryDoc.pageCount, 12);
      expect(geometryDoc.repairCount, 0);
      expect(geometryDoc.encrypted, isFalse);
      expect(geometryDoc.security.printPermission, PrintPermission.allowed);
      expect(geometryDoc.security.session, DocumentSession.none);

      final pages = await worker.geometry(0, 12);
      expect(pages, hasLength(12));
      expect(pages[0].cropBox, const PdfRect(20, 30, 220, 330));
      expect(pages[1].rotation, 90);
      expect(pages[1].width, closeTo(300, 1e-9));
      expect(pages[1].height, closeTo(200, 1e-9));
      expect(pages[4].userUnit, closeTo(2, 1e-9));
      expect(
        pages[5].userRectToDisplay(const PdfRect(10, 20, 60, 45)),
        const PdfRect(0, 0, 50, 100),
      );
      final shown = pages[1].userRectToDisplay(const PdfRect(20, 30, 220, 330));
      expect(shown.x0, closeTo(0, 1e-9));
      expect(shown.y0, closeTo(0, 1e-9));
      expect(shown.width, closeTo(300, 1e-9));
      expect(shown.height, closeTo(200, 1e-9));
      final restored = pages[1].displayRectToUser(shown);
      expect(restored.x0, closeTo(20, 1e-9));
      expect(restored.y0, closeTo(30, 1e-9));
      expect(restored.x1, closeTo(220, 1e-9));
      expect(restored.y1, closeTo(330, 1e-9));

      final labels = await worker.pageLabels();
      expect(labels.ranges, hasLength(5));
      expect(
        [for (var i = 0; i < 12; i++) labels.labelFor(i)],
        [
          'Cover 1',
          'Cover 2',
          'i',
          'ii',
          'IV',
          'V',
          'App-b',
          'App-c',
          'AA',
          'AB',
          'AC',
          'AD',
        ],
      );
      final preferences = await worker.viewerPreferences();
      expect(preferences.hideToolbar, isTrue);
      expect(preferences.fitWindow, isTrue);
      expect(preferences.direction, 1);
      expect(preferences.printScalingNone, isTrue);

      final rotated = await worker.open(upstream('rotated.pdf'));
      expect(rotated.pageCount, 1);
      final rotatedPage = await worker.pageInfo(0);
      expect(rotatedPage.rotation, 90);
      expect(rotatedPage.hasCropBox, isFalse);
      expect(rotatedPage.width, closeTo(rotatedPage.mediaBox.height, 1e-9));
      expect(rotatedPage.height, closeTo(rotatedPage.mediaBox.width, 1e-9));

      await worker.open(upstream('cropbox.pdf'));
      final cropped = await worker.pageInfo(0);
      expect(cropped.hasCropBox, isTrue);
      expect(cropped.cropBox.x0, greaterThan(cropped.mediaBox.x0));
      expect(cropped.width, closeTo(cropped.cropBox.width, 1e-9));

      final bookmarks = await worker.open(upstream('bookmarks.pdf'));
      expect(bookmarks.pageCount, 2);
      expect(bookmarks.title, isNull);
      expect(bookmarks.metadata.infoState, MetadataInfoState.absent);
      final outline = await worker.outline();
      expect(outline, hasLength(2));
      expect(outline[0].title, 'Chapter One');
      expect(outline[0].pageIndex, 1);
      expect(outline[0].hasDestination, isTrue);
      expect(outline[0].hasXy, isTrue);
      expect(outline[0].y, closeTo(100, 1e-9));
      expect(outline[1].title, 'Chapter Two');
      expect((await worker.pageLabels()).isEmpty, isTrue);
    },
    skip: !native,
  );

  test(
    'content flags preserve known, unknown and unknown-reason states',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);

      await worker.open(upstream('content/03-normal-text.pdf'));
      final normal = await worker.pageContentFlags(0);
      expect(normal.hasText, isTrue);
      expect(normal.hasVisibleText, isTrue);
      expect(normal.hasSearchableText, isTrue);
      expect(normal.hasTransparency, isFalse);
      expect(normal.unknownReason, 0);

      await worker.open(upstream('content/04-transparent.pdf'));
      for (var page = 0; page < 4; page++) {
        final flags = await worker.pageContentFlags(page);
        expect(flags.hasText, isFalse, reason: 'page $page');
        expect(flags.hasTransparency, isTrue, reason: 'page $page');
        expect(flags.unknownReason, 0, reason: 'page $page');
      }

      await worker.open(upstream('content/05-unknown.pdf'));
      final unknown = await worker.pageContentFlags(0);
      expect(unknown.hasText, isNull);
      expect(unknown.hasSearchableText, isNull);
      expect(unknown.hasTransparency, isNull);
      expect(
        unknown.unknownReason & PageContentUnknown.contentFilter,
        isNot(0),
      );
      final partial = await worker.pageContentFlags(1);
      expect(partial.hasText, isNull);
      expect(partial.hasSearchableText, isFalse);
      expect(partial.hasTransparency, isNull);
      expect(partial.unknownReason & PageContentUnknown.streamDecode, isNot(0));
      final missing = await worker.pageContentFlags(2);
      expect(missing.hasText, isNull);
      expect(missing.hasSearchableText, isFalse);
      expect(missing.unknownReason & PageContentUnknown.resource, isNot(0));

      await worker.open(upstream('content/07-combined.pdf'));
      final combined = await worker.pageContentFlags(0);
      expect(combined.hasText, isTrue);
      expect(combined.hasVisibleText, isTrue);
      expect(combined.hasSearchableText, isTrue);
      expect(combined.hasTransparency, isTrue);
      final form = await worker.pageContentFlags(1);
      expect(form.hasText, isTrue);
      expect(form.hasVisibleText, isTrue);
      expect(form.hasSearchableText, isFalse);
      expect(form.hasTransparency, isTrue);
    },
    skip: !native,
  );

  test(
    'locked and wrong-password opens fail clearly while a valid password opens',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      final encrypted = upstream('encrypted-rc4.pdf');
      await expectLater(
        worker.open(encrypted),
        throwsA(
          isA<EngineException>().having(
            (e) => e.code,
            'code',
            EngineErrorCode.locked,
          ),
        ),
      );
      expect(worker.isOpen, isFalse);
      await expectLater(
        worker.open(encrypted, password: 'wrong'),
        throwsA(
          isA<EngineException>().having(
            (e) => e.code,
            'code',
            EngineErrorCode.wrongPassword,
          ),
        ),
      );
      final info = await worker.open(encrypted, password: 'secret');
      expect(worker.isOpen, isTrue);
      expect(info.pageCount, greaterThan(0));
      expect(info.encrypted, isTrue);
      expect(info.security.lockState, DocumentLockState.unlocked);

      final allowed = await worker.open(
        upstream('permissions-print-allowed.pdf'),
        password: 'user',
      );
      expect(allowed.security.printPermission, PrintPermission.allowed);
      expect(allowed.security.session, DocumentSession.user);
      final reduced = await worker.open(
        upstream('permissions-print-reduced.pdf'),
        password: 'user',
      );
      expect(reduced.security.printPermission, PrintPermission.reducedQuality);
      final denied = await worker.open(
        upstream('permissions-print-denied-scaling-none.pdf'),
        password: 'user',
      );
      expect(denied.security.printPermission, PrintPermission.denied);
      expect((await worker.viewerPreferences()).printScalingNone, isTrue);
      final emptyPassword = await worker.open(
        upstream('permissions-empty-user.pdf'),
      );
      expect(emptyPassword.security.printPermission, PrintPermission.allowed);
      expect(emptyPassword.security.encryption, DocumentEncryption.encrypted);
    },
    skip: !native,
  );

  test(
    'normalized search preserves source snippets and highlight coordinates',
    () async {
      final worker = await DocumentWorker.start();
      addTearDown(worker.close);
      await worker.open(upstream('text/search-case.pdf'));
      final geometry = await worker.pageInfo(0);

      final hello = (await worker.searchPage(0, 'HELLO WORLD')).single;
      expect(hello.page, 0);
      expect(hello.snippet, 'Hello  WORLD');
      expect(hello.rect.width, greaterThan(0));
      expect(hello.rect.height, greaterThan(0));
      final shown = geometry.userRectToDisplay(hello.rect);
      expect(shown.x0, greaterThanOrEqualTo(-1e-6));
      expect(shown.y0, greaterThanOrEqualTo(-1e-6));
      expect(shown.x1, lessThanOrEqualTo(geometry.width + 1e-6));
      expect(shown.y1, lessThanOrEqualTo(geometry.height + 1e-6));

      final hyphen = (await worker.searchPage(0, 'hyphen')).single;
      expect(hyphen.snippet, 'hy-\nphen');
      expect(hyphen.rect.height, greaterThan(10));
      final combined = (await worker.searchPage(0, 'world hyphen')).single;
      expect(combined.snippet, contains('WORLD'));
      expect(combined.snippet, contains('phen'));
      expect(combined.rect.x1, greaterThan(combined.rect.x0));

      final zeroWidth = (await worker.searchPage(0, 'zero\u200Bwidth')).single;
      expect(zeroWidth.snippet, 'zero\u200Bwidth');
      final combining = (await worker.searchPage(0, 'e\u0301x')).single;
      expect(combining.snippet, 'e\u0301x');
      expect(await worker.searchPage(0, 'missing'), isEmpty);
      expect(await worker.searchPage(0, 'hyphen', maxHits: 0), isEmpty);

      await worker.open(upstream('text/cjk-lines.pdf'));
      final cjk = await worker.searchPage(0, '国家图书馆');
      expect(cjk.length, greaterThanOrEqualTo(2));
      expect(cjk.every((hit) => hit.snippet.contains('国家图书馆')), isTrue);
      expect(cjk[0].rect.y0, isNot(closeTo(cjk[1].rect.y0, 1e-6)));
      expect(await worker.searchPage(0, '国家图书馆', maxHits: 2), hasLength(2));

      await worker.open(upstream('text/extb-emoji.pdf'));
      final emoji = (await worker.searchPage(0, '😀')).single;
      expect(emoji.snippet, 'A\u{20000}\uFE01B😀');
      final b = (await worker.searchPage(0, 'b')).single;
      expect(b.snippet, emoji.snippet);
      expect(
        b.rect.x0,
        lessThan(emoji.rect.x0),
        reason: 'the surrogate pair search must keep source order',
      );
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

  test('vector fixture reuses the warmed document arena', () async {
    final worker = await DocumentWorker.start();
    addTearDown(worker.close);
    await expectLater(worker.documentBytes(), throwsA(isA<EngineException>()));
    await worker.open(fixture);
    final page = await worker.pageInfo(0);
    final request = RasterRequest(scale: 640 / page.width);
    await worker.rasterize(0, request);
    final warm = await worker.documentBytes();
    expect(warm, greaterThanOrEqualTo(File(fixture).lengthSync()));
    for (var i = 0; i < 10; i++) {
      await worker.rasterize(0, request);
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
          index,
          RasterRequest(scale: 640 / page.width),
        );
        expect(raster.width, closeTo(640, 1));
        expect(raster.pixels.length, raster.width * raster.height * 4);
      }
    },
    skip: !native || scan == null,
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
        final image = await worker.rasterize(i, RasterRequest(scale: scale));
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
        expect(image.isComplete, isTrue, reason: 'Completeness on page $i');
        expect(image.pixels.length, image.width * image.height * 4);
      }
      debugPrint('Rendered ${document.pageCount} scan pages at $width px');
    },
    skip: !native || scan == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
