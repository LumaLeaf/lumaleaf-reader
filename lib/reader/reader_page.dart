import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'reader_controller.dart';

/// Match cache keys for visible and prefetched pages, including rotated
/// mixed-size documents. Rasterization always uses unrotated coordinates.
int pagePixelWidth({
  required double width,
  required double naturalAspect,
  required int rotation,
  required double devicePixelRatio,
}) {
  final sourceWidth = (rotation ~/ 90).isOdd ? width / naturalAspect : width;
  final limit = math.min(
    math.sqrt(8000000 / naturalAspect),
    8192 / naturalAspect,
  );
  return math.min(sourceWidth * devicePixelRatio, limit).round().clamp(1, 8192);
}

/// Maps a highlight rectangle from PDF user space into the page bitmap.
///
/// [PageGeometry.userRectToDisplay] applies the effective crop origin, the
/// page's own `/Rotate` and `/UserUnit` exactly once. The bitmap is already
/// rendered in that display space, so the result is only scaled from display
/// points to the bitmap's [width] and [height]. The reader's extra on-screen
/// rotation stays on the enclosing [RotatedBox] and must not be applied here.
Rect highlightRectInPage(
  PageGeometry page,
  PdfRect rect, {
  required double width,
  required double height,
}) {
  if (page.width <= 0 || page.height <= 0 || width <= 0 || height <= 0) {
    return Rect.zero;
  }
  final display = page.userRectToDisplay(rect);
  final sx = width / page.width;
  final sy = height / page.height;
  return Rect.fromLTWH(
    display.x0 * sx,
    display.y0 * sy,
    display.width * sx,
    display.height * sy,
  );
}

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
    final first = controller.cachedPageInfo(index) ?? controller.firstPage;
    final natural = first == null ? 1.414 : first.height / first.width;
    final quarter = (rotation ~/ 90) % 4;
    final aspect = quarter.isOdd ? 1 / natural : natural;
    final height = width * aspect;
    // Rasterize in the unrotated page space. Bound allocations for large drawings.
    final sourceWidth = quarter.isOdd ? height : width;
    final sourceHeight = quarter.isOdd ? width : height;
    final pixelWidth = pagePixelWidth(
      width: width,
      naturalAspect: natural,
      rotation: rotation,
      devicePixelRatio: devicePixelRatio,
    );

    return Center(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: colors.page,
          borderRadius: BorderRadius.circular(2),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: RotatedBox(
          quarterTurns: quarter,
          child: Stack(
            fit: StackFit.expand,
            children: [
              PageBitmap(
                key: ValueKey((controller, index)),
                controller: controller,
                page: index,
                width: pixelWidth,
                placeholder: _placeholder,
              ),
              if (first != null && controller.highlight?.page == index)
                _highlight(
                  first,
                  controller.highlight!.rect,
                  sourceWidth,
                  sourceHeight,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _highlight(
    PageGeometry page,
    PdfRect rect,
    double width,
    double height,
  ) {
    final mapped = highlightRectInPage(
      page,
      rect,
      width: width,
      height: height,
    );
    if (mapped.width <= 0 || mapped.height <= 0) {
      return const SizedBox.shrink();
    }
    return Positioned(
      left: mapped.left,
      top: mapped.top,
      width: mapped.width,
      height: mapped.height,
      child: Container(
        decoration: BoxDecoration(
          color: colors.hitCurrent.withValues(alpha: 0.42),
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

// A page owns its displayed image handle independently of cache eviction.
// While zooming, resample the last frame until the final raster arrives.
class PageBitmap extends StatefulWidget {
  const PageBitmap({
    super.key,
    required this.controller,
    required this.page,
    required this.width,
    required this.placeholder,
    this.thumbnail = false,
  });
  final ReaderController controller;
  final int page, width;
  final Widget Function() placeholder;
  final bool thumbnail;

  @override
  State<PageBitmap> createState() => _PageBitmapState();
}

class _PageBitmapState extends State<PageBitmap> {
  ui.Image? _frame;
  Timer? _timer;
  int _generation = 0;
  int? _displayedWidth;
  int? _pending;

  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void didUpdateWidget(PageBitmap oldWidget) {
    super.didUpdateWidget(oldWidget);
    assert(
      oldWidget.controller == widget.controller &&
          oldWidget.page == widget.page,
    );
    if (oldWidget.width != widget.width) _request();
  }

  void _cancel() {
    _timer?.cancel();
    if (_pending != null) {
      widget.controller.releaseImageRequest(widget.page, _pending!);
      _pending = null;
    }
  }

  void _show(ui.Image image, int? width) {
    final previous = _frame;
    _frame = image.clone();
    _displayedWidth = width;
    if (previous != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  void _request() {
    _cancel();
    final generation = ++_generation;
    final width = widget.width;
    if (_displayedWidth == width) return;
    final controller = widget.controller;
    final hit = controller.cachedImage(widget.page, width);
    if (hit != null) {
      _show(hit, width);
      return;
    }
    final resizing = _frame != null;
    if (!resizing && !widget.thumbnail) {
      final preview = controller.cachedImage(widget.page, width, preview: true);
      if (preview != null) _show(preview, null);
    }

    Future<void> load() async {
      _pending = width;
      final image = await controller.imageFor(
        widget.page,
        width,
        thumbnail: widget.thumbnail,
      );
      if (!mounted || generation != _generation) return;
      _pending = null;
      if (image != null) setState(() => _show(image, width));
    }

    if (!resizing) {
      unawaited(load());
    } else {
      _timer = Timer(const Duration(milliseconds: 85), load);
    }
  }

  @override
  void dispose() {
    _cancel();
    _frame?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _frame == null
      ? widget.placeholder()
      : RawImage(
          image: _frame,
          fit: widget.thumbnail ? BoxFit.contain : BoxFit.fill,
          filterQuality: FilterQuality.medium,
        );
}
