import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'reader_controller.dart';

/// 纸张视图：极简 chrome + 悬浮导航条。
class PaperView extends StatelessWidget {
  const PaperView({
    super.key,
    required this.controller,
    required this.colors,
    required this.title,
    this.repairCount,
    required this.pageArea,
    required this.zoomPercent,
    required this.onPrev,
    required this.onNext,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onRotate,
    required this.onToggleSidebar,
    required this.onSearch,
    required this.onExitPaper,
    required this.onJumpPage,
  });

  final ReaderController controller;
  final InkColors colors;
  final String title;
  final int? repairCount;
  final Widget pageArea;
  final int zoomPercent;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onRotate;
  final VoidCallback onToggleSidebar;
  final VoidCallback onSearch;
  final VoidCallback onExitPaper;
  final ValueChanged<int> onJumpPage;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      color: c.canvas,
      child: Stack(
        children: [
          Positioned.fill(child: pageArea),
          Positioned(top: 18, left: 22, child: _header(c)),
          Positioned(
            bottom: 22,
            left: 0,
            right: 0,
            child: Center(child: _pill(context, c)),
          ),
        ],
      ),
    );
  }

  Widget _header(InkColors c) {
    return Row(
      children: [
        BrandMark.onSurface(size: 22, surface: c.canvas),
        const SizedBox(width: 8),
        Text(
          title,
          style: T.ui12.copyWith(
            color: c.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 10),
        Text('已自动保存', style: T.ui11.copyWith(color: c.textTertiary)),
        if (repairCount != null && repairCount! > 0) ...[
          const SizedBox(width: 10),
          Tooltip(
            message: '已修复 $repairCount 处\n修复仅用于本次阅读，原文件未改动。',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                LeafIcon(LeafGlyph.repair, size: 13, color: c.accent),
                const SizedBox(width: 4),
                Text(
                  '已修复 $repairCount 处',
                  style: T.ui11.copyWith(
                    color: c.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (controller.error != null) ...[
          const SizedBox(width: 12),
          Text(
            controller.error!,
            style: T.ui11.copyWith(color: const Color(0xFFB45309)),
          ),
        ],
      ],
    );
  }

  Widget _pill(BuildContext context, InkColors c) {
    Widget item(Widget child, {VoidCallback? onTap, bool active = false}) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: child,
        ),
      );
    }

    Widget divider() => Container(
      width: 1,
      height: 16,
      color: c.chromeLine,
      margin: const EdgeInsets.symmetric(horizontal: 4),
    );

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: c.chromeLine),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          item(
            LeafIcon(LeafGlyph.tiles, size: 15, color: c.textSecondary),
            onTap: onToggleSidebar,
          ),
          item(
            Icon(Icons.search, size: 15, color: c.textSecondary),
            onTap: onSearch,
          ),
          divider(),
          item(
            GestureDetector(
              onTap: () => _promptPage(context),
              child: Text(
                '${controller.page + 1} / ${controller.pageCount}',
                style: T.numSm.copyWith(
                  color: c.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          item(
            Text(
              '$zoomPercent%',
              style: T.numSm.copyWith(
                color: c.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
            onTap: onZoomIn,
          ),
          divider(),
          item(
            Icon(Icons.remove, size: 14, color: c.textSecondary),
            onTap: onZoomOut,
          ),
          item(
            Icon(Icons.add, size: 14, color: c.textSecondary),
            onTap: onZoomIn,
          ),
          item(
            Icon(Icons.rotate_right, size: 15, color: c.textSecondary),
            onTap: onRotate,
          ),
          item(
            LeafIcon(LeafGlyph.sidebar, size: 15, color: c.textSecondary),
            onTap: onToggleSidebar,
          ),
          item(
            Icon(Icons.close_fullscreen, size: 15, color: c.textSecondary),
            onTap: onExitPaper,
          ),
        ],
      ),
    );
  }

  Future<void> _promptPage(BuildContext context) async {
    final field = TextEditingController(text: '${controller.page + 1}');
    final page = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('跳转到页'),
        content: TextField(
          controller: field,
          autofocus: true,
          keyboardType: TextInputType.number,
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
                Navigator.of(context).pop(int.tryParse(field.text)),
            child: const Text('跳转'),
          ),
        ],
      ),
    );
    if (page != null && page >= 1 && page <= controller.pageCount) {
      onJumpPage(page - 1);
    }
  }
}
