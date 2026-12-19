import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/leaf_scrollbar.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';

({ScrollbarPainter painter, RenderBox box}) _painter(WidgetTester tester) {
  final finder = find.byWidgetPredicate(
    (widget) =>
        widget is CustomPaint && widget.foregroundPainter is ScrollbarPainter,
  );
  expect(finder, findsOneWidget);
  final element = finder.evaluate().single;
  return (
    painter:
        (element.widget as CustomPaint).foregroundPainter! as ScrollbarPainter,
    box: element.renderObject! as RenderBox,
  );
}

Rect _thumb(WidgetTester tester) {
  final (:painter, :box) = _painter(tester);
  final size = box.size;
  bool hit(double x, double y) => painter.hitTestOnlyThumbInteractive(
    Offset(x, y),
    PointerDeviceKind.mouse,
  );
  double? top, bottom;
  final centerX = size.width - 6 - 4;
  for (var y = 0.0; y <= size.height; y += .5) {
    if (hit(centerX, y)) {
      top ??= y;
      bottom = y;
    }
  }
  expect(top, isNotNull, reason: 'the scrollbar thumb should be visible');
  final midY = (top! + bottom!) / 2;
  double? left, right;
  for (var x = 0.0; x <= size.width; x += .5) {
    if (hit(x, midY)) {
      left ??= x;
      right = x;
    }
  }
  return Rect.fromLTRB(left!, top, right!, bottom);
}

Rect _global(WidgetTester tester, Rect local) {
  final origin = _painter(tester).box.localToGlobal(Offset.zero);
  return local.shift(origin);
}

List<RecentEntry> _docs(int count) => [
  for (var i = 0; i < count; i++)
    RecentEntry(
      path: 'C:/Docs/Document-$i.pdf',
      title: 'Document-$i.pdf',
      pageCount: 20,
      page: i % 20,
      zoom: 1,
      updatedAt: DateTime(2026, 1, 1).add(Duration(minutes: i)),
    ),
];

class _Home extends StatefulWidget {
  const _Home({required this.docs, required this.search});

  final List<RecentEntry> docs;
  final FocusNode search;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  bool grid = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: StartScreen(
        recents: widget.docs,
        colors: InkColors.light,
        onOpenPath: (_) {},
        onChooseFile: () {},
        searchFocus: widget.search,
        density: 1,
        grid: grid,
        onGrid: (value) => setState(() => grid = value),
        onRemove: (_) {},
        onStar: (_) {},
      ),
    );
  }
}

void main() {
  testWidgets('recent rows keep their actions out of the scrollbar gutter', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1464, 946);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final search = FocusNode();
    addTearDown(search.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: _Home(docs: _docs(32), search: search),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate((widget) => widget is RawScrollbar),
      findsOneWidget,
    );
    final list = tester.getRect(find.byType(ListView));
    expect(list.left, closeTo(102, .01));
    expect(list.width, closeTo(1260 - LeafScrollbar.gutter, .01));

    final bar = _painter(tester).box;
    expect(bar.size.width, closeTo(1260, .01));
    expect(bar.localToGlobal(Offset.zero).dx, closeTo(102, .01));

    final thumb = _global(tester, _thumb(tester));
    expect(thumb.width, closeTo(8, .6));
    expect(thumb.left, greaterThan(list.right + 8));
    expect(thumb.top, closeTo(bar.localToGlobal(Offset.zero).dy + 10, .6));

    // Row content and trailing actions end at the list edge, before the bar.
    final more = find.byTooltip('更多操作');
    expect(more, findsWidgets);
    for (var i = 0; i < more.evaluate().length; i++) {
      final rect = tester.getRect(more.at(i));
      expect(rect.right, lessThanOrEqualTo(list.right + .01));
      expect(rect.right, lessThan(thumb.left));
    }
    for (var i = 28; i < 32; i++) {
      final rect = tester.getRect(
        find.byKey(ValueKey('C:/Docs/Document-$i.pdf')),
      );
      expect(rect.right, closeTo(list.right, .01));
      expect(rect.right, lessThan(thumb.left));
    }
    // The toolbar shares the row width, keeping its view switches aligned.
    expect(
      tester.getRect(find.byTooltip('网格视图')).right,
      closeTo(list.right, .01),
    );

    // At the bottom of the list the rounded end still clears the window edge.
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final bottom = _global(tester, _thumb(tester));
    expect(bottom.bottom, closeTo(946 - 10, .7));
    expect(bottom.top, greaterThan(bar.localToGlobal(Offset.zero).dy + 10));

    // Leaving the thumb resting: it stays visible after the scroll stops.
    await tester.pump(const Duration(seconds: 2));
    expect(_global(tester, _thumb(tester)).bottom, closeTo(946 - 10, .7));

    // Grid view keeps the same single scrollbar in the same gutter.
    await tester.tap(find.byTooltip('网格视图'));
    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsOneWidget);
    expect(
      find.byWidgetPredicate((widget) => widget is RawScrollbar),
      findsOneWidget,
    );
    final grid = tester.getRect(find.byType(GridView));
    expect(grid.left, closeTo(102, .01));
    expect(grid.width, closeTo(1260 - LeafScrollbar.gutter, .01));
    final gridThumb = _global(tester, _thumb(tester));
    expect(gridThumb.left, greaterThan(grid.right + 8));
    for (final element in find.byType(GestureDetector).evaluate()) {
      final key = (element.widget as GestureDetector).key;
      if (key is! ValueKey<String> || !key.value.startsWith('C:/Docs/')) {
        continue;
      }
      final box = element.renderObject! as RenderBox;
      expect(
        box.localToGlobal(Offset.zero).dx + box.size.width,
        lessThanOrEqualTo(grid.right + .01),
      );
    }
  });

  testWidgets('hovering a row action does not capture the scrollbar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1464, 946);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final search = FocusNode();
    addTearDown(search.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: _Home(docs: _docs(32), search: search),
      ),
    );
    await tester.pumpAndSettle();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    await mouse.moveTo(tester.getCenter(find.byTooltip('更多操作').first));
    await tester.pumpAndSettle();
    expect(_painter(tester).painter.color, InkColors.light.scrollbar);
    expect(_global(tester, _thumb(tester)).width, closeTo(8, .6));

    await mouse.moveTo(_global(tester, _thumb(tester)).center);
    await tester.pumpAndSettle();
    expect(
      _painter(tester).painter.color,
      InkColors.light.text.withValues(alpha: .42),
    );
    expect(_global(tester, _thumb(tester)).width, closeTo(10, .6));
  });
}
