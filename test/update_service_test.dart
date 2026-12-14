import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/update_service.dart';

const _base = 'https://github.com/LumaLeaf/lumaleaf-reader/releases';
const _cdn =
    'https://release-assets.githubusercontent.com/'
    'github-production-release-asset/1496420751/test?download=1';
const _payload = [1, 2, 3, 4];

Map<String, dynamic> _manifest({
  String version = 'v0.10.1',
  bool setup = true,
}) {
  Map<String, dynamic> asset(String suffix) => {
    'url': '$_base/download/$version/lumaleaf-reader-$version-win-x64$suffix',
    'size': _payload.length,
    'sha256': sha256.convert(_payload).toString().toUpperCase(),
  };

  return {
    'version': version,
    'native': 'native-v0.2.3',
    ...asset('.zip'),
    if (setup) 'installer': asset('-setup.exe'),
  };
}

class _Client extends Fake implements HttpClient {
  _Client(this.replies);
  final List<_Reply> replies;
  final urls = <Uri>[];
  bool closed = false;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    urls.add(url);
    return _Request(replies.removeAt(0));
  }

  @override
  void close({bool force = false}) => closed = force;
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.reply);
  final _Reply reply;

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async {
    expect(followRedirects, isFalse);
    return reply;
  }
}

class _Headers extends Fake implements HttpHeaders {
  _Headers(this.location);
  final String? location;

  @override
  String? value(String name) =>
      name == HttpHeaders.locationHeader ? location : null;
}

class _Reply extends StreamView<List<int>> implements HttpClientResponse {
  _Reply(
    super.stream, {
    this.statusCode = 200,
    this.contentLength = -1,
    String? location,
  }) : headers = _Headers(location);
  _Reply.redirect(String url)
    : this(const Stream.empty(), statusCode: 302, location: url);
  _Reply.json(Object body) : this(Stream.value(utf8.encode(jsonEncode(body))));

  @override
  final HttpHeaders headers;
  @override
  final int statusCode, contentLength;
  @override
  bool get isRedirect => statusCode == 302;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory temp;
  late _Client client;
  late UpdateService updates;
  final release = UpdateRelease.fromJson(_manifest());
  test('stable release replaces only an equal or older preview', () {
    expect(release.newerThan('0.10.1', preview: true), isTrue);
    expect(release.newerThan('0.10.1', preview: false), isFalse);
    expect(release.newerThan('0.10.2', preview: true), isFalse);
    expect(release.newerThan('0.10.0', preview: true), isTrue);
  });
  setUp(() {
    temp = Directory.systemTemp.createTempSync('lumaleaf-test-updates-');
    client = _Client([]);
    updates = UpdateService(clientFactory: () => client, tempDirectory: temp);
  });
  tearDown(() {
    updates.close();
    temp.deleteSync(recursive: true);
  });

  test(
    'legacy latest.json uses numeric version order and the real GitHub redirect chain',
    () async {
      client.replies.addAll([
        _Reply.redirect('$_base/download/v0.10.1/latest.json'),
        _Reply.redirect(_cdn),
        _Reply.json(_manifest(setup: false)),
      ]);
      final next = await updates.check('0.9.99');
      expect(next!.version, 'v0.10.1');
      expect(next.installer, isNull);
      expect(next.portable.url.path, endsWith('v0.10.1-win-x64.zip'));
      expect(
        client.urls.first.toString(),
        '$_base/latest/download/latest.json',
      );
      expect(client.urls.last.toString(), _cdn);
      expect(client.closed, isTrue);
    },
  );

  test('equal and earlier stable releases never trigger a downgrade', () async {
    for (final current in ['v0.10.1', '0.10.2', '0.11.0', '1.0.0']) {
      client.replies.add(_Reply.json(_manifest()));
      expect(await updates.check(current), isNull);
    }
  });

  test(
    'rejects malformed tags, hashes, sizes, names and cross-repo assets',
    () {
      final valid = _manifest();
      for (final json in [
        for (final tag in [
          '0.1.1',
          'v01.0.0',
          'v1.2',
          'v2.0.0-beta',
          'v2.0.0+meta',
        ])
          _manifest(version: tag),
        for (final size in [0, -1, 1.5, '4', 1024 * 1024 * 1024])
          {...valid, 'size': size},
        for (final hash in ['z' * 64, 'a' * 63, 'a' * 65, null])
          {...valid, 'sha256': hash},
        for (final url in [
          'http://github.com/example.zip',
          '${valid['url']}?other',
          '${valid['url']}'.replaceAll('LumaLeaf/', 'Other/'),
          '${valid['url']}'.replaceAll('v0.10.1', 'v0.9.0'),
        ])
          {...valid, 'url': url},
        {...valid, 'installer': null},
        {...valid, 'installer': valid},
      ]) {
        expect(() => UpdateRelease.fromJson(json), throwsFormatException);
      }
    },
  );

  test(
    'never follows an untrusted location or an unbounded redirect loop',
    () async {
      for (final location in [
        _cdn.replaceFirst('https:', 'http:'),
        _cdn.replaceFirst('1496420751', '123'),
        _cdn.replaceFirst('.com/', '.com.attacker.test/'),
        _cdn.replaceFirst('.com/', '.com:444/'),
        '$_base/download/v1.0.0/readme.txt',
        'https://github.com/other/repo/releases/download/v1.0.0/latest.json',
      ]) {
        final before = client.urls.length;
        client.replies.add(_Reply.redirect(location));
        await expectLater(updates.check('0.1.0'), throwsFormatException);
        expect(client.urls.length, before + 1);
      }
      client.replies.addAll(List.generate(5, (_) => _Reply.redirect(_cdn)));
      await expectLater(updates.check('0.1.0'), throwsFormatException);
    },
  );

  test('limits the manifest and rejects HTTP errors and non-objects', () async {
    client.replies.addAll([
      _Reply(const Stream.empty(), statusCode: 404),
      _Reply.json([]),
      _Reply(const Stream.empty(), contentLength: 65537),
      _Reply(Stream.value(List.filled(65537, 0))),
    ]);
    await expectLater(updates.check('0.1.0'), throwsA(isA<HttpException>()));
    for (var i = 0; i < 3; i++) {
      await expectLater(updates.check('0.1.0'), throwsFormatException);
    }
  });

  test('reports progress and only returns a verified installer', () async {
    client.replies.addAll([
      _Reply.json(_manifest()),
      _Reply.redirect(_cdn),
      _Reply(
        Stream.fromIterable([
          [1, 2],
          [3, 4],
        ]),
      ),
    ]);
    final next = await updates.check('v0.2.0');
    final installer = next!.installer!;
    final progress = <int>[];
    final file = await updates.download(installer, (received, total) {
      expect(total, 4);
      expect(
        temp.listSync(recursive: true).whereType<File>().single.path,
        endsWith('.part'),
      );
      progress.add(received);
    });
    expect(progress, [2, 4]);
    expect(
      file.uri.pathSegments.last,
      'lumaleaf-reader-v0.10.1-win-x64-setup.exe',
    );
    expect(file.readAsBytesSync(), _payload);
    expect(file.parent.listSync(), hasLength(1));
  });

  test(
    'removes downloads after truncation, overflow, digest mismatch or cancellation',
    () async {
      for (final bytes in [
        [1],
        [..._payload, 5],
        [4, 3, 2, 1],
      ]) {
        client.replies.add(_Reply(Stream.value(bytes)));
        await expectLater(
          updates.download(release.portable, (_, _) {}),
          throwsFormatException,
        );
        expect(temp.listSync(), isEmpty);
      }
      client.replies.add(
        _Reply(
          Stream.fromIterable([
            [1, 2],
            [3, 4],
          ]),
        ),
      );
      await expectLater(
        updates.download(release.portable, (_, _) => updates.close()),
        throwsA(isA<HttpException>()),
      );
      expect(temp.listSync(), isEmpty);
      expect(client.closed, isTrue);
      await expectLater(updates.check('0.1.0'), throwsA(isA<HttpException>()));
    },
  );

  test('a stalled connection times out and leaves no partial file', () async {
    final body = StreamController<List<int>>();
    client.replies.add(_Reply(body.stream));
    final service = UpdateService(
      clientFactory: () => client,
      tempDirectory: temp,
      timeout: const Duration(milliseconds: 25),
    );
    addTearDown(service.close);
    await expectLater(
      service.download(release.portable, (_, _) {}),
      throwsA(isA<TimeoutException>()),
    );
    await body.close();
    expect(temp.listSync(), isEmpty);
    expect(client.closed, isTrue);
  });
}
