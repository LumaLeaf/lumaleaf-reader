import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/reader_input.dart';

void main() {
  const pointer = Offset(360, 260);
  late ScrollController x, y;
  late int zooms, focus;
  late List<int> turns;

  setUp(() {
    x = ScrollController();
    y = ScrollController();
    zooms = focus = 0;
    turns = [];
  });
  tearDown(() {
    x.dispose();
    y.dispose();
  });

  Future<void> canvas(
    WidgetTester t, {
    bool hand = false,
    bool reduce = false,
    bool single = false,
  }) {
    return t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: ReaderInput(
            vertical: y,
            horizontal: x,
            hand: hand,
            onZoom: (_) => zooms++,
            onFocus: () => focus++,
            onTurn: single ? turns.add : null,
            child: SingleChildScrollView(
              controller: x,
              scrollDirection: Axis.horizontal,
              child: SingleChildScrollView(
                controller: y,
                child: const SizedBox(width: 2000, height: 3000),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> wheel(WidgetTester t, double dy) => t.sendEventToBinding(
    PointerScrollEvent(position: pointer, scrollDelta: Offset(0, dy)),
  );

  testWidgets(
    'a burst accumulates once, reverses immediately and clamps at the edge',
    (t) async {
      await canvas(t);
      await wheel(t, 120);
      await wheel(t, 120);
      await t.pump();
      await t.pump(const Duration(milliseconds: 35));
      expect(y.offset, inExclusiveRange(0, 240));
      await t.pumpAndSettle();
      expect(y.offset, 240);
      await wheel(t, 180);
      await t.pump();
      await t.pump(const Duration(milliseconds: 25));
      final midway = y.offset;
      await wheel(t, -100);
      await t.pumpAndSettle();
      expect(y.offset, closeTo(midway - 100, 0.01));
      await wheel(t, -1000);
      await t.pumpAndSettle();
      expect(y.offset, 0);
      expect(x.offset, 0);
    },
  );

  testWidgets(
    'small deltas, reduced motion and shift scrolling track the input directly',
    (t) async {
      await canvas(t);
      await wheel(t, 2.5);
      expect(y.offset, 2.5);
      await canvas(t, reduce: true);
      await wheel(t, 90);
      expect(y.offset, 92.5);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await wheel(t, 80);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(x.offset, 80);
      expect(y.offset, 92.5);
    },
  );

  testWidgets(
    'zoom cancels momentum and single page turns only at the boundary',
    (t) async {
      await canvas(t, single: true);
      await wheel(t, -120);
      expect(turns, [-1]);
      await wheel(t, 120);
      await t.pump();
      await t.pump(const Duration(milliseconds: 22));
      final midway = y.offset;
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await wheel(t, -120);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      expect(zooms, 1);
      expect(y.offset, midway);
      expect(turns, [-1]);
      y.jumpTo(y.position.maxScrollExtent);
      await wheel(t, 120);
      expect(turns, [-1, 1]);
    },
  );

  testWidgets(
    'hand, middle mouse, release, cancellation and scrollbar margins',
    (t) async {
      await canvas(t);
      Future<TestGesture> start({
        int button = kPrimaryMouseButton,
        Offset pos = pointer,
      }) => t.startGesture(pos, kind: PointerDeviceKind.mouse, buttons: button);
      var drag = await start();
      await drag.moveBy(const Offset(-40, -80));
      await drag.up();
      expect((x.offset, y.offset), (0.0, 0.0));
      drag = await start(button: kMiddleMouseButton);
      await drag.moveBy(const Offset(-40, -80));
      await drag.up();
      expect((x.offset, y.offset), (40.0, 80.0));
      await canvas(t, hand: true);
      drag = await start();
      await drag.moveBy(const Offset(-30, -20));
      expect((x.offset, y.offset), (70.0, 100.0));
      await canvas(t, hand: false);
      await drag.moveBy(const Offset(-80, -60));
      await drag.up();
      expect((x.offset, y.offset), (70.0, 100.0));
      await canvas(t, hand: true);
      drag = await start();
      await drag.cancel();
      drag = await start(pos: const Offset(795, 100));
      await drag.moveBy(const Offset(-60, -40));
      await drag.up();
      expect(x.offset, 70);
      expect(focus, 5);
    },
  );
}
