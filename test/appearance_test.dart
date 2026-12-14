import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/appearance.dart';
import 'package:lumaleaf_reader/reader/update_schedule.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File file;
  late Appearance prefs;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('graphite_prefs_');
    file = File.fromUri(dir.uri.resolve('appearance.json'));
    prefs = Appearance(file: file);
  });

  tearDown(() {
    prefs.dispose();
    dir.deleteSync(recursive: true);
  });

  test('Force dark only overrides a single session', () async {
    prefs.forceDark();
    prefs.grid = true;
    expect(prefs.dark, isTrue);
    await prefs.saved;
    final reopened = Appearance(file: file);
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.dark, isFalse);
    expect(reopened.grid, isTrue);
  });

  test('Corrupt settings do not interfere with reading', () async {
    await file.writeAsString('{');
    await prefs.load();
    expect(prefs.colors, InkColors.light);
    await file.writeAsString(
      '{"mode":"dark","density":234,"theme":false,"grid":3}',
    );
    await prefs.load();
    expect(prefs.colors, InkColors.dark);
    expect(prefs.density, 1);
    expect(prefs.grid, isFalse);
  });

  test(
    'Update preferences and last successful check survive restart',
    () async {
      expect(prefs.updates.frequency, UpdateFrequency.manual);
      final checked = DateTime.utc(2026, 12, 14, 12);
      prefs.updates.select(UpdateFrequency.weekly);
      prefs.updates.checked(now: checked);
      await prefs.saved;
      final reopened = Appearance(file: file);
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.updates.frequency, UpdateFrequency.weekly);
      expect(reopened.updates.lastCheck, checked);
    },
  );

  testWidgets(
    'Windows update settings work in a narrow, dark window',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 430));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      prefs.forceDark();
      prefs.showSettings(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('软件更新'));
      await tester.pumpAndSettle();
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('尚未检查'), findsOneWidget);
      for (final frequency in [
        UpdateFrequency.daily,
        UpdateFrequency.weekly,
        UpdateFrequency.manual,
      ]) {
        await tester.tap(find.text(frequency.label));
        await tester.pumpAndSettle();
        expect(prefs.updates.frequency, frequency);
      }
      await tester.ensureVisible(find.text('完成'));
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await waitForWrites(tester, prefs);
    },
    skip: !Platform.isWindows,
  );

  testWidgets('Narrow settings can scroll to the final controls', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 430));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    prefs.showSettings(tester.element(find.byType(Scaffold)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('完成'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('外观设置'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Dialog applies preferences immediately and persists the last selection',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = tester.element(find.byType(Scaffold));
      prefs.showSettings(context);
      await tester.pumpAndSettle();
      Future<void> choose(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await choose('深色');
      expect(prefs.dark, isTrue);
      await choose('米色');
      await choose('宽松');
      await choose('星云');
      expect(prefs.colors.accent, InkPalette.nebula.accent(true));
      expect(prefs.colors.canvas, const Color(0xFFE6E2D4));
      expect(prefs.density, 1.15);
      await choose('完成');
      expect(find.text('外观设置'), findsNothing);
      await waitForWrites(tester, prefs);
      await tester.runAsync(() async {
        final other = Appearance(file: file);
        addTearDown(other.dispose);
        await other.load();
        expect(other.colors.accent, prefs.colors.accent);
        expect(other.colors.canvas, prefs.colors.canvas);
        expect(other.density, prefs.density);
      });
      prefs.showSettings(context);
      await tester.pumpAndSettle();
      await choose('恢复默认');
      expect(prefs.colors, InkColors.light);
      await choose('完成');
      await waitForWrites(tester, prefs);
    },
  );
}

Future<void> waitForWrites(WidgetTester tester, Appearance prefs) async {
  var complete = false;
  prefs.saved.then((_) => complete = true);
  for (var turn = 0; !complete && turn < 100; turn++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(complete, isTrue);
}
