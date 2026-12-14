import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';
import 'package:lumaleaf_shell/shell.dart';

void main() {
  test('Legacy reading history keeps its position and accepts favorites', () {
    final entry = RecentEntry.fromJson({
      'path': 'legacy.pdf',
      'page': 1,
      'pageCount': 3,
    });
    expect(entry.progress, closeTo(2 / 3, 0.001));
    expect(entry.bookmarks, isEmpty);
    expect(RecentEntry.fromJson(entry.toggleStar().toJson()).starred, isTrue);
  });
  testWidgets(
    'Real PDF opens at saved page and bookmarks persist across relaunch',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('lumaleaf-reader-');
      RecentsStore.testDirectory = dir;
      addTearDown(() {
        RecentsStore.testDirectory = null;
        dir.deleteSync(recursive: true);
      });
      t.view.physicalSize = const Size(1280, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final path = File('testdata/mixed-sizes.pdf').absolute.path;
      Future<void> wait() async {
        for (int i = 0; i < 5; i++) {
          await t.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 80));
          });
          await t.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> waitForDocument() async {
        for (var i = 0; i < 10; i++) {
          await wait();
          if (find.byType(ReaderPage).evaluate().isNotEmpty &&
              find
                  .descendant(
                    of: find.byType(ReaderPage),
                    matching: find.byType(RawImage),
                  )
                  .evaluate()
                  .isNotEmpty) {
            return;
          }
        }
        fail('Expected a rendered document');
      }

      ReaderToolBar bar() =>
          t.widget<ReaderToolBar>(find.byType(ReaderToolBar));
      await t.pumpWidget(ReaderApp(initialPaths: [path], initialPage: 2));
      await waitForDocument();
      expect(bar().pages, 3);
      expect(bar().page, 2);
      Rect paper() {
        final page = find.byWidgetPredicate(
          (w) => w is ReaderPage && w.index == 1,
        );
        return t.getRect(
          find.descendant(of: page, matching: find.byType(Container)).first,
        );
      }

      const pointer = Offset(750, 380);
      expect(bar().handActive, isFalse);
      await t.sendKeyDownEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(bar().handActive, isTrue);
      final start = paper().top;
      final drag = await t.startGesture(pointer, kind: PointerDeviceKind.mouse);
      await drag.moveBy(const Offset(0, -40));
      await t.pump();
      expect(paper().top, closeTo(start - 40, 0.1));
      await t.sendKeyUpEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(bar().handActive, isFalse);
      await drag.moveBy(const Offset(0, -40));
      await drag.up();
      await t.pump();
      expect(paper().top, closeTo(start - 40, 0.1));
      await t.sendKeyEvent(LogicalKeyboardKey.keyH);
      await t.pump();
      expect(bar().handActive, isTrue);
      await t.tap(find.byTooltip('手型工具 (H) · 按住空格临时拖动'));
      await t.pump();
      expect(bar().handActive, isFalse);
      final before = paper();
      final originalZoom = bar().zoom;
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendEventToBinding(
        const PointerScrollEvent(
          position: pointer,
          scrollDelta: Offset(0, -60),
        ),
      );
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      final firstFrame = paper();
      final firstAnchor =
          firstFrame.topLeft +
          (pointer - before.topLeft) * (firstFrame.width / before.width);
      expect(
        (firstAnchor - pointer).distance,
        lessThan(1.0),
        reason: 'The first zoom frame must already be anchored',
      );
      await wait();
      expect(bar().zoom, greaterThan(originalZoom));
      final after = paper();
      final anchored =
          after.topLeft +
          (pointer - before.topLeft) * (after.width / before.width);
      expect((anchored - pointer).distance, lessThan(1.0));
      bar().onZoomPercent!(125);
      await wait();
      expect(bar().zoom, 125);
      expect(bar().manualZoom, isTrue);
      bar().onToggleSidebar!();
      await wait();
      expect(bar().zoom, 125);
      expect(bar().page, 2);
      await t.tap(find.byTooltip('添加书签'));
      await wait();
      expect(bar().bookmarked, isTrue);
      final initialTop = paper().top;
      await t.sendEventToBinding(
        const PointerScrollEvent(
          position: pointer,
          scrollDelta: Offset(0, 105),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 45));
      expect(paper().top, inExclusiveRange(initialTop - 105, initialTop));
      await t.pump(const Duration(milliseconds: 120));
      final savedTop = paper().top;
      expect(savedTop, closeTo(initialTop - 105, 0.1));
      expect(savedTop, lessThan(60));
      await t.tap(find.byTooltip('主页'));
      await wait();
      final recent = t
          .widget<StartScreen>(find.byType(StartScreen))
          .recents
          .single;
      expect(recent.bookmarks, [1]);
      expect(recent.pageFraction, greaterThan(0));
      await t.pumpWidget(const SizedBox());
      var flushed = false;
      RecentsStore.saved.then((_) => flushed = true);
      for (var i = 0; i < 10 && !flushed; i++) {
        await wait();
      }
      expect(flushed, isTrue);
      await t.pumpWidget(ReaderApp(initialPaths: [path]));
      await waitForDocument();
      expect(bar().page, 2);
      expect(bar().bookmarked, isTrue);
      expect(bar().zoom, 125);
      await wait();
      expect(paper().top, closeTo(savedTop, 1));
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyG);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '0');
      await t.tap(find.text('跳转'));
      await t.pumpAndSettle();
      expect(find.text('请输入 1 至 3 之间的页码'), findsOneWidget);
      await t.enterText(find.byType(TextField), '2');
      await t.tap(find.text('跳转'));
      await t.pumpAndSettle();
      expect(find.text('跳转到页'), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await wait();
      expect(bar().page, 3);
      await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await wait();
      expect(bar().page, 2);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await wait();
      expect(find.text('在文档中查找'), findsOneWidget);
      await t.tap(find.byType(TextField));
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.keyH);
      await t.sendKeyDownEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(bar().handActive, isFalse);
      await t.sendKeyUpEvent(LogicalKeyboardKey.space);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait();
      expect(find.text('在文档中查找'), findsNothing);
      await t.pumpWidget(const SizedBox());
      var saved = false;
      RecentsStore.saved.then((_) {
        saved = true;
      });
      for (var i = 0; i < 10 && !saved; i++) {
        await wait();
      }
      expect(saved, isTrue);
    },
    skip: !Platform.environment.containsKey('QUIREWISE_DLL'),
  );
}
