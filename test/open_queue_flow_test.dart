import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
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

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_open_flow_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  fileFrom(String name) {
    final file = File.fromUri(dir.uri.resolve(name));
    file.writeAsBytesSync(File('testdata/mixed-sizes.pdf').readAsBytesSync());
    return file;
  }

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

  Future<void> dropFiles(WidgetTester tester, List<DropItem> files) async {
    final target = tester.widget<DropTarget>(find.byType(DropTarget));
    target.onDragDone?.call(
      DropDoneDetails(
        files: files,
        localPosition: Offset.zero,
        globalPosition: Offset.zero,
      ),
    );
    await tester.pump();
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester, turns: 20);
  }

  testWidgets(
    'a multi-file drop opens PDFs in order and merges skipped-item notices',
    (tester) async {
      final a = fileFrom('a.pdf');
      final b = fileFrom('b.pdf');
      final image = File.fromUri(dir.uri.resolve('cover.png'))
        ..writeAsStringSync('image');
      final folder = Directory.fromUri(dir.uri.resolve('folder.pdf'))
        ..createSync();
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const ReaderApp());
      await tester.pump();
      await dropFiles(tester, [
        DropItemFile(a.path),
        DropItemFile(image.path),
        DropItemFile(b.path),
        DropItemFile(a.path),
        DropItemDirectory(folder.path, const []),
      ]);
      await waitFor(
        tester,
        () =>
            find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
            tester
                    .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                    .paths
                    ?.length ==
                2,
      );
      await waitFor(
        tester,
        () => find.textContaining('已忽略 2 个非 PDF 文件或文件夹').evaluate().isNotEmpty,
      );
      await settle(tester, turns: 4);
      final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
      expect(bar.paths, [a.path, b.path]);
      expect(bar.active, 0);
      expect(find.byType(ReaderPage), findsWidgets);
      expect(find.textContaining('已忽略 2 个非 PDF 文件或文件夹'), findsOneWidget);
      expect(find.textContaining('已忽略 1 个重复项目'), findsOneWidget);
      await closeApp(tester);
    },
  );

  testWidgets(
    'the first valid file is shown and later failures never steal focus',
    (tester) async {
      final missing = File.fromUri(dir.uri.resolve('gone.pdf')).path;
      final a = fileFrom('a.pdf');
      final b = fileFrom('b.pdf');
      final missingLast = File.fromUri(dir.uri.resolve('gone-last.pdf')).path;
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const ReaderApp());
      await tester.pump();
      await dropFiles(tester, [
        DropItemFile(missing),
        DropItemFile(a.path),
        DropItemFile(b.path),
        DropItemFile(missingLast),
      ]);
      await waitFor(
        tester,
        () =>
            find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
            tester
                    .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                    .paths
                    ?.length ==
                4,
      );
      await settle(tester, turns: 6);
      final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
      expect(bar.paths, [missing, a.path, b.path, missingLast]);
      expect(bar.active, 1);
      expect(find.byType(ReaderPage), findsWidgets);
      expect(find.text(ReaderController.missingMessage), findsNothing);
      expect(find.textContaining('2 个文件无法打开'), findsOneWidget);
      await closeApp(tester);
    },
  );
}
