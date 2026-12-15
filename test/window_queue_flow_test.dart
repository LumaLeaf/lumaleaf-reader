import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/platform/windows_open_queue.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_shell/shell.dart';

class _FakeQueue implements WindowOpenQueueService {
  final _controller = StreamController<List<ExternalOpenRequest>>.broadcast();
  bool started = false;
  bool disposed = false;

  @override
  Stream<List<ExternalOpenRequest>> get requests => _controller.stream;

  void emit(List<ExternalOpenRequest> batch) => _controller.add(batch);

  @override
  void start() => started = true;

  @override
  void dispose() {
    disposed = true;
    unawaited(_controller.close());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File a;
  late File b;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_handoff_');
    RecentsStore.testDirectory = Directory.fromUri(dir.uri.resolve('profile/'));
    final bytes = File('testdata/mixed-sizes.pdf').readAsBytesSync();
    a = File.fromUri(dir.uri.resolve('a.pdf'))..writeAsBytesSync(bytes);
    b = File.fromUri(dir.uri.resolve('b.pdf'))..writeAsBytesSync(bytes);
  });

  tearDown(() {
    RecentsStore.testDirectory = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() ready, {
    int turns = 60,
  }) async {
    for (var turn = 0; turn < turns; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      if (ready()) return;
    }
  }

  Future<void> settle(WidgetTester tester, {int turns = 10}) async {
    for (var turn = 0; turn < turns; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets(
    'handoffs wait for the initial open and leave the last request focused',
    (tester) async {
      final queue = _FakeQueue();
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ReaderApp(initialPaths: [a.path], windowOpenQueue: queue),
      );
      await tester.pump();
      expect(queue.started, isTrue);
      // The primary was launched with A. B and then A are delivered while A is
      // still initializing; requests must be processed in order after A.
      queue.emit([
        ExternalOpenRequest(id: 'request-b', paths: [b.path]),
        ExternalOpenRequest(id: 'request-a', paths: [a.path]),
        ExternalOpenRequest(id: 'request-a', paths: [a.path]),
      ]);

      await waitFor(
        tester,
        () =>
            find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
            tester
                    .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                    .paths
                    ?.length ==
                2 &&
            find.byType(ReaderPage).evaluate().isNotEmpty,
      );
      await settle(tester, turns: 8);
      final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
      expect(bar.paths, [a.path, b.path]);
      expect(bar.active, 0);
      expect(find.byType(ReaderPage), findsWidgets);

      await tester.pumpWidget(const SizedBox());
      await settle(tester, turns: 20);
      expect(queue.disposed, isTrue);
    },
  );

  testWidgets('a failed poll retries and the same request opens once', (
    tester,
  ) async {
    var calls = 0;
    const channel = MethodChannel(WindowsOpenQueueService.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'takePendingOpenRequests');
          calls++;
          if (calls == 1) {
            throw PlatformException(code: 'not_ready');
          }
          return [
            {
              'id': 'retry-single',
              'paths': [b.path],
            },
          ];
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final queue = WindowsOpenQueueService(
      pollInterval: const Duration(milliseconds: 80),
    );
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ReaderApp(initialPaths: [a.path], windowOpenQueue: queue),
    );
    await waitFor(
      tester,
      () =>
          find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
          tester
                  .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                  .paths
                  ?.length ==
              2 &&
          find.byType(ReaderPage).evaluate().isNotEmpty,
      turns: 120,
    );
    // Let several more polls return the same request id.
    await settle(tester, turns: 10);
    final bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.paths, [a.path, b.path]);
    expect(calls, greaterThanOrEqualTo(4));

    await tester.pumpWidget(const SizedBox());
    await settle(tester, turns: 20);
  });
}
