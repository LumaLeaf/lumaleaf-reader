import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/reader_controller.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_shell/shell.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File copy;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_external_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
    copy = File.fromUri(dir.uri.resolve('watched.pdf'));
    copy.writeAsBytesSync(File('testdata/mixed-sizes.pdf').readAsBytesSync());
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() ready, {
    int turns = 30,
  }) async {
    for (var turn = 0; turn < turns; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (ready()) return;
    }
  }

  Future<void> settle(WidgetTester tester) async {
    for (var turn = 0; turn < 4; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  Future<void> openWatched(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ReaderApp(initialPaths: [copy.path]));
    await waitFor(
      tester,
      () =>
          find.byType(ReaderPage).evaluate().isNotEmpty &&
          find.byType(ReaderToolBar).evaluate().isNotEmpty &&
          tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).pages > 0,
    );
    await settle(tester);
  }

  Future<void> resume(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    for (var turn = 0; turn < 8; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
    }
  }

  testWidgets('a changed file offers reload or keeping the open snapshot', (
    tester,
  ) async {
    await openWatched(tester);
    final backup = File('${copy.path}.old');
    copy.renameSync(backup.path);
    copy.writeAsStringSync('replacement content with a different length');
    await resume(tester);
    await waitFor(
      tester,
      () => find.textContaining('原文件已更新').evaluate().isNotEmpty,
    );
    expect(find.textContaining('原文件已更新'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);
    expect(find.text('保留当前版本'), findsOneWidget);
    final toolbar = tester.widget<ReaderToolBar>(find.byType(ReaderToolBar));
    expect(toolbar.pages, greaterThan(0));
    await tester.tap(find.text('保留当前版本'));
    await tester.pump();
    expect(find.textContaining('原文件已更新'), findsNothing);
    expect(find.byType(ReaderPage), findsWidgets);
    await closeApp(tester);
  }, skip: !Platform.environment.containsKey('QUIREWISE_DLL'));

  testWidgets('a moved file keeps reading and reports a failed reload', (
    tester,
  ) async {
    await openWatched(tester);
    copy.deleteSync();
    await resume(tester);
    await waitFor(
      tester,
      () => find.textContaining('原文件已移动或当前不可访问').evaluate().isNotEmpty,
    );
    expect(find.text('原文件已移动或当前不可访问。当前仍显示已打开的版本。'), findsOneWidget);
    await tester.tap(find.text('重新加载'));
    await tester.pump();
    await waitFor(
      tester,
      () => find.text(ReaderController.missingMessage).evaluate().isNotEmpty,
    );
    expect(find.text(ReaderController.missingMessage), findsOneWidget);
    expect(find.text('重试重新加载'), findsOneWidget);
    expect(find.text('保留当前版本'), findsOneWidget);
    expect(find.byType(ReaderPage), findsWidgets);
    await tester.tap(find.text('保留当前版本'));
    await tester.pump();
    expect(find.text(ReaderController.missingMessage), findsNothing);
    expect(find.text('重试重新加载'), findsNothing);
    expect(find.byType(ReaderPage), findsWidgets);
    await closeApp(tester);
  }, skip: !Platform.environment.containsKey('QUIREWISE_DLL'));
}
