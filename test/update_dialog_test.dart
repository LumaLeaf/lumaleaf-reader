import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/update_dialog.dart';
import 'package:lumaleaf_reader/reader/update_schedule.dart';
import 'package:lumaleaf_reader/reader/update_service.dart';

UpdateRelease release({bool installer = true}) {
  Map<String, dynamic> asset(String suffix) => {
    'url':
        'https://github.com/LumaLeaf/lumaleaf-reader/releases/download/v0.3.0/lumaleaf-reader-v0.3.0-win-x64$suffix',
    'size': 3,
    'sha256': sha256.convert([1, 2, 3]).toString(),
  };
  return UpdateRelease.fromJson({
    'version': 'v0.3.0',
    ...asset('.zip'),
    if (installer) 'installer': asset('-setup.exe'),
  });
}

class _Updates extends Fake implements UpdateService {
  UpdateRelease? next = release();
  bool offline = false;
  bool closed = false;
  int checks = 0;
  Completer<UpdateRelease?>? checking;
  Completer<File>? pending;
  final requests = <UpdateAsset>[];
  late File file;
  @override
  Future<UpdateRelease?> check(String currentVersion) async {
    expect(currentVersion, '0.2.1');
    checks++;
    if (offline) throw const SocketException('offline');
    if (checking != null) return checking!.future;
    return next;
  }

  @override
  Future<File> download(
    UpdateAsset asset,
    void Function(int, int) onProgress,
  ) async {
    requests.add(asset);
    onProgress(1, 2);
    if (pending != null) return pending!.future;
    return file;
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  late _Updates updates;
  late Directory dir;
  late List<String> events;
  setUp(() {
    events = [];
    dir = Directory.systemTemp.createTempSync('reader-update-test-');
    updates = _Updates()
      ..file = (File.fromUri(dir.uri.resolve('payload'))
        ..writeAsBytesSync([1, 2, 3]));
  });
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  test('Reads the bundled version and distinguishes installer and ZIP', () {
    expect(ReaderBuild.read(dir).version, isNull);
    final version = File.fromUri(dir.uri.resolve('data/reader-version.txt'))
      ..createSync(recursive: true);
    version.writeAsStringSync('0.2.1\n');
    expect(ReaderBuild.read(dir).label, 'v0.2.1  ·  便携版');
    File.fromUri(dir.uri.resolve('lumaleaf-installed.marker')).createSync();
    expect(ReaderBuild.read(dir).label, 'v0.2.1  ·  安装版');
    version.writeAsStringSync('invalid');
    expect(ReaderBuild.read(dir).version, isNull);
  });

  group('Automatic checks', () {
    final time = DateTime.utc(2026, 12, 14, 14);
    late UpdateSchedule schedule;
    setUp(() => schedule = UpdateSchedule(() {}));
    tearDown(() => schedule.dispose());
    Future<UpdateRelease?> check({String? version = '0.2.1', DateTime? now}) =>
        schedule.checkOnStartup(
          version,
          now: now ?? time,
          createService: () => updates,
        );
    test(
      'Manual mode, unknown preferences and missing versions stay offline',
      () async {
        expect(await check(), isNull);
        schedule.restore({'frequency': 'unexpected', 'lastCheck': 9});
        expect(await check(), isNull);
        schedule.select(UpdateFrequency.daily);
        expect(await check(version: null), isNull);
        expect(updates.checks, 0);
      },
    );
    for (final frequency in [UpdateFrequency.daily, UpdateFrequency.weekly]) {
      test('${frequency.name} checks only when due; never downloads', () async {
        schedule.select(frequency);
        schedule.checked(now: time);
        final due = time.add(frequency.interval!);
        expect(
          await check(now: due.subtract(const Duration(seconds: 1))),
          isNull,
        );
        expect(updates.checks, 0);
        expect(await check(now: due), updates.next);
        expect(updates.checks, 1);
        expect(updates.requests, isEmpty);
        expect(updates.closed, isTrue);
        expect(schedule.lastCheck, due);
        expect(await check(now: due), isNull);
        expect(updates.checks, 1);
      });
    }
    test(
      'Network failure is silent and can be retried on the next launch',
      () async {
        schedule.select(UpdateFrequency.weekly);
        updates.offline = true;
        expect(await check(), isNull);
        expect(schedule.lastCheck, isNull);
        expect(updates.closed, isTrue);
        updates = _Updates()..next = null;
        expect(await check(), isNull);
        expect(schedule.lastCheck, time);
      },
    );
    test(
      'Disabling reminders cancels the check and ignores late replies',
      () async {
        schedule.select(UpdateFrequency.daily);
        updates.checking = Completer<UpdateRelease?>();
        final pending = check();
        expect(await check(), isNull);
        expect(updates.checks, 1);
        schedule.select(UpdateFrequency.manual);
        expect(updates.closed, isTrue);
        updates.checking!.complete(updates.next);
        expect(await pending, isNull);
        expect(schedule.lastCheck, isNull);
      },
    );
  });

  Future<void> open(
    WidgetTester tester, {
    bool installed = true,
    UpdateRelease? available,
    VoidCallback? onChecked,
  }) async {
    await tester.binding.setSurfaceSize(const Size(390, 430));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    unawaited(
      showDialog<void>(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => UpdateDialog(
          colors: InkColors.dark,
          buildInfo: ReaderBuild('0.2.1', installed: installed),
          available: available,
          onChecked: onChecked,
          service: updates,
          beforeInstall: () async {
            events.add('flush');
          },
          launchInstaller: (file) async {
            events.add('launch');
          },
          saveZip: (file) async {
            events.add('save');
            return 'D:/reader.zip';
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Opening the reminder reuses the checked manifest without downloading',
    (tester) async {
      await open(tester, available: updates.next);
      expect(find.text('发现新版本 v0.3.0'), findsOneWidget);
      expect(updates.checks, 0);
      expect(updates.requests, isEmpty);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(events, isEmpty);
    },
  );

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> apply(WidgetTester tester) async {
    await tester.tap(find.text('退出并安装'));
    await tester.pump();
    for (
      var i = 0;
      i < 100 && events.length < 2 && find.text('更新未完成').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
  }

  testWidgets(
    'Installation requires consent and waits for persisted settings',
    (tester) async {
      await open(tester);
      await tap(tester, '下载安装包');
      expect(updates.requests.single, updates.next!.installer);
      expect(events, isEmpty);
      await apply(tester);
      expect(events, ['flush', 'launch']);
    },
  );
  testWidgets('A modified installer never launches', (tester) async {
    await open(tester);
    await tap(tester, '下载安装包');
    updates.file.writeAsBytesSync([3, 2, 1]);
    await apply(tester);
    expect(find.textContaining('未通过校验'), findsOneWidget);
    expect(events, ['flush']);
  });
  testWidgets('Portable reader saves only the ZIP', (tester) async {
    await open(tester, installed: false);
    await tap(tester, '下载便携包');
    expect(updates.requests.single, updates.next!.portable);
    await tap(tester, '另存为 ZIP');
    expect(find.textContaining('D:/reader.zip'), findsOneWidget);
    expect(events, ['save']);
  });
  testWidgets('Older manifests only offer portable downloads', (tester) async {
    updates.next = release(installer: false);
    await open(tester);
    expect(find.text('下载便携包'), findsOneWidget);
    expect(find.text('下载安装包'), findsNothing);
  });
  testWidgets('Check can be retried after a connection failure', (
    tester,
  ) async {
    updates.offline = true;
    var successes = 0;
    await open(tester, onChecked: () => successes++);
    expect(successes, 0);
    expect(find.textContaining('检查网络'), findsOneWidget);
    updates
      ..offline = false
      ..next = null;
    await tap(tester, '重试');
    expect(successes, 1);
    expect(find.text('暂无可用更新'), findsOneWidget);
  });
  testWidgets('Cancel closes the connection and ignores late errors', (
    tester,
  ) async {
    updates.pending = Completer<File>();
    await open(tester);
    await tap(tester, '下载安装包');
    expect(find.textContaining('50%'), findsOneWidget);
    await tap(tester, '取消');
    expect(updates.closed, isTrue);
    updates.pending!.completeError(const HttpException('cancelled'));
    await tester.pump();
    expect(events, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
