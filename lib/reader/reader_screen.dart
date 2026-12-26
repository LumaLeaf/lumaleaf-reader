import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_shell/shell.dart';
import 'package:window_manager/window_manager.dart';

import '../platform/printing/print_contract.dart';
import '../platform/windows_open_queue.dart';
import 'appearance.dart';
import 'closed_tabs.dart';
import 'commands/command.dart';
import 'commands/reader_commands.dart';
import 'commands/shortcut_dialog.dart';
import 'document_contract.dart';
import 'file_version.dart';
import 'file_operations.dart';
import 'open_queue.dart';
import 'paper_view.dart';
import 'page_raster_cache.dart';
import 'printing/print_preview_dialog.dart';
import 'properties/document_properties_dialog.dart';
import 'reader_controller.dart';
import 'reader_input.dart';
import 'recents.dart';
import 'start_screen.dart';
import 'reader_page.dart';
import 'reader_sidebar.dart';
import 'relocate.dart';
import 'update_dialog.dart';
import 'window_geometry.dart';

Future<List<String>> pickPdfs() async {
  const group = XTypeGroup(label: 'PDF', extensions: <String>['pdf']);
  final files = await openFiles(acceptedTypeGroups: const [group]);
  return [for (final file in files) file.path];
}

Future<String?> pickPdf() async {
  const group = XTypeGroup(label: 'PDF', extensions: <String>['pdf']);
  final file = await openFile(acceptedTypeGroups: const [group]);
  return file?.path;
}

enum FitMode { width, page, manual }

enum _TabAction { copyName, copyPath, reveal, close, closeOthers }

// Resolve zoom against the new extents during layout, before the viewport
// paints. A post-frame jump would expose a frame at the old scroll offset.
class _ZoomController extends ScrollController {
  double? target;
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ZoomPosition(
    this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _ZoomPosition extends ScrollPositionWithSingleContext {
  _ZoomPosition(
    this.owner, {
    required super.physics,
    required super.context,
    super.oldPosition,
  });
  final _ZoomController owner;
  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = owner.target;
    if (target != null) {
      owner.target = null;
      final next = target.clamp(minScrollExtent, maxScrollExtent);
      if (next != pixels) {
        correctPixels(next);
        // SingleChildScrollView applies dimensions once, while a sliver
        // viewport also needs a second layout pass for its new visible range.
        super.applyContentDimensions(minScrollExtent, maxScrollExtent);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// 一个标签的完整状态：文档、滚动位置、缩放、旋转、历史。
class ReaderTabState {
  ReaderTabState(this.path);

  final String path;
  final ReaderController controller = ReaderController();
  final scroll = _ZoomController();

  final bookmarks = <int>{};
  bool restore = true;
  bool searching = false;
  String query = '';
  double zoomFactor = 1;
  double pageFraction = 0;
  Timer? positionTimer;
  ({int page, double x, double y, Offset pointer})? zoomAnchor;
  String? fileSize;
  final horizontal = _ZoomController();
  final singleScroll = _ZoomController();
  bool get paged => singlePage || paper;
  ScrollController get vertical => paged ? singleScroll : scroll;
  double? paperZoom;
  Size viewport = Size.zero;
  double pixelRatio = 1;
  FitMode fitMode = FitMode.width;
  double itemExtent = 0;
  int rotation = 0;
  bool singlePage = false;
  bool paper = false;
  bool hidden = false;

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
    positionTimer?.cancel();
    horizontal.dispose();
    singleScroll.dispose();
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
    this.printService,
    this.windowOpenQueue,
    this.fileService = const LocalDocumentFileService(),
    this.pickPdfFile,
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
  final PrintService? printService;
  final WindowOpenQueueService? windowOpenQueue;
  final DocumentFileService fileService;

  /// Overrides the file picker used by "重新定位…". Production uses the
  /// system picker; tests inject a deterministic selection or cancellation.
  final Future<String?> Function()? pickPdfFile;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver, WindowListener
    implements ReaderCommandHost {
  final _tabs = <ReaderTabState>[];
  DocumentFileService get _files => widget.fileService;
  final _closedTabs = ClosedTabHistory();
  int _active = 0;

  List<RecentEntry> _recents = const [];
  final _appearance = Appearance();
  final _readerFocus = FocusNode();
  final _viewportKey = GlobalKey();
  final _homeSearch = FocusNode();
  final _find = GlobalKey<SearchPaneState>();
  bool _home = false;
  bool _dragging = false;
  bool _hand = false;
  int _selectionEpoch = 0;
  bool _space = false;
  bool get _panEnabled => _hand || _space;
  bool _sidebarOpen = true;
  int _sidebarTab = 0;
  late final CommandRegistry _commands;
  ReaderCommand? _heldCommand;
  CommandShortcut? _heldShortcut;
  bool _showingShortcuts = false;
  bool _showingProperties = false;
  bool _showingPrint = false;
  bool _relocating = false;
  bool _reopening = false;
  Future<void> _initialOpen = Future<void>.value();
  StreamSubscription<List<ExternalOpenRequest>>? _windowOpenSubscription;
  final _externalOpenQueue = <ExternalOpenRequest>[];
  final _externalRequestIds = <String>{};
  bool _drainingExternalOpen = false;
  Timer? _windowGeometryTimer;
  WindowGeometry? _lastWindowGeometry;
  late bool _zen = widget.initialZen;
  bool get _dark => _appearance.dark;
  InkColors get _colors => _appearance.colors;
  ReaderTabState? get _tab => _tabs.isEmpty || _home ? null : _tabs[_active];
  late final Future<void> _ready;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _readerFocus.addListener(_focusChanged);
    _appearance.addListener(_onControllerChanged);
    _sidebarTab = widget.initialTab == 1 ? 1 : 0;
    _commands = buildReaderCommands(this);
    _ready = _initialize();
    final openQueue = widget.windowOpenQueue;
    if (openQueue != null) {
      _windowOpenSubscription = openQueue.requests.listen(
        _onExternalOpenRequests,
      );
      openQueue.start();
    }
    if (Platform.isWindows) {
      windowManager.addListener(this);
      unawaited(_initWindowGeometry());
    }
  }

  Future<void> _initialize() async {
    final recent = RecentsStore.load();
    await _appearance.load();
    final entries = await recent;
    if (!mounted) return;
    if (widget.initialDark) _appearance.forceDark();
    setState(() => _recents = entries);
    if (widget.initialPaths.isNotEmpty) {
      _initialOpen = _openInitialPaths(widget.initialPaths);
    }
    if (Platform.isWindows) unawaited(_checkForUpdates());
  }

  Future<void> _openInitialPaths(List<String> paths) async {
    final seen = <String>{};
    final queue = [
      for (final path in paths)
        if (path.trim().isNotEmpty && seen.add(OpenQueueBuilder.pathKey(path)))
          path,
    ];
    if (queue.isEmpty) return;
    final multiple = queue.length > 1;
    var failures = 0;
    for (final path in queue) {
      final opened = await _openPath(
        path,
        initial: true,
        keepFocusOnFailure: multiple,
      );
      if (!opened) failures++;
    }
    if (failures > 0 && multiple && mounted) _showOpenFailures(failures);
  }

  void _showOpenFailures(int count) {
    final colors = _colors;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: colors.surface,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 9),
        content: Text(
          '$count 个文件无法打开。可在对应标签中查看原因，或重新选择文件。',
          style: T.ui13.copyWith(color: colors.text),
        ),
        action: SnackBarAction(
          textColor: colors.accent,
          label: '选择其他文件',
          onPressed: _openDialog,
        ),
      ),
    );
  }

  Future<void> _saveBeforeInstall() async {
    _flushPosition();
    await Future.wait([RecentsStore.saved, _appearance.saved]);
  }

  Future<void> _checkForUpdates() async {
    final build = ReaderBuild.current;
    final release = await _appearance.updates.checkOnStartup(build.version);
    if (!mounted ||
        release == null ||
        _zen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final colors = _colors;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: colors.surface,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 9),
        persist: false,
        width: 390,
        showCloseIcon: true,
        closeIconColor: colors.textSecondary,
        content: Text(
          'LumaLeaf Reader ${release.version} 可用',
          style: T.ui13.copyWith(color: colors.text),
        ),
        action: SnackBarAction(
          textColor: colors.accent,
          label: '查看更新',
          onPressed: () {
            if (!mounted) return;
            showDialog<void>(
              context: context,
              barrierDismissible: false,
              animationStyle: _appearance.motion
                  ? null
                  : AnimationStyle.noAnimation,
              builder: (_) => UpdateDialog(
                colors: _colors,
                buildInfo: build,
                available: release,
                beforeInstall: _saveBeforeInstall,
              ),
            );
          },
        ),
      ),
    );
  }

  RecentEntry? _entry(String path) {
    final key = OpenQueueBuilder.pathKey(path);
    return _recents
        .where((entry) => OpenQueueBuilder.pathKey(entry.path) == key)
        .firstOrNull;
  }

  void _save(List<RecentEntry> next) {
    _recents = next;
    unawaited(RecentsStore.save(next));
  }

  void _persist(ReaderTabState tab) {
    final info = tab.controller.info;
    if (info == null || !_tabs.contains(tab)) return;
    tab.positionTimer?.cancel();
    final entry = RecentEntry(
      pageFraction: tab.pageFraction,
      path: tab.path,
      title: tab.title,
      pageCount: info.pageCount,
      page: tab.controller.page,
      zoom: tab.zoomFactor,
      updatedAt: DateTime.now(),
      hidden: tab.hidden,
      fitPage: tab.fitMode == FitMode.page,
      manualZoom: tab.fitMode == FitMode.manual,
      starred: _entry(tab.path)?.starred ?? false,
      bookmarks: tab.bookmarks.toList()..sort(),
    );
    var remaining = RecentsStore.maxEntries - 1;
    _save([
      entry,
      for (final old in _recents)
        if (old.path != entry.path &&
            (old.starred || old.bookmarks.isNotEmpty || remaining-- > 0))
          old,
    ]);
  }

  void _select(int i) {
    _flushPosition();
    _selectionEpoch++;
    _readerFocus.requestFocus();
    setState(() {
      _active = i;
      _home = false;
      _tabs[i].restore = true;
      _persist(_tabs[i]);
    });
    unawaited(_tabs[i].controller.probeExternalFile());
  }

  Future<void> _addTab(String path) async {
    await _ready;
    if (mounted) await _openPath(path);
  }

  Future<bool> _openPath(
    String path, {
    bool initial = false,
    bool keepFocusOnFailure = false,
    bool activate = true,
    ClosedTab? restore,
  }) async {
    final key = OpenQueueBuilder.pathKey(path);
    _markVisible(path);
    final existing = _tabs.indexWhere(
      (t) => OpenQueueBuilder.pathKey(t.path) == key,
    );
    if (existing >= 0) {
      final controller = _tabs[existing].controller;
      if (controller.busy || controller.hasDocument) {
        if (activate) _select(existing);
        return true;
      }
      _closeTab(existing, remember: false);
    }
    final previous = !activate || _home || _tabs.isEmpty
        ? null
        : _tabs[_active];
    final entry = _entry(path);
    _flushPosition();
    final tab = ReaderTabState(path)
      ..zoomFactor = (restore?.zoomFactor ?? entry?.zoom ?? 1.0).clamp(
        0.25,
        4.0,
      )
      ..fitMode = restore != null
          ? restore.manualZoom
                ? FitMode.manual
                : restore.fitPage
                ? FitMode.page
                : FitMode.width
          : entry?.manualZoom == true
          ? FitMode.manual
          : entry?.fitPage == true
          ? FitMode.page
          : FitMode.width
      ..rotation =
          restore?.rotation ?? (initial && widget.initialRotate ? 90 : 0)
      ..singlePage = restore?.singlePage ?? (initial && widget.initialSingle)
      ..paper = restore?.paper ?? (initial && widget.initialPaper)
      ..query = initial ? widget.initialQuery ?? '' : '';
    tab.fileSize = _fileSizeLabel(tab);
    tab.controller.addListener(_onControllerChanged);
    tab.scroll.addListener(() => _onScroll(tab));
    setState(() {
      if (activate) {
        _home = false;
        _tabs.add(tab);
        _active = _tabs.length - 1;
      } else {
        _tabs.add(tab);
      }
    });
    if (activate) _readerFocus.requestFocus();
    await tab.controller.open(path);
    if (!mounted || !_tabs.contains(tab)) return false;
    if (tab.controller.pageCount == 0 || !tab.controller.hasDocument) {
      if (activate &&
          keepFocusOnFailure &&
          previous != null &&
          _tabs.contains(previous) &&
          _tab == tab) {
        setState(() {
          _active = _tabs.indexOf(previous);
          _home = false;
          previous.restore = true;
        });
        _readerFocus.requestFocus();
      }
      return false;
    }
    final target = restore != null
        ? restore.page
        : initial && widget.initialPage > 0
        ? widget.initialPage - 1
        : entry?.page ?? 0;
    tab.controller.setPage(target.clamp(0, tab.controller.pageCount - 1));
    if (restore != null) {
      if (restore.pageCount == tab.controller.pageCount &&
          restore.page == tab.controller.page) {
        tab.pageFraction = restore.pageFraction;
      }
    } else if (!(initial && widget.initialPage > 0) &&
        entry?.pageCount == tab.controller.pageCount) {
      tab.pageFraction = entry!.pageFraction;
    }
    tab.bookmarks.addAll(
      (restore != null ? restore.bookmarks : entry?.bookmarks ?? const <int>[])
          .where((v) => v >= 0),
    );
    tab.record(tab.controller.page);
    tab.searching = initial && (widget.initialTab == 2 || tab.query.isNotEmpty);
    tab.restore = true;
    if (activate && tab == _tab) _readerFocus.requestFocus();
    _persist(tab);
    _closedTabs.removePath(path);
    setState(() {});
    return true;
  }

  void _search() {
    final tab = _tab;
    if (tab == null) {
      _homeSearch.requestFocus();
      return;
    }
    if (!tab.controller.hasDocument) return;
    setState(() {
      _zen = false;
      tab.paper = false;
      tab.searching = true;
    });
    _find.currentState?.focus();
  }

  void _dismissSearch() {
    final tab = _tab;
    if (tab == null) return;
    tab.controller.cancelSearch();
    tab.controller.setHighlight(tab.controller.page, null);
    setState(() => tab.searching = false);
  }

  void _bookmark() {
    final tab = _tab;
    if (tab == null || !tab.controller.hasDocument) return;
    _toggleBookmark(tab, tab.controller.page);
  }

  void _toggleBookmark(ReaderTabState tab, int page) {
    setState(() {
      if (!tab.bookmarks.add(page)) tab.bookmarks.remove(page);
      _persist(tab);
    });
  }

  void _onControllerChanged() => setState(() {});

  void _onScroll(ReaderTabState tab) {
    if (tab.controller.pageCount == 0) return;
    if (tab != _tab || tab.restore || !tab.scroll.hasClients) return;
    final offsets = tab.offsets;
    final page = offsets == null
        ? (tab.itemExtent <= 0
              ? 0
              : (tab.scroll.offset / tab.itemExtent).floor())
        : _pageAtOffset(tab, tab.scroll.offset);
    final end = tab.scroll.position.maxScrollExtent;
    final clamped = end > 0 && tab.scroll.offset >= end - 0.1
        ? tab.controller.pageCount - 1
        : page.clamp(0, tab.controller.pageCount - 1);
    if (offsets != null) {
      tab.pageFraction =
          ((tab.scroll.offset - offsets[clamped]) /
                  (offsets[clamped + 1] - offsets[clamped]))
              .clamp(0.0, 1.0);
    }
    _prefetch(tab);
    if (clamped != tab.controller.page) {
      tab.controller.setPage(clamped);
      _persist(tab);
    } else {
      tab.positionTimer?.cancel();
      tab.positionTimer = Timer(
        const Duration(milliseconds: 300),
        () => _persist(tab),
      );
    }
  }

  void _flushPosition() {
    final tab = _tab;
    tab?.controller.prefetch(const []);
    if (tab != null && tab.positionTimer?.isActive == true) _persist(tab);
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

  void _jumpTo(int page, {bool record = true, bool bottom = false}) {
    final tab = _tab;
    if (tab == null) return;
    if (page < 0 || page >= tab.controller.pageCount) return;
    final offsets = tab.offsets;
    if (tab.scroll.hasClients && !tab.paged) {
      final dy = offsets != null && page < offsets.length - 1
          ? offsets[page]
          : page * tab.itemExtent;
      tab.scroll.jumpTo(dy.clamp(0.0, tab.scroll.position.maxScrollExtent));
    }
    if (tab.paged && tab.singleScroll.hasClients) {
      // Resolve against the incoming page's dimensions before its first paint.
      if (page == tab.controller.page) {
        tab.singleScroll.jumpTo(0);
      } else {
        tab.singleScroll.target = bottom ? double.infinity : 0;
      }
    }
    tab.pageFraction = 0;
    tab.controller.setPage(page);
    _persist(tab);
    if (record) {
      tab.record(page);
      tab.controller.setHighlight(page, null);
    }
  }

  void _jumpToHit(SearchHit hit) {
    _jumpTo(hit.page);
    final tab = _tab;
    if (tab == null) return;
    tab.controller.setHighlight(hit.page, hit.rect);
    final info =
        tab.controller.cachedPageInfo(hit.page) ?? tab.controller.firstPage;
    if (info == null ||
        tab.rotation != 0 ||
        !tab.scroll.hasClients ||
        tab.offsets == null) {
      return;
    }
    // SearchHit rectangles stay in PDF user space. Map them once through the
    // page's own rotation, crop origin and user unit before scrolling.
    final display = info.userRectToDisplay(hit.rect);
    final pos = tab.scroll.position;
    final y = display.y0 * tab.offsetsWidth / info.width;
    if (y > pos.viewportDimension * 0.75) {
      tab.scroll.jumpTo(
        (tab.offsets![hit.page] + y - pos.viewportDimension * 0.35).clamp(
          0.0,
          pos.maxScrollExtent,
        ),
      );
    }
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
    final paths = await pickPdfs();
    if (paths.isNotEmpty) await _openPickedPaths(paths);
  }

  Future<void> _openPickedPaths(List<String> paths) async {
    await _ready;
    if (!mounted) return;
    final queue = await OpenQueueBuilder.build(paths);
    if (!mounted) return;
    final notices = <String>[];
    if (queue.ignored > 0) {
      notices.add('已忽略 ${queue.ignored} 个非 PDF 文件或文件夹');
    }
    if (queue.duplicates > 0) {
      notices.add('已忽略 ${queue.duplicates} 个重复项目');
    }
    if (queue.paths.isEmpty) {
      if (notices.isNotEmpty) _showQueueNotice(notices.join('，'));
      return;
    }
    await _openQueuedPaths(queue.paths);
    if (notices.isNotEmpty && mounted) {
      _showQueueNotice(notices.join('，'));
    }
  }

  void _onExternalOpenRequests(List<ExternalOpenRequest> requests) {
    if (!mounted) return;
    for (final request in requests) {
      if (!_externalRequestIds.add(request.id)) continue;
      if (_externalRequestIds.length > 64) {
        _externalRequestIds.remove(_externalRequestIds.first);
      }
      _externalOpenQueue.add(request);
    }
    unawaited(_drainExternalOpenQueue());
  }

  Future<void> _drainExternalOpenQueue() async {
    if (_drainingExternalOpen) return;
    _drainingExternalOpen = true;
    try {
      await _ready;
      await _initialOpen;
      while (mounted && _externalOpenQueue.isNotEmpty) {
        final request = _externalOpenQueue.removeAt(0);
        try {
          await _bringWindowToFrontForOpen();
          if (!mounted) return;
          if (request.paths.isNotEmpty) {
            await _openPickedPaths(request.paths);
          }
        } catch (_) {
          // Keep processing later handoffs even if one request is malformed.
        }
      }
    } finally {
      _drainingExternalOpen = false;
    }
  }

  Future<void> _bringWindowToFrontForOpen() async {
    if (!Platform.isWindows) return;
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {
      // The system may refuse foreground activation; the open still proceeds.
    }
  }

  Future<void> _openQueuedPaths(List<String> paths) async {
    var failures = 0;
    var activated = false;
    var userInteracted = false;
    for (final path in paths) {
      final activate = !activated && !userInteracted;
      final epoch = _selectionEpoch;
      final opened = await _openPath(
        path,
        keepFocusOnFailure: activate && paths.length > 1,
        activate: activate,
      );
      if (opened) {
        activated = true;
      } else {
        failures++;
        if (_selectionEpoch != epoch) userInteracted = true;
      }
      if (!mounted) return;
    }
    if (failures > 0 && paths.length > 1) _showOpenFailures(failures);
  }

  void _showQueueNotice(String message) {
    final colors = _colors;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: colors.surface,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 8),
        content: Text(message, style: T.ui13.copyWith(color: colors.text)),
      ),
    );
  }

  void _markVisible(String path) {
    final key = OpenQueueBuilder.pathKey(path);
    var changed = false;
    final next = <RecentEntry>[];
    for (final entry in _recents) {
      if (OpenQueueBuilder.pathKey(entry.path) == key && entry.hidden) {
        next.add(entry.withHidden(false));
        changed = true;
      } else {
        next.add(entry);
      }
    }
    if (changed) _save(next);
    for (final tab in _tabs) {
      if (OpenQueueBuilder.pathKey(tab.path) == key) tab.hidden = false;
    }
  }

  void _hideRecent(String path) {
    final key = OpenQueueBuilder.pathKey(path);
    var changed = false;
    final next = <RecentEntry>[];
    for (final entry in _recents) {
      if (OpenQueueBuilder.pathKey(entry.path) == key) {
        next.add(entry.withHidden(true));
        if (!entry.hidden) changed = true;
      } else {
        next.add(entry);
      }
    }
    for (final tab in _tabs) {
      if (OpenQueueBuilder.pathKey(tab.path) == key) tab.hidden = true;
    }
    if (changed) setState(() => _save(next));
  }

  /// Hides every recent-reading entry without deleting files or any related
  /// data. Favorites, bookmarks and reading progress stay in the record; open
  /// tabs keep their hidden flag so closing them cannot repopulate the list.
  void _clearRecent() {
    var changed = false;
    final next = <RecentEntry>[];
    for (final entry in _recents) {
      if (entry.hidden) {
        next.add(entry);
      } else {
        next.add(entry.withHidden(true));
        changed = true;
      }
    }
    final hiddenKeys = {
      for (final entry in next)
        if (entry.hidden) OpenQueueBuilder.pathKey(entry.path),
    };
    for (final closed in _closedTabs.entries) {
      if (hiddenKeys.contains(OpenQueueBuilder.pathKey(closed.path))) {
        _closedTabs.removePath(closed.path);
      }
    }
    for (final tab in _tabs) {
      tab.hidden = true;
    }
    if (changed) setState(() => _save(next));
  }

  void _forgetRecent(String path) {
    final key = OpenQueueBuilder.pathKey(path);
    _closedTabs.removePath(path);
    final next = [
      for (final entry in _recents)
        if (OpenQueueBuilder.pathKey(entry.path) != key) entry,
    ];
    final wasHome = _home;
    _selectionEpoch++;
    for (var index = _tabs.length - 1; index >= 0; index--) {
      if (OpenQueueBuilder.pathKey(_tabs[index].path) != key) continue;
      final tab = _tabs.removeAt(index);
      tab.dispose();
      if (_tabs.isEmpty) {
        _active = 0;
      } else if (index < _active) {
        _active--;
      } else if (_active >= _tabs.length) {
        _active = _tabs.length - 1;
      }
    }
    if (_tabs.isEmpty && !wasHome) _zen = false;
    setState(() => _save(next));
  }

  Future<void> _relocateRecent(String oldPath) async {
    if (_relocating) return;
    await _ready;
    if (!mounted) return;
    final oldKey = OpenQueueBuilder.pathKey(oldPath);
    final oldEntry = _recents
        .where((entry) => OpenQueueBuilder.pathKey(entry.path) == oldKey)
        .firstOrNull;
    if (oldEntry == null) return;
    final picker = widget.pickPdfFile ?? pickPdf;
    final newPath = await picker();
    if (!mounted || newPath == null) return;
    final newKey = OpenQueueBuilder.pathKey(newPath);
    if (newKey == oldKey) return;
    _relocating = true;
    final probe = ReaderController();
    try {
      await probe.open(newPath);
      if (!mounted) return;
      if (!probe.hasDocument) {
        await _showRelocateMessage(
          '无法重新定位',
          probe.error ?? ReaderController.genericMessage,
        );
        return;
      }
      final newCount = probe.pageCount;
      final targetEntry = _recents
          .where((entry) => OpenQueueBuilder.pathKey(entry.path) == newKey)
          .firstOrNull;
      final oldCount = oldEntry.pageCount;
      final notice = relocateNotice(
        oldPageCount: oldCount,
        newPageCount: newCount,
        targetExists: targetEntry != null,
      );
      if (notice != null) {
        final confirmed = await _confirmRelocate(notice);
        if (!mounted || confirmed != true) return;
      }
      final merge = mergeRelocatedRecent(
        recents: _recents,
        oldEntry: oldEntry,
        newPath: newPath,
        newPageCount: newCount,
      );
      if (!mounted) return;
      setState(() => _save(merge.recents));
      for (var index = _tabs.length - 1; index >= 0; index--) {
        final tab = _tabs[index];
        if (OpenQueueBuilder.pathKey(tab.path) == oldKey &&
            !tab.controller.hasDocument) {
          _closeTab(index, remember: false);
        }
      }
      _showQueueNotice('已重新定位到 ${merge.merged.title}');
    } finally {
      probe.dispose();
      _relocating = false;
    }
  }

  Future<void> _showRelocateMessage(String title, String message) async {
    final colors = _colors;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        title: Text(
          title,
          style: T.ui16.copyWith(
            fontWeight: FontWeight.w600,
            color: colors.text,
          ),
        ),
        content: Text(
          message,
          style: T.ui13.copyWith(color: colors.text, height: 1.5),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirmRelocate(String message) {
    final colors = _colors;
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        title: Text(
          '重新定位文档',
          style: T.ui16.copyWith(
            fontWeight: FontWeight.w600,
            color: colors.text,
          ),
        ),
        content: Text(
          message,
          style: T.ui13.copyWith(color: colors.text, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('继续'),
          ),
        ],
      ),
    );
  }

  Future<void> _reopenClosedTab() async {
    if (_reopening || _closedTabs.isEmpty) return;
    _reopening = true;
    var skipped = 0;
    try {
      while (_closedTabs.isNotEmpty) {
        final closed = _closedTabs.pop()!;
        final key = OpenQueueBuilder.pathKey(closed.path);
        final alreadyOpen = _tabs.any(
          (tab) =>
              OpenQueueBuilder.pathKey(tab.path) == key &&
              tab.controller.hasDocument,
        );
        if (!alreadyOpen) {
          FileSystemEntityType type;
          try {
            type = await FileSystemEntity.type(closed.path, followLinks: true);
          } catch (_) {
            type = FileSystemEntityType.notFound;
          }
          if (type != FileSystemEntityType.file) {
            skipped++;
            continue;
          }
        }
        if (!mounted) return;
        await _openPath(closed.path, restore: closed);
        break;
      }
      if (skipped > 0 && mounted) {
        _showQueueNotice('已跳过 $skipped 个找不到的已关闭标签');
      }
    } finally {
      _reopening = false;
      if (mounted) setState(() {});
    }
  }

  void _closeTab(int index, {bool remember = true}) {
    if (index < 0 || index >= _tabs.length) return;
    _selectionEpoch++;
    if (index == _active) _flushPosition();
    final tab = _tabs.removeAt(index);
    if (remember && tab.controller.hasDocument) {
      _closedTabs.add(
        ClosedTab(
          path: tab.path,
          page: tab.controller.page,
          pageCount: tab.controller.pageCount,
          pageFraction: tab.pageFraction,
          zoomFactor: tab.zoomFactor,
          fitPage: tab.fitMode == FitMode.page,
          manualZoom: tab.fitMode == FitMode.manual,
          rotation: tab.rotation,
          singlePage: tab.singlePage,
          paper: tab.paper,
          bookmarks: tab.bookmarks.toList()..sort(),
        ),
      );
    }
    tab.dispose();
    if (_tabs.isEmpty) {
      _zen = false;
      _home = false;
      _active = 0;
    } else if (index < _active) {
      _active--;
    } else if (_active >= _tabs.length) {
      _active = _tabs.length - 1;
    }
    setState(() {});
  }

  /// Closes every tab except [keep]. The target becomes active even when it
  /// was not active at the time of the menu action.
  void _closeOtherTabs(ReaderTabState keep) {
    if (_tabs.length <= 1 || !_tabs.contains(keep)) return;
    while (_tabs.length > 1) {
      final keepIndex = _tabs.indexOf(keep);
      if (keepIndex < 0) return;
      _closeTab(keepIndex == 0 ? 1 : 0);
    }
    final index = _tabs.indexOf(keep);
    if (index >= 0 && mounted) {
      setState(() {
        _active = index;
        _home = false;
      });
    }
  }

  Future<void> _showTabMenu(int index, Offset globalPosition) async {
    if (index < 0 || index >= _tabs.length) return;
    final tab = _tabs[index];
    final c = _colors;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final anchor = overlay.globalToLocal(globalPosition);
    PopupMenuItem<_TabAction> item(
      _TabAction action,
      IconData icon,
      String label, {
      bool enabled = true,
    }) => PopupMenuItem<_TabAction>(
      value: action,
      enabled: enabled,
      height: 36,
      child: Row(
        spacing: 11,
        children: [
          Icon(
            icon,
            size: 17,
            color: enabled ? c.textSecondary : c.textTertiary,
          ),
          Text(
            label,
            style: T.ui13.copyWith(
              color: enabled ? c.text : c.textSecondary,
            ),
          ),
        ],
      ),
    );
    final action = await showMenu<_TabAction>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(anchor.dx, anchor.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      constraints: const BoxConstraints.tightFor(width: 204),
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 5,
      shadowColor: c.shadow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: c.chromeLine),
      ),
      items: [
        item(_TabAction.copyName, Icons.copy_outlined, '复制文件名'),
        item(_TabAction.copyPath, Icons.link_outlined, '复制完整路径'),
        item(_TabAction.reveal, Icons.folder_open_outlined, '在文件夹中显示'),
        const PopupMenuDivider(height: 4),
        item(_TabAction.close, Icons.close, '关闭标签'),
        item(
          _TabAction.closeOthers,
          Icons.tab_unselected_outlined,
          '关闭其他标签',
          enabled: _tabs.length > 1,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _TabAction.copyName:
        await _copyReaderText(tab.title, '已复制文件名');
      case _TabAction.copyPath:
        await _copyReaderText(tab.path, '已复制完整路径');
      case _TabAction.reveal:
        await _revealDocumentPath(tab.path);
      case _TabAction.close:
        final current = _tabs.indexOf(tab);
        if (current >= 0) _closeTab(current);
      case _TabAction.closeOthers:
        _closeOtherTabs(tab);
    }
  }

  @override
  void dispose() {
    _flushPosition();
    if (Platform.isWindows) {
      windowManager.removeListener(this);
      _windowGeometryTimer?.cancel();
      _saveWindowGeometrySync();
    }
    _windowOpenSubscription?.cancel();
    _windowOpenSubscription = null;
    widget.windowOpenQueue?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _readerFocus.removeListener(_focusChanged);
    _readerFocus.dispose();
    _homeSearch.dispose();
    _appearance.dispose();
    for (final tab in _tabs) {
      tab.dispose();
    }
    super.dispose();
  }

  Future<void> _initWindowGeometry() async {
    if (!mounted || !Platform.isWindows) return;
    try {
      final stored = await WindowGeometryStore.load();
      if (!mounted) return;
      if (stored != null) _lastWindowGeometry = stored;
      if (await windowManager.isMinimized() ||
          await windowManager.isFullScreen()) {
        return;
      }
      if (!await windowManager.isMaximized()) {
        _lastWindowGeometry = WindowGeometry(
          bounds: await windowManager.getBounds(),
          maximized: false,
        );
      } else if (_lastWindowGeometry != null) {
        _lastWindowGeometry = WindowGeometry(
          bounds: _lastWindowGeometry!.bounds,
          maximized: true,
        );
      }
    } catch (_) {
      // Tests and managed desktops may not provide the window plugin.
    }
  }

  Future<void> _rememberWindowGeometry() async {
    if (!mounted || !Platform.isWindows) return;
    try {
      if (await windowManager.isMinimized() ||
          await windowManager.isFullScreen()) {
        return;
      }
      if (await windowManager.isMaximized()) {
        final previous = _lastWindowGeometry;
        if (previous != null) {
          _lastWindowGeometry = WindowGeometry(
            bounds: previous.bounds,
            maximized: true,
          );
        } else {
          final stored = await WindowGeometryStore.load();
          if (stored != null) {
            _lastWindowGeometry = WindowGeometry(
              bounds: stored.bounds,
              maximized: true,
            );
          }
        }
      } else {
        _lastWindowGeometry = WindowGeometry(
          bounds: await windowManager.getBounds(),
          maximized: false,
        );
      }
    } catch (_) {}
  }

  void _scheduleWindowGeometrySave() {
    if (!Platform.isWindows) return;
    _windowGeometryTimer?.cancel();
    unawaited(_rememberWindowGeometry());
    _windowGeometryTimer = Timer(
      const Duration(milliseconds: 400),
      _saveWindowGeometry,
    );
  }

  void _saveWindowGeometry() {
    final geometry = _lastWindowGeometry;
    if (geometry != null) {
      unawaited(WindowGeometryStore.save(geometry));
    }
  }

  void _saveWindowGeometrySync() {
    final geometry = _lastWindowGeometry;
    if (geometry != null) WindowGeometryStore.saveSync(geometry);
  }

  Future<void> _closeWindow() async {
    _windowGeometryTimer?.cancel();
    await _rememberWindowGeometry();
    _saveWindowGeometrySync();
    try {
      await windowManager.close();
    } catch (_) {}
  }

  @override
  void onWindowMoved() => _scheduleWindowGeometrySave();

  @override
  void onWindowResized() => _scheduleWindowGeometrySave();

  @override
  void onWindowMaximize() => _scheduleWindowGeometrySave();

  @override
  void onWindowUnmaximize() => _scheduleWindowGeometrySave();

  @override
  void onWindowRestore() => _scheduleWindowGeometrySave();

  @override
  void onWindowClose() => _saveWindowGeometrySync();

  void _focusChanged() {
    if (_readerFocus.hasPrimaryFocus) return;
    if (_space) setState(() => _space = false);
    final held = _heldCommand;
    _heldCommand = null;
    _heldShortcut = null;
    held?.release?.call();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      if (_space) setState(() => _space = false);
      final held = _heldCommand;
      _heldCommand = null;
      _heldShortcut = null;
      held?.release?.call();
    } else {
      final tab = _tab;
      if (tab != null) {
        unawaited(tab.controller.probeExternalFile(force: true));
      }
    }
  }

  void _toggleHand() {
    _readerFocus.requestFocus();
    setState(() => _hand = !_hand);
  }

  EditableTextState? get _focusedEditable {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return null;
    return context.findAncestorStateOfType<EditableTextState>();
  }

  bool get _editingText => _focusedEditable != null;

  bool get _composing {
    final editable = _focusedEditable;
    if (editable == null) return false;
    return !editable.widget.controller.value.composing.isCollapsed;
  }

  CommandAvailability get _availability {
    final tab = _tab;
    return CommandAvailability(
      surface: tab == null ? CommandSurface.home : CommandSurface.reader,
      hasDocument: tab?.controller.hasDocument ?? false,
      prints: widget.printService != null,
      canReopen: _closedTabs.isNotEmpty,
      searching: tab?.searching ?? false,
      zen: _zen,
      paper: tab?.paper ?? false,
      editingText: _editingText,
      composing: _composing,
      readerFocused: _readerFocus.hasPrimaryFocus,
      tabCount: _tabs.length,
      currentPage: tab?.controller.page ?? 0,
      pageCount: tab?.controller.pageCount ?? 0,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) {
      final held = _heldCommand;
      final shortcut = _heldShortcut;
      if (held != null && shortcut != null && shortcut.matchesRelease(event)) {
        _heldCommand = null;
        _heldShortcut = null;
        held.release?.call();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    // While an IME is composing, keys (including Esc) belong to the text field.
    if (_composing) return KeyEventResult.ignored;
    if (event is KeyRepeatEvent) {
      return _heldCommand == null
          ? KeyEventResult.ignored
          : KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final match = _commands.matchShortcut(event, _availability);
    if (match == null) return KeyEventResult.ignored;
    if (match.shortcut.hold) {
      if (_heldCommand != null) return KeyEventResult.handled;
      _heldCommand = match.command;
      _heldShortcut = match.shortcut;
      match.command.execute();
      return KeyEventResult.handled;
    }
    match.command.execute();
    return KeyEventResult.handled;
  }

  @override
  void openDocumentDialog() => unawaited(_openDialog());

  @override
  void openDocumentProperties() => unawaited(_openDocumentProperties());

  @override
  void openPrintPreview() => unawaited(_openPrintPreview());

  @override
  void reopenClosedTab() => unawaited(_reopenClosedTab());

  @override
  void copyDocumentName() => unawaited(_copyCurrentFileName());

  @override
  void copyDocumentPath() => unawaited(_copyCurrentDocumentPath());

  @override
  void revealDocument() => unawaited(_revealCurrentDocument());

  Future<void> _copyCurrentFileName() async {
    final tab = _tab;
    if (tab == null) return;
    await _copyReaderText(tab.title, '已复制文件名');
  }

  Future<void> _copyCurrentDocumentPath() async {
    final tab = _tab;
    if (tab == null) return;
    await _copyReaderText(tab.path, '已复制完整路径');
  }

  Future<void> _copyReaderText(String text, String success) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = success;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      message = '未能访问剪贴板';
    }
    if (!mounted) return;
    final colors = _colors;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: colors.surface,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        content: Text(message, style: T.ui13.copyWith(color: colors.text)),
      ),
    );
  }

  Future<void> _revealCurrentDocument() async {
    final tab = _tab;
    if (tab == null) return;
    await _revealDocumentPath(tab.path);
  }

  Future<void> _revealDocumentPath(String path) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await _files.reveal(path);
    if (!mounted) return;
    final colors = _colors;
    switch (result) {
      case RevealResult.selected:
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            backgroundColor: colors.surface,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 3),
            content: Text(
              '已在文件夹中选中该文件',
              style: T.ui13.copyWith(color: colors.text),
            ),
          ),
        );
      case RevealResult.parentAvailable:
        final open = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: colors.surface,
            title: Text(
              '原文件已移动或不可访问',
              style: T.ui16.copyWith(
                fontWeight: FontWeight.w600,
                color: colors.text,
              ),
            ),
            content: Text(
              '是否打开它所在的文件夹？不会自动搜索硬盘。',
              style: T.ui13.copyWith(color: colors.text, height: 1.5),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('打开文件夹'),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (open == true) {
          final opened = await _files.openFolder(File(path).parent.path);
          if (!mounted) return;
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              backgroundColor: colors.surface,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 3),
              content: Text(
                opened ? '已打开文件夹' : '未能打开文件夹',
                style: T.ui13.copyWith(color: colors.text),
              ),
            ),
          );
        }
      case RevealResult.failed:
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            backgroundColor: colors.surface,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 3),
            content: Text(
              '未能打开所在的文件夹',
              style: T.ui13.copyWith(color: colors.text),
            ),
          ),
        );
    }
  }

  Future<void> _openPrintPreview() async {
    final service = widget.printService;
    final tab = _tab;
    if (service == null || tab == null || _showingPrint) return;
    if (!tab.controller.hasDocument) return;
    final session = tab.controller.acquireSession();
    if (session == null) return;
    _showingPrint = true;
    unawaited(tab.controller.probeExternalFile(force: true));
    try {
      var scaleMode = PrintScaleMode.fit;
      try {
        if ((await session.viewerPreferences()).printScalingNone) {
          scaleMode = PrintScaleMode.actual;
        }
      } on EngineException {
        // Optional PDF preferences must not block the print dialog.
      }
      if (!mounted || _tab != tab || tab.controller.info != session.info) {
        await session.release();
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PrintPreviewDialog(
          initialScaleMode: scaleMode,
          service: service,
          session: session,
          currentPage: tab.controller.page,
          colors: _colors,
        ),
      );
    } finally {
      _showingPrint = false;
    }
  }

  Future<void> _openDocumentProperties() async {
    if (_showingProperties) return;
    final tab = _tab;
    if (tab == null || !tab.controller.hasDocument) return;
    final info = tab.controller.info;
    if (info == null) return;
    _showingProperties = true;
    try {
      unawaited(tab.controller.probeExternalFile(force: true));
      final pageIndex = tab.controller.page;
      final page =
          tab.controller.cachedPageInfo(pageIndex) ??
          (pageIndex == 0 ? tab.controller.firstPage : null);
      await showDocumentProperties(
        context,
        document: info,
        page: page,
        pageIndex: pageIndex,
        pageLoader: (index) => tab.controller.pageInfo(index),
        colors: _colors,
        motion: _appearance.motion,
      );
    } finally {
      _showingProperties = false;
    }
  }

  @override
  void focusFind() => _search();

  @override
  void findNext({bool reverse = false}) {
    final tab = _tab;
    if (tab == null) return;
    if (tab.searching) {
      _find.currentState?.next(reverse: reverse);
    } else {
      _search();
    }
  }

  @override
  void promptPageJump() => unawaited(_promptJumpToPage());

  @override
  void zoomStep(bool increase) => _stepZoom(increase);

  @override
  void setZoomPercent(int percent) => _setZoom(percent);

  @override
  void goToPreviousPage() {
    final tab = _tab;
    if (tab == null) return;
    _jumpTo(tab.controller.page - 1);
  }

  @override
  void goToNextPage() {
    final tab = _tab;
    if (tab == null) return;
    _jumpTo(tab.controller.page + 1);
  }

  @override
  void goToFirstPage() => _jumpTo(0);

  @override
  void goToLastPage() {
    final tab = _tab;
    if (tab == null) return;
    _jumpTo(tab.controller.pageCount - 1);
  }

  @override
  void toggleHandTool() => _toggleHand();

  @override
  void beginTemporaryHand() {
    if (!_space) setState(() => _space = true);
  }

  @override
  void endTemporaryHand() {
    if (_space) setState(() => _space = false);
  }

  @override
  void toggleSidebarVisibility() =>
      setState(() => _sidebarOpen = !_sidebarOpen);

  @override
  void rotateDocument() {
    final tab = _tab;
    if (tab == null) return;
    setState(() => tab.rotation = (tab.rotation + 90) % 360);
  }

  @override
  void toggleSinglePage() {
    final tab = _tab;
    if (tab == null) return;
    setState(() => tab.singlePage = !tab.singlePage);
  }

  @override
  void toggleDarkMode() => _appearance.toggleDark();

  @override
  void toggleZenMode() {
    if (_tab == null) return;
    setState(() => _zen = !_zen);
  }

  @override
  void enterPaperView() {
    final tab = _tab;
    if (tab == null) return;
    setState(() {
      tab.paperZoom = null;
      tab.paper = true;
    });
  }

  @override
  void closeActiveTab() {
    if (_tab == null) return;
    _closeTab(_active);
  }

  @override
  void switchTab(int delta) {
    if (_tabs.isEmpty) return;
    _select((_active + delta) % _tabs.length);
  }

  @override
  void dismissOverlay() {
    if (_tab?.searching == true) {
      _dismissSearch();
    } else if (_zen) {
      setState(() => _zen = false);
    }
  }

  @override
  void openShortcutReference() => unawaited(_openShortcutReference());

  Future<void> _openShortcutReference() async {
    if (_showingShortcuts) return;
    _showingShortcuts = true;
    try {
      await showShortcutReference(
        context,
        registry: _commands,
        state: _availability,
        colors: _colors,
        motion: _appearance.motion,
      );
    } finally {
      _showingShortcuts = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ThemeData(
      useMaterial3: true,
      fontFamily: 'Segoe UI',
      fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
      brightness: _dark ? Brightness.dark : Brightness.light,
      colorSchemeSeed: _colors.accent,
    );
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations:
            !_appearance.motion || MediaQuery.disableAnimationsOf(context),
      ),
      child: Theme(
        data: data,
        child: DropTarget(
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: (details) {
            setState(() => _dragging = false);
            unawaited(
              _openPickedPaths([for (final file in details.files) file.path]),
            );
          },
          child: Stack(
            children: [
              Positioned.fill(
                child: Scaffold(
                  backgroundColor: _colors.canvas,
                  body: Focus(
                    focusNode: _readerFocus,
                    autofocus: true,
                    onKeyEvent: _onKey,
                    child: _zen
                        ? _buildZen()
                        : (_tab == null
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
        ),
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
    return PaperView(
      controller: tab.controller,
      colors: _colors,
      title: tab.title,
      repairCount: tab.controller.info?.repairCount,
      pageArea: _body(),
      zoomPercent: (_effectiveScale(tab, _viewport(context)) * 100).round(),
      onPrev: () => _jumpTo(tab.controller.page - 1),
      onNext: () => _jumpTo(tab.controller.page + 1),
      onZoomIn: () => _stepZoom(true),
      onZoomOut: () => _stepZoom(false),
      onRotate: () => setState(() => tab.rotation = (tab.rotation + 90) % 360),
      onToggleSidebar: () => setState(() {
        tab.paper = false;
        _sidebarOpen = true;
      }),
      onSearch: _search,
      onExitPaper: () => setState(() => tab.paper = false),
      onJumpPage: _jumpTo,
    );
  }

  Widget _buildStart() {
    return Column(
      children: [
        _titleBar(tabs: false),
        Expanded(
          child: StartScreen(
            recents: _recents,
            density: _appearance.density,
            grid: _appearance.grid,
            onGrid: (v) => _appearance.grid = v,
            searchFocus: _homeSearch,
            onStar: (path) => setState(
              () => _save([
                for (final e in _recents) e.path == path ? e.toggleStar() : e,
              ]),
            ),
            onRemove: _hideRecent,
            onForget: _forgetRecent,
            onClearRecent: _clearRecent,
            colors: _colors,
            onOpenPath: (path) => _addTab(path),
            onChooseFile: _openDialog,
            fileService: _files,
            onRelocate: (path) => unawaited(_relocateRecent(path)),
          ),
        ),
      ],
    );
  }

  Widget _titleBar({required bool tabs}) {
    Future<void> maximize() async {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    }

    return GestureDetector(
      onPanStart: Platform.isWindows
          ? (_) => windowManager.startDragging()
          : null,
      onDoubleTap: Platform.isWindows ? maximize : null,
      child: ReaderTitleBar(
        c: _colors,
        paths: _tabs.map((t) => t.path).toList(),
        titles: _tabs.map((t) => t.title).toList(),
        active: _active,
        home: !tabs,
        onSelect: _select,
        onClose: _closeTab,
        onTabContextMenu: (index, position) =>
            unawaited(_showTabMenu(index, position)),
        onOpen: _openDialog,
        onHome: () {
          _flushPosition();
          setState(() => _home = true);
        },
        onSettings: () => _appearance.showSettings(
          context,
          beforeInstall: _saveBeforeInstall,
        ),
        onHomeSearch: _search,
        onMinimize: Platform.isWindows ? () => windowManager.minimize() : null,
        onMaximize: Platform.isWindows ? maximize : null,
        onWindowClose: Platform.isWindows ? _closeWindow : null,
        density: _appearance.density,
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

  Future<void> _reloadTab(ReaderTabState tab) async {
    if (!_tabs.contains(tab) || tab.controller.reloading) return;
    final oldPage = tab.controller.page;
    final ok = await tab.controller.reload();
    if (!mounted || !_tabs.contains(tab)) return;
    if (!ok) {
      setState(() {});
      return;
    }
    tab.restore = true;
    if (tab.controller.page != oldPage) tab.pageFraction = 0;
    if (tab.bookmarks.any((page) => page >= tab.controller.pageCount)) {
      final colors = _colors;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: colors.surface,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 9),
          content: Text(
            '部分书签超出新文档页数，已保留，请核对。',
            style: T.ui13.copyWith(color: colors.text),
          ),
        ),
      );
    }
    _persist(tab);
    setState(() {});
  }

  Widget _externalNotice(ReaderTabState tab) {
    final c = _colors;
    final controller = tab.controller;
    final message = controller.reloading
        ? '正在重新加载文档…'
        : controller.reloadFailed
        ? controller.reloadError ?? '重新加载失败，仍保留当前版本'
        : controller.externalState == ExternalFileState.modified
        ? '原文件已更新。当前仍显示已打开的版本。'
        : controller.externalState == ExternalFileState.missing
        ? '原文件已移动或当前不可访问。当前仍显示已打开的版本。'
        : '';
    final actions = <Widget>[
      if (!controller.reloading) ...[
        TextButton(
          onPressed: () => unawaited(_reloadTab(tab)),
          style: _noticeButtonStyle(c.text),
          child: Text(controller.reloadFailed ? '重试重新加载' : '重新加载'),
        ),
        TextButton(
          onPressed: controller.dismissExternalNotice,
          style: _noticeButtonStyle(c.textSecondary),
          child: const Text('保留当前版本'),
        ),
      ],
    ];
    final text = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Icon(Icons.info_outline_rounded, size: 15, color: c.accent),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            message,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: T.ui12.copyWith(color: c.text, height: 1.45),
          ),
        ),
      ],
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 4, 10, 4),
      decoration: BoxDecoration(
        color: c.chrome,
        border: Border(bottom: BorderSide(color: c.chromeLine)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked =
              constraints.maxWidth < 620 ||
              MediaQuery.textScalerOf(context).scale(1) > 1.35;
          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                text,
                if (actions.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 23),
                    child: Wrap(children: actions),
                  ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: text),
              if (actions.isNotEmpty) Wrap(spacing: 2, children: actions),
            ],
          );
        },
      ),
    );
  }

  ButtonStyle _noticeButtonStyle(Color ink) => TextButton.styleFrom(
    foregroundColor: ink,
    textStyle: T.ui12,
    minimumSize: const Size(0, 30),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    animationDuration: _appearance.motion
        ? const Duration(milliseconds: 140)
        : Duration.zero,
  );

  Widget _moreMenu() {
    final c = _colors;
    final state = _availability;
    final items = <PopupMenuEntry<String>>[];
    CommandGroup? group;
    for (final command in _commands.visibleCommands(state)) {
      if (command.group != group) {
        if (group != null) items.add(const PopupMenuDivider(height: 4));
        group = command.group;
        items.add(
          PopupMenuItem<String>(
            enabled: false,
            height: 24,
            child: Text(
              command.group.label,
              style: T.ui11.copyWith(
                color: c.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      }
      final enabled = command.enabled(state);
      final reason = command.reason(state);
      final shortcut = command.shortcutLabel;
      items.add(
        PopupMenuItem<String>(
          value: command.id,
          enabled: enabled,
          height: reason == null ? 36 : 52,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      command.title,
                      style: T.ui12.copyWith(
                        color: enabled ? c.text : c.textSecondary,
                      ),
                    ),
                    if (reason != null)
                      Text(
                        reason,
                        style: T.ui11.copyWith(color: c.textSecondary),
                      ),
                  ],
                ),
              ),
              if (shortcut.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 14),
                  child: Text(
                    shortcut,
                    style: T.ui11.copyWith(color: c.textSecondary),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return PopupMenuButton<String>(
      tooltip: '更多',
      padding: EdgeInsets.zero,
      icon: Icon(Icons.more_horiz, size: 18, color: c.textSecondary),
      color: c.surface,
      onSelected: (id) {
        final command = _commands.byId(id);
        if (command != null && command.enabled(_availability)) {
          command.execute();
        }
      },
      itemBuilder: (_) => items,
    );
  }

  Widget _buildChrome(BuildContext context) {
    final tab = _tab;
    final info = tab?.controller.info;
    return Column(
      children: [
        _titleBar(tabs: true),
        ReaderToolBar(
          density: _appearance.density,
          bookmarked:
              tab != null && tab.bookmarks.contains(tab.controller.page),
          onBookmark: _bookmark,
          handActive: _panEnabled,
          onToggleHand: info == null ? null : _toggleHand,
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
          manualZoom: tab?.fitMode == FitMode.manual,
          onZoomPercent: _setZoom,
          onZoomIn: () => _stepZoom(true),
          onZoomOut: () => _stepZoom(false),
          onFitWidth: () => _fit(FitMode.width),
          onFitPage: () => _fit(FitMode.page),
          layout: tab?.singlePage == true ? 'single' : 'continuous',
          onToggleLayout: () {
            if (tab == null) return;
            setState(() => tab.singlePage = !tab.singlePage);
          },
          onRotate: () {
            if (tab == null) return;
            setState(() => tab.rotation = (tab.rotation + 90) % 360);
          },
          onSearch: _search,
          onPageTap: () => _promptJumpToPage(),
          more: _moreMenu(),
        ),
        if (tab != null &&
            (tab.controller.externalNoticeVisible ||
                tab.controller.reloading ||
                tab.controller.reloadFailed))
          _externalNotice(tab),
        Expanded(
          child: Row(
            children: [
              if (tab != null)
                ReaderSidebar(
                  density: _appearance.density,
                  c: _colors,
                  expanded: _sidebarOpen,
                  labels: const ['缩略图', '目录', '书签'],
                  glyphs: const [
                    LeafGlyph.tiles,
                    LeafGlyph.outline,
                    LeafGlyph.bookmark,
                  ],
                  selected: _sidebarTab,
                  onSelect: (i) => setState(() {
                    _sidebarOpen = !_sidebarOpen || _sidebarTab != i;
                    _sidebarTab = i;
                  }),
                  onCollapse: () => setState(() => _sidebarOpen = false),
                  body: ReaderSidebarBody(
                    key: ObjectKey(tab),
                    controller: tab.controller,
                    tab: _sidebarTab,
                    colors: _colors,
                    onJump: _jumpTo,
                    bookmarks: tab.bookmarks,
                    onToggleBookmark: (page) => _toggleBookmark(tab, page),
                  ),
                ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _body(),
                    if (tab != null && tab.searching)
                      Positioned(
                        top: 12,
                        right: 16,
                        child: KeyedSubtree(
                          key: ObjectKey(tab),
                          child: SearchPane(
                            key: _find,
                            controller: tab.controller,
                            colors: _colors,
                            initialQuery: tab.query,
                            onQuery: (q) => tab.query = q,
                            onJumpHit: _jumpToHit,
                            onClose: _dismissSearch,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ReaderStatusBar(
          density: _appearance.density,
          layout: tab?.singlePage == true ? 'single' : 'continuous',
          c: _colors,
          path: info?.path ?? '',
          page: (tab?.controller.page ?? 0) + 1,
          pages: tab?.controller.pageCount ?? 0,
          pageSize: _pageSizeLabel(tab),
          note: tab?.fileSize,
          repairCount: info?.repairCount,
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
    if (tab == null || !tab.controller.hasDocument) return _document();
    return SizedBox.expand(
      key: _viewportKey,
      child: ReaderInput(
        key: ValueKey((tab, tab.paged)),
        vertical: tab.vertical,
        horizontal: tab.horizontal,
        hand: _panEnabled,
        onFocus: _readerFocus.requestFocus,
        onZoom: _wheelZoom,
        onTurn: tab.paged ? _turn : null,
        child: _document(),
      ),
    );
  }

  void _turn(int direction) {
    final tab = _tab;
    if (tab == null) return;
    final next = tab.controller.page + direction;
    if (next < 0 || next >= tab.controller.pageCount) return;
    _jumpTo(next, bottom: direction < 0);
  }

  void _wheelZoom(PointerScrollEvent event) =>
      _stepZoom(event.scrollDelta.dy < 0, pointer: event.position);

  // Capture the physical page under the cursor, even when it is below the
  // active page. With no pointer, keep the same line at the top in continuous
  // mode, or the centre of a single page.
  void _captureAnchor(ReaderTabState tab, Offset? global) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final offsets = tab.offsets;
    if (box == null ||
        offsets == null ||
        !tab.vertical.hasClients ||
        !tab.horizontal.hasClients ||
        tab.offsetsWidth <= 0) {
      return;
    }
    for (final axis in [tab.horizontal, tab.vertical]) {
      if (axis.position.isScrollingNotifier.value) axis.jumpTo(axis.offset);
    }
    final pointer = global == null
        ? Offset(box.size.width / 2, tab.paged ? box.size.height / 2 : 24)
        : box.globalToLocal(global);
    final width = tab.offsetsWidth;
    final inset = width > box.size.width ? 24.0 : (box.size.width - width) / 2;
    final dy = tab.vertical.offset + pointer.dy;
    final index = tab.paged ? tab.controller.page : _pageAtOffset(tab, dy - 24);
    final height = offsets[index + 1] - offsets[index] - 16;
    final top = tab.paged
        ? _pageInset(tab, height, box.size.height)
        : offsets[index] + 24;
    tab.zoomAnchor = (
      page: index,
      pointer: pointer,
      x: ((tab.horizontal.offset + pointer.dx - inset) / width).clamp(0.0, 1.0),
      y: ((dy - top) / height).clamp(0.0, 1.0),
    );
  }

  double _pageInset(ReaderTabState tab, double height, double viewport) {
    final padding = tab.paper ? 70.0 : 20.0;
    return height + padding * 2 > viewport ? padding : (viewport - height) / 2;
  }

  Widget _document() {
    final tab = _tab;
    if (tab == null || !tab.controller.hasDocument) {
      return _EmptyState(
        controller: tab?.controller,
        onRetry: tab == null ? null : () => _addTab(tab.path),
        onOpen: _openDialog,
        colors: _colors,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final page =
            (tab.paged
                ? tab.controller.cachedPageInfo(tab.controller.page)
                : null) ??
            tab.controller.firstPage!;
        final viewport = Size(constraints.maxWidth, constraints.maxHeight);
        tab.viewport = viewport;
        tab.pixelRatio = MediaQuery.devicePixelRatioOf(context);
        final scale = _effectiveScale(tab, viewport);
        final displayWidth =
            ((tab.rotation ~/ 90).isOdd ? page.height : page.width) * scale;
        final old = tab.offsets;
        _ensureOffsets(tab, displayWidth);
        final anchor = tab.zoomAnchor;
        tab.zoomAnchor = null;
        if (anchor != null) {
          tab.horizontal.target =
              24 + anchor.x * displayWidth - anchor.pointer.dx;
          if (tab.paged) {
            final offsets = tab.offsets!;
            final height = offsets[anchor.page + 1] - offsets[anchor.page] - 16;
            tab.singleScroll.target =
                _pageInset(tab, height, viewport.height) +
                anchor.y * height -
                anchor.pointer.dy;
          }
        }
        if (!tab.paged &&
            (anchor != null ||
                tab.restore ||
                old != tab.offsets ||
                !tab.scroll.hasClients)) {
          final offsets = tab.offsets!;
          final pageIndex = anchor?.page ?? tab.controller.page;
          final extent = offsets[pageIndex + 1] - offsets[pageIndex];
          tab.restore = true;
          tab.scroll.target =
              offsets[pageIndex] +
              (anchor == null
                  ? tab.pageFraction * extent
                  : 24 + anchor.y * (extent - 16) - anchor.pointer.dy);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _tab != tab || !tab.scroll.hasClients) return;
            tab.restore = false;
            if (anchor != null) _onScroll(tab);
          });
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _tab == tab) _prefetch(tab);
        });
        if (tab.paged) {
          final current = tab.controller.page;
          return ColoredBox(
            color: _colors.canvas,
            child: SingleChildScrollView(
              controller: tab.horizontal,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: displayWidth > viewport.width
                    ? displayWidth + 48
                    : viewport.width,
                child: SingleChildScrollView(
                  // Even two equal-sized scans need a fresh vertical viewport
                  // so the requested top/bottom edge is applied before paint.
                  key: ValueKey(current),
                  controller: tab.singleScroll,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: viewport.height),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: tab.paper ? 70 : 20,
                      ),
                      child: ReaderPage(
                        controller: tab.controller,
                        index: current,
                        width: displayWidth,
                        rotation: tab.rotation,
                        devicePixelRatio: MediaQuery.devicePixelRatioOf(
                          context,
                        ),
                        colors: _colors,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }
        final pages = ListView.builder(
          key: ObjectKey(tab),
          controller: tab.scroll,
          cacheExtent: 0,
          itemExtentBuilder: (i, _) => i >= tab.controller.pageCount
              ? null
              : tab.offsets![i + 1] - tab.offsets![i],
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
        );
        return ColoredBox(
          color: _colors.canvas,
          child: SingleChildScrollView(
            controller: tab.horizontal,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: displayWidth > viewport.width
                  ? displayWidth + 48
                  : viewport.width,
              height: viewport.height,
              child: pages,
            ),
          ),
        );
      },
    );
  }

  // Warm the pages just outside the visible range, even when several small
  // pages fit on screen. Compute their real rotated size, not the current
  // page's dimensions, so a warm page is immediately usable at any DPI.
  void _prefetch(ReaderTabState tab) {
    final doc = tab.controller;
    if (!doc.hasDocument || tab.viewport.isEmpty) return;
    var first = doc.page;
    var last = first;
    if (!tab.paged) {
      if (!tab.scroll.hasClients || !tab.scroll.position.hasContentDimensions) {
        return;
      }
      final top = tab.scroll.offset - 16;
      first = _pageAtOffset(tab, top);
      last = _pageAtOffset(tab, top + tab.viewport.height);
    }
    final neighbors = <RasterKey>[];
    for (final index in [last + 1, first - 1]) {
      if (index < 0 || index >= doc.pageCount) continue;
      final info = doc.cachedPageInfo(index);
      if (info == null) continue;
      final width = tab.paged
          ? ((tab.rotation ~/ 90).isOdd ? info.height : info.width) *
                _effectiveScale(tab, tab.viewport, index: index)
          : tab.offsetsWidth;
      neighbors.add((
        page: index,
        width: pagePixelWidth(
          width: width,
          naturalAspect: info.height / info.width,
          rotation: tab.rotation,
          devicePixelRatio: tab.pixelRatio,
        ),
      ));
    }
    doc.prefetch(neighbors);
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
    if (_zen || _tab?.paper == true) return media;
    return Size(
      media.width - (_sidebarOpen ? M.sidebar : ReaderSidebar.railWidth),
      media.height -
          ReaderTitleBar.readerHeight -
          ReaderToolBar.heightFor(_appearance.density) -
          ReaderStatusBar.heightFor(_appearance.density),
    );
  }

  void _fit(FitMode mode) {
    final tab = _tab;
    if (tab == null) return;
    setState(() {
      tab.fitMode = mode;
      tab.zoomFactor = 1;
      _persist(tab);
    });
  }

  void _stepZoom(bool increase, {Offset? pointer}) {
    final tab = _tab;
    if (tab == null) return;
    final current = (_effectiveScale(tab, _viewport(context)) * 100).round();
    if (increase ? current >= 400 : current <= 25) return;
    const steps = [
      25,
      33,
      50,
      67,
      75,
      90,
      100,
      110,
      125,
      150,
      175,
      200,
      250,
      300,
      350,
      400,
    ];
    _setZoom(
      increase
          ? steps.firstWhere((v) => v > current, orElse: () => 400)
          : steps.lastWhere((v) => v < current, orElse: () => 25),
      pointer: pointer,
    );
  }

  void _setZoom(int percent, {Offset? pointer}) {
    final tab = _tab;
    if (tab == null || !tab.controller.hasDocument) return;
    final value = percent.clamp(25, 400) / 100;
    _captureAnchor(tab, pointer);
    setState(() {
      if (tab.paper) {
        tab.paperZoom = value;
        return;
      }
      tab.fitMode = FitMode.manual;
      tab.zoomFactor = value;
      _persist(tab);
    });
  }

  double _effectiveScale(ReaderTabState tab, Size viewport, {int? index}) {
    if (tab.paper && tab.paperZoom != null) return tab.paperZoom!;
    if (!tab.paper && tab.fitMode == FitMode.manual) return tab.zoomFactor;
    final page =
        (tab.paged
            ? tab.controller.cachedPageInfo(index ?? tab.controller.page)
            : null) ??
        tab.controller.firstPage;
    if (page == null) return 1;
    final quarter = (tab.rotation ~/ 90) % 4;
    final pageWidth = quarter.isOdd ? page.height : page.width;
    final pageHeight = quarter.isOdd ? page.width : page.height;

    final availableWidth = (viewport.width - (tab.paper ? 120 : 72)).clamp(
      200.0,
      4000.0,
    );
    final fitWidth = availableWidth / pageWidth;
    var base = fitWidth;
    if (tab.paper || tab.fitMode == FitMode.page) {
      final availableHeight = (viewport.height - (tab.paper ? 140 : 72)).clamp(
        200.0,
        4000.0,
      );
      final fitPage = availableHeight / pageHeight;
      base = fitPage < fitWidth ? fitPage : fitWidth;
    }
    return tab.paper ? base : base * tab.zoomFactor;
  }

  Future<void> _promptJumpToPage() async {
    final tab = _tab;
    if (tab == null) return;
    if (!tab.controller.hasDocument) return;
    final page = await showDialog<int>(
      context: context,
      animationStyle: _appearance.motion ? null : AnimationStyle.noAnimation,
      builder: (_) => _PageDialog(
        colors: _colors,
        current: tab.controller.page + 1,
        count: tab.controller.pageCount,
      ),
    );
    if (mounted &&
        _tab == tab &&
        page != null &&
        page >= 1 &&
        page <= tab.controller.pageCount) {
      _jumpTo(page - 1);
    }
  }
}

class _PageDialog extends StatefulWidget {
  const _PageDialog({
    required this.colors,
    required this.current,
    required this.count,
  });
  final InkColors colors;
  final int current, count;
  @override
  State<_PageDialog> createState() => _PageDialogState();
}

class _PageDialogState extends State<_PageDialog> {
  late final field = TextEditingController(text: widget.current.toString())
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.current.toString().length,
    );
  final focus = FocusNode();
  bool invalid = false;
  @override
  void dispose() {
    field.dispose();
    focus.dispose();
    super.dispose();
  }

  void submit() {
    final page = int.tryParse(field.text);
    if (page == null || page < 1 || page > widget.count) {
      setState(() => invalid = true);
      focus.requestFocus();
      field.selection = TextSelection(
        baseOffset: 0,
        extentOffset: field.text.length,
      );
      return;
    }
    Navigator.pop(context, page);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    return Dialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: SizedBox(
        width: 330,
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '跳转到页',
                style: T.ui16.copyWith(
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 18),
              TextField(
                autofocus: true,
                focusNode: focus,
                controller: field,
                style: T.ui14.copyWith(color: c.text),
                cursorColor: c.accent,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  isDense: true,
                  suffixText: '共 ${widget.count} 页',
                  suffixStyle: T.ui12.copyWith(color: c.textSecondary),
                  enabledBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: c.chromeLine),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: c.accent),
                  ),
                  errorText: invalid ? '请输入 1 至 ${widget.count} 之间的页码' : null,
                ),
                onChanged: (_) {
                  if (invalid) setState(() => invalid = false);
                },
                onSubmitted: (_) => submit(),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(
                      '取消',
                      style: T.ui13.copyWith(color: c.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _PrimaryButton(label: '跳转', colors: c, action: submit),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.label,
    required this.colors,
    required this.action,
  });
  final String label;
  final InkColors colors;
  final VoidCallback action;
  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(
      backgroundColor: colors.solid,
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    onPressed: action,
    child: Text(label),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.controller,
    required this.onOpen,
    required this.onRetry,
    required this.colors,
  });
  final ReaderController? controller;
  final VoidCallback onOpen;
  final VoidCallback? onRetry;
  final InkColors colors;
  @override
  Widget build(BuildContext context) {
    final c = colors;
    final busy = controller?.busy == true;
    return ColoredBox(
      color: c.canvas,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy)
                  SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      color: c.accent,
                      strokeWidth: 2,
                    ),
                  )
                else
                  Icon(
                    Icons.description_outlined,
                    color: c.textSecondary,
                    size: 38,
                  ),
                const SizedBox(height: 14),
                Text(
                  busy ? '正在打开文档…' : '无法打开此文档',
                  style: T.ui16.copyWith(
                    color: c.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (!busy) ...[
                  const SizedBox(height: 8),
                  Text(
                    controller?.error ?? '请检查文件是否存在，或重新选择文件。',
                    textAlign: TextAlign.center,
                    style: T.ui13.copyWith(color: c.textSecondary),
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    alignment: WrapAlignment.center,
                    children: [
                      if (onRetry != null)
                        TextButton(
                          onPressed: onRetry,
                          child: Text(
                            '重试',
                            style: T.ui13.copyWith(color: c.text),
                          ),
                        ),
                      _PrimaryButton(
                        label: '选择其他文件',
                        colors: c,
                        action: onOpen,
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
