import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/open_queue.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_open_queue_');
  });

  tearDown(() {
    dir.deleteSync(recursive: true);
  });

  test(
    'filters non-PDFs and directories, deduplicates and keeps display paths',
    () async {
      final pdf = File.fromUri(dir.uri.resolve('a b.pdf'))
        ..writeAsStringSync('%PDF');
      final image = File.fromUri(dir.uri.resolve('cover.png'))
        ..writeAsStringSync('png');
      final folder = Directory.fromUri(dir.uri.resolve('folder.pdf'))
        ..createSync();
      final variant =
          '${dir.path}${Platform.pathSeparator}sub${Platform.pathSeparator}..${Platform.pathSeparator}a b.PDF';
      final result = await OpenQueueBuilder.build([
        pdf.path,
        image.path,
        variant,
        '',
        '   ',
        folder.path,
        pdf.path,
      ]);
      expect(result.paths, [pdf.path]);
      expect(result.ignored, 2, reason: 'image and directory');
      expect(result.duplicates, 2, reason: 'variant and exact second copy');
    },
  );

  test('a missing PDF stays in the queue for the normal open error', () async {
    final missing = File.fromUri(dir.uri.resolve('gone.pdf')).path;
    final result = await OpenQueueBuilder.build([missing]);
    expect(result.paths, [missing]);
    expect(result.ignored, 0);
  });

  test('only PDF candidates are stat-checked', () async {
    final checked = <String>[];
    final result = await OpenQueueBuilder.build(
      ['a.pdf', 'b.txt', 'c.pdf'],
      typeOf: (path) async {
        checked.add(path);
        return path == 'c.pdf'
            ? FileSystemEntityType.directory
            : FileSystemEntityType.file;
      },
    );
    expect(checked, ['a.pdf', 'c.pdf']);
    expect(result.paths, ['a.pdf']);
    expect(result.ignored, 2);
  });

  test('pathKey normalizes separators, dot segments and case', () {
    final key = OpenQueueBuilder.pathKey(r'C:\Users\Test\Docs\..\Docs\.\A.PDF');
    expect(
      key,
      Platform.isWindows
          ? r'c:\users\test\docs\a.pdf'
          : r'C:\Users\Test\Docs\A.PDF',
    );
    final relative = OpenQueueBuilder.pathKey('folder/../doc.pdf');
    expect(
      relative.endsWith(Platform.isWindows ? r'doc.pdf' : 'doc.pdf'),
      isTrue,
    );
    expect(OpenQueueBuilder.pathKey(''), '');
    final unc = OpenQueueBuilder.pathKey(r'\\server\share\dir\..\a.pdf');
    expect(
      unc,
      Platform.isWindows ? r'\\server\share\a.pdf' : r'\\server\share\a.pdf',
    );
  });
}
