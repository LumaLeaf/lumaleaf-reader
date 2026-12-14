import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:engine_quirewise/engine_quirewise.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_shell/shell.dart';
import 'package:window_manager/window_manager.dart';

import 'paper_view.dart';
import 'reader_controller.dart';
import 'recents.dart';
import 'start_screen.dart';
import 'reader_page.dart';
import 'reader_sidebar.dart';

Future<String?> pickPdf() async {
  const group = XTypeGroup(label: 'PDF', extensions: <String>['pdf']);
  final file = await openFile(acceptedTypeGroups: const [group]);
  return file?.path;
}

enum FitMode { width, page }

/// 一个标签的完整状态：文档、滚动位置、缩放、旋转、历史。
class ReaderTabState {
  ReaderTabState(this.path);

  final String path;
  final ReaderController controller = ReaderController();
  final ScrollController scroll = ScrollController();

  double zoomFactor = 1;
  FitMode fitMode = FitMode.width;
  double itemExtent = 0;
  int rotation = 0;
  bool singlePage = false;
  bool paper = false;

  List<double>? offsets;
  double offsetsWidth = -1;
  int offsetsRotation = -1;
  int offsetsInfo = -1;

  final List<int> history = <int>[];
  int historyPos = -1;

  String get title {
    final index = path.lastIndexOf(RegExp(r'[\\/]'));
    return index < 0 ? path : path.substring(index + 1);
  }

  void record(int page) {
    if (historyPos >= 0 && history[historyPos] == page) return;
    if (historyPos + 1 < history.length) {
      history.removeRange(historyPos + 1, history.length);
    }
    history.add(page);
    if (history.length > 120) history.removeAt(0);
    historyPos = history.length - 1;
  }

  bool get canGoBack => historyPos > 0;
  bool get canGoForward => historyPos >= 0 && historyPos < history.length - 1;

  void dispose() {
    scroll.dispose();
    controller.dispose();
  }
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    this.initialPaths = const [],
    this.initialTab,
    this.initialQuery,
    this.initialDark = false,
    this.initialZen = false,
    this.initialRotate = false,
    this.initialSingle = false,
    this.initialPaper = false,
    this.initialPage = 0,
  });

  final List<String> initialPaths;
  final int? initialTab;
  final String? initialQuery;
  final bool initialDark;
  final bool initialZen;
  final bool initialRotate;
  final bool initialSingle;
  final bool initialPaper;
  final int initialPage;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final _tabs = <ReaderTabState>[];
  int _active = 0;

  List<RecentEntry> _recents = const [];
  Timer? _persistTimer;
  bool _dragging = false;
  bool _sidebarOpen = true;
  int _sidebarTab = 0;
  late bool _dark = widget.initialDark;
  late bool _zen = widget.initialZen;

  InkColors get _colors => _dark ? InkColors.dark : InkColors.light;

  ReaderTabState? get _tab => _tabs.isEmpty ? null : _tabs[_active];

  @override
  void initState() {
    super.initState();
    _sidebarTab = widget.initialTab ?? 0;
    _loadRecents();
    for (final path in widget.initialPaths) {
      if (path.isNotEmpty) _addTab(path);
    }
  }

  Future<void> _loadRecents() async {
    final entries = await RecentsStore.load();
    if (mounted) setState(() => _recents = entries);
  }

  void _schedulePersist(ReaderTabState tab) {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(seconds: 2), () => _persist(tab));
  }

  Future<void> _persist(ReaderTabState tab) async {
    final info = tab.controller.info;
    if (info == null) return;
    final entry = RecentEntry(
      path: tab.path,
      title: tab.title,
      pageCount: info.pageCount,
      page: tab.controller.page,
      zoom: tab.zoomFactor,
      updatedAt: DateTime.now(),
    );
    await RecentsStore.record(entry);
    if (mounted) await _loadRecents();
  }

  Future<void> _addTab(String path) async {
    final tab = ReaderTabState(path);
    tab.controller.addListener(_onControllerChanged);
    tab.scroll.addListener(() => _onScroll(tab));
    setState(() {
      _tabs.add(tab);
      _active = _tabs.length - 1;
    });
    await tab.controller.open(path);
    if (widget.initialQuery != null && widget.initialQuery!.isNotEmpty) {
      setState(() => _sidebarTab = 2);
      final hits = await tab.controller.search(widget.initialQuery!);
      if (hits.isNotEmpty) _jumpToHit(hits.first);
    }
    tab.record(tab.controller.page);
    _schedulePersist(tab);
    if (widget.initialRotate) tab.rotation = 90;
    if (widget.initialSingle) tab.singlePage = true;
    if (widget.initialPaper) tab.paper = true;
    if (widget.initialPage > 1) {
      final target = (widget.initialPage - 1).clamp(
        0,
        tab.controller.pageCount - 1,
      );
      _jumpTo(target);
    }
    if (mounted) setState(() {});
  }

  void _onControllerChanged() => setState(() {});

  void _onScroll(ReaderTabState tab) {
    if (tab.controller.pageCount == 0) return;
    if (tab != _tab) return;
    final offsets = tab.offsets;
    final page = offsets == null
        ? (tab.itemExtent <= 0
              ? 0
              : (tab.scroll.offset / tab.itemExtent).floor())
        : _pageAtOffset(tab, tab.scroll.offset);
    final clamped = page.clamp(0, tab.controller.pageCount - 1);
    if (clamped != tab.controller.page) {
      tab.controller.setPage(clamped);
      _schedulePersist(tab);
    }
  }

  /// 二分查找：滚动偏移落在第几页。
  int _pageAtOffset(ReaderTabState tab, double dy) {
    final offsets = tab.offsets;
    if (offsets == null || offsets.length < 2) return 0;
    var lo = 0;
    var hi = offsets.length - 2;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (offsets[mid] <= dy) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  void _jumpTo(int page, {bool record = true}) {
    final tab = _tab;
    if (tab == null) return;
    final offsets = tab.offsets;
    if (tab.scroll.hasClients) {
      final dy = offsets != null && page < offsets.length - 1
          ? offsets[page]
          : page * tab.itemExtent;
      tab.scroll.jumpTo(dy);
    }
    tab.controller.setPage(page);
    if (record) {
      tab.record(page);
      tab.controller.setHighlight(page, null);
    }
  }

  void _jumpToHit(SearchHit hit) {
    _jumpTo(hit.page);
    _tab?.controller.setHighlight(hit.page, hit.rect);
  }

  void _historyBack() {
    final tab = _tab;
    if (tab == null || !tab.canGoBack) return;
    tab.historyPos--;
    _jumpTo(tab.history[tab.historyPos], record: false);
  }

  void _historyForward() {
    final tab = _tab;
    if (tab == null || !tab.canGoForward) return;
    tab.historyPos++;
    _jumpTo(tab.history[tab.historyPos], record: false);
  }

  Future<void> _openDialog() async {
    final path = await pickPdf();
    if (path != null) await _addTab(path);
  }

  void _closeTab(int index) {
    if (index < 0 || index >= _tabs.length) return;
    final tab = _tabs.removeAt(index);
    tab.dispose();
    if (_tabs.isEmpty) {
      _active = 0;
    } else if (_active >= _tabs.length) {
      _active = _tabs.length - 1;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _persistTimer?.cancel();
    for (final tab in _tabs) {
      tab.dispose();
    }
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.f11) {
      setState(() => _zen = !_zen);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && _zen) {
      setState(() => _zen = false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF &&
        HardwareKeyboard.instance.isControlPressed) {
      setState(() => _sidebarTab = 2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyB &&
        HardwareKeyboard.instance.isControlPressed) {
      setState(() => _sidebarOpen = !_sidebarOpen);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyO &&
        HardwareKeyboard.instance.isControlPressed) {
      _openDialog();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        for (final file in details.files) {
          if (file.path.toLowerCase().endsWith('.pdf')) {
            _addTab(file.path);
            break;
          }
        }
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: Scaffold(
              backgroundColor: _colors.canvas,
              body: Focus(
                autofocus: true,
                onKeyEvent: _onKey,
                child: _zen
                    ? _buildZen()
                    : (_tabs.isEmpty
                          ? _buildStart()
                          : (_tab?.paper == true
                                ? _buildPaper()
                                : _buildChrome(context))),
              ),
            ),
          ),
          if (_dragging)
            Positioned.fill(child: IgnorePointer(child: _dragOverlay())),
          if (Platform.isWindows) ..._resizeHandles(),
        ],
      ),
    );
  }

  Widget _dragOverlay() {
    final c = _colors;
    return Container(
      color: c.accent.withValues(alpha: 0.10),
      alignment: Alignment.center,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.accent, width: 2),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.file_download_outlined, size: 26, color: c.accent),
            const SizedBox(height: 8),
            Text(
              '松开以打开',
              style: T.ui12.copyWith(
                color: c.text,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 无边框窗口的四边/四角缩放手柄。
  List<Widget> _resizeHandles() {
    Widget handle(
      ResizeEdge edge, {
      double w = 6,
      double h = 6,
      MouseCursor? cursor,
      double? left,
      double? top,
      double? right,
      double? bottom,
    }) {
      return Positioned(
        left: left,
        top: top,
        right: right,
        bottom: bottom,
        child: MouseRegion(
          cursor: cursor ?? SystemMouseCursors.resizeUpDown,
          child: GestureDetector(
            onPanStart: (_) => windowManager.startResizing(edge),
            child: SizedBox(
              width: w,
              height: h,
              child: const ColoredBox(color: Colors.transparent),
            ),
          ),
        ),
      );
    }

    return [
      handle(
        ResizeEdge.left,
        w: 6,
        h: double.infinity,
        cursor: SystemMouseCursors.resizeLeftRight,
        left: 0,
        top: 0,
        bottom: 0,
      ),
      handle(
        ResizeEdge.right,
        w: 6,
        cursor: SystemMouseCursors.resizeLeftRight,
        right: 0,
        top: 0,
        bottom: 0,
      ),
      handle(
        ResizeEdge.top,
        h: 6,
        cursor: SystemMouseCursors.resizeUpDown,
        left: 0,
        right: 0,
        top: 0,
      ),
      handle(
        ResizeEdge.bottom,
        h: 6,
        cursor: SystemMouseCursors.resizeUpDown,
        left: 0,
        right: 0,
        bottom: 0,
      ),
      handle(
        ResizeEdge.topLeft,
        w: 12,
        h: 12,
        cursor: SystemMouseCursors.resizeUpLeftDownRight,
        left: 0,
        top: 0,
      ),
      handle(
        ResizeEdge.topRight,
        w: 12,
        h: 12,
        cursor: SystemMouseCursors.resizeUpRightDownLeft,
        right: 0,
        top: 0,
      ),
      handle(
        ResizeEdge.bottomLeft,
        w: 12,
        h: 12,
        cursor: SystemMouseCursors.resizeUpRightDownLeft,
        left: 0,
        bottom: 0,
      ),
      handle(
        ResizeEdge.bottomRight,
        w: 12,
        h: 12,
        cursor: SystemMouseCursors.resizeUpLeftDownRight,
        right: 0,
        bottom: 0,
      ),
    ];
  }

  Widget _buildPaper() {
    final tab = _tab;
    if (tab == null) return _buildStart();
    return Listener(
      onPointerSignal: (event) {
        if (event is! PointerScrollEvent) return;
        final delta = event.scrollDelta.dy;
        if (delta.abs() < 4) return;
        final next = (tab.controller.page + (delta > 0 ? 1 : -1)).clamp(
          0,
          tab.controller.pageCount - 1,
        );
        _jumpTo(next);
      },
      child: PaperView(
        controller: tab.controller,
        colors: _colors,
        title: tab.title,
        rotation: tab.rotation,
        zoomPercent: (_effectiveScale(tab, _viewport(context)) * 100).round(),
        onPrev: () => _jumpTo(
          (tab.controller.page - 1).clamp(0, tab.controller.pageCount - 1),
        ),
        onNext: () => _jumpTo(
          (tab.controller.page + 1).clamp(0, tab.controller.pageCount - 1),
        ),
        onZoomIn: () => setState(
          () => tab.zoomFactor = (tab.zoomFactor * 1.25).clamp(0.25, 4),
        ),
        onZoomOut: () => setState(
          () => tab.zoomFactor = (tab.zoomFactor / 1.25).clamp(0.25, 4),
        ),
        onRotate: () =>
            setState(() => tab.rotation = (tab.rotation + 90) % 360),
        onToggleSidebar: () => setState(() {
          tab.paper = false;
          _sidebarOpen = true;
        }),
        onSearch: () => setState(() {
          tab.paper = false;
          _sidebarTab = 2;
        }),
        onExitPaper: () => setState(() => tab.paper = false),
        onJumpPage: _jumpTo,
      ),
    );
  }

  Widget _buildStart() {
    return Column(
      children: [
        _titleBar(tabs: false),
        Expanded(
          child: StartScreen(
            recents: _recents,
            colors: _colors,
            onOpenPath: (path) => _addTab(path),
            onChooseFile: _openDialog,
          ),
        ),
      ],
    );
  }

  Widget _titleBar({required bool tabs}) {
    return GestureDetector(
      onPanStart: Platform.isWindows
          ? (_) => windowManager.startDragging()
          : null,
      child: Container(
        height: M.titleBar,
        color: _colors.chrome,
        child: Row(
          children: [
            if (!tabs) ...[
              const SizedBox(width: 12),
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: _colors.accent,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: const Icon(
                  Icons.auto_stories,
                  size: 11,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'LumaLeaf Reader',
                style: T.ui11.copyWith(
                  color: _colors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (tabs)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: ReaderTabStrip(
                    titles: _tabs.isEmpty
                        ? ['未打开文档']
                        : _tabs.map((t) => t.title).toList(),
                    active: _tabs.isEmpty ? 0 : _active,
                    c: _colors,
                    onSelect: (i) => setState(() => _active = i),
                    onClose: _closeTab,
                    onAdd: _openDialog,
                  ),
                ),
              ),
            if (!tabs) const Spacer(),
            WindowButtons(
              c: _colors,
              onMinimize: Platform.isWindows
                  ? () => windowManager.minimize()
                  : null,
              onMaximize: Platform.isWindows
                  ? () async {
                      if (await windowManager.isMaximized()) {
                        await windowManager.unmaximize();
                      } else {
                        await windowManager.maximize();
                      }
                    }
                  : null,
              onClose: Platform.isWindows ? () => windowManager.close() : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildZen() {
    return Stack(
      children: [
        Positioned.fill(
          child: Container(color: _colors.canvas, child: _body()),
        ),
        Positioned(
          top: 12,
          right: 16,
          child: GestureDetector(
            onTap: () => setState(() => _zen = false),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: _colors.surface,
                border: Border.all(color: _colors.chromeLine),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                '退出专注 (F11)',
                style: T.ui11.copyWith(color: _colors.textSecondary),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChrome(BuildContext context) {
    final tab = _tab;
    final info = tab?.controller.info;
    return Column(
      children: [
        _titleBar(tabs: true),
        ReaderToolBar(
          c: _colors,
          page: (tab?.controller.page ?? 0) + 1,
          pages: tab?.controller.pageCount ?? 0,
          zoom: tab == null
              ? 100
              : (_effectiveScale(tab, _viewport(context)) * 100).round(),
          sidebarOpen: _sidebarOpen,
          fitWidth: (tab?.fitMode ?? FitMode.width) == FitMode.width,
          canGoBack: (tab?.controller.page ?? 0) > 0,
          canGoForward:
              tab != null && tab.controller.page < tab.controller.pageCount - 1,
          canGoBackHistory: tab?.canGoBack ?? false,
          canGoForwardHistory: tab?.canGoForward ?? false,
          onHistoryBack: _historyBack,
          onHistoryForward: _historyForward,
          onToggleSidebar: () => setState(() => _sidebarOpen = !_sidebarOpen),
          onPrevPage: () {
            if (tab != null) {
              _jumpTo(
                (tab.controller.page - 1).clamp(
                  0,
                  tab.controller.pageCount - 1,
                ),
              );
            }
          },
          onNextPage: () {
            if (tab != null) {
              _jumpTo(
                (tab.controller.page + 1).clamp(
                  0,
                  tab.controller.pageCount - 1,
                ),
              );
            }
          },
          onZoomIn: () {
            if (tab == null) return;
            setState(
              () => tab.zoomFactor = (tab.zoomFactor * 1.25).clamp(0.25, 4),
            );
          },
          onZoomOut: () {
            if (tab == null) return;
            setState(
              () => tab.zoomFactor = (tab.zoomFactor / 1.25).clamp(0.25, 4),
            );
          },
          onFitWidth: () {
            if (tab == null) return;
            setState(() {
              tab.fitMode = FitMode.width;
              tab.zoomFactor = 1;
            });
          },
          onFitPage: () {
            if (tab == null) return;
            setState(() {
              tab.fitMode = FitMode.page;
              tab.zoomFactor = 1;
            });
          },
          layout: tab?.singlePage == true ? 'single' : 'continuous',
          onToggleLayout: () {
            if (tab == null) return;
            setState(() => tab.singlePage = !tab.singlePage);
          },
          onRotate: () {
            if (tab == null) return;
            setState(() => tab.rotation = (tab.rotation + 90) % 360);
          },
          onSearch: () => setState(() => _sidebarTab = 2),
          onPageTap: () => _promptJumpToPage(),
          more: PopupMenuButton<String>(
            tooltip: '更多',
            padding: EdgeInsets.zero,
            icon: Icon(
              Icons.more_horiz,
              size: 18,
              color: _colors.textSecondary,
            ),
            color: _colors.surface,
            onSelected: (value) {
              if (value == 'dark') setState(() => _dark = !_dark);
              if (value == 'zen') setState(() => _zen = true);
              if (value == 'open') _openDialog();
              if (value == 'paper') setState(() => tab?.paper = true);
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'dark',
                height: 34,
                child: Text(
                  _dark ? '浅色模式' : '深色模式',
                  style: T.ui12.copyWith(color: _colors.text),
                ),
              ),
              PopupMenuItem(
                value: 'zen',
                height: 34,
                child: Text(
                  '专注模式 (F11)',
                  style: T.ui12.copyWith(color: _colors.text),
                ),
              ),
              PopupMenuItem(
                value: 'paper',
                height: 34,
                child: Text(
                  '纸张视图',
                  style: T.ui12.copyWith(color: _colors.text),
                ),
              ),
              PopupMenuItem(
                value: 'open',
                height: 34,
                child: Text(
                  '打开文件… (Ctrl+O)',
                  style: T.ui12.copyWith(color: _colors.text),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            children: [
              if (_sidebarOpen && tab != null)
                ReaderSidebar(
                  c: _colors,
                  icons: const [
                    Icons.grid_view_outlined,
                    Icons.toc,
                    Icons.search,
                  ],
                  selected: _sidebarTab,
                  onSelect: (i) => setState(() => _sidebarTab = i),
                  onCollapse: () => setState(() => _sidebarOpen = false),
                  body: ReaderSidebarBody(
                    controller: tab.controller,
                    tab: _sidebarTab,
                    initialQuery: widget.initialQuery,
                    colors: _colors,
                    onJump: _jumpTo,
                    onJumpHit: _jumpToHit,
                  ),
                ),
              Expanded(child: _body()),
            ],
          ),
        ),
        ReaderStatusBar(
          c: _colors,
          path: info?.path ?? '',
          page: (tab?.controller.page ?? 0) + 1,
          pages: tab?.controller.pageCount ?? 0,
          pageSize: _pageSizeLabel(tab),
          note: _fileSizeLabel(tab),
          noteColor: _colors.textTertiary,
        ),
      ],
    );
  }

  String? _pageSizeLabel(ReaderTabState? tab) {
    if (tab == null) return null;
    final page =
        tab.controller.cachedPageInfo(tab.controller.page) ??
        tab.controller.firstPage;
    if (page == null) return null;
    final w = (page.width * 25.4 / 72).round();
    final h = (page.height * 25.4 / 72).round();
    return '${_paperName(page.width, page.height)} · $w × $h mm';
  }

  /// 常见纸张名（按 pt 尺寸近似匹配），认不出时返回长宽比。
  static String _paperName(double width, double height) {
    final w = width.round();
    final h = height.round();
    final short = w < h ? w : h;
    final long = w < h ? h : w;
    const papers = <String, List<int>>{
      'A3': [842, 1191],
      'A4': [595, 842],
      'A5': [420, 595],
      'B5': [499, 709],
      'Letter': [612, 792],
      'Legal': [612, 1008],
    };
    for (final entry in papers.entries) {
      final s = entry.value[0];
      final l = entry.value[1];
      if ((short - s).abs() <= 3 && (long - l).abs() <= 3) return entry.key;
    }
    return (long / short).toStringAsFixed(2);
  }

  String? _fileSizeLabel(ReaderTabState? tab) {
    if (tab == null) return null;
    try {
      final bytes = File(tab.path).lengthSync();
      if (bytes >= 1024 * 1024) {
        return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
      }
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    } catch (_) {
      return null;
    }
  }

  Widget _body() {
    final tab = _tab;
    if (tab == null || !tab.controller.hasDocument) {
      return _EmptyState(
        controller: tab?.controller,
        onOpen: _openDialog,
        colors: _colors,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final page = tab.controller.firstPage!;
        final viewport = Size(constraints.maxWidth, constraints.maxHeight);
        final scale = _effectiveScale(tab, viewport);
        final displayWidth = page.width * scale;
        _ensureOffsets(tab, displayWidth);

        if (tab.singlePage) {
          return Container(
            color: _colors.canvas,
            child: Listener(
              onPointerSignal: (event) {
                if (event is! PointerScrollEvent) return;
                final delta = event.scrollDelta.dy;
                if (delta.abs() < 4) return;
                final next = (tab.controller.page + (delta > 0 ? 1 : -1)).clamp(
                  0,
                  tab.controller.pageCount - 1,
                );
                _jumpTo(next);
              },
              child: Center(
                child: ReaderPage(
                  controller: tab.controller,
                  index: tab.controller.page,
                  width: displayWidth,
                  rotation: tab.rotation,
                  devicePixelRatio: MediaQuery.of(context).devicePixelRatio,
                  colors: _colors,
                ),
              ),
            ),
          );
        }
        return Container(
          color: _colors.canvas,
          child: ListView.builder(
            controller: tab.scroll,
            padding: const EdgeInsets.symmetric(vertical: 16),
            itemCount: tab.controller.pageCount,
            itemBuilder: (context, index) {
              final info = tab.controller.cachedPageInfo(index) ?? page;
              final quarterIsOdd = (tab.rotation ~/ 90).isOdd;
              final w = quarterIsOdd ? info.height : info.width;
              final h = quarterIsOdd ? info.width : info.height;
              final pageWidth = displayWidth;
              final pageHeight = pageWidth * (h / w);
              return SizedBox(
                height: pageHeight + 16,
                child: ReaderPage(
                  controller: tab.controller,
                  index: index,
                  width: pageWidth,
                  rotation: tab.rotation,
                  devicePixelRatio: MediaQuery.of(context).devicePixelRatio,
                  colors: _colors,
                ),
              );
            },
          ),
        );
      },
    );
  }

  /// 按真实页面尺寸构建滚动偏移；页面尺寸未就绪时用第 1 页兜底。
  void _ensureOffsets(ReaderTabState tab, double displayWidth) {
    final controller = tab.controller;
    if (tab.offsets != null &&
        (tab.offsetsWidth - displayWidth).abs() < 0.01 &&
        tab.offsetsRotation == tab.rotation &&
        tab.offsetsInfo == controller.infoCount) {
      return;
    }
    final first = controller.firstPage;
    if (first == null) return;
    final quarterIsOdd = (tab.rotation ~/ 90).isOdd;
    final offsets = List<double>.filled(controller.pageCount + 1, 0);
    var y = 0.0;
    for (var i = 0; i < controller.pageCount; i++) {
      final info = controller.cachedPageInfo(i) ?? first;
      final w = quarterIsOdd ? info.height : info.width;
      final h = quarterIsOdd ? info.width : info.height;
      y += displayWidth * (h / w) + 16;
      offsets[i + 1] = y;
    }
    tab.offsets = offsets;
    tab.offsetsWidth = displayWidth;
    tab.offsetsRotation = tab.rotation;
    tab.offsetsInfo = controller.infoCount;
    tab.itemExtent = offsets[1];
  }

  Size _viewport(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = media.width - (_sidebarOpen && !_zen ? M.sidebar : 0);
    return Size(width, media.height);
  }

  double _effectiveScale(ReaderTabState tab, Size viewport) {
    final page = tab.controller.firstPage;
    if (page == null) return 1;
    final quarter = (tab.rotation ~/ 90) % 4;
    final pageWidth = quarter.isOdd ? page.height : page.width;
    final pageHeight = quarter.isOdd ? page.width : page.height;

    final availableWidth = (viewport.width - 72).clamp(200.0, 4000.0);
    final fitWidth = availableWidth / pageWidth;
    var base = fitWidth;
    if (tab.fitMode == FitMode.page) {
      final availableHeight = (viewport.height - 72).clamp(200.0, 4000.0);
      final fitPage = availableHeight / pageHeight;
      base = fitPage < fitWidth ? fitPage : fitWidth;
    }
    return base * tab.zoomFactor;
  }

  Future<void> _promptJumpToPage() async {
    final tab = _tab;
    if (tab == null) return;
    final controller = TextEditingController(
      text: '${tab.controller.page + 1}',
    );
    final page = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('跳转到页'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: '页码'),
          onSubmitted: (value) =>
              Navigator.of(context).pop(int.tryParse(value)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(int.tryParse(controller.text)),
            child: const Text('跳转'),
          ),
        ],
      ),
    );
    if (page != null && page >= 1 && page <= tab.controller.pageCount) {
      _jumpTo(page - 1);
    }
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.controller,
    required this.onOpen,
    required this.colors,
  });

  final ReaderController? controller;
  final Future<void> Function() onOpen;
  final InkColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      color: c.canvas,
      child: Center(
        child: SizedBox(
          width: 480,
          height: 320,
          child: CustomPaint(
            painter: DashedRectPainter(
              color: const Color(0xFFC9C3B9),
              radius: 12,
            ),
            child: Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: c.accentSoft,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.note_add_outlined,
                      size: 24,
                      color: c.accent,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '打开一个 PDF',
                    style: T.ui16.copyWith(
                      color: c.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    controller?.busy == true ? '正在打开…' : '打开即读，不等待',
                    style: T.ui12.copyWith(color: c.textTertiary),
                  ),
                  const SizedBox(height: 18),
                  GestureDetector(
                    onTap: () => onOpen(),
                    child: Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      decoration: BoxDecoration(
                        color: c.accent,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Text(
                          '选择文件…',
                          style: T.ui12.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (controller?.error != null) ...[
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Text(
                        controller!.error!,
                        textAlign: TextAlign.center,
                        style: T.ui11.copyWith(color: const Color(0xFFB45309)),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
