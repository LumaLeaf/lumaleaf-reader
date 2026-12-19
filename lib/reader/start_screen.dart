import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'home_cover.dart';
import 'file_operations.dart';
import 'leaf_scrollbar.dart';
import 'recents.dart';

enum _Sort {
  name('文件名'),
  progress('阅读进度'),
  time('上次打开');

  const _Sort(this.label);
  final String label;
}

enum _Action {
  open,
  star,
  copyName,
  copyPath,
  reveal,
  relocate,
  remove,
  forget,
}

class StartScreen extends StatefulWidget {
  const StartScreen({
    super.key,
    required this.recents,
    required this.colors,
    required this.onOpenPath,
    required this.onChooseFile,
    required this.searchFocus,
    required this.density,
    required this.grid,
    required this.onGrid,
    required this.onRemove,
    required this.onStar,
    this.fileService = const LocalDocumentFileService(),
    this.onRelocate,
    this.onForget,
    this.onClearRecent,
  });

  final List<RecentEntry> recents;
  final InkColors colors;
  final ValueChanged<String> onOpenPath;
  final VoidCallback onChooseFile;
  final FocusNode searchFocus;
  final double density;
  final bool grid;
  final ValueChanged<bool> onGrid;
  final ValueChanged<String> onRemove;
  final ValueChanged<String> onStar;
  final DocumentFileService fileService;
  final ValueChanged<String>? onRelocate;
  final ValueChanged<String>? onForget;
  final VoidCallback? onClearRecent;

  @override
  State<StartScreen> createState() => _StartScreenState();
}

class _StartScreenState extends State<StartScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _files = FocusNode();
  String? _selected;
  bool _stars = false;
  bool _searching = false;
  _Sort _sort = _Sort.time;
  bool _ascending = false;

  InkColors get c => widget.colors;
  double get density => widget.density;
  String get _query => _input.text.trim().toLowerCase();

  @override
  void initState() {
    super.initState();
    _searching = widget.searchFocus.hasFocus;
    // The app shell also requests autofocus when it first mounts.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_files.hasFocus &&
          ModalRoute.of(context)?.isCurrent == true) {
        _files.requestFocus();
      }
    });
    widget.searchFocus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(StartScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchFocus != widget.searchFocus) {
      oldWidget.searchFocus.removeListener(_focusChanged);
      widget.searchFocus.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    widget.searchFocus.removeListener(_focusChanged);
    _input.dispose();
    _scroll.dispose();
    _files.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (mounted && widget.searchFocus.hasFocus && !_searching) {
      setState(() => _searching = true);
    }
  }

  void _resetScroll() {
    _selected = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _clearSearch({bool dismiss = false}) {
    _input.clear();
    if (dismiss) {
      _files.requestFocus();
    } else {
      widget.searchFocus.requestFocus();
    }
    setState(() => _searching = !dismiss);
    _resetScroll();
  }

  List<RecentEntry> _matches() {
    final query = _query;
    final matches = widget.recents
        .where(
          (e) =>
              (_stars ? e.starred : !e.hidden) &&
              (e.title.toLowerCase().contains(query) ||
                  e.path.toLowerCase().contains(query)),
        )
        .toList();
    matches.sort((a, b) {
      final difference = switch (_sort) {
        _Sort.time => a.updatedAt.compareTo(b.updatedAt),
        _Sort.name => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        _Sort.progress => a.progress.compareTo(b.progress),
      };
      if (difference == 0) return a.path.compareTo(b.path);
      return _ascending ? difference : -difference;
    });
    return matches;
  }

  // Keep only the shortest folder suffix that distinguishes identical names.
  String? _folder(RecentEntry doc) {
    final peers = widget.recents.where(
      (e) =>
          e.path != doc.path &&
          e.title.toLowerCase() == doc.title.toLowerCase(),
    );
    if (peers.isEmpty) return null;
    List<String> parts(String path) =>
        path.split(RegExp(r'[\\/]')).reversed.skip(1).toList();
    final folders = parts(doc.path);
    if (folders.isEmpty) return '.';
    final others = peers.map((e) => parts(e.path)).toList();
    var count = 1;
    while (count < folders.length &&
        others.any(
          (p) =>
              p.take(count).join('/').toLowerCase() ==
              folders.take(count).join('/').toLowerCase(),
        )) {
      count++;
    }
    return folders.take(count).toList().reversed.join(' / ');
  }

  KeyEventResult _navigate(
    FocusNode node,
    KeyEvent event,
    List<RecentEntry> matches,
    int columns,
    double extent,
    double spacing,
  ) {
    final editing = widget.searchFocus.hasFocus;
    if (matches.isEmpty ||
        event is KeyUpEvent ||
        (!node.hasPrimaryFocus && !editing) ||
        (editing && !_input.value.composing.isCollapsed) ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final current = matches.indexWhere((e) => e.path == _selected);
    if (!editing &&
        current >= 0 &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      if (event is KeyDownEvent) widget.onOpenPath(matches[current].path);
      return KeyEventResult.handled;
    }
    final delta = switch (key) {
      LogicalKeyboardKey.arrowDown => columns,
      LogicalKeyboardKey.arrowUp => -columns,
      LogicalKeyboardKey.arrowLeft when widget.grid && !editing => -1,
      LogicalKeyboardKey.arrowRight when widget.grid && !editing => 1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    final next = current < 0
        ? 0
        : (current + delta).clamp(0, matches.length - 1);
    setState(() => _selected = matches[next].path);
    if (_scroll.hasClients) {
      final position = _scroll.position;
      final top =
          (widget.grid ? 24.0 : 0.0) + (next ~/ columns) * (extent + spacing);
      final bottom = top + extent;
      if (top < position.pixels ||
          bottom > position.pixels + position.viewportDimension) {
        final destination = top < position.pixels
            ? top
            : bottom - position.viewportDimension;
        _scroll.jumpTo(destination.clamp(0.0, position.maxScrollExtent));
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final matches = _matches();
    final top = (size.height * .045).clamp(22.0, 48.0) * density;
    return Material(
      color: c.surface,
      child: LayoutBuilder(
        builder: (context, box) {
          final gap = box.maxWidth <= 720
              ? 18.0
              : box.maxWidth <= 920
              ? 28.0
              : box.maxWidth * .055;
          final width = math.min(1260.0, box.maxWidth - 2 * gap);
          // The scrollbar has its own gutter beside the rows instead of
          // painting over the trailing actions.
          const scrollbar = EdgeInsetsDirectional.only(
            end: LeafScrollbar.gutter,
          );
          final layout = _Columns(
            math.max(0.0, width - LeafScrollbar.gutter),
            box.maxWidth,
          );
          final grid = _gridLayout(layout);
          final listHeight = (.098 * size.height).clamp(74.0, 92.0) * density;
          return Focus(
            focusNode: _files,
            onKeyEvent: (node, event) => _navigate(
              node,
              event,
              matches,
              widget.grid ? grid.crossAxisCount : 1,
              widget.grid ? grid.mainAxisExtent! : listHeight,
              widget.grid ? grid.mainAxisSpacing : 0,
            ),
            child: Center(
              child: SizedBox(
                width: width,
                child: Column(
                  children: [
                    SizedBox(height: top),
                    Padding(
                      padding: scrollbar,
                      child: _toolbar(layout, matches),
                    ),
                    const SizedBox(height: 8),
                    if (matches.isNotEmpty)
                      Padding(padding: scrollbar, child: _header(layout)),
                    Expanded(
                      child: matches.isEmpty
                          ? _empty()
                          : LeafScrollbar(
                              controller: _scroll,
                              colors: c,
                              child: widget.grid
                                  ? _grid(layout, matches, grid)
                                  : ListView.builder(
                                      controller: _scroll,
                                      padding: const EdgeInsets.only(
                                        bottom: 24,
                                      ),
                                      cacheExtent: 0,
                                      itemExtent: listHeight,
                                      itemCount: matches.length,
                                      itemBuilder: (_, index) =>
                                          _doc(matches[index], layout),
                                    ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _tap(Widget child, VoidCallback action, {bool? selected}) => Semantics(
    button: true,
    selected: selected,
    child: InkWell(
      borderRadius: BorderRadius.circular(6),
      hoverColor: c.hover,
      focusColor: c.accentSoft,
      splashFactory: NoSplash.splashFactory,
      highlightColor: c.pressed,
      onTap: action,
      child: child,
    ),
  );

  Widget _icon(
    String label,
    IconData icon,
    VoidCallback action, {
    bool? selected,
    bool small = false,
  }) => Tooltip(
    message: label,
    child: _tap(
      Container(
        width: small ? 28 : 34,
        height: 32,
        decoration: BoxDecoration(
          color: selected == true ? c.accentSoft : null,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(
          icon,
          size: small ? 17 : 19,
          color: selected == true || icon == Icons.star_rounded
              ? c.accent
              : c.textSecondary,
        ),
      ),
      action,
      selected: selected,
    ),
  );

  Widget _toolbar(_Columns layout, List<RecentEntry> matches) {
    Widget tab(bool stars) {
      final active = _stars == stars;
      return _tap(
        Center(
          heightFactor: 1,
          widthFactor: 1,
          child: Text(
            stars ? '收藏' : '最近阅读',
            style: T.ui20.copyWith(
              fontSize: active ? (layout.narrow ? 20 : 23) : 17,
              letterSpacing: active ? -.5 : 0,
              color: active ? c.text : c.textSecondary,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
        () {
          setState(() => _stars = stars);
          _resetScroll();
        },
        selected: active,
      );
    }

    Widget view(bool grid) => _icon(
      grid ? '网格视图' : '列表视图',
      grid ? Icons.grid_view_outlined : Icons.format_list_bulleted,
      () {
        _resetScroll();
        widget.onGrid(grid);
      },
      selected: widget.grid == grid,
    );
    final search = Offstage(
      offstage: !_searching,
      child: Focus(
        skipTraversal: true,
        descendantsAreTraversable: _searching,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape &&
              _input.value.composing.isCollapsed) {
            _clearSearch(dismiss: _input.text.isEmpty);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: SizedBox(
          height: 34,
          width: layout.narrow ? double.infinity : 286,
          child: TextField(
            controller: _input,
            focusNode: widget.searchFocus,
            style: T.ui14.copyWith(color: c.text),
            cursorColor: c.accent,
            onChanged: (_) {
              setState(() {});
              _resetScroll();
            },
            onSubmitted: (_) {
              if (matches.isNotEmpty) {
                final selected = matches.firstWhere(
                  (e) => e.path == _selected,
                  orElse: () => matches.first,
                );
                widget.onOpenPath(selected.path);
              }
            },
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索文件名或路径',
              hintStyle: T.ui14.copyWith(color: c.textSecondary),
              contentPadding: EdgeInsets.zero,
              prefixIcon: Icon(Icons.search, size: 17, color: c.textSecondary),
              prefixIconConstraints: const BoxConstraints.tightFor(width: 34),
              suffixIcon: _icon(
                '关闭搜索',
                Icons.close,
                () => _clearSearch(dismiss: true),
                small: true,
              ),
              suffixIconConstraints: const BoxConstraints.tightFor(width: 32),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(7),
                borderSide: BorderSide(color: c.chromeLine),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(7),
                borderSide: BorderSide(color: c.accent),
              ),
            ),
          ),
        ),
      ),
    );
    return Column(
      children: [
        Row(
          children: [
            tab(false),
            SizedBox(width: layout.narrow ? 14 : 24),
            tab(true),
            const Spacer(),
            if (!layout.narrow) ...[search, const SizedBox(width: 16)],
            if (widget.onClearRecent != null &&
                !_stars &&
                widget.recents.any((entry) => !entry.hidden))
              PopupMenuButton<String>(
                key: const Key('recents-menu'),
                tooltip: '最近阅读操作',
                padding: EdgeInsets.zero,
                icon: Icon(
                  Icons.more_horiz,
                  size: 19,
                  color: c.textSecondary,
                ),
                color: c.surface,
                itemBuilder: (_) => [
                  PopupMenuItem<String>(
                    value: 'clear',
                    height: 36,
                    child: Row(
                      spacing: 11,
                      children: [
                        Icon(
                          Icons.history_toggle_off,
                          size: 17,
                          color: c.textSecondary,
                        ),
                        Text(
                          '清空最近阅读…',
                          style: T.ui13.copyWith(color: c.text),
                        ),
                      ],
                    ),
                  ),
                ],
                onSelected: (_) => unawaited(_confirmClearRecents()),
              ),
            view(false),
            const SizedBox(width: 4),
            view(true),
          ],
        ),
        if (layout.narrow) ...[
          if (_searching) const SizedBox(height: 8),
          search,
        ],
      ],
    );
  }

  Widget _header(_Columns layout) {
    Widget sort(_Sort order) => Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      child: Tooltip(
        message: '按${order.label}排序',
        child: _tap(
          SizedBox(
            height: 32,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  order.label,
                  style: T.ui13.copyWith(color: c.textSecondary),
                ),
                if (_sort == order) ...[
                  const SizedBox(width: 5),
                  Icon(
                    _ascending ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 14,
                    color: c.textSecondary,
                  ),
                ],
              ],
            ),
          ),
          () {
            setState(() {
              _ascending = _sort == order ? !_ascending : order == _Sort.name;
              _sort = order;
            });
            _resetScroll();
          },
        ),
      ),
    );
    return Container(
      height: 46 * density,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.chromeLine)),
      ),
      child: widget.grid || layout.tiny
          ? Row(
              spacing: layout.tiny ? 12 : 22,
              children: _Sort.values.map(sort).toList(),
            )
          : layout.row(
              sort(_Sort.name),
              sort(_Sort.progress),
              sort(_Sort.time),
              const SizedBox.shrink(),
            ),
    );
  }

  Widget _empty() {
    final search = _query.isNotEmpty;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Icon(
              search
                  ? Icons.search
                  : _stars
                  ? Icons.star_outline
                  : Icons.file_copy_outlined,
              size: 34,
              color: c.textSecondary,
            ),
            Text(
              search
                  ? '没有匹配的文档'
                  : _stars
                  ? '暂无收藏'
                  : '还没有阅读记录',
              style: T.ui16.copyWith(
                fontSize: 17,
                color: c.text,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (search)
              TextButton(
                onPressed: _clearSearch,
                child: Text('清除搜索', style: T.ui14.copyWith(color: c.accent)),
              )
            else if (_stars)
              Text(
                '点按文档旁的星标，即可在这里快速找到它。',
                style: T.ui13.copyWith(color: c.textSecondary),
              )
            else
              _tap(
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    '打开文件或将 PDF 拖到这里',
                    style: T.ui14.copyWith(color: c.textSecondary),
                  ),
                ),
                widget.onChooseFile,
              ),
          ],
        ),
      ),
    );
  }

  SliverGridDelegateWithFixedCrossAxisCount _gridLayout(_Columns layout) {
    final gap = layout.narrow ? 16.0 : 28.0;
    final min = layout.narrow ? 132.0 : 165 * density;
    final count = math.max(1, ((layout.width + gap) / (min + gap)).floor());
    final width = (layout.width - (count - 1) * gap) / count;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: count,
      mainAxisSpacing: layout.narrow ? 22 : 32 * density,
      crossAxisSpacing: gap,
      mainAxisExtent: width * 1.3 + 88,
    );
  }

  Widget _grid(
    _Columns layout,
    List<RecentEntry> matches,
    SliverGridDelegateWithFixedCrossAxisCount grid,
  ) {
    return GridView.builder(
      controller: _scroll,
      cacheExtent: 0,
      padding: const EdgeInsets.symmetric(vertical: 24),
      gridDelegate: grid,
      itemCount: matches.length,
      itemBuilder: (_, index) => _doc(matches[index], layout),
    );
  }

  Widget _doc(RecentEntry doc, _Columns layout) {
    final grid = widget.grid;
    final small = !grid && layout.tiny;
    final starLabel = doc.starred ? '取消收藏' : '添加收藏';
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: grid ? 0 : 4,
      children: [
        _icon(
          starLabel,
          doc.starred ? Icons.star_rounded : Icons.star_border_rounded,
          () => widget.onStar(doc.path),
          small: grid,
        ),
        Builder(
          builder: (ctx) => _icon('更多操作', Icons.more_horiz, () {
            final box = ctx.findRenderObject()! as RenderBox;
            _menu(
              doc,
              box.localToGlobal(box.size.bottomRight(Offset.zero)),
              alignRight: true,
            );
          }, small: grid),
        ),
      ],
    );
    final time = Text(
      RecentsStore.humanAge(doc.updatedAt),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: (grid ? T.ui12 : T.ui13).copyWith(color: c.textSecondary),
    );
    final cover = HomeCover(path: doc.path, colors: c, grid: grid);
    final pdf = doc.title.toLowerCase().endsWith('.pdf');
    final title = Text.rich(
      TextSpan(
        text: pdf ? doc.title.substring(0, doc.title.length - 4) : doc.title,
        children: [
          if (pdf)
            TextSpan(
              text: doc.title.substring(doc.title.length - 4),
              style: T.ui14.copyWith(
                color: c.textSecondary,
                fontWeight: FontWeight.w400,
              ),
            ),
        ],
      ),
      style: T.ui14.copyWith(
        fontSize: 15,
        color: c.text,
        fontWeight: FontWeight.w600,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final progress = _progress(doc, layout);
    final folder = _folder(doc);
    final subtitle = folder == null
        ? null
        : Text(
            folder,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: T.ui12.copyWith(color: c.textSecondary),
          );
    final name = Row(
      children: [
        SizedBox(width: 40 * density, height: 52 * density, child: cover),
        SizedBox(width: layout.narrow ? 10 : 17 * density),
        Expanded(
          child: small || subtitle != null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [title, ?subtitle, if (small) progress],
                )
              : title,
        ),
        const SizedBox(width: 10),
      ],
    );
    return GestureDetector(
      key: ValueKey(doc.path),
      onSecondaryTapDown: (d) => _menu(doc, d.globalPosition),
      child: Tooltip(
        message: doc.path,
        waitDuration: const Duration(milliseconds: 850),
        child: Material(
          color: _selected == doc.path ? c.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          animationDuration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 90),
          child: _tap(
            grid
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: cover),
                      const SizedBox(height: 12),
                      title,
                      const SizedBox(height: 6),
                      progress,
                      Row(
                        children: [
                          Expanded(child: subtitle ?? time),
                          actions,
                        ],
                      ),
                    ],
                  )
                : Container(
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: c.chromeLine)),
                    ),
                    child: small
                        ? Row(
                            children: [
                              Expanded(child: name),
                              actions,
                            ],
                          )
                        : layout.row(name, progress, time, actions),
                  ),
            () => widget.onOpenPath(doc.path),
            selected: _selected == doc.path,
          ),
        ),
      ),
    );
  }

  Widget _progress(RecentEntry doc, _Columns layout) {
    final track = ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        color: c.accent,
        backgroundColor: c.chromeLine,
        minHeight: 4,
        value: doc.progress.clamp(0, 1),
      ),
    );
    final small = widget.grid || layout.tiny;
    final style = (small ? T.ui12 : T.ui13).copyWith(
      color: c.textSecondary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final text = Text.rich(
      TextSpan(
        text: doc.pageCount == 0
            ? '—'
            : '${(doc.page + 1).clamp(1, doc.pageCount)}',
        style: style.copyWith(color: c.text, fontWeight: FontWeight.w500),
        children: [
          if (doc.pageCount > 0)
            TextSpan(text: ' / ${doc.pageCount} 页', style: style),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    if (!widget.grid && layout.narrow) return text;
    if (widget.grid) {
      return Row(
        spacing: 9,
        children: [
          Expanded(child: track),
          LimitedBox(maxWidth: 98, child: text),
        ],
      );
    }
    return Row(
      children: [
        SizedBox(
          width: (layout.progress * .4).clamp(70.0, 120.0),
          child: track,
        ),
        SizedBox(width: (layout.width * .012).clamp(10.0, 18.0)),
        Expanded(child: text),
      ],
    );
  }

  Future<void> _menu(
    RecentEntry doc,
    Offset point, {
    bool alignRight = false,
  }) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final anchor = overlay.globalToLocal(point);
    const menuWidth = 204.0;
    PopupMenuItem<_Action> item(_Action action, IconData icon, String name) =>
        PopupMenuItem(
          value: action,
          height: 36,
          child: Row(
            spacing: 11,
            children: [
              Icon(icon, color: c.textSecondary, size: 17),
              Text(name, style: T.ui13.copyWith(color: c.text)),
            ],
          ),
        );
    final action = await showMenu<_Action>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(
          anchor.dx - (alignRight ? menuWidth : 0),
          anchor.dy,
          alignRight ? menuWidth : 0,
          0,
        ),
        Offset.zero & overlay.size,
      ),
      constraints: const BoxConstraints.tightFor(width: menuWidth),
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 5,
      shadowColor: c.shadow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: c.chromeLine),
      ),
      items: [
        item(_Action.open, Icons.menu_book_outlined, '打开文档'),
        item(_Action.star, Icons.star_outline, doc.starred ? '取消收藏' : '添加收藏'),
        item(_Action.copyName, Icons.copy_outlined, '复制文件名'),
        item(_Action.copyPath, Icons.link_outlined, '复制完整路径'),
        item(_Action.reveal, Icons.folder_open_outlined, '在文件夹中显示'),
        if (widget.onRelocate != null)
          item(_Action.relocate, Icons.drive_file_move_outline, '重新定位…'),
        item(_Action.remove, Icons.history_toggle_off, '从最近阅读移除'),
        if (widget.onForget != null)
          item(_Action.forget, Icons.delete_outline, '忘记此文档…'),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case _Action.open:
        widget.onOpenPath(doc.path);
      case _Action.star:
        widget.onStar(doc.path);
      case _Action.remove:
        widget.onRemove(doc.path);
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              doc.starred || doc.bookmarks.isNotEmpty
                  ? '已从最近阅读移除，收藏和书签仍保留'
                  : '已从最近阅读移除',
            ),
            duration: const Duration(seconds: 3),
          ),
        );
      case _Action.forget:
        await _forget(doc);
      case _Action.copyName:
        await _copyText(doc.title, '已复制文件名');
      case _Action.copyPath:
        await _copyText(doc.path, '已复制完整路径');
      case _Action.reveal:
        await _reveal(doc);
      case _Action.relocate:
        widget.onRelocate?.call(doc.path);
      case null:
        return;
    }
  }

  Future<void> _copyText(String text, String success) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = success;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      message = '未能访问剪贴板';
    }
    if (mounted) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
    }
  }

  Future<void> _confirmClearRecents() async {
    final visible = widget.recents.where((entry) => !entry.hidden).length;
    if (visible == 0) return;
    final favorites = widget.recents.where((entry) => entry.starred).length;
    final bookmarks = widget.recents.fold<int>(
      0,
      (sum, entry) => sum + entry.bookmarks.length,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: c.surface,
        title: Text(
          '清空最近阅读？',
          style: T.ui16.copyWith(
            fontWeight: FontWeight.w600,
            color: c.text,
          ),
        ),
        content: Text(
          '将从「最近阅读」隐藏 $visible 篇文档。\n'
          '收藏（$favorites 篇）、书签（$bookmarks 个）和阅读进度仍保留在本机记录中，原文件不会被删除或修改。\n'
          '仅隐藏的记录仍可能包含文件路径，此操作不会清除全部本地记录。',
          style: T.ui13.copyWith(color: c.text, height: 1.5),
        ),
        actions: [
          TextButton(
            key: const Key('clear-recents-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('clear-recents-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    widget.onClearRecent?.call();
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          favorites > 0 || bookmarks > 0
              ? '已清空最近阅读，收藏和书签仍保留'
              : '已清空最近阅读',
        ),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _forget(RecentEntry doc) async {
    final details = <String>[
      '阅读进度（第 ${doc.page + 1} / ${doc.pageCount} 页）',
      doc.starred ? '收藏（已收藏）' : '收藏（未收藏）',
      '${doc.bookmarks.length} 个书签',
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: c.surface,
        title: Text(
          '忘记此文档？',
          style: T.ui16.copyWith(fontWeight: FontWeight.w600, color: c.text),
        ),
        content: Text(
          '将从本机记录中清除：${details.join('、')}。\n'
          '原文件不会被删除或修改。',
          style: T.ui13.copyWith(color: c.text, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('忘记'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true) return;
    widget.onForget?.call(doc.path);
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('已忘记此文档的本地记录'),
        duration: Duration(seconds: 3),
      ),
    );
  }

  Future<void> _reveal(RecentEntry doc) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await widget.fileService.reveal(doc.path);
    if (!mounted) return;
    switch (result) {
      case RevealResult.selected:
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('已在文件夹中选中该文件'),
            duration: Duration(seconds: 3),
          ),
        );
      case RevealResult.parentAvailable:
        final open = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: c.surface,
            title: Text(
              '原文件已移动或不可访问',
              style: T.ui16.copyWith(
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
            content: Text(
              '是否打开它所在的文件夹？不会自动搜索硬盘。',
              style: T.ui13.copyWith(color: c.text, height: 1.5),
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
          final opened = await widget.fileService.openFolder(
            File(doc.path).parent.path,
          );
          if (!mounted) return;
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              content: Text(opened ? '已打开文件夹' : '未能打开文件夹'),
              duration: const Duration(seconds: 3),
            ),
          );
        }
      case RevealResult.failed:
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('未能打开所在的文件夹'),
            duration: Duration(seconds: 3),
          ),
        );
    }
  }
}

class _Columns {
  const _Columns(this.width, this.window);
  final double width, window;
  bool get narrow => window <= 720;
  bool get tiny => window <= 560;
  double get progress => narrow
      ? 110
      : window <= 920
      ? 190
      : math.max(200, width * .25);
  double get time => narrow
      ? 100
      : window <= 920
      ? 110
      : math.max(112, width * .14);

  Widget row(Widget name, Widget pages, Widget age, Widget actions) => Row(
    children: [
      Expanded(child: name),
      SizedBox(width: progress, child: pages),
      SizedBox(width: time, child: age),
      SizedBox(width: 72, child: actions),
    ],
  );
}
