import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';

void main() {
  late FocusNode search;
  String? opened;
  setUp(() {
    search = FocusNode();
    opened = null;
  });
  tearDown(() => search.dispose());

  Widget home({double density = 1, bool dark = false, List<String>? paths}) {
    bool grid = false;
    final docs = [
      for (final name in paths ?? ['Moon.pdf', 'Earth.pdf'])
        RecentEntry(
          path: name,
          title: name.split("/").last,
          pageCount: 48,
          page: name == 'Moon.pdf' ? 11 : 19,
          zoom: 1,
          updatedAt: DateTime(2026, 1, name == 'Moon.pdf' ? 2 : 1),
        ),
    ];
    return MaterialApp(
      home: Scaffold(
        body: Focus(
          autofocus: true,
          child: StatefulBuilder(
            builder: (_, update) => StartScreen(
              recents: docs,
              colors: dark ? InkColors.dark : InkColors.light,
              searchFocus: search,
              density: density,
              grid: grid,
              onGrid: (value) => update(() => grid = value),
              onRemove: (path) =>
                  update(() => docs.removeWhere((e) => e.path == path)),
              onStar: (path) => update(() {
                final index = docs.indexWhere((e) => e.path == path);
                docs[index] = docs[index].toggleStar();
              }),
              onOpenPath: (path) => opened = path,
              onChooseFile: () => opened = 'choose',
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('recent list, progress sorting, favorite, grid and menu', (
    tester,
  ) async {
    await tester.pumpWidget(home());
    expect(find.text('12 / 48 页'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Moon.pdf')).dy,
      lessThan(tester.getTopLeft(find.text('Earth.pdf')).dy),
    );
    await tester.tap(find.text('阅读进度'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Moon.pdf')).dy,
      greaterThan(tester.getTopLeft(find.text('Earth.pdf')).dy),
    );
    await tester.tap(find.byTooltip('添加收藏').first);
    await tester.pumpAndSettle();
    expect(opened, isNull);
    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(find.text('Moon.pdf'), findsNothing);
    expect(find.text('Earth.pdf'), findsOneWidget);
    await tester.tap(find.byTooltip('网格视图'));
    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从最近阅读移除'));
    await tester.pumpAndSettle();
    expect(find.text('暂无收藏'), findsOneWidget);
  });

  testWidgets('search focus, case insensitive match, enter and escape', (
    tester,
  ) async {
    await tester.pumpWidget(home());
    search.requestFocus();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'xx');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的文档'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'moon');
    await tester.pumpAndSettle();
    expect(find.text('Earth.pdf'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(opened, 'Moon.pdf');
    search.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Earth.pdf'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets('compact dark and wide layouts preserve controls', (
    tester,
  ) async {
    addTearDown(() => tester.view.reset());
    tester.view.devicePixelRatio = 1;
    for (final width in [460.0, 720.0, 1360.0]) {
      tester.view.physicalSize = Size(width, 600);
      await tester.pumpWidget(
        home(density: width < 800 ? 0.85 : 1.15, dark: true),
      );
      search.requestFocus();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('网格视图'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('列表视图'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('keyboard navigation opens the highlighted recent file', (
    t,
  ) async {
    await t.pumpWidget(home());
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(opened, 'Earth.pdf');
  });
  testWidgets(
    'duplicate names show distinctive folders and support path searches',
    (t) async {
      await t.pumpWidget(
        home(paths: ['D:/North/doc/report.pdf', 'E:/South/doc/report.pdf']),
      );
      expect(find.text('North / doc'), findsOneWidget);
      expect(find.text('South / doc'), findsOneWidget);
      search.requestFocus();
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'report');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      await t.testTextInput.receiveAction(TextInputAction.done);
      expect(opened, 'E:/South/doc/report.pdf');
      await t.enterText(find.byType(TextField), 'north');
      await t.pumpAndSettle();
      expect(find.text('South / doc'), findsNothing);
      expect(find.text('North / doc'), findsOneWidget);
    },
  );
}
