import 'dart:math' as math;

import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;

import '../../platform/printing/print_contract.dart';
import '../document_session.dart';

const double mmPerInch = 25.4;
const double pointsPerInch = 72.0;
const double mmToPt = pointsPerInch / mmPerInch;

/// Limit the source bitmap to 64 MiB of RGBA per page. A 600 dpi device
/// can still print a 300 dpi source at the requested physical size.
const int defaultMaxPagePixels = 64 * 1024 * 1024 ~/ 4;
const int maxImageDimension = 32768;
const int standardPrintDpi = 300;
const int restrictedPrintDpi = 150;

class PrintPageLayout {
  const PrintPageLayout({
    required this.placement,
    required this.scale,
    required this.leftPt,
    required this.topPt,
    required this.widthPt,
    required this.heightPt,
    required this.overflowLeft,
    required this.overflowRight,
    required this.overflowTop,
    required this.overflowBottom,
    required this.pixelCount,
  });

  final PrintPagePlacement placement;

  /// Points per document point: 1 for actual size, fit/shrink per printable
  /// rectangle for the other modes.
  final double scale;
  final double leftPt;
  final double topPt;
  final double widthPt;
  final double heightPt;
  final bool overflowLeft;
  final bool overflowRight;
  final bool overflowTop;
  final bool overflowBottom;
  final int pixelCount;

  bool get overflows =>
      overflowLeft || overflowRight || overflowTop || overflowBottom;

  List<String> get overflowSides => [
    if (overflowLeft) '左',
    if (overflowRight) '右',
    if (overflowTop) '上',
    if (overflowBottom) '下',
  ];
}

class PrintLayoutResult {
  const PrintLayoutResult(this.layout) : error = null;
  const PrintLayoutResult.error(this.error) : layout = null;

  final PrintPageLayout? layout;
  final String? error;
  bool get isValid => layout != null;
}

class PrintPlanBuildResult {
  const PrintPlanBuildResult(this.plan, this.overflowPages) : error = null;
  const PrintPlanBuildResult.error(this.error)
    : plan = null,
      overflowPages = const [];

  final PrintPlan? plan;

  /// 0-based document pages whose actual-size layout extends outside the
  /// printable rectangle. Empty for fit/shrink.
  final List<int> overflowPages;
  final String? error;
  bool get isValid => plan != null;
}

/// One layout implementation for preview and output. Both use the same
/// placement (pixels and points); the preview only draws it at a lower
/// resolution.
class PrintLayoutEngine {
  const PrintLayoutEngine({
    this.maxPagePixels = defaultMaxPagePixels,
    this.maxDimension = maxImageDimension,
  });

  final int maxPagePixels;
  final int maxDimension;

  PrintLayoutResult layout({
    required PrinterCapabilities capabilities,
    required PageGeometry page,
    required PrintScaleMode mode,
    required int placementIndex,
    required int documentPage,
    bool checkBudget = true,
    int? rasterDpi,
  }) {
    if (page.width <= 0 || page.height <= 0) {
      return const PrintLayoutResult.error('页面尺寸无效');
    }
    if (capabilities.printableWidthMm <= 0 ||
        capabilities.printableHeightMm <= 0) {
      return const PrintLayoutResult.error('打印机没有可用的可打印区域');
    }
    if (capabilities.dpiX <= 0 || capabilities.dpiY <= 0) {
      return const PrintLayoutResult.error('打印机分辨率无效');
    }
    final left = capabilities.printableLeftMm * mmToPt;
    final top = capabilities.printableTopMm * mmToPt;
    final printableWidth = capabilities.printableWidthMm * mmToPt;
    final printableHeight = capabilities.printableHeightMm * mmToPt;
    if (printableWidth <= 0 || printableHeight <= 0) {
      return const PrintLayoutResult.error('打印机没有可用的可打印区域');
    }
    final fitWidth = printableWidth / page.width;
    final fitHeight = printableHeight / page.height;
    final fit = math.min(fitWidth, fitHeight);
    final scale = switch (mode) {
      PrintScaleMode.fit => fit,
      PrintScaleMode.actual => 1.0,
      PrintScaleMode.shrink => math.min(1.0, fit),
    };
    if (!scale.isFinite || scale <= 0) {
      return const PrintLayoutResult.error('无法计算适合页面的缩放');
    }
    final widthPt = page.width * scale;
    final heightPt = page.height * scale;
    final leftPt = left + (printableWidth - widthPt) / 2;
    final topPt = top + (printableHeight - heightPt) / 2;
    const epsilon = 0.01;
    final overflowLeft = leftPt < left - epsilon;
    final overflowRight = leftPt + widthPt > left + printableWidth + epsilon;
    final overflowTop = topPt < top - epsilon;
    final overflowBottom = topPt + heightPt > top + printableHeight + epsilon;

    final xPx = (leftPt / pointsPerInch * capabilities.dpiX).round();
    final yPx = (topPt / pointsPerInch * capabilities.dpiY).round();
    final widthPx = math.max(
      1,
      (widthPt / pointsPerInch * capabilities.dpiX).round(),
    );
    final heightPx = math.max(
      1,
      (heightPt / pointsPerInch * capabilities.dpiY).round(),
    );
    if (checkBudget && (widthPx > maxDimension || heightPx > maxDimension)) {
      return const PrintLayoutResult.error('页面在所选分辨率下尺寸过大');
    }
    // Bound sampling on both the source page and the physical output.
    // Enlarging a reduced-quality document must not reveal more detail.
    final limit = rasterDpi == null
        ? double.infinity
        : rasterDpi / pointsPerInch;
    final sampling = math.min(
      math.min(widthPx / page.width, heightPx / page.height),
      math.min(limit, scale * limit),
    );
    final rasterWidth = rasterDpi == null
        ? widthPx
        : (page.width * sampling).floor();
    final rasterHeight = rasterDpi == null
        ? heightPx
        : (page.height * sampling).floor();
    if (rasterWidth < 1 || rasterHeight < 1) {
      return const PrintLayoutResult.error('页面过小，无法按所选分辨率打印');
    }
    final pixels = rasterWidth * rasterHeight;
    if (checkBudget && pixels > maxPagePixels) {
      return PrintLayoutResult.error(
        '当前页在所选分辨率下约 $pixels 像素，超出单页打印内存预算。'
        '请降低打印机分辨率或选择其他纸张。',
      );
    }
    return PrintLayoutResult(
      PrintPageLayout(
        placement: PrintPagePlacement(
          placementIndex: placementIndex,
          documentPage: documentPage,
          xPx: xPx,
          yPx: yPx,
          widthPx: widthPx,
          heightPx: heightPx,
          rasterWidth: rasterWidth,
          rasterHeight: rasterHeight,
        ),
        scale: scale,
        leftPt: leftPt,
        topPt: topPt,
        widthPt: widthPt,
        heightPt: heightPt,
        overflowLeft: overflowLeft,
        overflowRight: overflowRight,
        overflowTop: overflowTop,
        overflowBottom: overflowBottom,
        pixelCount: pixels,
      ),
    );
  }
}

/// Scale for a real output raster that must fit [placement]'s planned raster
/// box. ABI 3 derives both bitmap dimensions from `scale` and rounds each up,
/// so the smaller of the two fit ratios keeps neither dimension above the
/// planned box (and therefore never above the planned raster DPI).
double printRasterScale(PrintPagePlacement placement, PageGeometry page) {
  if (page.width <= 0 || page.height <= 0) return 1;
  return math.min(
    placement.rasterWidth / page.width,
    placement.rasterHeight / page.height,
  );
}

/// Scale for the on-screen preview bitmap of [page].
///
/// [desiredWidth] and [desiredHeight] bound the preview box in pixels. A
/// `PRINT` preview of a reduced-quality document is additionally capped at
/// [PrintPolicy.reducedQualityMaxScale]; a `VIEW` preview is never restricted
/// by print permission. The result is positive and never exceeds the planned
/// raster box.
double previewRasterScale({
  required PageGeometry page,
  required PrintPagePlacement placement,
  required int desiredWidth,
  required int desiredHeight,
  required RasterPurpose purpose,
  required PrintPermission permission,
}) {
  if (page.width <= 0 || page.height <= 0) return 1;
  final boxWidth = math.max(1, math.min(desiredWidth, placement.rasterWidth));
  var scale = math.min(
    math.min(boxWidth / page.width, placement.rasterHeight / page.height),
    math.max(1, desiredHeight) / page.height,
  );
  if (purpose == RasterPurpose.print &&
      permission == PrintPermission.reducedQuality) {
    scale = math.min(scale, PrintPolicy.reducedQualityMaxScale);
  }
  return scale;
}

/// Builds the immutable output plan for a list of 0-based document pages.
/// Only the selected pages are asked for geometry. A failure on any page
/// returns an error naming that page and no plan, so O never submits a
/// partially planned job.
Future<PrintPlanBuildResult> buildPrintPlan({
  required DocumentSession session,
  required PrinterCapabilities capabilities,
  required List<int> documentPages,
  required PrintScaleMode scaleMode,
  required int copies,
  required bool duplex,
  required bool color,
  PrintLayoutEngine engine = const PrintLayoutEngine(),
  int? rasterDpi,
}) async {
  if (documentPages.isEmpty) {
    return const PrintPlanBuildResult.error('请至少选择一页');
  }
  if (copies < 1 || copies > 99) {
    return const PrintPlanBuildResult.error('份数必须在 1 至 99 之间');
  }
  if (duplex && !capabilities.duplexSupported) {
    return const PrintPlanBuildResult.error('此打印机不支持双面打印');
  }
  if (color && !capabilities.colorSupported) {
    return const PrintPlanBuildResult.error('此打印机不支持彩色打印');
  }
  final ordered = documentPages.toSet().toList()..sort();
  if (ordered.any((page) => page < 0 || page >= session.pageCount)) {
    return const PrintPlanBuildResult.error('所选页码超出当前文档范围');
  }
  if (ordered.length > session.pageCount) {
    return const PrintPlanBuildResult.error('所选页码超出当前文档范围');
  }
  final placements = <PrintPagePlacement>[];
  final overflowPages = <int>[];
  for (var index = 0; index < ordered.length; index++) {
    final page = ordered[index];
    final PageGeometry geometry;
    try {
      geometry = await session.pageInfo(page);
    } catch (_) {
      return PrintPlanBuildResult.error('无法读取第 ${page + 1} 页的页面信息');
    }
    final result = engine.layout(
      capabilities: capabilities,
      page: geometry,
      mode: scaleMode,
      placementIndex: index,
      documentPage: page,
      rasterDpi:
          session.printPermission == PrintPermission.reducedQuality
          ? math.min(rasterDpi ?? restrictedPrintDpi, restrictedPrintDpi)
          : rasterDpi,
    );
    if (!result.isValid) {
      return PrintPlanBuildResult.error(
        '第 ${page + 1} 页：${result.error ?? '无法排版'}',
      );
    }
    final layout = result.layout!;
    if (layout.overflows) overflowPages.add(page);
    placements.add(layout.placement);
  }
  return PrintPlanBuildResult(
    PrintPlan(
      printerId: capabilities.printerId,
      configurationVersion: capabilities.configurationVersion,
      placements: List.unmodifiable(placements),
      copies: copies,
      duplex: duplex,
      color: color,
      scaleMode: scaleMode,
      documentSessionId: session.id,
      printPermissionKnown: session.canPrint,
    ),
    List.unmodifiable(overflowPages),
  );
}
