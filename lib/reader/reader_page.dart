import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:engine_quirewise/engine_quirewise.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'reader_controller.dart';

/// 一页纸。按需向控制器要位图，未就绪时显示骨架。
class ReaderPage extends StatelessWidget {
  const ReaderPage({
    super.key,
    required this.controller,
    required this.index,
    required this.width,
    required this.devicePixelRatio,
    required this.colors,
    this.rotation = 0,
  });

  final ReaderController controller;
  final int index;
  final double width;
  final double devicePixelRatio;
  final InkColors colors;
  final int rotation;

  @override
  Widget build(BuildContext context) {
    final first = controller.firstPage;
    final natural = first == null ? 1.414 : first.height / first.width;
    final quarter = (rotation ~/ 90) % 4;
    final aspect = quarter.isOdd ? 1 / natural : natural;
    final height = width * aspect;
    final pixelWidth = (width * devicePixelRatio).round();

    return Center(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: colors.page,
          borderRadius: BorderRadius.circular(2),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 22,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder<ui.Image?>(
              future: controller.imageFor(index, pixelWidth),
              builder: (context, snapshot) {
                final image = snapshot.data;
                if (image == null) {
                  return _placeholder();
                }
                return RotatedBox(
                  quarterTurns: quarter,
                  child: RawImage(image: image, fit: BoxFit.fill),
                );
              },
            ),
            if (quarter == 0 && controller.highlight?.page == index)
              _highlight(controller.highlight!.rect, width, height),
          ],
        ),
      ),
    );
  }

  Widget _highlight(PdfRect rect, double width, double height) {
    final first = controller.firstPage;
    if (first == null) return const SizedBox.shrink();
    final sx = width / first.width;
    final sy = height / first.height;
    final left = rect.x0 * sx;
    final top = (first.height - rect.y1) * sy;
    final w = (rect.x1 - rect.x0) * sx;
    final h = (rect.y1 - rect.y0) * sy;
    return Positioned(
      left: left,
      top: top,
      width: w.abs(),
      height: h.abs(),
      child: Container(
        decoration: BoxDecoration(
          color: colors.accent.withValues(alpha: 0.22),
          border: Border.all(color: colors.accent.withValues(alpha: 0.65)),
        ),
      ),
    );
  }

  Widget _placeholder() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: colors.accentSoft,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              Icons.picture_as_pdf_outlined,
              size: 15,
              color: colors.accent,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '第 ${index + 1} 页',
            style: T.ui11.copyWith(color: colors.textTertiary),
          ),
        ],
      ),
    );
  }
}
