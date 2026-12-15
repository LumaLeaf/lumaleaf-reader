import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/window_geometry.dart';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_window_');
    RecentsStore.testDirectory = dir;
  });
  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  test('first launch centers the default window in the primary display', () {
    final plan = planWindowStart(
      displayAreas: const [Rect.fromLTWH(0, 0, 1920, 1040)],
      primaryArea: const Rect.fromLTWH(0, 0, 1920, 1040),
    );
    expect(plan.center, isTrue);
    expect(plan.maximized, isFalse);
    expect(plan.bounds.size, const Size(1280, 820));
    expect(plan.bounds.left, 320);
    expect(plan.bounds.top, 110);
  });

  test(
    'a saved window on a still-connected second display keeps its position',
    () {
      const second = Rect.fromLTWH(1920, 0, 2560, 1400);
      final saved = WindowGeometry(
        bounds: const Rect.fromLTWH(2000, 100, 1200, 800),
        maximized: true,
      );
      final plan = planWindowStart(
        saved: saved,
        displayAreas: const [Rect.fromLTWH(0, 0, 1920, 1040), second],
        primaryArea: const Rect.fromLTWH(0, 0, 1920, 1040),
      );
      expect(plan.center, isFalse);
      expect(plan.maximized, isTrue);
      expect(plan.bounds, saved.bounds);
    },
  );

  test('an unplugged display moves the window into the primary display', () {
    final saved = WindowGeometry(
      bounds: const Rect.fromLTWH(3000, 100, 1200, 900),
      maximized: true,
    );
    final plan = planWindowStart(
      saved: saved,
      displayAreas: const [Rect.fromLTWH(0, 0, 1920, 1040)],
      primaryArea: const Rect.fromLTWH(0, 0, 1920, 1040),
    );
    expect(plan.center, isFalse);
    expect(plan.maximized, isTrue);
    expect(plan.bounds.size, const Size(1200, 900));
    expect(plan.bounds.left, 360);
    expect(plan.bounds.top, 70);
  });

  test(
    'smaller resolution clamps a window that would otherwise hang off-screen',
    () {
      final saved = WindowGeometry(
        bounds: const Rect.fromLTWH(100, 50, 1280, 820),
        maximized: false,
      );
      final plan = planWindowStart(
        saved: saved,
        displayAreas: const [Rect.fromLTWH(0, 0, 1024, 768)],
        primaryArea: const Rect.fromLTWH(0, 0, 1024, 768),
      );
      expect(plan.bounds.left, 0);
      expect(plan.bounds.top, 0);
      expect(plan.bounds.width, 1024);
      expect(plan.bounds.height, 768);
      expect(plan.minimumSize, const Size(900, 600));
    },
  );

  test('a negative off-screen position is clamped into the display', () {
    final saved = WindowGeometry(
      bounds: const Rect.fromLTWH(-500, -300, 1200, 800),
      maximized: false,
    );
    final plan = planWindowStart(
      saved: saved,
      displayAreas: const [Rect.fromLTWH(0, 0, 1920, 1040)],
      primaryArea: const Rect.fromLTWH(0, 0, 1920, 1040),
    );
    expect(plan.bounds.left, 0);
    expect(plan.bounds.top, 0);
    expect(plan.bounds.size, const Size(1200, 800));
  });

  test('a small display below the usual minimum still fits', () {
    final plan = planWindowStart(
      displayAreas: const [Rect.fromLTWH(0, 0, 800, 500)],
      primaryArea: const Rect.fromLTWH(0, 0, 800, 500),
    );
    expect(plan.bounds.size, const Size(800, 500));
    expect(plan.minimumSize, const Size(800, 500));
    expect(plan.center, isTrue);
  });

  test('geometry round-trips and corrupt files fall back to null', () async {
    const geometry = WindowGeometry(
      bounds: Rect.fromLTWH(10.5, 20.25, 1300, 900),
      maximized: true,
    );
    await WindowGeometryStore.save(geometry);
    final loaded = await WindowGeometryStore.load();
    expect(loaded, isNotNull);
    expect(loaded!.bounds, geometry.bounds);
    expect(loaded.maximized, isTrue);

    WindowGeometryStore.saveSync(
      const WindowGeometry(
        bounds: Rect.fromLTWH(1, 2, 1000, 700),
        maximized: false,
      ),
    );
    final synced = await WindowGeometryStore.load();
    expect(synced!.bounds, const Rect.fromLTWH(1, 2, 1000, 700));

    final file = File('${dir.path}/window.json');
    file.writeAsStringSync('not json');
    expect(await WindowGeometryStore.load(), isNull);
  });
}
