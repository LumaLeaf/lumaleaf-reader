import 'dart:io';

enum FileProbeKind { available, missing, unreadable, unknown }

/// User-facing relationship between the open snapshot and the file on disk.
enum ExternalFileState { unknown, unchanged, modified, missing, unreadable }

class FileVersion {
  const FileVersion({
    required this.length,
    required this.modified,
    required this.changed,
  });

  final int length;
  final DateTime modified;
  final DateTime changed;

  bool matches(FileVersion other) =>
      length == other.length &&
      modified == other.modified &&
      changed == other.changed;
}

class FileProbe {
  const FileProbe(this.kind, [this.version]);
  const FileProbe.missing() : this(FileProbeKind.missing);
  const FileProbe.unreadable() : this(FileProbeKind.unreadable);
  const FileProbe.unknown() : this(FileProbeKind.unknown);

  final FileProbeKind kind;
  final FileVersion? version;
}

/// Captures lightweight file identity without reading the document bytes.
/// Length plus the file system's modification and change times are enough to
/// notice a typical external overwrite; uncertainty is reported as `unknown`
/// or `unreadable` instead of pretending the file is unchanged.
abstract interface class FileVersionService {
  Future<FileProbe> probe(String path);
}

class LocalFileVersionService implements FileVersionService {
  const LocalFileVersionService();

  @override
  Future<FileProbe> probe(String path) async {
    try {
      final stat = await File(path).stat();
      if (stat.type == FileSystemEntityType.notFound) {
        return const FileProbe.missing();
      }
      if (stat.type != FileSystemEntityType.file) {
        return const FileProbe.unreadable();
      }
      return FileProbe(
        FileProbeKind.available,
        FileVersion(
          length: stat.size,
          modified: stat.modified,
          changed: stat.changed,
        ),
      );
    } on FileSystemException {
      return const FileProbe.unreadable();
    } on ArgumentError {
      return const FileProbe.unreadable();
    }
  }
}
