import 'dart:io';
import 'dart:ui' as ui;
import 'package:quirewise_pdf/quirewise_pdf.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/reader_input.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_shell/shell.dart';

Future<void> _waitFor(WidgetTester t, bool Function() ready) async {
  for (int i = 0; i < 160; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await t.pump(const Duration(milliseconds: 40));
    if (ready()) return;
  }
  fail('Timed out waiting for PDF render');
}

Future<void> _open(WidgetTester t, ReaderApp app, {double dpr = 1}) async {
  final dir = Directory.systemTemp.createTempSync('lumaleaf-canvas-');
  RecentsStore.testDirectory = dir;
  addTearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });
  t.view.physicalSize = const Size(1280, 820) * dpr;
  t.view.devicePixelRatio = dpr;
  addTearDown(t.view.reset);
  await t.pumpWidget(app);
  await _waitFor(t, () => _images().evaluate().isNotEmpty);
}

Finder _images() => find.descendant(
  of: find.byType(ReaderPage),
  matching: find.byType(RawImage),
);
Rect _paper(WidgetTester t) => t.getRect(
  find
      .descendant(of: find.byType(ReaderPage), matching: find.byType(Container))
      .first,
);

Future<void> _wheel(
  WidgetTester t,
  Offset position,
  double delta, {
  bool zoom = false,
}) async {
  if (zoom) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await t.sendEventToBinding(
    PointerScrollEvent(position: position, scrollDelta: Offset(0, delta)),
  );
  if (zoom) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await t.pump();
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  var saved = false;
  RecentsStore.saved.then((_) => saved = true);
  await _waitFor(t, () => saved);
}

// Inspect the pixels returned to the actual desktop page widget. A non-null
// PDF handle or a correctly sized but empty white sheet is not sufficient.
Future<void> _expectContent(WidgetTester t, ui.Image image) async {
  final data = await t.runAsync(() => image.toByteData());
  final bytes = data!.buffer.asUint8List();
  var dark = 0;
  var light = 0;
  for (var i = 0; i < bytes.length; i += 4 * 13) {
    if (bytes[i + 3] == 0) continue;
    if (bytes[i] < 145) dark++;
    if (bytes[i] > 180) light++;
  }
  expect(dark, greaterThan(25));
  expect(light, greaterThan(25));
}

void main() {
  final fixture = File('testdata/mixed-sizes.pdf').absolute.path;
  final native = Platform.environment.containsKey('QUIREWISE_DLL');
  testWidgets(
    'single page follows zoom on both axes and turns to the correct edge on first paint',
    (t) async {
      await _open(
        t,
        ReaderApp(initialPaths: [fixture], initialPage: 2, initialSingle: true),
      );
      ReaderToolBar bar() =>
          t.widget<ReaderToolBar>(find.byType(ReaderToolBar));
      ReaderInput canvas() => t.widget<ReaderInput>(find.byType(ReaderInput));
      bar().onZoomPercent!(175);
      await t.pump();
      expect(canvas().horizontal.position.maxScrollExtent, greaterThan(0));
      expect(canvas().vertical.position.maxScrollExtent, greaterThan(0));
      const pointer = Offset(820, 420);
      final before = _paper(t);
      await _wheel(t, pointer, -100, zoom: true);
      final after = _paper(t);
      final anchor =
          after.topLeft +
          (pointer - before.topLeft) * (after.width / before.width);
      expect((anchor - pointer).distance, lessThan(1.0));
      expect(_images(), findsOneWidget);
      expect(bar().zoom, 200);
      await _wheel(t, pointer, 100, zoom: true);
      expect((_paper(t).topLeft - before.topLeft).distance, lessThan(1.0));
      canvas().vertical.jumpTo(0);
      await _wheel(t, pointer, -100);
      expect(bar().page, 1);
      expect(canvas().vertical.position.extentAfter, 0);
      await _wheel(t, pointer, 100);
      expect(bar().page, 2);
      expect(canvas().vertical.offset, 0);
      await _close(t);
    },
    skip: !native,
  );

  testWidgets(
    'paper zoom changes the sheet and leaves regular zoom untouched',
    (t) async {
      await _open(
        t,
        ReaderApp(
          initialPaths: [fixture],
          initialPaper: true,
          initialRotate: true,
        ),
      );
      final initial = _paper(t);
      expect(initial.width, greaterThan(initial.height));
      await t.tap(find.byIcon(Icons.add));
      await t.pump();
      expect(_paper(t).width, greaterThan(initial.width));
      expect(_images(), findsOneWidget);
      await t.tap(find.byIcon(Icons.close_fullscreen));
      await t.pump();
      expect(
        t.widget<ReaderToolBar>(find.byType(ReaderToolBar)).fitWidth,
        isTrue,
      );
      await _close(t);
    },
    skip: !native,
  );

  for (final single in [true, false]) {
    testWidgets(
      'adjacent pages paint immediately after a turn (single=$single)',
      (t) async {
        await _open(
          t,
          ReaderApp(
            initialPaths: [fixture],
            initialPage: 2,
            initialSingle: single,
            initialRotate: true,
          ),
          dpr: 1.5,
        );
        final current = t
            .widgetList<ReaderPage>(find.byType(ReaderPage))
            .firstWhere((p) => p.index == 1);
        final doc = current.controller;
        final width = current.width;
        int key(int index) {
          final page = doc.cachedPageInfo(index)!;
          return pagePixelWidth(
            width: width,
            naturalAspect: page.height / page.width,
            rotation: 90,
            devicePixelRatio: 1.5,
          );
        }

        await _waitFor(
          t,
          () =>
              doc.infoCount == 3 &&
              [
                0,
                1,
                2,
              ].every((index) => doc.cachedImage(index, key(index)) != null),
        );
        for (final index in [2, 1, 0]) {
          final bar = t.widget<ReaderToolBar>(find.byType(ReaderToolBar));
          if (index > doc.page) {
            bar.onNextPage!();
          } else {
            bar.onPrevPage!();
          }
          await t.pump();
          expect(doc.page, index);
          final paper = find.byWidgetPredicate(
            (w) => w is ReaderPage && w.index == index,
          );
          final raw = find.descendant(
            of: paper,
            matching: find.byType(RawImage),
          );
          expect(raw, findsOneWidget);
          final image = t.widget<RawImage>(raw).image!;
          expect(image.isCloneOf(doc.cachedImage(index, key(index))!), isTrue);
        }
        await _close(t);
      },
      skip: !native,
    );
  }

  testWidgets(
    'a wheel burst cannot carry into another document or a closing tab',
    (t) async {
      // Relative and absolute paths for one file now open the same tab.
      var other = Platform.environment['LUMALEAF_TEST_PDF'];
      if (other == null) {
        final dir = Directory.systemTemp.createTempSync('lumaleaf-wheel-');
        addTearDown(() => dir.deleteSync(recursive: true));
        other = File(fixture).copySync('${dir.path}/second.pdf').path;
      }
      await _open(t, ReaderApp(initialPaths: [fixture, other]));
      ReaderInput canvas() => t.widget<ReaderInput>(find.byType(ReaderInput));
      final second = t
          .widgetList<ReaderPage>(find.byType(ReaderPage))
          .first
          .controller;
      final pointer = t.getCenter(find.byType(ReaderInput));
      await _wheel(t, pointer, 240);
      await t.pump(const Duration(milliseconds: 35));
      final saved = canvas().vertical.offset;
      expect(saved, inExclusiveRange(0, 240));
      Future<void> control(LogicalKeyboardKey key) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(key);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await t.pump();
        await _waitFor(t, () => _images().evaluate().isNotEmpty);
      }

      await control(LogicalKeyboardKey.tab);
      await t.pump(const Duration(milliseconds: 200));
      expect(canvas().vertical.offset, 0);
      expect(
        t.widgetList<ReaderPage>(find.byType(ReaderPage)).first.controller,
        isNot(same(second)),
      );
      await _wheel(t, pointer, 180);
      await t.pump(const Duration(milliseconds: 25));
      await control(LogicalKeyboardKey.keyW);
      await t.pump(const Duration(milliseconds: 200));
      expect(canvas().vertical.offset, closeTo(saved, 0.1));
      expect(
        t.widgetList<ReaderPage>(find.byType(ReaderPage)).first.controller,
        same(second),
      );
      await _close(t);
    },
    skip: !native,
  );

  testWidgets(
    'the status bar follows real index repairs and resets on clean tabs',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('lumaleaf-repair-tab-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final missing = File('${dir.path}/缺少索引.pdf');
      // Keep the original three sheets and strip just the xref and trailer.
      final data = File(fixture).readAsBytesSync();
      final end = String.fromCharCodes(data).indexOf('xref');
      expect(end, greaterThan(0));
      final damaged = [...data.take(end), ...'%%EOF\n'.codeUnits];
      missing.writeAsBytesSync(damaged);
      await _open(t, ReaderApp(initialPaths: [fixture, missing.path]));
      ReaderStatusBar status() =>
          t.widget<ReaderStatusBar>(find.byType(ReaderStatusBar));
      expect(status().pages, 3);
      expect(status().repairCount, 1);
      expect(find.text('已修复 1 处'), findsOneWidget);
      expect(find.byTooltip('已修复 1 处\n修复仅用于本次阅读，原文件未改动。'), findsOneWidget);
      expect(missing.readAsBytesSync(), orderedEquals(damaged));

      Future<void> switchTab() async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await t.pump();
        await _waitFor(t, () => _images().evaluate().isNotEmpty);
      }

      await switchTab();
      expect(status().repairCount, 0);
      expect(find.textContaining('已修复'), findsNothing);
      await switchTab();
      expect(status().repairCount, 1);
      expect(find.text('已修复 1 处'), findsOneWidget);
      missing.renameSync('${dir.path}/已改名.pdf').deleteSync();
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await t.pump();
      await _waitFor(
        t,
        () => find
            .descendant(
              of: find.byWidgetPredicate(
                (w) => w is ReaderPage && w.index == 2,
              ),
              matching: find.byType(RawImage),
            )
            .evaluate()
            .isNotEmpty,
      );
      expect(status().page, 3);
      expect(status().repairCount, 1);
      await _close(t);
    },
    skip: !native || QuirewiseBindings.tryLoad()?.supportsRepair != true,
  );

  final real = Platform.environment['LUMALEAF_TEST_PDF'];
  testWidgets(
    'continuous view keeps the saved line through geometry, window and sidebar changes',
    (t) async {
      await _open(t, ReaderApp(initialPaths: [real!], initialPage: 17));
      final input = find.byType(ReaderInput);
      final active = find.byWidgetPredicate(
        (w) => w is ReaderPage && w.index == 16,
      );
      final doc = t.widget<ReaderPage>(active).controller;
      await _waitFor(t, () => doc.infoCount == doc.pageCount);
      expect(doc.page, 16);
      final pointer = t.getCenter(input);
      await _wheel(t, pointer, 115);
      await t.pump(const Duration(milliseconds: 48));
      expect(
        t
            .widget<ReaderInput>(input)
            .vertical
            .position
            .isScrollingNotifier
            .value,
        isTrue,
      );
      await t.pump(const Duration(milliseconds: 150));
      double line() {
        final paper = t.getRect(
          find.descendant(of: active, matching: find.byType(Container)).first,
        );
        return (t.getTopLeft(input).dy + 24 - paper.top) / (paper.height + 16);
      }

      final saved = line();
      expect(saved, greaterThan(0));
      for (final size in [
        const Size(1000, 700),
        const Size(1440, 970),
        const Size(1280, 820),
      ]) {
        t.view.physicalSize = size;
        await t.pump();
        expect(doc.page, 16);
        expect(line(), closeTo(saved, 0.001));
      }
      t.widget<ReaderToolBar>(find.byType(ReaderToolBar)).onToggleSidebar!();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(doc.page, 16);
      expect(line(), closeTo(saved, 0.001));
      final total = doc.pageCount;
      await _close(t);
      await t.pumpWidget(ReaderApp(initialPaths: [real]));
      await _waitFor(
        t,
        () =>
            active.evaluate().isNotEmpty &&
            t.widget<ReaderPage>(active).controller.infoCount == total &&
            find
                .descendant(of: active, matching: find.byType(RawImage))
                .evaluate()
                .isNotEmpty,
      );
      expect(t.widget<ReaderPage>(active).controller.page, 16);
      expect(line(), closeTo(saved, 0.001));
      await _close(t);
    },
    skip: !native || real == null,
  );

  testWidgets(
    'scanned PDF retains ink through repeated wheel zoom and hot page turns',
    (t) async {
      await _open(
        t,
        ReaderApp(initialPaths: [real!], initialPage: 17, initialSingle: true),
      );
      final sheet = t.widget<ReaderPage>(find.byType(ReaderPage));
      final doc = sheet.controller;
      expect(doc.usingMock, isFalse);
      expect(doc.pageCount, greaterThanOrEqualTo(18));
      expect(doc.page, 16);
      final width = sheet.width.round();
      await _waitFor(
        t,
        () => [15, 16, 17].every((i) => doc.cachedImage(i, width) != null),
      );
      ui.Image image() => t.widget<RawImage>(_images()).image!;
      expect(image().isCloneOf(doc.cachedImage(16, width)!), isTrue);
      await _expectContent(t, image());
      for (final key in [
        LogicalKeyboardKey.pageDown,
        LogicalKeyboardKey.pageUp,
      ]) {
        await t.sendKeyEvent(key);
        await t.pump();
        expect(_images(), findsOneWidget);
        expect(image().isCloneOf(doc.cachedImage(doc.page, width)!), isTrue);
        await _expectContent(t, image());
      }
      final pointer = t.getCenter(find.byType(ReaderInput));
      final oldSize = _paper(t).width;
      for (final delta in [-90.0, -90.0, -90.0, 90.0, -90.0, 90.0]) {
        final before = _paper(t);
        await _wheel(t, pointer, delta, zoom: true);
        final after = _paper(t);
        expect(_images(), findsOneWidget);
        expect(image().debugDisposed, isFalse);
        final anchor =
            after.topLeft +
            (pointer - before.topLeft) * (after.width / before.width);
        expect((anchor - pointer).distance, lessThan(1.0));
      }
      expect(_paper(t).width, greaterThan(oldSize));
      final target = t
          .widget<PageBitmap>(
            find.descendant(
              of: find.byType(ReaderPage),
              matching: find.byType(PageBitmap),
            ),
          )
          .width;
      await _waitFor(
        t,
        () =>
            doc.cachedImage(16, target) != null &&
            image().isCloneOf(doc.cachedImage(16, target)!),
      );
      await _expectContent(t, image());
      expect(doc.error, isNull);
      final scroll = t.widget<ReaderInput>(find.byType(ReaderInput)).vertical;
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await _wheel(t, pointer, 90);
      expect(doc.page, 17);
      expect(scroll.offset, 0);
      await _wheel(t, pointer, -90);
      expect(doc.page, 16);
      expect(scroll.position.extentAfter, 0);
      debugPrint(
        'Scanned PDF verified: ${doc.pageCount} pages, sheet width $width -> $target px',
      );
      await _close(t);
    },
    skip: !native || real == null,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
