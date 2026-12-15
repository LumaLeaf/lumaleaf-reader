import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_relocate_flow_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() ready, {
    int turns = 70,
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

  testWidgets(
    'relocation picker cancels cleanly and merges only after confirmation',
    (tester) async {
      final target = File.fromUri(dir.uri.resolve('renamed.pdf'))
        ..writeAsBytesSync(
          File('testdata/mixed-sizes.pdf').readAsBytesSync(),
        );
      final oldPath = File.fromUri(dir.uri.resolve('old.pdf')).path;
      final answers = <String?>[null, target.path, target.path];
      var pickerCalls = 0;
      await tester.runAsync(() async {
        await RecentsStore.save([
          RecentEntry(
            path: oldPath,
            title: 'old.pdf',
            pageCount: 5,
            page: 1,
            zoom: 1.4,
            updatedAt: DateTime(2026, 1, 1),
            starred: true,
            bookmarks: const [0, 2],
          ),
        ]);
        await RecentsStore.saved;
      });

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ReaderApp(
          pickPdfFile: () async {
            pickerCalls++;
            return answers.removeAt(0);
          },
        ),
      );
      await waitFor(
        tester,
        () =>
            find.byType(StartScreen).evaluate().isNotEmpty &&
            find.text('old.pdf').evaluate().isNotEmpty,
      );
      await settle(tester, turns: 4);

      Future<void> chooseRelocate() async {
        await tester.tap(find.byTooltip('更多操作').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('重新定位…'));
      }

      // Cancelling the file picker keeps the record untouched.
      await chooseRelocate();
      await settle(tester, turns: 6);
      expect(pickerCalls, 1);
      expect(find.text('重新定位文档'), findsNothing);
      var entries = await tester.runAsync(RecentsStore.load);
      expect(entries!.single.path, oldPath);
      expect(entries.single.pageCount, 5);
      expect(find.text('old.pdf'), findsOneWidget);

      // A page-count difference asks first; declining keeps the old record.
      await chooseRelocate();
      await waitFor(
        tester,
        () => find.text('重新定位文档').evaluate().isNotEmpty,
      );
      expect(pickerCalls, 2);
      expect(find.textContaining('新文件页数与原来不同'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await settle(tester, turns: 6);
      entries = await tester.runAsync(RecentsStore.load);
      expect(entries!.single.path, oldPath);
      expect(entries.single.pageCount, 5);
      expect(find.text('old.pdf'), findsOneWidget);

      // Confirming merges the records, keeps bookmarks/star, and clamps page.
      await chooseRelocate();
      await waitFor(
        tester,
        () => find.text('重新定位文档').evaluate().isNotEmpty,
      );
      expect(pickerCalls, 3);
      await tester.tap(find.text('继续'));
      await waitFor(
        tester,
        () => find.text('已重新定位到 renamed.pdf').evaluate().isNotEmpty,
      );
      await settle(tester, turns: 6);
      entries = await tester.runAsync(RecentsStore.load);
      expect(entries, hasLength(1));
      expect(entries!.single.path, target.path);
      expect(entries.single.title, 'renamed.pdf');
      expect(entries.single.pageCount, 3);
      expect(entries.single.page, 1);
      expect(entries.single.zoom, 1.4);
      expect(entries.single.starred, isTrue);
      expect(entries.single.bookmarks, [0, 2]);
      expect(target.existsSync(), isTrue);
      expect(find.text('old.pdf'), findsNothing);
      expect(find.text('renamed.pdf'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await settle(tester, turns: 20);
    },
    skip: QuirewiseBindings.tryLoad() == null,
  );
}
