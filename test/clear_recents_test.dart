import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';

import 'wait_for_save.dart';

RecentEntry _entry(
  String path, {
  required String title,
  bool starred = false,
  bool hidden = false,
  int page = 0,
  int pageCount = 3,
  double? zoom,
  List<int> bookmarks = const [],
  DateTime? updatedAt,
}) => RecentEntry(
  path: path,
  title: title,
  pageCount: pageCount,
  page: page,
  zoom: zoom ?? 1,
  updatedAt: updatedAt ?? DateTime(2026, 1, 1),
  starred: starred,
  hidden: hidden,
  bookmarks: bookmarks,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late FocusNode search;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_clear_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
    search = FocusNode();
  });

  tearDown(() {
    search.dispose();
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Widget home(List<RecentEntry> docs, {VoidCallback? onClearRecent}) =>
      MaterialApp(
        home: Scaffold(
          body: StartScreen(
            recents: docs,
            colors: InkColors.light,
            searchFocus: search,
            density: 1,
            grid: false,
            onGrid: (_) {},
            onRemove: (_) {},
            onStar: (_) {},
            onOpenPath: (_) {},
            onChooseFile: () {},
            onClearRecent: onClearRecent,
          ),
        ),
      );

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() ready, {
    int turns = 60,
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

  testWidgets('batch clear explains retained data and respects cancel', (
    tester,
  ) async {
    var cleared = 0;
    final docs = [
      _entry(
        r'C:\Docs\a.pdf',
        title: 'a.pdf',
        starred: true,
        page: 1,
        bookmarks: const [0, 2],
      ),
      _entry(r'C:\Docs\b.pdf', title: 'b.pdf'),
      _entry(
        r'C:\Docs\c.pdf',
        title: 'c.pdf',
        starred: true,
        hidden: true,
        bookmarks: const [1],
      ),
    ];
    await tester.pumpWidget(home(docs, onClearRecent: () => cleared++));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recents-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空最近阅读…'));
    await tester.pumpAndSettle();

    expect(find.text('清空最近阅读？'), findsOneWidget);
    expect(find.textContaining('隐藏 2 篇文档'), findsOneWidget);
    expect(find.textContaining('收藏（2 篇）'), findsOneWidget);
    expect(find.textContaining('书签（3 个）'), findsOneWidget);
    expect(find.textContaining('原文件不会被删除或修改'), findsOneWidget);
    expect(find.textContaining('仅隐藏的记录仍可能包含文件路径'), findsOneWidget);
    await tester.tap(find.byKey(const Key('clear-recents-cancel')));
    await tester.pumpAndSettle();
    expect(cleared, 0);
    expect(find.text('清空最近阅读？'), findsNothing);

    await tester.tap(find.byKey(const Key('recents-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空最近阅读…'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('clear-recents-confirm')));
    await tester.pumpAndSettle();
    expect(cleared, 1);
    expect(find.text('已清空最近阅读，收藏和书签仍保留'), findsOneWidget);
  });

  testWidgets('the batch menu is absent when nothing is visible', (
    tester,
  ) async {
    await tester.pumpWidget(
      home([
        _entry(r'C:\Docs\a.pdf', title: 'a.pdf', hidden: true),
      ], onClearRecent: () {}),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recents-menu')), findsNothing);
  });

  testWidgets(
    'clearing hides records, keeps favorites/bookmarks and survives closing a tab',
    (tester) async {
      final a = File.fromUri(dir.uri.resolve('a.pdf'))
        ..writeAsBytesSync(File('testdata/mixed-sizes.pdf').readAsBytesSync());
      final b = File.fromUri(dir.uri.resolve('b.pdf'))
        ..writeAsBytesSync(File('testdata/mixed-sizes.pdf').readAsBytesSync());
      final gone = File.fromUri(dir.uri.resolve('sub/gone.pdf')).path;
      final updated = DateTime(2026, 2, 2);
      await tester.runAsync(() async {
        await RecentsStore.save([
          _entry(
            b.path,
            title: 'b.pdf',
            page: 2,
            pageCount: 3,
            starred: true,
            bookmarks: const [1],
            updatedAt: updated,
          ),
          _entry(
            a.path,
            title: 'a.pdf',
            page: 1,
            pageCount: 3,
            zoom: 1.25,
            starred: true,
            bookmarks: const [0, 2],
            updatedAt: updated,
          ),
          _entry(
            gone,
            title: 'gone.pdf',
            pageCount: 2,
            starred: true,
            hidden: true,
            bookmarks: const [0],
            updatedAt: updated,
          ),
        ]);
        await RecentsStore.saved;
      });

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ReaderApp(initialPaths: [a.path]));
      await waitFor(
        tester,
        () => find.byType(ReaderPage).evaluate().isNotEmpty,
      );
      await settle(tester);
      final opened = tester
          .widgetList<ReaderPage>(find.byType(ReaderPage))
          .first
          .controller;
      final openedPageCount = opened.pageCount;
      if (!opened.usingMock) expect(openedPageCount, 3);
      await tester.tap(find.byTooltip('主页'));
      await waitFor(
        tester,
        () => find.byType(StartScreen).evaluate().isNotEmpty,
      );
      await settle(tester);
      expect(find.text('a.pdf'), findsOneWidget);
      expect(find.text('b.pdf'), findsOneWidget);
      expect(find.text('gone.pdf'), findsNothing);

      await tester.tap(find.byKey(const Key('recents-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空最近阅读…'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clear-recents-confirm')));
      await settle(tester, turns: 10);
      expect(find.text('a.pdf'), findsNothing);
      expect(find.text('b.pdf'), findsNothing);
      expect(find.text('还没有阅读记录'), findsOneWidget);
      expect(a.existsSync(), isTrue);
      expect(b.existsSync(), isTrue);

      await waitForSave(tester, RecentsStore.saved);
      final afterClear = await tester.runAsync(RecentsStore.load);
      expect(afterClear, hasLength(3));
      final savedA = afterClear!.firstWhere((entry) => entry.path == a.path);
      expect(savedA.hidden, isTrue);
      expect(savedA.starred, isTrue);
      expect(savedA.bookmarks, [0, 2]);
      expect(savedA.page, 1);
      expect(savedA.pageCount, openedPageCount);
      expect(savedA.zoom, 1.25);
      final savedB = afterClear.firstWhere((entry) => entry.path == b.path);
      expect(savedB.hidden, isTrue);
      expect(savedB.starred, isTrue);
      expect(savedB.bookmarks, [1]);
      expect(savedB.page, 2);
      final savedGone = afterClear.firstWhere((entry) => entry.path == gone);
      expect(savedGone.hidden, isTrue);
      expect(savedGone.starred, isTrue);
      expect(savedGone.bookmarks, [0]);

      await tester.tap(find.text('收藏'));
      await settle(tester, turns: 2);
      expect(find.text('a.pdf'), findsOneWidget);
      expect(find.text('b.pdf'), findsOneWidget);
      expect(find.text('gone.pdf'), findsOneWidget);
      await tester.tap(find.text('最近阅读'));
      await settle(tester, turns: 2);

      await tester.tap(find.byTooltip('返回 a.pdf'));
      await waitFor(
        tester,
        () => find.byType(ReaderPage).evaluate().isNotEmpty,
      );
      await settle(tester);
      await tester.tap(find.byTooltip('关闭 a.pdf'));
      await settle(tester, turns: 10);
      expect(find.byType(StartScreen), findsOneWidget);
      expect(find.text('a.pdf'), findsNothing);
      await waitForSave(tester, RecentsStore.saved);
      final afterClose = await tester.runAsync(RecentsStore.load);
      expect(
        afterClose!.firstWhere((entry) => entry.path == a.path).hidden,
        isTrue,
      );

      await tester.pumpWidget(const SizedBox());
      await settle(tester, turns: 20);
      await tester.pumpWidget(const ReaderApp());
      await waitFor(
        tester,
        () => find.byType(StartScreen).evaluate().isNotEmpty,
      );
      await settle(tester);
      expect(find.text('a.pdf'), findsNothing);
      expect(find.text('b.pdf'), findsNothing);
      await tester.tap(find.text('收藏'));
      await settle(tester, turns: 2);
      expect(find.text('a.pdf'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await settle(tester, turns: 20);
    },
  );
}
