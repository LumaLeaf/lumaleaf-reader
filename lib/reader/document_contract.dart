import 'dart:typed_data';

import 'package:quirewise_pdf/quirewise_pdf.dart';

/// Reader-side error codes mapped from stable Quirewise ABI 3 statuses.
enum EngineErrorCode {
  ok,
  argument,
  io,
  format,
  locked,
  wrongPassword,
  unsupported,
  limit,
  canceled,
  truncated,
  internal,
  missingLibrary,
  loadFailure,
  incompatibleLibrary,
}

/// An error crossing the document worker boundary.
class EngineException implements Exception {
  EngineException(
    this.code,
    this.message, {
    this.page,
    this.status,
    this.statusName,
    this.operation,
  });

  final EngineErrorCode code;
  final String message;
  final int? page;
  final int? status;
  final String? statusName;
  final String? operation;

  @override
  String toString() => 'EngineException(${code.name}): $message';
}

/// Maps a binding failure to a stable Reader error without parsing messages.
EngineException mapNativeError(Object error, {int? page}) {
  if (error is EngineException) return error;
  if (error is QuirewiseStatusException) {
    final code = switch (error.status) {
      QwvStatus.invalidArgument => EngineErrorCode.argument,
      QwvStatus.structSize ||
      QwvStatus.abiMismatch => EngineErrorCode.incompatibleLibrary,
      QwvStatus.outOfMemory || QwvStatus.resourceLimit => EngineErrorCode.limit,
      QwvStatus.io => EngineErrorCode.io,
      QwvStatus.format ||
      QwvStatus.empty ||
      QwvStatus.decode => EngineErrorCode.format,
      QwvStatus.unsupported ||
      QwvStatus.externalDecoderRequired => EngineErrorCode.unsupported,
      QwvStatus.cancelled => EngineErrorCode.canceled,
      QwvStatus.security => EngineErrorCode.locked,
      _ => EngineErrorCode.internal,
    };
    return EngineException(
      code,
      error.message,
      page: page,
      status: error.status,
      statusName: error.statusName,
      operation: error.operation,
    );
  }
  if (error is QuirewiseReducedQualityPrintException) {
    return EngineException(EngineErrorCode.limit, error.message, page: page);
  }
  if (error is QuirewiseException) {
    return EngineException(EngineErrorCode.internal, error.message, page: page);
  }
  return EngineException(
    EngineErrorCode.internal,
    error.toString(),
    page: page,
  );
}

/// Distinguishes a missing, unreadable and incompatible native library.
EngineException mapNativeLoadError(Object error) {
  if (error is EngineException) return error;
  if (error is QuirewiseLibraryMissingException) {
    return EngineException(EngineErrorCode.missingLibrary, error.message);
  }
  if (error is QuirewiseIncompatibleLibraryException ||
      error is QuirewiseLayoutMismatchException ||
      error is QuirewiseSymbolMissingException) {
    return EngineException(
      EngineErrorCode.incompatibleLibrary,
      (error as QuirewiseException).message,
    );
  }
  if (error is QuirewiseLibraryLoadException) {
    return EngineException(EngineErrorCode.loadFailure, error.message);
  }
  if (error is QuirewiseException) {
    return EngineException(EngineErrorCode.loadFailure, error.message);
  }
  return EngineException(EngineErrorCode.loadFailure, error.toString());
}

/// Immutable document facts copied on the owning isolate when a file opens.
class DocumentInfo {
  const DocumentInfo({
    required this.path,
    required this.pageCount,
    required this.repairCount,
    required this.metadata,
    required this.security,
  });

  final String path;
  final int pageCount;
  final int repairCount;
  final DocumentMetadata metadata;
  final SecurityInfo security;

  String? get title => metadata.title.value;
  String? get author => metadata.author.value;
  bool? get encrypted => security.encrypted;
}

/// One search hit in PDF user space. The rectangle uses a lower-left origin
/// with y up, like [PdfQuad] and [PageGeometry.userRectToDisplay].
class SearchHit {
  const SearchHit({
    required this.page,
    required this.snippet,
    required this.rect,
  });

  final int page;
  final String snippet;
  final PdfRect rect;
}

/// Completeness of a raster result under the diagnostics the SDK can report.
enum RasterCompleteness { complete, incomplete, unknown }

/// Copies an ABI 3 raster report into a sendable value.
///
/// Pixel bytes are RGBA8, top-down, with no row padding. The diagnostic
/// fields describe what the engine can account for; [completeness] keeps the
/// historical fail-closed classification and never treats missing coverage as
/// complete.
class DocumentRaster {
  DocumentRaster({
    required this.width,
    required this.height,
    required this.pixels,
    required this.purpose,
    required this.truncated,
    required this.opsApplied,
    required this.opsSkipped,
    required this.coverage,
    required this.annotationsMissingAppearance,
    required this.widgetsMissingAppearance,
    required this.needsAppearances,
  }) : assert(pixels.length == width * height * 4);

  final int width;
  final int height;
  final Uint8List pixels;
  final RasterPurpose purpose;
  final bool truncated;
  final int opsApplied;
  final int opsSkipped;

  /// `QW_PDF_RASTER_DIAG_*` facts this build can report.
  final int coverage;
  final int annotationsMissingAppearance;
  final int widgetsMissingAppearance;
  final bool needsAppearances;

  static const int _accountingCoverage = 1 | 2 | 4 | 8;

  int get byteLength => pixels.length;

  RasterCompleteness get completeness {
    if (opsSkipped > 0 ||
        truncated ||
        annotationsMissingAppearance > 0 ||
        widgetsMissingAppearance > 0) {
      return RasterCompleteness.incomplete;
    }
    if (needsAppearances) return RasterCompleteness.unknown;
    if ((coverage & _accountingCoverage) == _accountingCoverage) {
      return RasterCompleteness.complete;
    }
    return RasterCompleteness.unknown;
  }

  bool get isComplete => completeness == RasterCompleteness.complete;
}

/// Cross-isolate cancellation token for one render operation.
abstract interface class RenderOperation {
  int get id;
  ({OperationState state, int status})? get state;
  int cancel();
  int release();
}

/// Asynchronous document boundary. Implementations run on their owning
/// isolate; callers only exchange immutable values, ids and copied pixels.
abstract class DocumentSource {
  bool get isOpen;

  Future<DocumentInfo> open(String path, {String? password});
  Future<PageGeometry> pageInfo(int page);
  Future<PageContentFlags> pageContentFlags(int page);
  Future<ViewerPreferences> viewerPreferences();
  Future<PageLabels> pageLabels();
  Future<List<OutlineEntry>> outline();
  Future<List<SearchHit>> searchPage(
    int page,
    String query, {
    int maxHits = 300,
  });
  Future<DocumentRaster> rasterize(int page, RasterRequest request);
  RenderOperation? beginRender();
  Future<void> close();
}
