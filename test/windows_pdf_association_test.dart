import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/windows_pdf_association.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(WindowsPdfAssociationService.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  void respond(Future<Object?> Function(MethodCall call) handler) =>
      messenger.setMockMethodCallHandler(channel, handler);

  test('maps all four association states', () async {
    for (final status in PdfAssociationStatus.values) {
      respond((call) async {
        expect(call.method, 'queryPdfAssociation');
        return status.name;
      });
      final service = WindowsPdfAssociationService();
      expect(await service.queryPdfAssociation(), status);
    }
  });

  test('maps all three settings-launch results', () async {
    for (final launch in DefaultAppsLaunch.values) {
      respond((call) async {
        expect(call.method, 'openDefaultApps');
        return launch.name;
      });
      final service = WindowsPdfAssociationService();
      expect(await service.openDefaultApps(), launch);
    }
  });

  test('unknown or malformed replies do not throw', () async {
    final service = WindowsPdfAssociationService();
    respond((call) async => 'mandatory');
    expect(await service.queryPdfAssociation(), PdfAssociationStatus.unknown);
    expect(await service.openDefaultApps(), DefaultAppsLaunch.failed);
    respond((call) async => null);
    expect(await service.queryPdfAssociation(), PdfAssociationStatus.unknown);
    expect(await service.openDefaultApps(), DefaultAppsLaunch.failed);
  });

  test('a missing channel ends the wait', () async {
    final service = WindowsPdfAssociationService(
      timeout: const Duration(milliseconds: 50),
    );
    expect(await service.queryPdfAssociation(), PdfAssociationStatus.unknown);
    expect(await service.openDefaultApps(), DefaultAppsLaunch.failed);
  });

  test('a hanging native call times out instead of blocking startup', () async {
    final pending = Completer<Object?>();
    respond((call) => pending.future);
    final service = WindowsPdfAssociationService(
      timeout: const Duration(milliseconds: 20),
    );
    expect(await service.queryPdfAssociation(), PdfAssociationStatus.unknown);
    expect(await service.openDefaultApps(), DefaultAppsLaunch.failed);
  });

  test('platform errors and unsupported methods fail safely', () async {
    final service = WindowsPdfAssociationService();
    respond((call) async => throw PlatformException(code: 'access_denied'));
    expect(await service.queryPdfAssociation(), PdfAssociationStatus.unknown);
    expect(await service.openDefaultApps(), DefaultAppsLaunch.failed);
    respond((call) async => throw MissingPluginException());
    expect(await service.queryPdfAssociation(), PdfAssociationStatus.unknown);
  });
}
