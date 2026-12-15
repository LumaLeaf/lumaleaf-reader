import 'package:flutter/services.dart';

import 'command.dart';

/// State mutations the command table is allowed to perform. Keeping the table
/// independent from the widget makes conflict and alignment checks possible
/// without pumping the whole reader.
abstract interface class ReaderCommandHost {
  void openDocumentDialog();
  void openDocumentProperties();
  void openPrintPreview();
  void focusFind();
  void findNext({bool reverse = false});
  void promptPageJump();
  void zoomStep(bool increase);
  void setZoomPercent(int percent);
  void goToPreviousPage();
  void goToNextPage();
  void goToFirstPage();
  void goToLastPage();
  void toggleHandTool();
  void beginTemporaryHand();
  void endTemporaryHand();
  void toggleSidebarVisibility();
  void rotateDocument();
  void toggleSinglePage();
  void toggleDarkMode();
  void toggleZenMode();
  void enterPaperView();
  void closeActiveTab();
  void switchTab(int delta);
  void dismissOverlay();
  void openShortcutReference();
}

const _both = {CommandSurface.home, CommandSurface.reader};
const _readerOnly = {CommandSurface.reader};

bool _readerDocument(CommandAvailability state) =>
    state.surface == CommandSurface.reader && state.hasDocument;

CommandRegistry buildReaderCommands(ReaderCommandHost host) {
  const control = true;
  CommandShortcut ctrl(LogicalKeyboardKey key, {bool shift = false}) =>
      CommandShortcut(key, control: control, shift: shift);

  return CommandRegistry([
    ReaderCommand(
      id: 'open',
      group: CommandGroup.file,
      title: '打开文件…',
      englishTitle: 'Open file',
      aliases: const ['open', '文件', '打开'],
      scopes: _both,
      shortcuts: [ctrl(LogicalKeyboardKey.keyO)],
      visible: (_) => true,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.openDocumentDialog,
    ),
    ReaderCommand(
      id: 'properties',
      group: CommandGroup.file,
      title: '文档属性',
      englishTitle: 'Document properties',
      aliases: const ['properties', 'metadata', '属性', '信息', '详情'],
      scopes: _readerOnly,
      shortcuts: [ctrl(LogicalKeyboardKey.keyD)],
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.openDocumentProperties,
    ),
    ReaderCommand(
      id: 'print',
      group: CommandGroup.file,
      title: '打印…',
      englishTitle: 'Print',
      aliases: const ['print', '打印', '预览', '打印预览'],
      scopes: _readerOnly,
      shortcuts: [ctrl(LogicalKeyboardKey.keyP)],
      visible: (state) => _readerDocument(state) && state.prints,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.openPrintPreview,
    ),
    ReaderCommand(
      id: 'find',
      group: CommandGroup.find,
      title: '查找…',
      englishTitle: 'Find in document',
      aliases: const ['find', 'search', '查找', '搜索', 'Ctrl+K'],
      scopes: _both,
      shortcuts: [ctrl(LogicalKeyboardKey.keyF), ctrl(LogicalKeyboardKey.keyK)],
      visible: (_) => true,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.focusFind,
    ),
    ReaderCommand(
      id: 'find_next',
      group: CommandGroup.find,
      title: '查找下一个',
      englishTitle: 'Find next',
      aliases: const ['next match', '搜索下一个', '查找'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.f3)],
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: () => host.findNext(),
    ),
    ReaderCommand(
      id: 'find_previous',
      group: CommandGroup.find,
      title: '查找上一个',
      englishTitle: 'Find previous',
      aliases: const ['previous match', '搜索上一个', '查找'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.f3, shift: true)],
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: () => host.findNext(reverse: true),
    ),
    ReaderCommand(
      id: 'jump_page',
      group: CommandGroup.find,
      title: '跳转到页…',
      englishTitle: 'Go to page',
      aliases: const ['page', '页码', '跳页'],
      scopes: _readerOnly,
      shortcuts: [ctrl(LogicalKeyboardKey.keyG)],
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.promptPageJump,
    ),
    ReaderCommand(
      id: 'zoom_in',
      group: CommandGroup.view,
      title: '放大',
      englishTitle: 'Zoom in',
      aliases: const ['zoom', '缩放', '放大'],
      scopes: _readerOnly,
      shortcuts: [
        ctrl(LogicalKeyboardKey.equal),
        ctrl(LogicalKeyboardKey.numpadAdd),
      ],
      mouseHint: 'Ctrl + 滚轮向上',
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: () => host.zoomStep(true),
    ),
    ReaderCommand(
      id: 'zoom_out',
      group: CommandGroup.view,
      title: '缩小',
      englishTitle: 'Zoom out',
      aliases: const ['zoom', '缩放', '缩小'],
      scopes: _readerOnly,
      shortcuts: [
        ctrl(LogicalKeyboardKey.minus),
        ctrl(LogicalKeyboardKey.numpadSubtract),
      ],
      mouseHint: 'Ctrl + 滚轮向下',
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: () => host.zoomStep(false),
    ),
    ReaderCommand(
      id: 'zoom_reset',
      group: CommandGroup.view,
      title: '缩放至 100%',
      englishTitle: 'Actual size',
      aliases: const ['zoom reset', '还原', '实际大小', '100%'],
      scopes: _readerOnly,
      shortcuts: [
        ctrl(LogicalKeyboardKey.digit0),
        ctrl(LogicalKeyboardKey.numpad0),
      ],
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: () => host.setZoomPercent(100),
    ),
    ReaderCommand(
      id: 'previous_page',
      group: CommandGroup.reading,
      title: '上一页',
      englishTitle: 'Previous page',
      aliases: const ['上一页', '上页', 'page up'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.pageUp)],
      mouseHint: '滚动到页首后继续向上',
      visible: (state) => _readerDocument(state) && !state.searching,
      enabled: (state) => !state.atFirstPage,
      disabledReason: (_) => '已在第一页',
      execute: host.goToPreviousPage,
    ),
    ReaderCommand(
      id: 'next_page',
      group: CommandGroup.reading,
      title: '下一页',
      englishTitle: 'Next page',
      aliases: const ['下一页', '下页', 'page down'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.pageDown)],
      mouseHint: '滚动到页尾后继续向下',
      visible: (state) => _readerDocument(state) && !state.searching,
      enabled: (state) => !state.atLastPage,
      disabledReason: (_) => '已在最后一页',
      execute: host.goToNextPage,
    ),
    ReaderCommand(
      id: 'first_page',
      group: CommandGroup.reading,
      title: '第一页',
      englishTitle: 'First page',
      aliases: const ['首页', '开头', 'home'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.home)],
      visible: (state) => _readerDocument(state) && !state.searching,
      enabled: (state) => !state.atFirstPage,
      disabledReason: (_) => '已在第一页',
      execute: host.goToFirstPage,
    ),
    ReaderCommand(
      id: 'last_page',
      group: CommandGroup.reading,
      title: '最后一页',
      englishTitle: 'Last page',
      aliases: const ['末页', '结尾', 'end'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.end)],
      visible: (state) => _readerDocument(state) && !state.searching,
      enabled: (state) => !state.atLastPage,
      disabledReason: (_) => '已在最后一页',
      execute: host.goToLastPage,
    ),
    ReaderCommand(
      id: 'hand_tool',
      group: CommandGroup.reading,
      title: '抓手工具',
      englishTitle: 'Hand tool',
      aliases: const ['hand', '平移', '抓手', '拖动'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.keyH)],
      mouseHint: '按住鼠标左键拖动页面',
      visible: _readerDocument,
      enabled: (_) => true,
      requiresReaderFocus: true,
      execute: host.toggleHandTool,
    ),
    ReaderCommand(
      id: 'temporary_hand',
      group: CommandGroup.reading,
      title: '临时抓手',
      englishTitle: 'Temporary hand tool',
      aliases: const ['space', '空格', '临时拖动', '平移'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.space, hold: true)],
      mouseHint: '按住空格并拖动页面',
      visible: _readerDocument,
      enabled: (_) => true,
      requiresReaderFocus: true,
      execute: host.beginTemporaryHand,
      release: host.endTemporaryHand,
    ),
    ReaderCommand(
      id: 'toggle_sidebar',
      group: CommandGroup.view,
      title: '切换侧栏',
      englishTitle: 'Toggle sidebar',
      aliases: const ['sidebar', '侧栏', '缩略图', '目录', '书签'],
      scopes: _readerOnly,
      shortcuts: [ctrl(LogicalKeyboardKey.keyB)],
      visible: _readerDocument,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.toggleSidebarVisibility,
    ),
    ReaderCommand(
      id: 'rotate',
      group: CommandGroup.view,
      title: '顺时针旋转',
      englishTitle: 'Rotate clockwise',
      aliases: const ['rotate', '旋转'],
      scopes: _readerOnly,
      visible: _readerDocument,
      enabled: (_) => true,
      execute: host.rotateDocument,
    ),
    ReaderCommand(
      id: 'toggle_layout',
      group: CommandGroup.reading,
      title: '切换单页与连续阅读',
      englishTitle: 'Toggle page layout',
      aliases: const ['layout', '布局', '单页', '连续'],
      scopes: _readerOnly,
      visible: _readerDocument,
      enabled: (_) => true,
      execute: host.toggleSinglePage,
    ),
    ReaderCommand(
      id: 'toggle_dark',
      group: CommandGroup.view,
      title: '切换深浅色',
      englishTitle: 'Toggle dark mode',
      aliases: const ['dark', 'light', 'theme', '深色', '浅色', '主题'],
      scopes: _readerOnly,
      visible: _readerDocument,
      enabled: (_) => true,
      execute: host.toggleDarkMode,
    ),
    ReaderCommand(
      id: 'zen',
      group: CommandGroup.view,
      title: '专注模式',
      englishTitle: 'Focus mode',
      aliases: const ['zen', 'focus', '专注', '全屏'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.f11)],
      mouseHint: '退出专注：Esc 或再次按 F11',
      visible: (state) => state.surface == CommandSurface.reader,
      enabled: (_) => true,
      execute: host.toggleZenMode,
    ),
    ReaderCommand(
      id: 'paper',
      group: CommandGroup.view,
      title: '纸张视图',
      englishTitle: 'Paper view',
      aliases: const ['paper', '纸张'],
      scopes: _readerOnly,
      visible: (state) => _readerDocument(state) && !state.paper,
      enabled: (_) => true,
      execute: host.enterPaperView,
    ),
    ReaderCommand(
      id: 'dismiss',
      group: CommandGroup.view,
      title: '关闭查找 / 退出专注',
      englishTitle: 'Dismiss search or leave focus mode',
      aliases: const ['escape', 'esc', '关闭查找', '退出专注'],
      scopes: _readerOnly,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.escape)],
      visible: (state) =>
          state.surface == CommandSurface.reader &&
          (state.searching || state.zen),
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.dismissOverlay,
    ),
    ReaderCommand(
      id: 'close_tab',
      group: CommandGroup.tab,
      title: '关闭标签',
      englishTitle: 'Close tab',
      aliases: const ['close', '关闭', '标签'],
      scopes: _readerOnly,
      shortcuts: [ctrl(LogicalKeyboardKey.keyW)],
      visible: (state) => state.surface == CommandSurface.reader,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.closeActiveTab,
    ),
    ReaderCommand(
      id: 'previous_tab',
      group: CommandGroup.tab,
      title: '上一个标签',
      englishTitle: 'Previous tab',
      aliases: const ['prev tab', '标签', '切换标签'],
      scopes: _readerOnly,
      shortcuts: [ctrl(LogicalKeyboardKey.tab, shift: true)],
      visible: (state) =>
          state.surface == CommandSurface.reader && state.tabCount > 1,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: () => host.switchTab(-1),
    ),
    ReaderCommand(
      id: 'next_tab',
      group: CommandGroup.tab,
      title: '下一个标签',
      englishTitle: 'Next tab',
      aliases: const ['next tab', '标签', '切换标签'],
      scopes: _readerOnly,
      shortcuts: [ctrl(LogicalKeyboardKey.tab)],
      visible: (state) =>
          state.surface == CommandSurface.reader && state.tabCount > 1,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: () => host.switchTab(1),
    ),
    ReaderCommand(
      id: 'help',
      group: CommandGroup.help,
      title: '快捷键速查',
      englishTitle: 'Keyboard shortcuts',
      aliases: const ['help', 'shortcuts', 'keys', '帮助', '快捷键', 'F1'],
      scopes: _both,
      shortcuts: [const CommandShortcut(LogicalKeyboardKey.f1)],
      visible: (_) => true,
      enabled: (_) => true,
      allowWhileEditing: true,
      execute: host.openShortcutReference,
    ),
  ]);
}
