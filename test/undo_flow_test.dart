import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_shell/shell.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File a;
  late File b;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_undo_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
    final bytes = File('testdata/mixed-sizes.pdf').readAsBytesSync();
    a = File.fromUri(dir.uri.resolve('a.pdf'))..writeAsBytesSync(bytes);
    b = File.fromUri(dir.uri.resolve('b.pdf'))..writeAsBytesSync(bytes);
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() ready, {
    int turns = 50,
  }) async {
    for (var turn = 0; turn < turns; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      if (ready()) return;
    }
  }

  Future<void> settle(WidgetTester tester, {int turns = 8}) async {
    for (var turn = 0; turn < turns; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> chord(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool shift = false,
  }) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  testWidgets('Ctrl+Shift+T restores a closed tab at its page position', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ReaderApp(initialPaths: [a.path, b.path]));
    await waitFor(
      tester,
      () =>
          find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
          tester
                  .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                  .paths
                  ?.length ==
              2 &&
          find.byType(ReaderPage).evaluate().isNotEmpty,
    );
    await settle(tester, turns: 5);

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await settle(tester, turns: 5);
    final before = tester.widget<ReaderToolBar>(find.byType(ReaderToolBar));
    expect(before.pages, greaterThan(1));
    expect(before.page, before.pages);

    await chord(tester, LogicalKeyboardKey.keyW);
    await waitFor(
      tester,
      () =>
          find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
          tester
                  .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                  .paths
                  ?.length ==
              1,
    );
    expect(tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar)).paths, [
      a.path,
    ]);

    await chord(tester, LogicalKeyboardKey.keyT, shift: true);
    await waitFor(
      tester,
      () =>
          find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
          tester
                  .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                  .paths
                  ?.length ==
              2 &&
          find.byType(ReaderToolBar).evaluate().isNotEmpty &&
          tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).pages ==
              before.pages &&
          tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).page ==
              before.page,
    );
    await settle(tester, turns: 5);
    final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.paths, [a.path, b.path]);
    expect(bar.active, 1);
    final after = tester.widget<ReaderToolBar>(find.byType(ReaderToolBar));
    expect(after.pages, before.pages);
    expect(after.page, before.page);
    expect(find.byType(ReaderPage), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    await settle(tester, turns: 20);
  });
}
