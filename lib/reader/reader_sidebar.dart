import 'dart:ui' as ui;

import 'package:engine_quirewise/engine_quirewise.dart';
import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'reader_controller.dart';

/// 侧栏内容：缩略图 / 目录 / 搜索。
class ReaderSidebarBody extends StatelessWidget {
  const ReaderSidebarBody({
    super.key,
    required this.controller,
    required this.tab,
    required this.colors,
    required this.onJump,
    this.initialQuery,
    this.onJumpHit,
  });

  final ReaderController controller;
  final int tab;
  final InkColors colors;
  final ValueChanged<int> onJump;
  final String? initialQuery;
  final ValueChanged<SearchHit>? onJumpHit;

  @override
  Widget build(BuildContext context) {
    switch (tab) {
      case 1:
        return _TocPane(controller: controller, colors: colors, onJump: onJump);
      case 2:
        return SearchPane(
          controller: controller,
          colors: colors,
          onJump: onJump,
          initialQuery: initialQuery,
          onJumpHit: onJumpHit,
        );
      default:
        return _thumbnails();
    }
  }

  Widget _thumbnails() {
    if (controller.pageCount == 0) return const SizedBox.shrink();
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      itemCount: controller.pageCount,
      itemBuilder: (context, index) {
        final active = index == controller.page;
        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            children: [
              GestureDetector(
                onTap: () => onJump(index),
                child: _thumb(index, active),
              ),
              const SizedBox(height: 6),
              Text(
                '${index + 1}',
                style: T.numSm.copyWith(
                  color: active ? colors.accent : colors.textTertiary,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _thumb(int index, bool active) {
    final info = controller.cachedPageInfo(index) ?? controller.firstPage;
    final aspect = info == null ? 1.3 : info.height / info.width;
    final thumbHeight = (72 * aspect).clamp(36.0, 150.0);
    return Container(
      width: 72,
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
      child: FutureBuilder<ui.Image?>(
        future: controller.imageFor(index, 144),
        builder: (context, snapshot) {
          final image = snapshot.data;
          if (image == null) {
            return Center(
              child: Text(
                '${index + 1}',
                style: T.numSm.copyWith(color: colors.textTertiary),
              ),
            );
          }
          return RawImage(image: image, fit: BoxFit.cover);
        },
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
      return _empty(Icons.toc, '没有目录', '此文档没有书签，或解析未提供');
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final active = entry.pageIndex == controller.page;
        return InkWell(
          onTap: entry.hasDestination ? () => onJump(entry.pageIndex) : null,
          child: Container(
            padding: EdgeInsets.fromLTRB(10 + entry.depth * 14.0, 6, 10, 6),
            color: active ? colors.accentSoft : Colors.transparent,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    entry.title,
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

class SearchPane extends StatefulWidget {
  const SearchPane({
    super.key,
    required this.controller,
    required this.colors,
    required this.onJump,
    this.initialQuery,
    this.onJumpHit,
  });

  final ReaderController controller;
  final InkColors colors;
  final ValueChanged<int> onJump;
  final String? initialQuery;
  final ValueChanged<SearchHit>? onJumpHit;

  @override
  State<SearchPane> createState() => SearchPaneState();
}

class SearchPaneState extends State<SearchPane> {
  final _field = TextEditingController();
  List<SearchHit> _hits = const [];

  @override
  void initState() {
    super.initState();
    final q = widget.initialQuery;
    if (q != null && q.isNotEmpty) {
      _field.text = q;
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final query = _field.text;
    if (query.trim().isEmpty) {
      setState(() => _hits = const []);
      return;
    }
    final hits = await widget.controller.search(query);
    if (!mounted) return;
    setState(() {
      _hits = hits;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final searching = widget.controller.searching;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: c.surface,
              border: Border.all(color: c.sidebarLine),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              children: [
                Icon(Icons.search, size: 14, color: c.textTertiary),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _field,
                    autofocus: true,
                    style: T.ui12.copyWith(color: c.text),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '搜索全文',
                      hintStyle: T.ui12.copyWith(color: c.textTertiary),
                    ),
                    onSubmitted: (_) => _run(),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (searching)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: LinearProgressIndicator(
                    value: widget.controller.scanTotal == 0
                        ? null
                        : widget.controller.scanPages /
                              widget.controller.scanTotal,
                    minHeight: 2,
                    backgroundColor: c.sidebarLine,
                    color: c.accent,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${widget.controller.scanPages}/${widget.controller.scanTotal}',
                  style: T.numSm.copyWith(color: c.textTertiary),
                ),
              ],
            ),
          ),
        if (!searching && _hits.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '${_hits.length} 处结果',
                style: T.ui11.copyWith(color: c.textTertiary),
              ),
            ),
          ),
        if (!searching && _hits.isEmpty && _field.text.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('没有找到', style: T.ui12.copyWith(color: c.textTertiary)),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 12),
            itemCount: _hits.length,
            itemBuilder: (context, index) {
              final hit = _hits[index];
              return InkWell(
                onTap: () {
                  widget.onJumpHit?.call(hit);
                  if (widget.onJumpHit == null) widget.onJump(hit.page);
                },
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hit.snippet,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: T.ui12.copyWith(color: c.text),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '第 ${hit.page + 1} 页',
                        style: T.numSm.copyWith(color: c.textTertiary),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

Widget _empty(IconData icon, String title, String subtitle) {
  return Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: const Color(0xFF9A958C)),
        const SizedBox(height: 8),
        Text(title, style: T.ui12.copyWith(color: const Color(0xFF5C5850))),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            subtitle,
            textAlign: TextAlign.center,
            style: T.ui11.copyWith(color: const Color(0xFF9A958C)),
          ),
        ),
      ],
    ),
  );
}
