import 'dart:io';

/// Facts read from the disk, kept separate from the opened PDF snapshot.
class DiskFileInfo {
  const DiskFileInfo({
    required this.path,
    required this.size,
    required this.modified,
  });

  final String path;
  final int size;
  final DateTime modified;
}

/// File facts and the explicit reveal action used by properties and, later,
/// the recent-document menu. Tests inject a fake; the default never scans a
/// directory or opens network paths.
abstract interface class DocumentFileService {
  Future<DiskFileInfo?> stat(String path);

  Future<bool> revealInFolder(String path);
}

class LocalDocumentFileService implements DocumentFileService {
  const LocalDocumentFileService();

  @override
  Future<DiskFileInfo?> stat(String path) async {
    try {
      final result = await File(path).stat();
      if (result.type == FileSystemEntityType.notFound) return null;
      return DiskFileInfo(
        path: path,
        size: result.size,
        modified: result.modified,
      );
    } on FileSystemException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  @override
  Future<bool> revealInFolder(String path) async {
    if (!Platform.isWindows) return false;
    try {
      // Explorer is invoked with one fixed action and the known file path.
      // No shell command or arbitrary arguments are accepted.
      await Process.start('explorer.exe', [
        '/select,',
        path,
      ], mode: ProcessStartMode.detached);
      return true;
    } on ProcessException {
      return false;
    } on ArgumentError {
      return false;
    }
  }
}
