import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/platform/printing/windows_print_service.dart';

PrintPlan _plan({bool permissionKnown = true}) => PrintPlan(
  printerId: 'Microsoft Print to PDF',
  configurationVersion: 'v1',
  placements: const [
    PrintPagePlacement(
      placementIndex: 0,
      documentPage: 0,
      xPx: 10,
      yPx: 20,
      widthPx: 4,
      heightPx: 2,
    ),
    PrintPagePlacement(
      placementIndex: 1,
      documentPage: 4,
      xPx: 30,
      yPx: 40,
      widthPx: 4,
      heightPx: 2,
    ),
  ],
  copies: 2,
  duplex: false,
  color: false,
  scaleMode: PrintScaleMode.fit,
  printPermissionKnown: permissionKnown,
);

PrintPageData _page(int index) => PrintPageData(
  placementIndex: index,
  widthPx: 4,
  heightPx: 2,
  rgba: Uint8List(4 * 2 * 4),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(WindowsPrintService.channelName);

  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  test('lists native printers and decodes a default flag', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'listPrinters');
          return [
            {
              'id': 'Microsoft Print to PDF',
              'name': 'Microsoft Print to PDF',
              'isDefault': true,
              'isSimulated': false,
            },
            {'id': '', 'name': 'ignored'},
          ];
        });
    final service = WindowsPrintService();
    final printers = await service.listPrinters();
    expect(printers, hasLength(1));
    expect(printers.single.id, 'Microsoft Print to PDF');
    expect(printers.single.name, 'Microsoft Print to PDF');
    expect(printers.single.isDefault, isTrue);
    expect(printers.single.isSimulated, isFalse);
  });

  test('queries and decodes capabilities with the selected options', () async {
    Map<Object?, Object?>? arguments;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'queryCapabilities');
          arguments = call.arguments as Map<Object?, Object?>;
          return {
            'printerId': 'Building printer',
            'printerName': 'Building printer',
            'configurationVersion': 'win-2-1234',
            'paperId': 'default',
            'paperName': '默认纸张',
            'paperWidthMm': 210.0,
            'paperHeightMm': 297.0,
            'printableLeftMm': 5.0,
            'printableTopMm': 5.0,
            'printableWidthMm': 200.0,
            'printableHeightMm': 287.0,
            'dpiX': 600.0,
            'dpiY': 600.0,
            'landscape': true,
            'duplexSupported': false,
            'colorSupported': false,
            'duplex': false,
            'color': false,
            'printPermissionKnown': false,
            'paperOptions': [
              {
                'id': 'default',
                'name': '默认纸张',
                'widthMm': 210.0,
                'heightMm': 297.0,
                'isDefault': true,
              },
            ],
          };
        });
    final service = WindowsPrintService();
    final caps = await service.queryCapabilities(
      'Building printer',
      paperId: 'default',
      landscape: true,
      duplex: true,
      color: true,
    );
    expect(arguments, {
      'printerId': 'Building printer',
      'paperId': 'default',
      'landscape': true,
      'duplex': true,
      'color': true,
    });
    expect(caps.printerId, 'Building printer');
    expect(caps.configurationVersion, 'win-2-1234');
    expect(caps.paperName, '默认纸张');
    expect(caps.paperWidthMm, 210.0);
    expect(caps.printableWidthMm, 200.0);
    expect(caps.dpiX, 600.0);
    expect(caps.landscape, isTrue);
    expect(caps.duplexSupported, isFalse);
    expect(caps.colorSupported, isFalse);
    expect(caps.printPermissionKnown, isFalse);
    expect(caps.paperOptions.single.name, '默认纸张');
    expect(caps.paperOptions.single.isDefault, isTrue);
  });

  test(
    'native errors become PrintExceptions and real output is refused',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'print_backend');
          });
      final service = WindowsPrintService();
      await expectLater(service.listPrinters(), throwsA(isA<PrintException>()));
      await expectLater(
        service.queryCapabilities('Broken printer'),
        throwsA(isA<PrintException>()),
      );
      final plan = PrintPlan(
        printerId: 'Broken printer',
        configurationVersion: 'v1',
        placements: const [
          PrintPagePlacement(
            placementIndex: 0,
            documentPage: 0,
            xPx: 0,
            yPx: 0,
            widthPx: 10,
            heightPx: 10,
          ),
        ],
        copies: 1,
        duplex: false,
        color: false,
        scaleMode: PrintScaleMode.fit,
      );
      await expectLater(service.startJob(plan), throwsA(isA<PrintException>()));
    },
  );

  test('a saved document without verified permission never starts a job', () async {
    var started = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'startJob') started = true;
          return null;
        });
    final service = WindowsPrintService();
    await expectLater(
      service.startJob(_plan(permissionKnown: false)),
      throwsA(
        isA<PrintException>().having(
          (error) => error.message,
          'message',
          contains('打印权限'),
        ),
      ),
    );
    expect(started, isFalse);
  });

  test('starts a job, sends ordered pages and commits once', () async {
    final calls = <String>[];
    Map<Object?, Object?>? startArguments;
    var submitted = 0;
    var state = 'starting';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'startJob':
              startArguments = call.arguments as Map<Object?, Object?>;
              state = 'ready';
              return 'job-1';
            case 'jobStatus':
              return {
                'state': state,
                'placementsSubmitted': submitted,
                'printedPages': submitted,
                'lastPlacement': submitted - 1,
                'failedPlacement': -1,
                'cancelRequested': state == 'canceled',
                'error': '',
              };
            case 'addPage':
              submitted++;
              return null;
            case 'commitJob':
              state = 'committed';
              return null;
            case 'cancelJob':
            case 'disposeJob':
              return null;
          }
          return null;
        });
    final service = WindowsPrintService(
      pollInterval: const Duration(milliseconds: 5),
    );
    final job = await service.startJob(_plan());
    final events = <PrintEventKind>[];
    final subscription = job.events.listen((event) => events.add(event.kind));
    addTearDown(subscription.cancel);
    expect(startArguments?['printerId'], 'Microsoft Print to PDF');
    expect(startArguments?['configurationVersion'], 'v1');
    expect(startArguments?['copies'], 2);
    expect(startArguments?['printPermissionKnown'], isTrue);
    expect(startArguments?.containsKey('syntheticOutputPath'), isFalse);
    final placements = startArguments?['placements'] as List<dynamic>;
    expect(placements, hasLength(2));
    expect((placements[0] as Map)['placementIndex'], 0);
    expect((placements[1] as Map)['xPx'], 30);

    await job.addPage(_page(0));
    await job.addPage(_page(1));
    await job.commit();
    await Future<void>.delayed(Duration.zero);
    expect(events, [PrintEventKind.prepared, PrintEventKind.prepared, PrintEventKind.submitted]);
    await job.dispose();
    await job.dispose();
    expect(calls.where((method) => method == 'commitJob'), hasLength(1));
    expect(calls.where((method) => method == 'disposeJob'), hasLength(1));
    expect(events.last, PrintEventKind.submitted);
  });

  test('a failed page reports its document page and blocks further writes', () async {
    var submitted = 0;
    var state = 'ready';
    var failedPlacement = -1;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'startJob':
              return 'job-2';
            case 'jobStatus':
              return {
                'state': state,
                'placementsSubmitted': submitted,
                'printedPages': submitted,
                'lastPlacement': submitted - 1,
                'failedPlacement': failedPlacement,
                'cancelRequested': state == 'canceled',
                'error': state == 'failed' ? 'end_page_failed:1:183' : '',
              };
            case 'addPage':
              if (submitted == 0) {
                submitted = 1;
                return null;
              }
              state = 'failed';
              failedPlacement = 1;
              throw PlatformException(code: 'print_page');
            case 'cancelJob':
            case 'disposeJob':
              return null;
          }
          return null;
        });
    final service = WindowsPrintService(
      pollInterval: const Duration(milliseconds: 5),
    );
    final job = await service.startJob(_plan());
    final failures = <PrintEvent>[];
    final subscription = job.events.listen((event) {
      if (event.kind == PrintEventKind.failed) failures.add(event);
    });
    addTearDown(subscription.cancel);
    await job.addPage(_page(0));
    await expectLater(
      job.addPage(_page(1)),
      throwsA(
        isA<PrintException>().having(
          (error) => error.message,
          'message',
          contains('第 5 页'),
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(failures.single.documentPage, 4);
    expect(failures.single.message, contains('第 5 页'));
    await job.dispose();
  });

  test('start errors map to actionable messages and failed start is disposed', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'startJob') {
            throw PlatformException(code: 'print_config');
          }
          return null;
        });
    final service = WindowsPrintService();
    await expectLater(
      service.startJob(_plan()),
      throwsA(
        isA<PrintException>().having(
          (error) => error.message,
          'message',
          '打印设置已变化，请重新预览',
        ),
      ),
    );

    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'startJob') return 'job-3';
          if (call.method == 'jobStatus') {
            return {
              'state': 'failed',
              'placementsSubmitted': 0,
              'printedPages': 0,
              'lastPlacement': -1,
              'failedPlacement': -1,
              'cancelRequested': false,
              'error': 'device_unavailable:2',
            };
          }
          return null;
        });
    final failing = WindowsPrintService(
      pollInterval: const Duration(milliseconds: 5),
    );
    await expectLater(
      failing.startJob(_plan()),
      throwsA(
        isA<PrintException>().having(
          (error) => error.message,
          'message',
          '打印设备不可用',
        ),
      ),
    );
    expect(calls, containsAll(['startJob', 'jobStatus', 'disposeJob']));
  });

  test('cancel surfaces a canceled status without extra submissions', () async {
    var state = 'ready';
    var submitted = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'startJob':
              return 'job-4';
            case 'jobStatus':
              return {
                'state': state,
                'placementsSubmitted': submitted,
                'printedPages': submitted,
                'lastPlacement': submitted - 1,
                'failedPlacement': -1,
                'cancelRequested': state == 'canceled',
                'error': '',
              };
            case 'addPage':
              submitted++;
              return null;
            case 'cancelJob':
              state = 'canceled';
              return null;
            case 'disposeJob':
              return null;
          }
          return null;
        });
    final service = WindowsPrintService(
      pollInterval: const Duration(milliseconds: 5),
    );
    final job = await service.startJob(_plan());
    await job.addPage(_page(0));
    await job.cancel();
    await expectLater(job.addPage(_page(1)), throwsA(isA<PrintException>()));
    await job.cancel();
    await job.dispose();
  });

  test('malformed native maps are rejected rather than faked', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => {'printerId': 7});
    final service = WindowsPrintService();
    await expectLater(
      service.queryCapabilities('Broken printer'),
      throwsA(isA<PrintException>()),
    );
  });
}
