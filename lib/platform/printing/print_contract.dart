import 'dart:async';
import 'dart:typed_data';

/// Device identifier kept in memory only. It is never written to history or
/// logs and never becomes a file path.
class PrinterInfo {
  const PrinterInfo({
    required this.id,
    required this.name,
    this.isDefault = false,
    this.isSimulated = false,
  });

  final String id;
  final String name;
  final bool isDefault;
  final bool isSimulated;
}

class PaperOption {
  const PaperOption({
    required this.id,
    required this.name,
    required this.widthMm,
    required this.heightMm,
    this.isDefault = false,
  });

  final String id;
  final String name;
  final double widthMm;
  final double heightMm;
  final bool isDefault;
}

enum PrintScaleMode { fit, actual, shrink }

/// Confirmed device configuration. Geometric fields already reflect the
/// requested orientation; callers must not swap them a second time.
class PrinterCapabilities {
  const PrinterCapabilities({
    required this.printerId,
    required this.printerName,
    required this.configurationVersion,
    required this.paperId,
    required this.paperName,
    required this.paperWidthMm,
    required this.paperHeightMm,
    required this.printableLeftMm,
    required this.printableTopMm,
    required this.printableWidthMm,
    required this.printableHeightMm,
    required this.dpiX,
    required this.dpiY,
    required this.landscape,
    required this.paperOptions,
    this.duplexSupported = false,
    this.colorSupported = false,
    this.duplex = false,
    this.color = false,
  });

  final String printerId;
  final String printerName;
  final String configurationVersion;
  final String paperId;
  final String paperName;
  final double paperWidthMm;
  final double paperHeightMm;
  final double printableLeftMm;
  final double printableTopMm;
  final double printableWidthMm;
  final double printableHeightMm;
  final double dpiX;
  final double dpiY;
  final bool landscape;

  final List<PaperOption> paperOptions;
  final bool duplexSupported;
  final bool colorSupported;
  final bool duplex;
  final bool color;
}

class PrintPagePlacement {
  const PrintPagePlacement({
    required this.placementIndex,
    required this.documentPage,
    required this.xPx,
    required this.yPx,
    required this.widthPx,
    required this.heightPx,
    int? rasterWidth,
    int? rasterHeight,
  }) : rasterWidth = rasterWidth ?? widthPx,
       rasterHeight = rasterHeight ?? heightPx;

  final int placementIndex;
  final int documentPage; // 0-based document page index
  final int xPx;
  final int yPx;
  final int widthPx;
  final int heightPx;

  // The driver destination stays in device pixels even when the source
  // bitmap is limited by document permissions or the chosen raster DPI.
  final int rasterWidth;
  final int rasterHeight;

  bool accepts(PrintPageData page) =>
      page.widthPx > 0 &&
      page.heightPx > 0 &&
      page.widthPx <= rasterWidth &&
      page.heightPx <= rasterHeight &&
      (page.widthPx == rasterWidth || page.heightPx == rasterHeight) &&
      page.rgba.length == page.widthPx * page.heightPx * 4;
}

/// Binds a printer configuration, page sequence, scale mode and copies to one
/// document snapshot. Copies are applied once by the job, never by rasterizing
/// pages multiple times.
class PrintPlan {
  const PrintPlan({
    required this.printerId,
    required this.configurationVersion,
    required this.placements,
    required this.copies,
    required this.duplex,
    required this.color,
    required this.scaleMode,
    this.documentSessionId,
    this.title = 'LumaLeaf Reader',
    this.printPermissionKnown = false,
  });

  final String printerId;
  final String configurationVersion;
  final List<PrintPagePlacement> placements;
  final int copies;
  final bool duplex;
  final bool color;
  final PrintScaleMode scaleMode;
  final int? documentSessionId;
  final String title;

  /// True only for a document authorized for the planned output quality.
  final bool printPermissionKnown;
}

class PrintPageData {
  const PrintPageData({
    required this.placementIndex,
    required this.widthPx,
    required this.heightPx,
    required this.rgba,
  });

  final int placementIndex;
  final int widthPx;
  final int heightPx;
  final Uint8List rgba;
}

enum PrintEventKind { prepared, submitted, canceled, failed }

class PrintEvent {
  const PrintEvent({
    required this.kind,
    this.placementIndex,
    this.documentPage,
    this.submittedCount = 0,
    this.totalCount = 0,
    this.message,
  });

  final PrintEventKind kind;
  final int? placementIndex;
  final int? documentPage;

  /// Number of pages accepted into the job before this event.
  final int submittedCount;
  final int totalCount;
  final String? message;
}

class PrintException implements Exception {
  const PrintException(this.message);
  final String message;

  @override
  String toString() => 'PrintException: $message';
}

/// Page pixels are sent one page at a time in plan order. The job keeps the
/// session lease alive; callers release it only after commit/cancel/dispose.
abstract interface class PrintJob {
  Stream<PrintEvent> get events;

  Future<void> addPage(PrintPageData page);

  Future<void> commit();

  Future<void> cancel();

  Future<void> dispose();
}

abstract interface class PrintService {
  Future<List<PrinterInfo>> listPrinters();

  Future<PrinterCapabilities> queryCapabilities(
    String printerId, {
    String? paperId,
    bool landscape = false,
    bool duplex = false,
    bool color = false,
  });

  Future<PrintJob> startJob(PrintPlan plan);
}
