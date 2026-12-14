import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

const _releases = 'https://github.com/LumaLeaf/lumaleaf-reader/releases';
const readerPreview = bool.fromEnvironment('LUMALEAF_PREVIEW');
final _manifest = Uri.parse('$_releases/latest/download/latest.json');
final _stable = RegExp(r'^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$');

List<int> _version(String tag) {
  if (tag.length > 48 || !_stable.hasMatch(tag)) {
    throw const FormatException('Invalid stable version');
  }
  return tag.substring(1).split('.').map(int.parse).toList();
}

final class UpdateAsset {
  const UpdateAsset._(this.url, this.size, this.sha256);

  final Uri url;
  final int size;
  final String sha256;

  factory UpdateAsset._read(Object? json, String tag, String suffix) {
    final name = 'lumaleaf-reader-$tag-win-x64$suffix';
    final url = '$_releases/download/$tag/$name';
    if (json case {'url': String link, 'size': int size, 'sha256': String hash}
        when link == url &&
            size > 0 &&
            size <= 512 * 1024 * 1024 &&
            RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash)) {
      return UpdateAsset._(Uri.parse(url), size, hash.toLowerCase());
    }
    throw const FormatException('Invalid release asset');
  }
}

final class UpdateRelease {
  const UpdateRelease._(this.version, this.portable, this.installer);

  final String version;
  final UpdateAsset portable;
  final UpdateAsset? installer;

  factory UpdateRelease.fromJson(Map<String, dynamic> json) {
    final tag = json['version'];
    if (tag is! String) throw const FormatException('Missing release version');
    _version(tag);
    return UpdateRelease._(
      tag,
      UpdateAsset._read(json, tag, '.zip'),
      json.containsKey('installer')
          ? UpdateAsset._read(json['installer'], tag, '-setup.exe')
          : null,
    );
  }

  bool newerThan(String current, {bool preview = readerPreview}) {
    final latest = _version(version);
    final local = _version(current.startsWith('v') ? current : 'v$current');
    for (var i = 0; i < latest.length; i++) {
      if (latest[i] != local[i]) return latest[i] > local[i];
    }
    // A stable build supersedes a preview with the same Windows version.
    return preview;
  }
}

/// One service per update dialog. Closing it aborts all pending transfers.
class UpdateService {
  UpdateService({
    HttpClient Function()? clientFactory,
    Directory? tempDirectory,
    Duration timeout = const Duration(seconds: 20),
  }) : _createClient = clientFactory ?? HttpClient.new,
       _temp = tempDirectory ?? Directory.systemTemp,
       _timeout = timeout;

  final HttpClient Function() _createClient;
  final Directory _temp;
  final Duration _timeout;
  final _clients = <HttpClient>{};
  bool _closed = false;

  void close() {
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
  }

  void _ensureOpen() {
    if (_closed) throw const HttpException('Update cancelled');
  }

  Future<UpdateRelease?> check(String currentVersion) async {
    final bytes = <int>[];
    await for (final chunk in _read(_manifest, 64 * 1024)) {
      bytes.addAll(chunk);
    }
    _ensureOpen();
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Invalid release manifest');
    }
    final release = UpdateRelease.fromJson(json);
    return release.newerThan(currentVersion) ? release : null;
  }

  /// Only a fully verified file gets its final extension. The caller owns the
  /// returned file and its dedicated temporary directory after success.
  Future<File> download(
    UpdateAsset asset,
    void Function(int received, int total) onProgress,
  ) async {
    _ensureOpen();
    final dir = await _temp.createTemp('lumaleaf-update-');
    try {
      final part = File.fromUri(dir.uri.resolve('download.part'));
      final output = await part.open(mode: FileMode.write);
      var received = 0;
      try {
        await for (final chunk in _read(asset.url, asset.size)) {
          await output.writeFrom(chunk);
          received += chunk.length;
          _ensureOpen();
          onProgress(received, asset.size);
        }
      } finally {
        await output.close();
      }
      _ensureOpen();
      if (received != asset.size ||
          (await crypto.sha256.bind(part.openRead()).single).toString() !=
              asset.sha256) {
        throw const FormatException('Update integrity check failed');
      }
      _ensureOpen();
      final target = File.fromUri(dir.uri.resolve(asset.url.pathSegments.last));
      await part.rename(target.path);
      _ensureOpen();
      return target;
    } catch (_) {
      await dir.delete(recursive: true);
      rethrow;
    }
  }

  // GitHub resolves /latest to the tagged manifest and serves asset bytes
  // from its CDN under the numeric repository ID of LumaLeaf/lumaleaf-reader.
  static bool _allowed(Uri uri, bool manifest) {
    if (!uri.isScheme('https') ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.hasFragment) {
      return false;
    }
    if (uri.host == 'release-assets.githubusercontent.com') {
      return uri.path.startsWith(
        '/github-production-release-asset/1496420751/',
      );
    }
    return manifest &&
        uri.host == 'github.com' &&
        !uri.hasQuery &&
        RegExp(
          r'^/LumaLeaf/lumaleaf-reader/releases/download/v\d+\.\d+\.\d+/latest\.json$',
        ).hasMatch(uri.path);
  }

  Stream<List<int>> _read(Uri source, int limit) async* {
    _ensureOpen();
    final client = _createClient()..connectionTimeout = _timeout;
    _clients.add(client);
    try {
      var url = source;
      for (var redirects = 0; ; redirects++) {
        final request = await client.getUrl(url).timeout(_timeout);
        request.followRedirects = false;
        final response = await request.close().timeout(_timeout);
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null ||
              redirects >= 4 ||
              !_allowed(url.resolve(location), source == _manifest)) {
            throw const FormatException('Untrusted update redirect');
          }
          url = url.resolve(location);
          await response.listen(null).cancel();
          _ensureOpen();
          continue;
        }
        if (response.statusCode != HttpStatus.ok) {
          throw HttpException('Update request failed (${response.statusCode})');
        }
        if (response.contentLength > limit) {
          throw const FormatException('Update response too large');
        }
        var received = 0;
        await for (final chunk in response.timeout(_timeout)) {
          _ensureOpen();
          received += chunk.length;
          if (received > limit) {
            throw const FormatException('Update response too large');
          }
          yield chunk;
        }
        return;
      }
    } finally {
      _clients.remove(client);
      client.close(force: true);
    }
  }
}
