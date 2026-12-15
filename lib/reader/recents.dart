import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';

/// 最近打开的文件：路径、页数、上次页码与缩放、时间。
class RecentEntry {
  const RecentEntry({
    required this.path,
    required this.title,
    required this.pageCount,
    required this.page,
    required this.zoom,
    required this.updatedAt,
    this.starred = false,
    this.hidden = false,
    this.bookmarks = const [],
    this.fitPage = false,
    this.manualZoom = false,
    this.pageFraction = 0,
  });

  final String path;
  final String title;
  final int pageCount;
  final int page;
  final double zoom;
  final DateTime updatedAt;
  final bool starred;
  final bool hidden;
  final bool fitPage;
  final bool manualZoom;
  final double pageFraction;
  final List<int> bookmarks;

  RecentEntry toggleStar() => RecentEntry(
    path: path,
    title: title,
    pageCount: pageCount,
    page: page,
    zoom: zoom,
    updatedAt: updatedAt,
    starred: !starred,
    hidden: hidden,
    bookmarks: bookmarks,
    fitPage: fitPage,
    manualZoom: manualZoom,
    pageFraction: pageFraction,
  );

  RecentEntry withHidden(bool value) => RecentEntry(
    path: path,
    title: title,
    pageCount: pageCount,
    page: page,
    zoom: zoom,
    updatedAt: updatedAt,
    starred: starred,
    hidden: value,
    bookmarks: bookmarks,
    fitPage: fitPage,
    manualZoom: manualZoom,
    pageFraction: pageFraction,
  );

  double get progress => pageCount <= 0 ? 0 : (page + 1) / pageCount;

  Map<String, Object?> toJson() => {
    'path': path,
    'starred': starred,
    'hidden': hidden,
    'bookmarks': bookmarks,
    'fitPage': fitPage,
    'manualZoom': manualZoom,
    'pageFraction': pageFraction,
    'title': title,
    'pageCount': pageCount,
    'page': page,
    'zoom': zoom,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory RecentEntry.fromJson(Map<String, Object?> json) => RecentEntry(
    starred: json['starred'] == true,
    hidden: json['hidden'] == true,
    fitPage: json['fitPage'] == true,
    manualZoom: json['manualZoom'] == true,
    pageFraction:
        (json['pageFraction'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 0,
    bookmarks:
        (json['bookmarks'] as List?)?.whereType<int>().toList() ?? const [],
    path: json['path'] as String? ?? '',
    title: json['title'] as String? ?? '',
    pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
    page: (json['page'] as num?)?.toInt() ?? 0,
    zoom: (json['zoom'] as num?)?.toDouble() ?? 1,
    updatedAt:
        DateTime.tryParse(json['updatedAt'] as String? ?? '') ?? DateTime.now(),
  );
}

/// 最近文件存储：`%APPDATA%/LumaLeaf/recents.json`（非 Windows 用 `~/.lumaleaf`）。
class RecentsStore {
  static const maxEntries = 40;

  @visibleForTesting
  static Directory? testDirectory;

  static Directory get directory {
    if (testDirectory != null) return testDirectory!;
    final base = Platform.isWindows
        ? (Platform.environment['APPDATA'] ?? Directory.current.path)
        : (Platform.environment['HOME'] ?? Directory.current.path);
    final dir = Platform.isWindows ? '$base\\LumaLeaf' : '$base/.lumaleaf';
    return Directory(dir);
  }

  static File get _file => File('${directory.path}/recents.json');

  static Future<List<RecentEntry>> load() async {
    try {
      if (!await _file.exists()) return <RecentEntry>[];
      final text = await _file.readAsString();
      final data = jsonDecode(text);
      if (data is! List) return <RecentEntry>[];
      return data
          .whereType<Map<String, Object?>>()
          .map(RecentEntry.fromJson)
          .where((e) => e.path.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  // Serialize writes so fast tab switches cannot overwrite newer progress.
  static Future<void>? _pending;

  static int _revision = 0;
  static Future<void> get saved => _pending ?? Future<void>.value();

  static Future<void> save(List<RecentEntry> entries) {
    final file = _file;
    final version = ++_revision;
    final json = jsonEncode(entries);
    return _pending = saved.then((_) async {
      try {
        if (version != _revision) return;
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.$pid.tmp');
        await temp.writeAsString(json, flush: true);
        await temp.rename(file.path);
      } on FileSystemException {
        // A read-only profile must still allow opening a PDF.
      } finally {
        if (version == _revision) _pending = null;
      }
    });
  }

  static String humanAge(DateTime time) {
    final delta = DateTime.now().difference(time);
    if (delta.inMinutes < 1) return '刚刚';
    if (delta.inMinutes < 60) return '${delta.inMinutes} 分钟前';
    if (delta.inHours < 24) return '${delta.inHours} 小时前';
    if (delta.inDays == 1) return '昨天';
    if (delta.inDays < 30) return '${delta.inDays} 天前';
    return '${(delta.inDays / 30).floor()} 个月前';
  }
}
