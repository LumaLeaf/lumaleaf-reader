import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';
import 'package:lumaleaf_shell/shell.dart';

import 'wait_for_save.dart';

RecentEntry _entry(
  String path, {
  required String title,
  bool starred = false,
  bool hidden = false,
  int page = 0,
  int pageCount = 5,
  List<int> bookmarks = const [],
}) => RecentEntry(
  path: path,
  title: title,
  pageCount: pageCount,
  page: page,
  zoom: 1,
  updatedAt: DateTime(2026, 1, 1),
  starred: starred,
  hidden: hidden,
  bookmarks: bookmarks,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late FocusNode search;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_history_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
    search = FocusNode();
  });

  tearDown(() {
    search.dispose();
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Widget home(
    List<RecentEntry> docs, {
    ValueChanged<String>? onRemove,
    ValueChanged<String>? onForget,
    ValueChanged<String>? onOpen,
  }) => MaterialApp(
    home: Scaffold(
      body: StartScreen(
        recents: docs,
        colors: InkColors.light,
        searchFocus: search,
        density: 1,
        grid: false,
        onGrid: (_) {},
        onRemove: onRemove ?? (_) {},
        onStar: (_) {},
        onOpenPath: onOpen ?? (_) {},
        onChooseFile: () {},
        onForget: onForget,
      ),
    ),
  );

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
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

  Future<void> settle(WidgetTester tester, {int turns = 10}) async {
    for (var turn = 0; turn < turns; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  test(
    'hidden recent records migrate and round-trip with stars and bookmarks',
    () async {
      final legacy = RecentEntry.fromJson({
        'path': r'C:\Docs\legacy.pdf',
        'title': 'legacy.pdf',
        'pageCount': 5,
        'page': 1,
        'zoom': 1,
        'updatedAt': '2026-01-01T00:00:00.000',
      });
      expect(legacy.hidden, isFalse);

      final entry = _entry(
        r'C:\Docs\hidden.pdf',
        title: 'hidden.pdf',
        starred: true,
        hidden: true,
        bookmarks: const [1, 3],
      );
      expect(entry.toggleStar().hidden, isTrue);
      expect(entry.withHidden(false).hidden, isFalse);
      expect(entry.toJson()['hidden'], isTrue);
      await RecentsStore.save([entry]);
      await RecentsStore.saved;
      final loaded = await RecentsStore.load();
      expect(loaded, hasLength(1));
      expect(loaded.single.hidden, isTrue);
      expect(loaded.single.starred, isTrue);
      expect(loaded.single.bookmarks, [1, 3]);
    },
  );

  testWidgets('hidden entries leave recent but remain reachable in favorites', (
    tester,
  ) async {
    final docs = [
      _entry(r'C:\Docs\Visible.pdf', title: 'Visible.pdf'),
      _entry(r'C:\Docs\Hidden.pdf', title: 'Hidden.pdf', hidden: true),
      _entry(
        r'C:\Docs\Saved.pdf',
        title: 'Saved.pdf',
        hidden: true,
        starred: true,
      ),
    ];
    await tester.pumpWidget(home(docs));
    expect(find.text('Visible.pdf'), findsOneWidget);
    expect(find.text('Hidden.pdf'), findsNothing);
    expect(find.text('Saved.pdf'), findsNothing);
    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(find.text('Saved.pdf'), findsOneWidget);
    expect(find.text('Visible.pdf'), findsNothing);
    expect(find.text('Hidden.pdf'), findsNothing);
  });

  testWidgets(
    'remove hides with a notice and forget lists exactly what is deleted',
    (tester) async {
      final path = r'C:\Docs\Moon.pdf';
      final doc = _entry(
        path,
        title: 'Moon.pdf',
        starred: true,
        page: 2,
        pageCount: 5,
        bookmarks: const [1, 3],
      );
      final removed = <String>[];
      final forgotten = <String>[];
      await tester.pumpWidget(
        home([doc], onRemove: removed.add, onForget: forgotten.add),
      );
      await openMenu(tester);
      await tester.tap(find.text('从最近阅读移除'));
      await tester.pumpAndSettle();
      expect(removed, [path]);
      expect(forgotten, isEmpty);
      expect(find.text('已从最近阅读移除，收藏和书签仍保留'), findsOneWidget);

      await openMenu(tester);
      await tester.tap(find.text('忘记此文档…'));
      await tester.pumpAndSettle();
      expect(find.text('忘记此文档？'), findsOneWidget);
      expect(find.textContaining('阅读进度（第 3 / 5 页）'), findsOneWidget);
      expect(find.textContaining('收藏（已收藏）'), findsOneWidget);
      expect(find.textContaining('2 个书签'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(forgotten, isEmpty);

      await openMenu(tester);
      await tester.tap(find.text('忘记此文档…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('忘记'));
      await tester.pumpAndSettle();
      expect(forgotten, [path]);
      expect(find.text('已忘记此文档的本地记录'), findsOneWidget);
    },
  );

  testWidgets('hiding and forgetting survive closing and reopening the app', (
    tester,
  ) async {
    final pdf = File.fromUri(dir.uri.resolve('Moon.pdf'));
    pdf.writeAsBytesSync(File('testdata/mixed-sizes.pdf').readAsBytesSync());
    final entry = _entry(
      pdf.path,
      title: 'Moon.pdf',
      starred: true,
      page: 1,
      pageCount: 3,
      bookmarks: const [1],
    );
    await tester.runAsync(() async {
      await RecentsStore.save([entry]);
      await RecentsStore.saved;
    });
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> openApp({bool withFile = false}) async {
      await tester.pumpWidget(
        ReaderApp(initialPaths: withFile ? [pdf.path] : const []),
      );
      await waitFor(
        tester,
        () =>
            find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
            (withFile
                ? find.byType(ReaderPage).evaluate().isNotEmpty
                : find.byType(StartScreen).evaluate().isNotEmpty),
      );
      await settle(tester, turns: 4);
    }

    await openApp(withFile: true);
    await tester.tap(find.byTooltip('主页'));
    await waitFor(tester, () => find.byType(StartScreen).evaluate().isNotEmpty);
    expect(find.text('Moon.pdf'), findsWidgets);
    await tester.tap(find.byTooltip('更多操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('从最近阅读移除'));
    await settle(tester, turns: 6);
    expect(find.text('Moon.pdf'), findsNothing);
    await tester.tap(find.text('收藏'));
    await settle(tester, turns: 2);
    expect(find.text('Moon.pdf'), findsOneWidget);
    await waitForSave(tester, RecentsStore.saved);
    final hidden = await tester.runAsync(RecentsStore.load);
    expect(hidden!.single.hidden, isTrue);
    await settle(tester);

    await tester.pumpWidget(const SizedBox());
    await settle(tester, turns: 20);
    await openApp();
    expect(find.text('Moon.pdf'), findsNothing);
    await tester.tap(find.text('收藏'));
    await settle(tester, turns: 2);
    expect(find.text('Moon.pdf'), findsOneWidget);

    await tester.tap(find.byTooltip('更多操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('忘记此文档…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('忘记'));
    await settle(tester, turns: 8);
    expect(find.text('Moon.pdf'), findsNothing);
    await waitForSave(tester, RecentsStore.saved);
    final forgotten = await tester.runAsync(RecentsStore.load);
    expect(forgotten, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await settle(tester, turns: 20);
    await openApp();
    expect(find.text('Moon.pdf'), findsNothing);
    await tester.tap(find.text('收藏'));
    await settle(tester, turns: 2);
    expect(find.text('Moon.pdf'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await settle(tester, turns: 20);
  });
}
