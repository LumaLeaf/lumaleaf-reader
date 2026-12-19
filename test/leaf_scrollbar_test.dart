import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/leaf_scrollbar.dart';

/// The one scrollbar painted by [LeafScrollbar] and the box it paints on.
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

/// Finds the thumb through its public hit test so the checks cover what the
/// pointer can actually grab, not just the configured thickness.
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
  expect(top, isNotNull, reason: 'the thumb should be visible');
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

Widget _host({
  required ScrollController controller,
  required Widget child,
  InkColors colors = InkColors.light,
}) {
  return MaterialApp(
    theme: ThemeData(platform: TargetPlatform.windows),
    home: Scaffold(
      body: LeafScrollbar(controller: controller, colors: colors, child: child),
    ),
  );
}

Widget _list(ScrollController controller) => ListView.builder(
  controller: controller,
  itemExtent: 40,
  itemCount: 60,
  itemBuilder: (_, index) => Text('row $index'),
);

Widget _grid(ScrollController controller) => GridView.builder(
  controller: controller,
  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: 4,
    mainAxisExtent: 80,
  ),
  itemCount: 60,
  itemBuilder: (_, index) => Text('cell $index'),
);

void main() {
  late ScrollController controller;
  setUp(() => controller = ScrollController());
  tearDown(() => controller.dispose());

  testWidgets('windows paints one resting thumb clear of content edges', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(controller: controller, child: _list(controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate((widget) => widget is RawScrollbar),
      findsOneWidget,
      reason: 'desktop must not add a second automatic scrollbar',
    );
    final view = tester.getRect(find.byType(ListView));
    expect(view.width, 800 - LeafScrollbar.gutter);

    final painter = _painter(tester).painter;
    expect(painter.color, InkColors.light.scrollbar);
    expect(painter.thickness, 8);
    expect(painter.mainAxisMargin, 10);
    expect(painter.crossAxisMargin, 6);
    expect(painter.radius, const Radius.circular(8));
    expect(painter.trackColor.a, 0);

    final thumb = _thumb(tester);
    expect(thumb.width, closeTo(8, .6));
    expect(thumb.left, closeTo(800 - 6 - 8, .6));
    expect(thumb.left, greaterThan(view.right));
    expect(thumb.top, closeTo(10, .6));

    // Resting thumb stays put instead of fading out after scrolling stops.
    await tester.pump(const Duration(seconds: 2));
    expect(_thumb(tester).width, closeTo(8, .6));
  });

  testWidgets('gutter is reserved without scrolling on a grid too', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(controller: controller, child: _grid(controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate((widget) => widget is RawScrollbar),
      findsOneWidget,
    );
    final view = tester.getRect(find.byType(GridView));
    expect(view.width, 800 - LeafScrollbar.gutter);
    final thumb = _thumb(tester);
    expect(thumb.left, greaterThan(view.right));
  });

  testWidgets('dark theme uses the dark scrollbar token at rest', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        controller: controller,
        colors: InkColors.dark,
        child: _list(controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(_painter(tester).painter.color, InkColors.dark.scrollbar);
    expect(_thumb(tester).left, closeTo(800 - 6 - 8, .6));
  });

  testWidgets('hover and drag widen and darken the same single thumb', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(controller: controller, child: _list(controller)),
    );
    await tester.pumpAndSettle();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    final box = _painter(tester).box;
    final thumb = _thumb(tester);
    final grab = box.localToGlobal(thumb.center);
    await mouse.moveTo(grab);
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate((widget) => widget is RawScrollbar),
      findsOneWidget,
    );
    final hovered = _thumb(tester);
    expect(hovered.width, closeTo(10, .6));
    expect(hovered.left, closeTo(800 - 6 - 10, .6));
    expect(_painter(tester).painter.thickness, 10);
    expect(
      _painter(tester).painter.color,
      InkColors.light.text.withValues(alpha: .42),
    );

    await mouse.down(grab);
    await tester.pump();
    await mouse.moveBy(const Offset(0, 60));
    await tester.pump();

    expect(controller.offset, greaterThan(0));
    expect(_painter(tester).painter.thickness, 10);
    expect(
      _painter(tester).painter.color,
      InkColors.light.text.withValues(alpha: .58),
    );

    await mouse.up();
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(_painter(tester).painter.color, InkColors.light.scrollbar);
    expect(controller.offset, greaterThan(0));
  });
}
