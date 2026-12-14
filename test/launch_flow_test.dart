import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/launch_arguments.dart';
import 'package:lumaleaf_reader/reader/reader_controller.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';
import 'package:lumaleaf_shell/shell.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_launch_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> pumpApp(WidgetTester tester, Widget app) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
  }

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    for (var turn = 0; turn < 20; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (ready()) return;
    }
  }

  testWidgets('no arguments stay on the home screen', (tester) async {
    await pumpApp(tester, const ReaderApp());
    await waitFor(tester, () => find.byType(StartScreen).evaluate().isNotEmpty);
    expect(find.byType(StartScreen), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);
    final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.home, isTrue);
    expect(bar.titles, isEmpty);
  });

  testWidgets('a moved file reports the reason and leaves recents alone', (
    tester,
  ) async {
    final moved = File.fromUri(dir.uri.resolve('moved before open.pdf'));
    moved.writeAsStringSync('placeholder');
    moved.deleteSync();
    await pumpApp(tester, ReaderApp(initialPaths: [moved.path]));
    await waitFor(
      tester,
      () => find.text(ReaderController.missingMessage).evaluate().isNotEmpty,
    );
    expect(find.text(ReaderController.missingMessage), findsOneWidget);
    expect(find.text('无法打开此文档'), findsOneWidget);
    expect(find.text('选择其他文件'), findsOneWidget);
    final entries = await tester.runAsync(RecentsStore.load);
    expect(entries, isEmpty);
  });

  testWidgets('a directory is not treated as a readable document', (
    tester,
  ) async {
    final folder = Directory.fromUri(dir.uri.resolve('not a pdf'))
      ..createSync();
    await pumpApp(tester, ReaderApp(initialPaths: [folder.path]));
    await waitFor(
      tester,
      () => find.text(ReaderController.notAFileMessage).evaluate().isNotEmpty,
    );
    expect(find.text(ReaderController.notAFileMessage), findsOneWidget);
    final entries = await tester.runAsync(RecentsStore.load);
    expect(entries, isEmpty);
  });

  testWidgets(
    'mixed valid and missing input keeps the valid document visible',
    (tester) async {
      final valid = File('testdata/mixed-sizes.pdf').absolute.path;
      final missing = File.fromUri(dir.uri.resolve('gone.pdf')).path;
      await pumpApp(tester, ReaderApp(initialPaths: [valid, missing]));
      await waitFor(
        tester,
        () =>
            find.byType(ReaderPage).evaluate().isNotEmpty &&
            find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
            tester
                    .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                    .titles
                    .length ==
                2,
      );
      final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
      expect(bar.titles, contains('mixed-sizes.pdf'));
      expect(bar.titles, contains('gone.pdf'));
      expect(bar.paths![bar.active], valid);
      expect(find.byType(ReaderPage), findsWidgets);
      expect(find.textContaining('1 个文件无法打开'), findsOneWidget);
      await waitFor(
        tester,
        () => find.text(ReaderController.missingMessage).evaluate().isNotEmpty,
      );
      expect(find.text(ReaderController.missingMessage), findsNothing);
      await tester.tap(find.text('gone.pdf'));
      await tester.pump();
      await waitFor(
        tester,
        () => find.text(ReaderController.missingMessage).evaluate().isNotEmpty,
      );
      expect(find.text(ReaderController.missingMessage), findsOneWidget);
    },
  );

  testWidgets('unknown switches do not create a file tab', (tester) async {
    final launch = LaunchArguments.parse(const ['--unknown', '--page=4']);
    await pumpApp(tester, ReaderApp(initialPaths: launch.paths));
    await waitFor(tester, () => find.byType(StartScreen).evaluate().isNotEmpty);
    final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.home, isTrue);
    expect(bar.titles, isEmpty);
    expect(launch.page, 4);
  });

  testWidgets(
    'a corrupt file reports damage without adding history',
    (tester) async {
      final corrupt = File.fromUri(dir.uri.resolve('broken.pdf'))
        ..writeAsStringSync('this is not a PDF document');
      await pumpApp(tester, ReaderApp(initialPaths: [corrupt.path]));
      await waitFor(
        tester,
        () => find
            .text(ReaderController.corruptMessage)
            .evaluate()
            .isNotEmpty,
      );
      expect(find.text(ReaderController.corruptMessage), findsOneWidget);
      final entries = await tester.runAsync(RecentsStore.load);
      expect(entries, isEmpty);
    },
    skip: QuirewiseBindings.tryLoad() == null,
  );

  testWidgets(
    'a file without read permission reports it without a path',
    (tester) async {
      final locked = File.fromUri(dir.uri.resolve('locked.pdf'))
        ..writeAsStringSync('placeholder');
      final user = Platform.environment['USERNAME'] ?? '';
      final denied = await tester.runAsync(
        () => Process.run('icacls', [locked.path, '/deny', '$user:(R)']),
      );
      if (denied == null || denied.exitCode != 0) return;
      try {
        await pumpApp(tester, ReaderApp(initialPaths: [locked.path]));
        await waitFor(
          tester,
          () => find
              .text(ReaderController.permissionMessage)
              .evaluate()
              .isNotEmpty,
        );
        expect(find.text(ReaderController.permissionMessage), findsOneWidget);
        expect(find.text(ReaderController.missingMessage), findsNothing);
        final entries = await tester.runAsync(RecentsStore.load);
        expect(entries, isEmpty);
      } finally {
        await tester.runAsync(
          () => Process.run('icacls', [locked.path, '/reset']),
        );
      }
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'existing progress and bookmarks restore on launch',
    (tester) async {
      final valid = File('testdata/mixed-sizes.pdf').absolute.path;
      await tester.runAsync(() async {
        RecentsStore.save([
          RecentEntry(
            path: valid,
            title: 'mixed-sizes.pdf',
            pageCount: 3,
            page: 1,
            zoom: 1.25,
            updatedAt: DateTime.now(),
            bookmarks: const [1],
            manualZoom: true,
          ),
        ]);
        await RecentsStore.saved;
      });
      await pumpApp(tester, ReaderApp(initialPaths: [valid]));
      await waitFor(
        tester,
        () => find.byType(ReaderPage).evaluate().isNotEmpty,
      );
      final bar = tester.widget<ReaderToolBar>(find.byType(ReaderToolBar));
      expect(bar.pages, 3);
      expect(bar.page, 2);
      expect(bar.bookmarked, isTrue);
      expect(bar.zoom, 125);
    },
    skip: QuirewiseBindings.tryLoad() == null,
  );
}
