import 'package:flutter/services.dart';

/// Where a command can be invoked. Home and reader are mutually exclusive
/// surfaces; a shortcut registered on both may only be shared by the same
/// command or by disjoint commands that are never visible together.
enum CommandSurface { home, reader }

/// Snapshot used by visibility, enablement, dispatch and the reference dialog.
class CommandAvailability {
  const CommandAvailability({
    required this.surface,
    this.hasDocument = false,
    this.prints = false,
    this.canReopen = false,
    this.searching = false,
    this.zen = false,
    this.paper = false,
    this.editingText = false,
    this.composing = false,
    this.readerFocused = false,
    this.tabCount = 0,
    this.currentPage = 0,
    this.pageCount = 0,
  });

  final CommandSurface surface;
  final bool hasDocument;
  final bool prints;
  final bool canReopen;
  final bool searching;
  final bool zen;
  final bool paper;
  final bool editingText;
  final bool composing;
  final bool readerFocused;
  final int tabCount;
  final int currentPage;
  final int pageCount;

  bool get atFirstPage => currentPage <= 0;
  bool get atLastPage => currentPage >= pageCount - 1;
}

enum CommandGroup {
  file('文件'),
  tab('标签'),
  reading('阅读'),
  find('查找'),
  view('视图'),
  help('帮助');

  const CommandGroup(this.label);
  final String label;
}

/// A key binding shown to users and matched by the dispatcher. [hold] is used
/// for press-and-hold gestures such as temporary panning with the space bar.
class CommandShortcut {
  const CommandShortcut(
    this.key, {
    this.control = false,
    this.shift = false,
    this.alt = false,
    this.meta = false,
    this.hold = false,
  });

  final LogicalKeyboardKey key;
  final bool control;
  final bool shift;
  final bool alt;
  final bool meta;
  final bool hold;

  bool matchesKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final keyboard = HardwareKeyboard.instance;
    return event.logicalKey == key &&
        keyboard.isControlPressed == control &&
        keyboard.isShiftPressed == shift &&
        keyboard.isAltPressed == alt &&
        keyboard.isMetaPressed == meta;
  }

  bool matchesRelease(KeyEvent event) =>
      event is KeyUpEvent && event.logicalKey == key;

  String get signature => '${key.keyId}:$control:$shift:$alt:$meta:$hold';

  String get label {
    final parts = <String>[
      if (control) 'Ctrl',
      if (shift) 'Shift',
      if (alt) 'Alt',
      if (meta) 'Meta',
      _keyLabel(key, hold: hold),
    ];
    return parts.join('+');
  }

  static String _keyLabel(LogicalKeyboardKey key, {required bool hold}) {
    if (hold) return '空格（按住）';
    if (key == LogicalKeyboardKey.space) return '空格';
    if (key == LogicalKeyboardKey.escape) return 'Esc';
    if (key == LogicalKeyboardKey.pageUp) return 'Page Up';
    if (key == LogicalKeyboardKey.pageDown) return 'Page Down';
    if (key == LogicalKeyboardKey.home) return 'Home';
    if (key == LogicalKeyboardKey.end) return 'End';
    if (key == LogicalKeyboardKey.tab) return 'Tab';
    if (key == LogicalKeyboardKey.equal) return '=';
    if (key == LogicalKeyboardKey.minus) return '-';
    if (key == LogicalKeyboardKey.numpadAdd) return 'Num +';
    if (key == LogicalKeyboardKey.numpadSubtract) return 'Num -';
    if (key == LogicalKeyboardKey.numpad0) return 'Num 0';
    final label = key.keyLabel;
    return label.isEmpty ? key.debugName ?? '按键' : label.toUpperCase();
  }
}

typedef CommandPredicate = bool Function(CommandAvailability state);
typedef CommandAction = void Function();

class ReaderCommand {
  const ReaderCommand({
    required this.id,
    required this.group,
    required this.title,
    required this.englishTitle,
    required this.scopes,
    required this.visible,
    required this.enabled,
    required this.execute,
    this.shortcuts = const [],
    this.aliases = const [],
    this.mouseHint,
    this.disabledReason,
    this.allowWhileEditing = false,
    this.requiresReaderFocus = false,
    this.release,
  });

  final String id;
  final CommandGroup group;
  final String title;
  final String englishTitle;
  final Set<CommandSurface> scopes;
  final CommandPredicate visible;
  final CommandPredicate enabled;
  final CommandAction execute;

  /// Invoked when a hold shortcut is released. Only hold commands set this.
  final CommandAction? release;

  final List<CommandShortcut> shortcuts;
  final List<String> aliases;
  final String? mouseHint;
  final String? Function(CommandAvailability state)? disabledReason;

  /// Single-key editing commands must not swallow keys owned by a text field.
  final bool allowWhileEditing;

  /// The original H/space gestures only acted while the document had focus.
  final bool requiresReaderFocus;

  bool canInvoke(CommandAvailability state) =>
      visible(state) &&
      enabled(state) &&
      (!state.editingText || allowWhileEditing) &&
      (!requiresReaderFocus || state.readerFocused);

  String? reason(CommandAvailability state) =>
      enabled(state) ? null : disabledReason?.call(state);

  String get shortcutLabel {
    if (shortcuts.isEmpty) return '';
    return shortcuts.map((shortcut) => shortcut.label).join(' / ');
  }

  String get searchableText => [
    title,
    englishTitle,
    ...aliases,
    ...shortcuts.map((shortcut) => shortcut.label),
    group.label,
  ].join(' ').toLowerCase();
}

class CommandConflict {
  const CommandConflict(this.first, this.second, this.shortcut);
  final ReaderCommand first;
  final ReaderCommand second;
  final CommandShortcut shortcut;
}

class CommandRegistry {
  CommandRegistry(List<ReaderCommand> commands)
    : commands = List.unmodifiable(commands);

  final List<ReaderCommand> commands;

  ReaderCommand? byId(String id) {
    for (final command in commands) {
      if (command.id == id) return command;
    }
    return null;
  }

  /// Commands shown in the current surface. The menu and reference dialog use
  /// this same query so they cannot drift from the executable table.
  Iterable<ReaderCommand> visibleCommands(CommandAvailability state) =>
      commands.where((command) => command.visible(state));

  ({ReaderCommand command, CommandShortcut shortcut})? matchShortcut(
    KeyEvent event,
    CommandAvailability state,
  ) {
    if (state.composing) return null;
    for (final command in commands) {
      if (!command.canInvoke(state)) continue;
      for (final shortcut in command.shortcuts) {
        if (shortcut.matchesKeyEvent(event)) {
          return (command: command, shortcut: shortcut);
        }
      }
    }
    return null;
  }

  List<CommandConflict> conflicts() {
    final result = <CommandConflict>[];
    for (var i = 0; i < commands.length; i++) {
      for (var j = i + 1; j < commands.length; j++) {
        final first = commands[i];
        final second = commands[j];
        if (!first.scopes.any(second.scopes.contains)) continue;
        for (final a in first.shortcuts) {
          for (final b in second.shortcuts) {
            if (a.signature == b.signature) {
              result.add(CommandConflict(first, second, a));
            }
          }
        }
      }
    }
    return result;
  }

  List<ReaderCommand> search(String query, CommandAvailability state) {
    final tokens = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList();
    final visible = visibleCommands(state).toList();
    if (tokens.isEmpty) return visible;
    return visible
        .where((command) => tokens.every(command.searchableText.contains))
        .toList();
  }
}
