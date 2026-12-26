import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'document_contract.dart';
import 'reader_controller.dart';
import 'reader_page.dart';

/// 侧栏内容：缩略图 / 目录 / 书签。
class ReaderSidebarBody extends StatelessWidget {
  const ReaderSidebarBody({
    super.key,
    required this.controller,
    required this.tab,
    required this.colors,
    required this.onJump,
    required this.bookmarks,
    this.onToggleBookmark,
  });

  final ReaderController controller;
  final int tab;
  final InkColors colors;
  final ValueChanged<int> onJump;
  final Set<int> bookmarks;
  final ValueChanged<int>? onToggleBookmark;
  @override
  Widget build(BuildContext context) {
    switch (tab) {
      case 1:
        return _TocPane(controller: controller, colors: colors, onJump: onJump);
      case 2:
        final pages = bookmarks.toList()..sort();
        if (pages.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LeafIcon(
                  LeafGlyph.bookmark,
                  size: 25,
                  color: colors.textTertiary,
                ),
                const SizedBox(height: 8),
                Text(
                  '暂无书签',
                  style: T.ui12.copyWith(color: colors.textSecondary),
                ),
                if (onToggleBookmark != null && controller.hasDocument)
                  TextButton(
                    onPressed: () => onToggleBookmark!(controller.page),
                    child: Text(
                      '添加当前页',
                      style: T.ui12.copyWith(color: colors.accent),
                    ),
                  ),
              ],
            ),
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.all(6),
          itemCount: pages.length,
          itemBuilder: (_, index) {
            final page = pages[index];
            final valid = page >= 0 && page < controller.pageCount;
            final active = page == controller.page;
            return Material(
              color: active ? colors.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
              child: InkWell(
                borderRadius: BorderRadius.circular(5),
                onTap: valid ? () => onJump(page) : null,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    LeafIcon(
                      LeafGlyph.bookmark,
                      active: true,
                      size: 16,
                      color: active ? colors.accent : colors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        valid ? '第 ${page + 1} 页' : '第 ${page + 1} 页 · 超出当前页数',
                        overflow: TextOverflow.ellipsis,
                        style: T.ui12.copyWith(
                          color: active ? colors.accent : colors.text,
                        ),
                      ),
                    ),
                    if (onToggleBookmark != null)
                      IconButton(
                        tooltip: '移除第 ${page + 1} 页书签',
                        icon: const Icon(Icons.close, size: 15),
                        color: colors.textSecondary,
                        onPressed: () => onToggleBookmark!(page),
                      )
                    else
                      const SizedBox(height: 40),
                  ],
                ),
              ),
            );
          },
        );
      default:
        return _Thumbnails(body: this, page: controller.page);
    }
  }

  double _aspect(int index) {
    final info = controller.cachedPageInfo(index) ?? controller.firstPage;
    return info == null || info.width <= 0 || info.height <= 0
        ? 1.3
        : info.height / info.width;
  }

  double _height(int index) => (108 * _aspect(index)).clamp(36.0, 140.0);

  Widget _thumb(int index, bool active) {
    final aspect = _aspect(index);
    final thumbHeight = _height(index);
    return Container(
      width: thumbHeight / aspect > 108 ? 108 : thumbHeight / aspect,
      height: thumbHeight,
      decoration: BoxDecoration(
        color: colors.page,
        border: Border.all(
          color: active ? colors.accent : colors.sidebarLine,
          width: active ? 2 : 1,
        ),
        borderRadius: BorderRadius.circular(2),
        boxShadow: [
          BoxShadow(
            color: colors.shadow.withValues(alpha: active ? 0.22 : 0.12),
            blurRadius: active ? 10 : 5,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: PageBitmap(
        key: ValueKey((controller, index)),
        controller: controller,
        page: index,
        width: 216,
        thumbnail: true,
        placeholder: () => Center(
          child: Text(
            '${index + 1}',
            style: T.numSm.copyWith(color: colors.textTertiary),
          ),
        ),
      ),
    );
  }
}

class _TocPane extends StatelessWidget {
  const _TocPane({
    required this.controller,
    required this.colors,
    required this.onJump,
  });

  final ReaderController controller;
  final InkColors colors;
  final ValueChanged<int> onJump;

  @override
  Widget build(BuildContext context) {
    final entries = controller.outline;
    if (entries.isEmpty) {
      return Center(
        child: Text(
          '此文档没有目录',
          style: T.ui12.copyWith(color: colors.textSecondary),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final active = entry.pageIndex == controller.page;
        // ABI 3 keeps a missing or undecodable title null, while an empty
        // title stays ''. Show an explicit placeholder instead of inventing a
        // title or rendering a blank, unclickable-looking row.
        final title = entry.title ?? '（无标题）';
        return InkWell(
          onTap: entry.hasDestination ? () => onJump(entry.pageIndex) : null,
          child: Container(
            padding: EdgeInsets.fromLTRB(10 + entry.depth * 14.0, 6, 10, 6),
            color: active ? colors.accentSoft : Colors.transparent,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.ui12.copyWith(
                      color: entry.depth == 0
                          ? colors.text
                          : colors.textSecondary,
                      fontWeight: entry.depth == 0
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ),
                if (entry.hasDestination)
                  Text(
                    '${entry.pageIndex + 1}',
                    style: T.numSm.copyWith(color: colors.textTertiary),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Thumbnails extends StatefulWidget {
  const _Thumbnails({required this.body, required this.page});
  final ReaderSidebarBody body;
  final int page;
  @override
  State<_Thumbnails> createState() => _ThumbnailsState();
}

class _ThumbnailsState extends State<_Thumbnails> {
  int _count = -1;
  double extent(int i) => widget.body._height(i) + 40;
  final scroll = ScrollController();
  void follow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final pos = scroll.position;
      var top = 0.0;
      for (int i = 0; i < widget.page; i++) {
        top += extent(i);
      }
      final height = extent(widget.page);
      if (top < pos.pixels ||
          top + height > pos.pixels + pos.viewportDimension) {
        scroll.jumpTo(
          (top - (pos.viewportDimension - height) / 2).clamp(
            0,
            pos.maxScrollExtent,
          ),
        );
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _count = widget.body.controller.infoCount;
    follow();
  }

  @override
  void didUpdateWidget(_Thumbnails old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page || _count != widget.body.controller.infoCount) {
      _count = widget.body.controller.infoCount;
      follow();
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = widget.body;
    return ListView.builder(
      controller: scroll,
      itemExtentBuilder: (i, _) =>
          i >= body.controller.pageCount ? null : extent(i),
      itemCount: body.controller.pageCount,
      itemBuilder: (_, index) {
        final selected = widget.page == index;
        return InkWell(
          onTap: () => body.onJump(index),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              body._thumb(index, selected),
              const SizedBox(height: 6),
              Text(
                '${index + 1}',
                style: T.numSm.copyWith(
                  color: selected
                      ? body.colors.accent
                      : body.colors.textSecondary,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class SearchPane extends StatefulWidget {
  const SearchPane({
    super.key,
    required this.controller,
    required this.colors,
    required this.initialQuery,
    required this.onQuery,
    required this.onJumpHit,
    required this.onClose,
  });
  final ReaderController controller;
  final InkColors colors;
  final String initialQuery;
  final ValueChanged<String> onQuery;
  final ValueChanged<SearchHit> onJumpHit;
  final VoidCallback onClose;

  @override
  State<SearchPane> createState() => SearchPaneState();
}

class SearchPaneState extends State<SearchPane> {
  final node = FocusNode();
  late final field = TextEditingController(text: widget.initialQuery);
  List<SearchHit> hits = const [];
  Timer? timer;
  int index = 0, generation = 0;
  bool failed = false;
  bool pending = false;
  bool complete = false;

  void next({bool reverse = false}) {
    if (widget.controller.searching || field.text.trim().isEmpty) return;
    if (hits.isEmpty) {
      run();
    } else {
      step(reverse ? -1 : 1);
    }
  }

  void _edit(String q) {
    timer?.cancel();
    generation++;
    widget.onQuery(q);
    widget.controller.cancelSearch();
    widget.controller.setHighlight(0, null);
    setState(() {
      hits = const [];
      failed = complete = false;
      pending = q.trim().isNotEmpty;
    });
    if (pending) timer = Timer(const Duration(milliseconds: 220), run);
  }

  void focus() {
    node.requestFocus();
    field.selection = TextSelection(
      baseOffset: 0,
      extentOffset: field.text.length,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      focus();
      if (field.text.isNotEmpty) run();
    });
  }

  @override
  void didUpdateWidget(SearchPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      generation++;
      timer?.cancel();
      hits = const [];
      failed = complete = pending = false;
      field.text = widget.initialQuery;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) run();
      });
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    field.dispose();
    node.dispose();
    super.dispose();
  }

  void step(int delta) {
    if (hits.isEmpty) return;
    setState(() => index = (index + delta) % hits.length);
    widget.onJumpHit(hits[index]);
  }

  Future<void> run() async {
    timer?.cancel();
    final id = ++generation;
    final c = widget.controller;
    final q = field.text.trim();
    if (q.isEmpty) return;
    setState(() {
      pending = true;
      complete = failed = false;
    });
    try {
      final results = await c.search(q);
      if (!mounted || id != generation) return;
      setState(() {
        pending = false;
        complete = true;
        hits = results;
        index = hits.indexWhere((h) => h.page >= c.page);
        if (index < 0) index = 0;
      });
      if (hits.isNotEmpty) widget.onJumpHit(hits[index]);
    } catch (_) {
      if (mounted && id == generation) {
        setState(() {
          pending = false;
          failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final ctrl = widget.controller;
    final busy = ctrl.searching;
    final status = busy
        ? '扫描 ${ctrl.scanPages} / ${ctrl.scanTotal}'
        : pending
        ? '查找中'
        : failed
        ? '查找失败'
        : !complete
        ? ''
        : hits.isEmpty
        ? '未找到'
        : '${index + 1} / ${hits.length}${hits.length == 300 ? '+' : ''}';
    Widget button(IconData icon, String hint, VoidCallback? action) =>
        IconButton(
          tooltip: hint,
          icon: Icon(icon, size: 17),
          color: c.textSecondary,
          onPressed: action,
          constraints: const BoxConstraints.tightFor(width: 32, height: 34),
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          padding: EdgeInsets.zero,
        );
    return Material(
      color: c.surface,
      elevation: 4,
      shadowColor: c.shadow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.chromeLine),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 360,
        height: 46,
        child: Stack(
          children: [
            Row(
              children: [
                const SizedBox(width: 12),
                Icon(Icons.search, size: 17, color: c.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        shift: true,
                      ): () =>
                          next(reverse: true),
                      const SingleActivator(
                        LogicalKeyboardKey.numpadEnter,
                        shift: true,
                      ): () =>
                          next(reverse: true),
                    },
                    child: TextField(
                      focusNode: node,
                      controller: field,
                      style: T.ui13.copyWith(color: c.text),
                      cursorColor: c.accent,
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: '在文档中查找',
                        hintStyle: T.ui12.copyWith(color: c.textTertiary),
                      ),
                      onChanged: _edit,
                      onEditingComplete: () {},
                      onSubmitted: (_) => next(
                        reverse: HardwareKeyboard.instance.isShiftPressed,
                      ),
                    ),
                  ),
                ),
                if (field.text.isNotEmpty)
                  button(Icons.cancel_outlined, '清空查找', () {
                    field.clear();
                    _edit('');
                    focus();
                  }),
                Semantics(
                  liveRegion: !busy,
                  child: Text(
                    status,
                    style: T.ui11.copyWith(color: c.textSecondary),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 18,
                  child: VerticalDivider(width: 1, color: c.chromeLine),
                ),
                button(
                  Icons.keyboard_arrow_up,
                  '上一个 (Shift+Enter)',
                  hits.isEmpty ? null : () => step(-1),
                ),
                button(
                  Icons.keyboard_arrow_down,
                  '下一个 (Enter)',
                  hits.isEmpty ? null : () => step(1),
                ),
                button(Icons.close, '关闭查找', widget.onClose),
                const SizedBox(width: 5),
              ],
            ),
            if (busy)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: c.accent,
                  backgroundColor: c.accentSoft,
                  value: ctrl.scanTotal == 0
                      ? null
                      : ctrl.scanPages / ctrl.scanTotal,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
