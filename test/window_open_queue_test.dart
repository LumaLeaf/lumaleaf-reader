import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/windows_open_queue.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'polls fixed channel, decodes batches and skips duplicate ids',
    () async {
      var calls = 0;
      final responses = <List<dynamic>>[
        [
          {
            'id': 'r1',
            'paths': [r'C:\Docs\report.pdf'],
          },
          {'id': 'r2', 'paths': <String>[]},
        ],
        [
          {
            'id': 'r1',
            'paths': [r'C:\Docs\report.pdf'],
          },
          {
            'id': 'r3',
            'paths': [r'C:\Docs\中文 & (1).pdf'],
          },
        ],
        <dynamic>[],
        [
          {'id': 7, 'paths': <String>[]},
          {'id': 'r4', 'paths': 'not a list'},
          {
            'id': 'r5',
            'paths': ['', 'C:\\Docs\\five.pdf'],
          },
        ],
      ];
      final channel = const MethodChannel(WindowsOpenQueueService.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'takePendingOpenRequests');
            final index = calls++;
            if (index < responses.length) return responses[index];
            return <dynamic>[];
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final service = WindowsOpenQueueService(
        pollInterval: const Duration(milliseconds: 100),
      );
      final batches = <List<ExternalOpenRequest>>[];
      final subscription = service.requests.listen(batches.add);
      addTearDown(subscription.cancel);
      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final all = batches.expand((batch) => batch).toList();
      expect(all.map((request) => request.id), ['r1', 'r2', 'r3', 'r5']);
      expect(all.first.paths, [r'C:\Docs\report.pdf']);
      expect(all[1].paths, isEmpty);
      expect(all[2].paths, [r'C:\Docs\中文 & (1).pdf']);
      expect(all[3].paths, [r'C:\Docs\five.pdf']);
      expect(calls, greaterThanOrEqualTo(4));
      service.dispose();
    },
  );

  test('a failed poll does not close the stream', () async {
    var calls = 0;
    final channel = const MethodChannel(WindowsOpenQueueService.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls++;
          if (calls == 1) {
            throw PlatformException(code: 'not_ready');
          }
          return [
            {
              'id': 'after-error',
              'paths': [r'C:\Docs\after.pdf'],
            },
          ];
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final service = WindowsOpenQueueService(
      pollInterval: const Duration(milliseconds: 100),
    );
    final batches = <List<ExternalOpenRequest>>[];
    final subscription = service.requests.listen(batches.add);
    addTearDown(subscription.cancel);
    service.start();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(
      batches.expand((batch) => batch).map((request) => request.id),
      contains('after-error'),
    );
    service.dispose();
  });

  test(
    'a retried poll after an error never re-emits an already delivered id',
    () async {
      var calls = 0;
      final channel = const MethodChannel(WindowsOpenQueueService.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls++;
            if (calls == 2) {
              throw PlatformException(code: 'not_ready');
            }
            if (calls == 1 || calls == 3) {
              return [
                {
                  'id': 'retry-1',
                  'paths': [r'C:\Docs\one.pdf'],
                },
              ];
            }
            if (calls == 4) {
              return [
                {
                  'id': 'retry-2',
                  'paths': [r'C:\Docs\two.pdf'],
                },
              ];
            }
            return <dynamic>[];
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final service = WindowsOpenQueueService(
        pollInterval: const Duration(milliseconds: 80),
      );
      final batches = <List<ExternalOpenRequest>>[];
      final subscription = service.requests.listen(batches.add);
      addTearDown(subscription.cancel);
      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      final ids = batches
          .expand((batch) => batch)
          .map((request) => request.id)
          .toList();
      expect(ids, ['retry-1', 'retry-2']);
      expect(calls, greaterThanOrEqualTo(4));
      service.dispose();
    },
  );
}
