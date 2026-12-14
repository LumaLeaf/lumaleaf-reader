import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/commands/shortcut_dialog.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';
import 'package:lumaleaf_shell/shell.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_shortcut_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> pumpApp(WidgetTester tester, Widget app) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
  }

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    for (var turn = 0; turn < 20; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (ready()) return;
    }
  }

  Future<void> openDocument(WidgetTester tester, {bool dark = false}) async {
    final path = File('testdata/mixed-sizes.pdf').absolute.path;
    await pumpApp(tester, ReaderApp(initialPaths: [path], initialDark: dark));
    await waitFor(
      tester,
      () =>
          find.byType(ReaderPage).evaluate().isNotEmpty &&
          find.byType(ReaderToolBar).evaluate().isNotEmpty,
    );
    await waitFor(tester, () {
      if (find.byType(ReaderToolBar).evaluate().isEmpty) return false;
      return tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).pages > 0;
    });
  }

  testWidgets('F1 works on home and restores focus after closing', (
    tester,
  ) async {
    await pumpApp(tester, const ReaderApp());
    await waitFor(tester, () => find.byType(StartScreen).evaluate().isNotEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsOneWidget);
    expect(find.text('打开文件…'), findsOneWidget);
    expect(find.text('上一页'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('reader F1 opens the reference and leaves the document intact', (
    tester,
  ) async {
    await openDocument(tester);
    final before = tester.widget<ReaderToolBar>(find.byType(ReaderToolBar));
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsOneWidget);
    expect(find.text('上一页'), findsOneWidget);
    expect(find.text('放大'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsNothing);
    final after = tester.widget<ReaderToolBar>(find.byType(ReaderToolBar));
    expect(after.page, before.page);
    expect(after.pages, before.pages);
    expect(after.zoom, before.zoom);
    // Focus returned to the document, so the next single-key command works.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.pump();
    expect(
      tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).handActive,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.pump();
  });

  testWidgets('space is a hold command instead of a toggle', (tester) async {
    await openDocument(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(
      tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).handActive,
      isTrue,
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(
      tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).handActive,
      isFalse,
    );
  });

  testWidgets('F1 is not intercepted while an IME is composing', (
    tester,
  ) async {
    await openDocument(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsNothing);
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: '你'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsOneWidget);
  });

  testWidgets('F1 on a second press does not stack dialogs', (tester) async {
    await openDocument(tester, dark: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsOneWidget);
    final dialog = tester.widget<Dialog>(find.byType(Dialog));
    expect(dialog.backgroundColor, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsNothing);
  });

  testWidgets('Tab moves between dialog controls and Escape restores focus', (
    tester,
  ) async {
    await openDocument(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    final before = FocusManager.instance.primaryFocus;
    expect(before, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNot(same(before)));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.pump();
    expect(
      tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).handActive,
      isTrue,
    );
  });

  testWidgets('the more menu is generated from the command table', (
    tester,
  ) async {
    await openDocument(tester);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('打开文件…'), findsOneWidget);
    expect(find.text('放大'), findsOneWidget);
    expect(find.text('打印…'), findsNothing);
    expect(find.text('重新加载'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('快捷键速查'),
      80,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('快捷键速查'));
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsNothing);
  });

  testWidgets('Ctrl+D opens document properties from the same table', (
    tester,
  ) async {
    await openDocument(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('文档属性'), findsOneWidget);
    expect(find.text('总页数'), findsOneWidget);
    expect(find.text('当前页尺寸'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('文档属性'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.pump();
    expect(
      tester.widget<ReaderToolBar>(find.byType(ReaderToolBar)).handActive,
      isTrue,
    );
  });
}
