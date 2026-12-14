import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'recents.dart';

/// 起始页：继续阅读 + 拖入打开。
class StartScreen extends StatelessWidget {
  const StartScreen({
    super.key,
    required this.recents,
    required this.colors,
    required this.onOpenPath,
    required this.onChooseFile,
  });

  final List<RecentEntry> recents;
  final InkColors colors;
  final ValueChanged<String> onOpenPath;
  final VoidCallback onChooseFile;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      color: c.canvas,
      child: Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(56, 36, 56, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 11, child: _recentsColumn(c)),
                  const SizedBox(width: 48),
                  Expanded(flex: 12, child: Center(child: _dropCard(c))),
                ],
              ),
            ),
          ),
          _shortcutBar(c),
        ],
      ),
    );
  }

  Widget _recentsColumn(InkColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '继续阅读',
          style: T.ui16.copyWith(
            color: c.text,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        Text('最近打开的文档会保留页码与缩放', style: T.ui11.copyWith(color: c.textTertiary)),
        const SizedBox(height: 18),
        if (recents.isEmpty)
          Text('还没有打开过文档', style: T.ui12.copyWith(color: c.textTertiary))
        else
          Expanded(
            child: ListView.separated(
              padding: EdgeInsets.zero,
              itemCount: recents.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) => _recentCard(c, recents[index]),
            ),
          ),
      ],
    );
  }

  Widget _recentCard(InkColors c, RecentEntry entry) {
    final percent = (entry.progress * 100).round();
    return GestureDetector(
      onTap: () => onOpenPath(entry.path),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.chromeLine),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: c.sidebar,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(
                    Icons.picture_as_pdf_outlined,
                    size: 17,
                    color: c.textSecondary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.ui12.copyWith(
                          color: c.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Text(
                            '${entry.pageCount} 页 · ${RecentsStore.humanAge(entry.updatedAt)}',
                            style: T.ui11.copyWith(color: c.textTertiary),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              entry.path,
                              maxLines: 1,
                              textAlign: TextAlign.right,
                              overflow: TextOverflow.ellipsis,
                              style: T.ui11.copyWith(
                                color: c.textTertiary,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  percent >= 100 ? '已读完' : '$percent%',
                  style: T.numSm.copyWith(
                    color: percent >= 100 ? c.textTertiary : c.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 48),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(1),
                child: LinearProgressIndicator(
                  value: entry.progress.clamp(0.0, 1.0),
                  minHeight: 2,
                  backgroundColor: c.sidebarLine,
                  color: percent >= 100 ? c.textTertiary : c.accent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dropCard(InkColors c) {
    return SizedBox(
      width: 470,
      height: 380,
      child: CustomPaint(
        foregroundPainter: DashedRectPainter(
          color: const Color(0xFFCFC8BD),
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
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: c.accentSoft,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.note_add_outlined, size: 24, color: c.accent),
              ),
              const SizedBox(height: 14),
              Text(
                '把 PDF 拖到这里',
                style: T.ui16.copyWith(
                  color: c.text,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 5),
              Text('打开即读，不等待', style: T.ui12.copyWith(color: c.textTertiary)),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: onChooseFile,
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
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
              const SizedBox(height: 14),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  KeyCap(label: 'Ctrl', c: c),
                  const SizedBox(width: 3),
                  KeyCap(label: 'O', c: c),
                  const SizedBox(width: 6),
                  Text(
                    '从最近列表继续',
                    style: T.ui11.copyWith(color: c.textTertiary),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shortcutBar(InkColors c) {
    Widget chip(String key, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        KeyCap(label: key, c: c),
        const SizedBox(width: 5),
        Text(label, style: T.ui11.copyWith(color: c.textSecondary)),
        const SizedBox(width: 16),
      ],
    );

    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 56),
      child: Row(
        children: [
          chip('Ctrl O', '打开'),
          chip('Ctrl F', '搜索'),
          chip('Ctrl B', '侧栏'),
          chip('F11', '全屏'),
          const Spacer(),
          Text(
            'LumaLeaf Reader',
            style: T.ui11.copyWith(color: c.textTertiary, fontSize: 10),
          ),
        ],
      ),
    );
  }
}
