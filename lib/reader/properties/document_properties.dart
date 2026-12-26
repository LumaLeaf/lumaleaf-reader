import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

import '../document_contract.dart';
import '../file_operations.dart';

enum PropertyUnits { millimeters, inches }

/// Status of the disk attributes under "磁盘文件". It is independent from the
/// document snapshot so a moved file never hides the opened document details.
enum PropertyFileStatus { loading, available, unavailable, notApplicable }

/// Formats a page size from the geometry the SDK already cropped and rotated.
/// [PageGeometry.width] and [PageGeometry.height] are display points with
/// `/CropBox`, `/Rotate` and `/UserUnit` already applied. Callers must never
/// apply the page rotation or user unit a second time.
String formatPageSize(PageGeometry? page, {required bool inches}) {
  if (page == null) return '不可用';
  if (inches) {
    final w = (page.width / 72).toStringAsFixed(2);
    final h = (page.height / 72).toStringAsFixed(2);
    return '$w × $h in · ${formatOrientation(page)}';
  }
  final w = (page.width * 25.4 / 72).toStringAsFixed(1);
  final h = (page.height * 25.4 / 72).toStringAsFixed(1);
  return '$w × $h mm · ${formatOrientation(page)}';
}

String formatOrientation(PageGeometry page) {
  if (page.width > page.height) return '横向';
  if (page.width < page.height) return '纵向';
  return '方形';
}

/// Formats the repair count. The ABI 3 document always reports a concrete
/// count; a null value is kept for callers that only render a pure value and
/// must stay "unknown" rather than silently look like a clean open.
String formatRepairCount(int? repairCount) {
  if (repairCount == null) return '未知';
  if (repairCount == 0) return '0 次';
  return '$repairCount 次（仅本次打开生效，原件未改动）';
}

String formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

String formatModifiedTime(DateTime time) {
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

String _basename(String path) {
  final index = path.lastIndexOf(RegExp(r'[\\/]'));
  return index < 0 ? path : path.substring(index + 1);
}

String? _nonEmpty(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : value;
}

/// Read-only properties for one open document. It only asks for the current
/// page geometry when that page is not already cached; it never walks all
/// pages and never performs network I/O.
class DocumentPropertiesController extends ChangeNotifier {
  DocumentPropertiesController({
    required DocumentInfo? document,
    required PageGeometry? page,
    required int pageIndex,
    Future<PageGeometry?> Function(int page)? pageLoader,
    DocumentFileService? fileService,
  }) : _document = document,
       _page = page,
       _currentPageIndex = pageIndex,
       _fileService = fileService ?? const LocalDocumentFileService() {
    if (_document == null) {
      _fileStatus = PropertyFileStatus.notApplicable;
    } else {
      unawaited(_loadFile());
      if (_page == null && pageLoader != null) {
        unawaited(_loadPage(pageIndex, pageLoader));
      }
    }
  }

  final DocumentInfo? _document;
  final DocumentFileService _fileService;

  PageGeometry? _page;
  DiskFileInfo? _file;
  PropertyFileStatus _fileStatus = PropertyFileStatus.loading;
  PropertyUnits _units = PropertyUnits.millimeters;
  bool _pathExpanded = false;
  bool _disposed = false;
  bool _pageLoading = false;
  int _fileGeneration = 0;
  int _pageGeneration = 0;
  int _currentPageIndex;

  DocumentInfo? get document => _document;
  PageGeometry? get page => _page;
  DiskFileInfo? get file => _file;
  PropertyFileStatus get fileStatus => _fileStatus;
  PropertyUnits get units => _units;
  bool get pathExpanded => _pathExpanded;
  int get currentPageIndex => _currentPageIndex;
  bool get pageLoading => _pageLoading;
  bool get hasDocument => _document != null;

  String get fileName {
    final path = _document?.path;
    if (path == null || path.isEmpty) return '未打开文档';
    return _basename(path);
  }

  String? get title => _nonEmpty(_document?.title);
  String? get author => _nonEmpty(_document?.author);

  String get filePath => _document?.path ?? '';

  String get totalPagesLabel {
    final document = _document;
    if (document == null) return '不可用';
    return '${document.pageCount} 页';
  }

  String get pageSizeLabel =>
      formatPageSize(_page, inches: _units == PropertyUnits.inches);

  String get repairLabel => formatRepairCount(_document?.repairCount);

  String? get encryptionLabel => switch (_document?.encrypted) {
    true => '已加密',
    false => '未加密',
    null => _document == null ? null : '未知',
  };

  String? get printLabel => switch (_document?.security.printPermission) {
    PrintPermission.allowed => '允许',
    PrintPermission.reducedQuality => '仅限低质量（最高 150 dpi）',
    PrintPermission.denied => '禁止',
    PrintPermission.unknown => '未知',
    null => null,
  };

  String get summary {
    final document = _document;
    if (document == null) return '未打开文档';
    return [
      '页数：${document.pageCount} 页',
      '当前页尺寸：$pageSizeLabel',
      '修复：$repairLabel',
    ].join('\n');
  }

  void toggleUnits() {
    _units = _units == PropertyUnits.millimeters
        ? PropertyUnits.inches
        : PropertyUnits.millimeters;
    notifyListeners();
  }

  void togglePath() {
    _pathExpanded = !_pathExpanded;
    notifyListeners();
  }

  /// Requests one page geometry. A result arriving after another page was
  /// selected is dropped so a late first-page read cannot replace a new tab's
  /// page information.
  Future<void> selectPage(
    int index, {
    PageGeometry? page,
    Future<PageGeometry?> Function(int page)? pageLoader,
  }) async {
    if (_disposed) return;
    _pageGeneration++;
    _currentPageIndex = index;
    _page = page;
    _pageLoading = false;
    notifyListeners();
    if (page == null && pageLoader != null) {
      await _loadPage(index, pageLoader);
    }
  }

  Future<void> _loadPage(
    int index,
    Future<PageGeometry?> Function(int page) loader,
  ) async {
    final generation = ++_pageGeneration;
    _pageLoading = true;
    notifyListeners();
    try {
      final loaded = await loader(index);
      if (_disposed ||
          generation != _pageGeneration ||
          index != _currentPageIndex) {
        return;
      }
      _page = loaded;
      _pageLoading = false;
      notifyListeners();
    } catch (_) {
      if (_disposed || generation != _pageGeneration) return;
      _page = null;
      _pageLoading = false;
      notifyListeners();
    }
  }

  Future<void> reloadFile() async {
    if (_document == null) {
      _fileStatus = PropertyFileStatus.notApplicable;
      notifyListeners();
      return;
    }
    await _loadFile();
  }

  Future<void> _loadFile() async {
    final path = _document?.path;
    if (path == null) return;
    final generation = ++_fileGeneration;
    _fileStatus = PropertyFileStatus.loading;
    _file = null;
    notifyListeners();
    DiskFileInfo? info;
    try {
      info = await _fileService.stat(path);
    } catch (_) {
      info = null;
    }
    if (_disposed || generation != _fileGeneration) return;
    _file = info;
    _fileStatus = info == null
        ? PropertyFileStatus.unavailable
        : PropertyFileStatus.available;
    notifyListeners();
  }

  Future<bool> revealInFolder() async {
    final path = _document?.path;
    if (path == null) return false;
    try {
      return await _fileService.revealInFolder(path);
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _fileGeneration++;
    _pageGeneration++;
    super.dispose();
  }
}
