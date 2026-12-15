import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/platform/printing/windows_print_service.dart';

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
