import 'dart:io';

/// User-selected paths after filtering non-PDF items and duplicates. Display
/// paths are preserved as supplied; only the deduplication key is normalized.
class OpenQueue {
  const OpenQueue({
    required this.paths,
    required this.ignored,
    required this.duplicates,
  });

  final List<String> paths;
  final int ignored;
  final int duplicates;
  bool get isEmpty => paths.isEmpty;
}

abstract final class OpenQueueBuilder {
  /// Filters extensions case-insensitively, skips directories (including one
  /// whose name ends in `.pdf`) and deduplicates by normalized path. Missing
  /// `.pdf` paths are kept so they can receive the normal missing-file error
  /// instead of disappearing silently.
  static Future<OpenQueue> build(
    Iterable<String> rawPaths, {
    Future<FileSystemEntityType> Function(String path)? typeOf,
  }) async {
    final seen = <String>{};
    final paths = <String>[];
    var ignored = 0;
    var duplicates = 0;
    for (final raw in rawPaths) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      if (!path.toLowerCase().endsWith('.pdf')) {
        ignored++;
        continue;
      }
      if (typeOf != null) {
        final type = await typeOf(path);
        if (type == FileSystemEntityType.directory) {
          ignored++;
          continue;
        }
      } else {
        final type = await FileSystemEntity.type(path, followLinks: true);
        if (type == FileSystemEntityType.directory) {
          ignored++;
          continue;
        }
      }
      final key = pathKey(path);
      if (!seen.add(key)) {
        duplicates++;
        continue;
      }
      paths.add(path);
    }
    return OpenQueue(
      paths: List.unmodifiable(paths),
      ignored: ignored,
      duplicates: duplicates,
    );
  }

  /// Normalized identity key. It resolves relative paths, collapses `.`/`..`
  /// and redundant separators, preserves UNC roots and lower-cases only on
  /// Windows for comparison; display paths are never rewritten.
  static String pathKey(String path) {
    var value = path.trim();
    if (value.isEmpty) return '';
    value = value.replaceAll('/', r'\');
    final hasDrive = RegExp(r'^[A-Za-z]:').hasMatch(value);
    final isUnc = value.startsWith(r'\\');
    if (!hasDrive && !isUnc) {
      try {
        value = File(value).absolute.path.replaceAll('/', r'\');
      } catch (_) {}
    }
    String root;
    String rest;
    if (value.startsWith(r'\\')) {
      final parts = value.substring(2).split(r'\');
      if (parts.length >= 2) {
        root = '\\\\${parts[0]}\\${parts[1]}';
        rest = parts.skip(2).join(r'\');
      } else {
        root = value;
        rest = '';
      }
    } else if (RegExp(r'^[A-Za-z]:').hasMatch(value)) {
      root = value.substring(0, 2);
      rest = value.substring(2).replaceFirst(RegExp(r'^\\+'), '');
    } else if (value.startsWith(r'\')) {
      root = r'\';
      rest = value.replaceFirst(RegExp(r'^\\+'), '');
    } else {
      root = '';
      rest = value;
    }
    final segments = <String>[];
    for (final segment in rest.split(r'\')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (segments.isNotEmpty) segments.removeLast();
        continue;
      }
      segments.add(segment);
    }
    String result;
    if (segments.isEmpty) {
      result = root;
    } else if (root.isEmpty) {
      result = segments.join(r'\');
    } else if (root.endsWith(r'\')) {
      result = '$root${segments.join(r'\')}';
    } else {
      result = '$root\\${segments.join(r'\')}';
    }
    return Platform.isWindows ? result.toLowerCase() : result;
  }
}
