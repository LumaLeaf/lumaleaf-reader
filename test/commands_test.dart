import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/commands/command.dart';
import 'package:lumaleaf_reader/reader/commands/reader_commands.dart';
import 'package:lumaleaf_reader/reader/commands/shortcut_dialog.dart';

class _FakeHost implements ReaderCommandHost {
  final calls = <String>[];

  @override
  void openDocumentDialog() => calls.add('open');

  @override
  void openDocumentProperties() => calls.add('properties');

  @override
  void openPrintPreview() => calls.add('print');

  @override
  void copyDocumentName() => calls.add('copy_name');

  @override
  void copyDocumentPath() => calls.add('copy_path');

  @override
  void revealDocument() => calls.add('reveal');

  @override
  void reopenClosedTab() => calls.add('reopen');

  @override
  void focusFind() => calls.add('find');

  @override
  void findNext({bool reverse = false}) =>
      calls.add(reverse ? 'find_previous' : 'find_next');

  @override
  void promptPageJump() => calls.add('jump');

  @override
  void zoomStep(bool increase) => calls.add(increase ? 'zoom_in' : 'zoom_out');

  @override
  void setZoomPercent(int percent) => calls.add('zoom_reset:$percent');

  @override
  void goToPreviousPage() => calls.add('previous_page');

  @override
  void goToNextPage() => calls.add('next_page');

  @override
  void goToFirstPage() => calls.add('first_page');

  @override
  void goToLastPage() => calls.add('last_page');

  @override
  void toggleHandTool() => calls.add('hand_tool');

  @override
  void beginTemporaryHand() => calls.add('begin_temporary_hand');

  @override
  void endTemporaryHand() => calls.add('end_temporary_hand');

  @override
  void toggleSidebarVisibility() => calls.add('toggle_sidebar');

  @override
  void rotateDocument() => calls.add('rotate');

  @override
  void toggleSinglePage() => calls.add('toggle_layout');

  @override
  void toggleDarkMode() => calls.add('toggle_dark');

  @override
  void toggleZenMode() => calls.add('toggle_zen');

  @override
  void enterPaperView() => calls.add('paper');

  @override
  void closeActiveTab() => calls.add('close_tab');

  @override
  void switchTab(int delta) => calls.add('switch_tab:$delta');

  @override
  void dismissOverlay() => calls.add('dismiss');

  @override
  void openShortcutReference() => calls.add('help');
}

const _home = CommandAvailability(surface: CommandSurface.home);
const _reader = CommandAvailability(
  surface: CommandSurface.reader,
  hasDocument: true,
  pageCount: 3,
  currentPage: 0,
);

void main() {
  late _FakeHost host;
  late CommandRegistry registry;

  setUp(() {
    host = _FakeHost();
    registry = buildReaderCommands(host);
  });

  test('command ids are unique and shortcuts never conflict in one scope', () {
    final ids = registry.commands.map((command) => command.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(registry.conflicts(), isEmpty);
  });

  test('socket shortcuts include the visible alternatives', () {
    expect(registry.byId('find')!.shortcuts.map((s) => s.label), [
      'Ctrl+F',
      'Ctrl+K',
    ]);
    expect(registry.byId('help')!.shortcutLabel, 'F1');
    expect(registry.byId('temporary_hand')!.shortcutLabel, '空格（按住）');
  });

  test('home exposes only commands that apply there', () {
    expect(
      registry.visibleCommands(_home).map((command) => command.id).toSet(),
      {'open', 'find', 'help'},
    );
  });

  test('reading hides commands that need a document or another context', () {
    final visible = registry
        .visibleCommands(_reader)
        .map((command) => command.id)
        .toSet();
    expect(visible, containsAll(['zoom_in', 'hand_tool', 'next_page']));
    expect(visible, isNot(contains('dismiss')));
    expect(visible, isNot(contains('previous_tab')));
    expect(
      registry
          .visibleCommands(
            const CommandAvailability(
              surface: CommandSurface.reader,
              pageCount: 3,
            ),
          )
          .map((command) => command.id),
      containsAll(['open', 'find', 'help', 'close_tab']),
    );
  });

  test('print is visible only when a print service is attached', () {
    final print = registry.byId('print')!;
    expect(print.visible(_reader), isFalse);
    const withPrint = CommandAvailability(
      surface: CommandSurface.reader,
      hasDocument: true,
      prints: true,
      pageCount: 3,
      currentPage: 0,
    );
    expect(print.visible(withPrint), isTrue);
    expect(print.shortcutLabel, 'Ctrl+P');
    print.execute();
    expect(host.calls, ['print']);
  });

  test('file location actions are available for an open document', () {
    final visible = registry
        .visibleCommands(_reader)
        .map((command) => command.id)
        .toSet();
    expect(visible, containsAll(['copy_name', 'copy_path', 'reveal_file']));
    registry.byId('copy_name')!.execute();
    registry.byId('copy_path')!.execute();
    registry.byId('reveal_file')!.execute();
    expect(host.calls, ['copy_name', 'copy_path', 'reveal']);
  });

  test('reopen closed tab appears only with undo history', () {
    final reopen = registry.byId('reopen_closed')!;
    expect(reopen.visible(_reader), isFalse);
    const withHistory = CommandAvailability(
      surface: CommandSurface.reader,
      hasDocument: true,
      canReopen: true,
      pageCount: 3,
      currentPage: 0,
    );
    expect(reopen.visible(withHistory), isTrue);
    expect(reopen.shortcutLabel, 'Ctrl+Shift+T');
    reopen.execute();
    expect(host.calls, ['reopen']);
  });

  test('page boundary commands are disabled with an actionable reason', () {
    final previous = registry.byId('previous_page')!;
    expect(previous.enabled(_reader), isFalse);
    expect(previous.reason(_reader), '已在第一页');
    final next = registry.byId('next_page')!;
    expect(next.enabled(_reader), isTrue);
    expect(
      registry
          .byId('last_page')!
          .enabled(
            const CommandAvailability(
              surface: CommandSurface.reader,
              hasDocument: true,
              pageCount: 3,
              currentPage: 2,
            ),
          ),
      isFalse,
    );
  });

  test('Chinese, English, key and group searches find commands', () {
    List<String> ids(String query) =>
        registry.search(query, _reader).map((command) => command.id).toList();
    expect(ids('上一页'), contains('previous_page'));
    expect(ids('zoom'), containsAll(['zoom_in', 'zoom_out', 'zoom_reset']));
    expect(ids('Ctrl'), contains('open'));
    expect(ids('查找'), containsAll(['find', 'find_next', 'find_previous']));
    expect(ids('视图'), contains('zoom_in'));
    expect(ids('打印'), isEmpty);
    expect(ids('print'), isEmpty);
    expect(ids('重载'), isEmpty);
    expect(ids('文档属性'), contains('properties'));
    expect(ids('properties'), contains('properties'));
  });

  test('a command can be looked up by id for menu dispatch', () {
    expect(registry.byId('help')!.execute, isNotNull);
    registry.byId('help')!.execute();
    expect(host.calls, ['help']);
  });

  test('the dispatcher resolves F3 through the same command table', () {
    final match = registry.matchShortcut(
      const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.f3,
        logicalKey: LogicalKeyboardKey.f3,
        timeStamp: Duration.zero,
      ),
      _reader,
    );
    expect(match?.command.id, 'find_next');
    match!.command.execute();
    expect(host.calls, ['find_next']);
  });

  testWidgets('reference dialog shows exactly the visible command table', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showShortcutReference(
                  context,
                  registry: registry,
                  state: _reader,
                  colors: InkColors.light,
                  motion: false,
                ),
                child: const Text('open-help'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-help'));
    await tester.pumpAndSettle();
    for (final command in registry.visibleCommands(_reader)) {
      expect(find.text(command.title), findsWidgets, reason: command.id);
      for (final shortcut in command.shortcuts) {
        expect(find.text(shortcut.label), findsWidgets, reason: command.id);
      }
    }
    expect(find.text('上一页'), findsOneWidget);
    expect(find.text('已在第一页'), findsNWidgets(2));
    expect(find.text('放大'), findsOneWidget);
  });

  testWidgets('dialog search works in Chinese and English and clears', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showShortcutReference(
                context,
                registry: registry,
                state: _reader,
                colors: InkColors.dark,
                motion: false,
              ),
              child: const Text('open-help'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-help'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    await tester.enterText(field, 'zoom');
    await tester.pumpAndSettle();
    expect(find.text('放大'), findsOneWidget);
    expect(find.text('打开文件…'), findsNothing);
    await tester.enterText(field, '打印');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的命令'), findsOneWidget);
    await tester.tap(find.text('清除搜索'));
    await tester.pumpAndSettle();
    expect(find.text('打开文件…'), findsOneWidget);
    await tester.enterText(field, 'Ctrl');
    await tester.pumpAndSettle();
    expect(find.text('打开文件…'), findsOneWidget);
  });

  testWidgets('Escape clears the query first and then closes with focus', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showShortcutReference(
                context,
                registry: registry,
                state: _reader,
                colors: InkColors.light,
                motion: false,
              ),
              child: const Text('open-help'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-help'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.enterText(field, 'zoom');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('打开文件…'), findsOneWidget);
    expect(find.text('放大'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsNothing);
  });

  testWidgets('composing text is not intercepted by the dialog', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showShortcutReference(
                context,
                registry: registry,
                state: _reader,
                colors: InkColors.light,
                motion: false,
              ),
              child: const Text('open-help'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-help'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ni');
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ShortcutReferenceDialog), findsOneWidget);
  });

  testWidgets('a narrow dark window with large text scrolls the reference', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 430));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2.0)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showShortcutReference(
                context,
                registry: registry,
                state: _reader,
                colors: InkColors.dark,
                motion: false,
              ),
              child: const Text('open-help'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-help'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('放大'), findsOneWidget);
  });
}
