import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/launch_arguments.dart';

void main() {
  test('no arguments open the home screen with defaults', () {
    final launch = LaunchArguments.parse(const []);
    expect(launch.paths, isEmpty);
    expect(launch.tab, isNull);
    expect(launch.query, isNull);
    expect(launch.dark, isFalse);
    expect(launch.rotate, isFalse);
    expect(launch.single, isFalse);
    expect(launch.paper, isFalse);
    expect(launch.zen, isFalse);
    expect(launch.page, 0);
  });

  test('known switches keep their existing semantics', () {
    final launch = LaunchArguments.parse(const [
      '--page=12',
      '--search=folded leaf',
      '--tab=2',
      '--dark',
      '--single',
      '--paper',
      '--rotate',
      '--zen',
    ]);
    expect(launch.page, 12);
    expect(launch.query, 'folded leaf');
    expect(launch.tab, 2);
    expect(launch.dark, isTrue);
    expect(launch.single, isTrue);
    expect(launch.paper, isTrue);
    expect(launch.rotate, isTrue);
    expect(launch.zen, isTrue);
    expect(launch.paths, isEmpty);
  });

  test('unknown switches are ignored instead of becoming files', () {
    final launch = LaunchArguments.parse(const [
      '--unknown',
      '--another=value',
      '--page=3',
    ]);
    expect(launch.paths, isEmpty);
    expect(launch.page, 3);
  });

  test('paths with spaces and Chinese survive in input order', () {
    final launch = LaunchArguments.parse(const [
      r'C:\资料 2026\报告 一.PDF',
      '--dark',
      r'D:\docs\second file.pdf',
      '--page=2',
    ]);
    expect(launch.paths, [r'C:\资料 2026\报告 一.PDF', r'D:\docs\second file.pdf']);
    expect(launch.dark, isTrue);
    expect(launch.page, 2);
  });

  test('a relative or single-dash name is still a path candidate', () {
    final launch = LaunchArguments.parse(const [
      'report.pdf',
      r'D:\a\b\c.pdf',
      './-draft.pdf',
      '',
    ]);
    expect(launch.paths, ['report.pdf', r'D:\a\b\c.pdf', './-draft.pdf']);
  });

  test('invalid numeric switches fall back safely', () {
    final launch = LaunchArguments.parse(const [
      '--page=abc',
      '--tab=',
      '--search=',
    ]);
    expect(launch.page, 0);
    expect(launch.tab, isNull);
    expect(launch.query, '');
  });
}
