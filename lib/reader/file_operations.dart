import 'dart:io';

enum RevealResult { selected, parentAvailable, failed }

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

  Future<RevealResult> reveal(String path);

  Future<bool> openFolder(String path);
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
    final result = await reveal(path);
    return switch (result) {
      RevealResult.selected => true,
      RevealResult.parentAvailable => openFolder(File(path).parent.path),
      RevealResult.failed => false,
    };
  }

  @override
  Future<RevealResult> reveal(String path) async {
    if (!Platform.isWindows) return RevealResult.failed;
    try {
      final type = await FileSystemEntity.type(path, followLinks: true);
      if (type != FileSystemEntityType.notFound) {
        final opened = await _explorer(['/select,', path]);
        return opened ? RevealResult.selected : RevealResult.failed;
      }
      if (await File(path).parent.exists()) return RevealResult.parentAvailable;
      return RevealResult.failed;
    } on FileSystemException {
      return RevealResult.failed;
    } on ArgumentError {
      return RevealResult.failed;
    }
  }

  @override
  Future<bool> openFolder(String path) async {
    if (!Platform.isWindows) return false;
    try {
      final type = await FileSystemEntity.type(path, followLinks: true);
      if (type != FileSystemEntityType.directory) return false;
      return _explorer([path]);
    } on FileSystemException {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  /// Explorer is invoked with one fixed action and a known path. No shell
  /// command or arbitrary argument string is ever accepted.
  Future<bool> _explorer(List<String> arguments) async {
    try {
      await Process.start(
        'explorer.exe',
        arguments,
        mode: ProcessStartMode.detached,
      );
      return true;
    } on ProcessException {
      return false;
    } on ArgumentError {
      return false;
    }
  }
}
