import 'dart:convert';
import 'dart:io';

/// 最近打开的文件：路径、页数、上次页码与缩放、时间。
class RecentEntry {
  const RecentEntry({
    required this.path,
    required this.title,
    required this.pageCount,
    required this.page,
    required this.zoom,
    required this.updatedAt,
  });

  final String path;
  final String title;
  final int pageCount;
  final int page;
  final double zoom;
  final DateTime updatedAt;

  double get progress => pageCount <= 0 ? 0 : (page + 1) / pageCount;

  Map<String, Object?> toJson() => {
    'path': path,
    'title': title,
    'pageCount': pageCount,
    'page': page,
    'zoom': zoom,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory RecentEntry.fromJson(Map<String, Object?> json) => RecentEntry(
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
  static const _maxEntries = 8;

  static File get _file {
    final base = Platform.isWindows
        ? (Platform.environment['APPDATA'] ?? Directory.current.path)
        : (Platform.environment['HOME'] ?? Directory.current.path);
    final dir = Platform.isWindows ? '$base\\LumaLeaf' : '$base/.lumaleaf';
    return File('$dir\\recents.json'.replaceAll('\\', Platform.pathSeparator));
  }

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

  static Future<void> record(RecentEntry entry) async {
    try {
      final entries = await load();
      entries.removeWhere((e) => e.path == entry.path);
      entries.insert(0, entry);
      while (entries.length > _maxEntries) {
        entries.removeLast();
      }
      await _file.parent.create(recursive: true);
      await _file.writeAsString(
        jsonEncode(entries.map((e) => e.toJson()).toList()),
      );
    } catch (_) {
      // 记录失败不影响阅读
    }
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
