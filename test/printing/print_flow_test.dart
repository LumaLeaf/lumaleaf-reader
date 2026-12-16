import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/printing/simulated_print_service.dart';
import 'package:lumaleaf_shell/shell.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File copy;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_print_flow_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
    copy = File.fromUri(dir.uri.resolve('watched.pdf'));
    copy.writeAsBytesSync(File('testdata/mixed-sizes.pdf').readAsBytesSync());
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() ready, {
    int turns = 40,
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

  // A mock document has no verified print permission, even on a simulated
  // printer. Only the real SDK can authorize the fixture.
  Future<bool> verifyPreviewOnly(
    WidgetTester tester,
    SimulatedPrintService service,
  ) async {
    if (QuirewiseBindings.tryLoad() != null) return false;
    expect(Platform.environment.containsKey('QUIREWISE_DLL'), isFalse);
    expect(find.textContaining('无法确认此文档的打印权限'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('print-button')),
    );
    expect(button.onPressed, isNull);
    expect(service.startJobCalls, 0);
    await tester.tap(find.byKey(const Key('print-cancel')));
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    var saved = false;
    RecentsStore.saved.then((_) => saved = true);
    await waitFor(tester, () => saved);
    expect(saved, isTrue, reason: 'Recent files were still being saved');
    return true;
  }

  testWidgets(
    'Ctrl+P previews the open session and prints it after the disk file is replaced',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = SimulatedPrintService(
        printers: const [
          SimulatedPrinter(
            id: 'sim-a',
            name: '合成打印机 A',
            isDefault: true,
            duplexSupported: true,
            colorSupported: true,
            dpi: 96,
          ),
        ],
      );
      await tester.pumpWidget(
        ReaderApp(initialPaths: [copy.path], printService: service),
      );
      await waitFor(
        tester,
        () =>
            find.byType(ReaderPage).evaluate().isNotEmpty &&
            find.byType(ReaderToolBar).evaluate().isNotEmpty,
      );
      await settle(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await waitFor(tester, () => find.text('打印预览').evaluate().isNotEmpty);
      expect(find.text('打印预览'), findsOneWidget);
      await waitFor(
        tester,
        () =>
            find.byKey(const Key('print-range-current')).evaluate().isNotEmpty,
      );

      final backup = File('${copy.path}.old');
      copy.renameSync(backup.path);
      copy.writeAsStringSync('replacement that is not a valid PDF');

      await tester.tap(find.byKey(const Key('print-range-current')));
      await settle(tester, turns: 4);
      expect(find.text('打印 1 页'), findsOneWidget);
      if (await verifyPreviewOnly(tester, service)) return;
      await tester.tap(find.byKey(const Key('print-button')));
      await settle(tester, turns: 30);

      expect(service.startJobCalls, 1);
      expect(service.jobs, hasLength(1));
      final job = service.jobs.single;
      expect(job.committed, isTrue);
      expect(job.pages, hasLength(1));
      expect(job.plan.placements.single.documentPage, 0);
      expect(find.textContaining('已提交到打印队列'), findsOneWidget);

      await tester.tap(find.byKey(const Key('print-close')));
      await settle(tester);
      await tester.pumpWidget(const SizedBox());
      await settle(tester, turns: 20);
    },
  );

  testWidgets(
    'P08 twenty preview/cancel cycles keep reading interactive and submit only confirmed pages',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = SimulatedPrintService(
        printers: const [
          SimulatedPrinter(
            id: 'sim-a',
            name: '合成打印机 A',
            isDefault: true,
            duplexSupported: true,
            colorSupported: true,
            dpi: 96,
          ),
        ],
      );
      await tester.pumpWidget(
        ReaderApp(initialPaths: [copy.path], printService: service),
      );
      await waitFor(
        tester,
        () =>
            find.byType(ReaderPage).evaluate().isNotEmpty &&
            find.byType(ReaderToolBar).evaluate().isNotEmpty,
      );
      await settle(tester);

      Future<void> openPreview() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await waitFor(
          tester,
          () => find
              .byKey(const Key('print-range-current'))
              .evaluate()
              .isNotEmpty,
        );
        await settle(tester, turns: 2);
      }

      for (var cycle = 0; cycle < 20; cycle++) {
        await openPreview();
        expect(find.text('打印预览'), findsOneWidget);
        await tester.tap(find.byKey(const Key('print-cancel')));
        await settle(tester, turns: 4);
        await waitFor(
          tester,
          () => find.text('打印预览').evaluate().isEmpty,
          turns: 30,
        );
        expect(find.text('打印预览'), findsNothing);
        expect(service.jobs, isEmpty);
        expect(find.byType(ReaderPage), findsWidgets);
      }

      await openPreview();
      await tester.tap(find.byKey(const Key('print-range-current')));
      await settle(tester, turns: 4);
      if (await verifyPreviewOnly(tester, service)) return;
      await tester.tap(find.byKey(const Key('print-button')));
      await settle(tester, turns: 30);
      expect(service.startJobCalls, 1);
      expect(service.jobs.single.committed, isTrue);
      expect(service.jobs.single.plan.placements, hasLength(1));
      expect(service.jobs.single.pages, hasLength(1));
      await tester.tap(find.byKey(const Key('print-close')));
      await settle(tester);
      await tester.pumpWidget(const SizedBox());
      await settle(tester, turns: 20);
    },
  );
}
