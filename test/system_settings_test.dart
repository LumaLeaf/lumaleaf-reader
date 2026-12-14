import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/windows_pdf_association.dart';
import 'package:lumaleaf_reader/reader/appearance.dart';
import 'package:lumaleaf_reader/reader/system_settings.dart';

class _FakeAssociation implements PdfAssociationService {
  PdfAssociationStatus status = PdfAssociationStatus.other;
  DefaultAppsLaunch launchResult = DefaultAppsLaunch.appPageRequested;
  Completer<PdfAssociationStatus>? nextQuery;
  Completer<DefaultAppsLaunch>? nextLaunch;
  int queries = 0;
  int launches = 0;

  @override
  Future<PdfAssociationStatus> queryPdfAssociation() {
    queries++;
    final pending = nextQuery;
    if (pending != null) {
      nextQuery = null;
      return pending.future;
    }
    return Future.value(status);
  }

  @override
  Future<DefaultAppsLaunch> openDefaultApps() {
    launches++;
    final pending = nextLaunch;
    if (pending != null) {
      nextLaunch = null;
      return pending.future;
    }
    return Future.value(launchResult);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File file;
  late _FakeAssociation service;
  late Appearance prefs;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_system_');
    file = File.fromUri(dir.uri.resolve('appearance.json'));
    service = _FakeAssociation();
    prefs = Appearance(
      file: file,
      association: service,
      installed: true,
      windows: true,
    );
  });

  tearDown(() {
    prefs.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> openSettings(WidgetTester tester, {Widget? app}) async {
    await tester.pumpWidget(app ?? const MaterialApp(home: Scaffold()));
    prefs.showSettings(tester.element(find.byType(Scaffold)));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'startup and appearance-only visits never query or open settings',
    (tester) async {
      await openSettings(tester);
      expect(service.queries, 0);
      expect(service.launches, 0);
      expect(find.text('系统'), findsOneWidget);

      await tester.ensureVisible(find.text('软件更新'));
      await tester.tap(find.text('软件更新'));
      await tester.pumpAndSettle();
      expect(service.queries, 0);
      expect(service.launches, 0);

      await tester.tap(find.text('系统'));
      await tester.pumpAndSettle();
      expect(service.queries, 1);
      expect(service.launches, 0);
      expect(find.text('还未设为默认 PDF 阅读器'), findsOneWidget);
      expect(find.text(SystemSettingsText.hint), findsOneWidget);
    },
  );

  testWidgets('double tap opens settings once and resume does not relaunch', (
    tester,
  ) async {
    await openSettings(tester);
    await tester.tap(find.text('系统'));
    await tester.pumpAndSettle();
    final pendingLaunch = Completer<DefaultAppsLaunch>();
    service.nextLaunch = pendingLaunch;
    await tester.tap(find.text('打开 Windows 设置'));
    await tester.pump();
    expect(service.launches, 1);
    await tester.tap(find.text('打开 Windows 设置'));
    await tester.pump();
    expect(service.launches, 1);
    pendingLaunch.complete(DefaultAppsLaunch.appPageRequested);
    await tester.pump();
    expect(service.launches, 1);
    expect(find.text('还未设为默认 PDF 阅读器'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await tester.pump();
    expect(service.launches, 1);

    await tester.tap(find.text('外观设置'));
    await tester.pumpAndSettle();
    final before = service.queries;
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await tester.pump();
    expect(service.queries, before);
  });

  testWidgets('system page shows each queried state', (tester) async {
    for (final entry in {
      PdfAssociationStatus.other: ('还未设为默认 PDF 阅读器', '打开 Windows 设置', false),
      PdfAssociationStatus.current: ('已是默认 PDF 阅读器', '管理默认应用', false),
      PdfAssociationStatus.unknown: ('无法确认当前默认应用', '打开 Windows 设置', true),
      PdfAssociationStatus.unregistered: ('此副本尚未注册为 PDF 阅读器', '查看注册步骤', false),
    }.entries) {
      service.status = entry.key;
      await openSettings(tester);
      await tester.tap(find.text('系统'));
      await tester.pumpAndSettle();
      expect(find.text(entry.value.$1), findsOneWidget);
      expect(find.text(entry.value.$2), findsOneWidget);
      expect(find.text('重新检查'), entry.value.$3 ? findsOneWidget : findsNothing);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('unregistered copy explains registration steps without success', (
    tester,
  ) async {
    service.status = PdfAssociationStatus.unregistered;
    await openSettings(tester);
    await tester.tap(find.text('系统'));
    await tester.pumpAndSettle();
    expect(find.text('此副本尚未注册为 PDF 阅读器'), findsOneWidget);
    await tester.tap(find.text('查看注册步骤'));
    await tester.pumpAndSettle();
    expect(find.text(SystemSettingsText.registeredExplanation), findsOneWidget);
    expect(find.text('打开 Windows 设置'), findsNothing);
    expect(service.launches, 0);
  });

  testWidgets('portable copy never queries and never opens settings', (
    tester,
  ) async {
    final portable = Appearance(
      file: file,
      association: service,
      installed: false,
      windows: true,
    );
    addTearDown(portable.dispose);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    portable.showSettings(tester.element(find.byType(Scaffold)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统'));
    await tester.pumpAndSettle();
    expect(service.queries, 0);
    expect(find.text('此副本不会注册到 Windows'), findsOneWidget);
    await tester.tap(find.text('查看安装版说明'));
    await tester.pumpAndSettle();
    expect(find.text(SystemSettingsText.portableExplanation), findsOneWidget);
    expect(service.launches, 0);
  });

  testWidgets('failed settings launch shows manual steps and copy action', (
    tester,
  ) async {
    service.status = PdfAssociationStatus.unknown;
    service.launchResult = DefaultAppsLaunch.failed;
    await openSettings(tester);
    await tester.tap(find.text('系统'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开 Windows 设置'));
    await tester.pumpAndSettle();
    expect(find.text(SystemSettingsText.manualSteps), findsOneWidget);
    expect(find.text('复制操作步骤'), findsOneWidget);
    expect(find.text('无法确认当前默认应用'), findsOneWidget);
    expect(service.launches, 1);
  });

  testWidgets('checking state disables submission and keeps its layout', (
    tester,
  ) async {
    service.nextQuery = Completer<PdfAssociationStatus>();
    await openSettings(tester);
    await tester.tap(find.text('系统'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('正在检查默认应用…'), findsOneWidget);
    final button = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '打开 Windows 设置'),
    );
    expect(button.onPressed, isNull);
    expect(service.queries, 1);
    expect(service.launches, 0);
  });

  testWidgets('closing the dialog drops a late query without errors', (
    tester,
  ) async {
    final pending = Completer<PdfAssociationStatus>();
    service.nextQuery = pending;
    await openSettings(tester);
    await tester.tap(find.text('系统'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(service.queries, 1);
    pending.complete(PdfAssociationStatus.current);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  test('late results after leaving the page are dropped', () async {
    final fake = _FakeAssociation();
    final controller = SystemSettingsController(
      service: fake,
      installed: true,
      windows: true,
    );
    addTearDown(controller.dispose);
    final pending = Completer<PdfAssociationStatus>();
    fake.nextQuery = pending;
    controller.setVisible(true);
    expect(controller.querying, isTrue);
    controller.setVisible(false);
    pending.complete(PdfAssociationStatus.current);
    await Future<void>.delayed(Duration.zero);
    expect(controller.view, isNot(SystemAssociationView.current));
    fake.status = PdfAssociationStatus.other;
    controller.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    expect(controller.view, SystemAssociationView.other);
    expect(fake.queries, 2);
  });

  testWidgets('narrow dark window with large text remains scrollable', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 430));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    prefs.forceDark();
    service.status = PdfAssociationStatus.unregistered;
    await openSettings(
      tester,
      app: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2.0)),
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    await tester.tap(find.text('系统'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看注册步骤'));
    await tester.pumpAndSettle();
    expect(find.text(SystemSettingsText.registeredExplanation), findsOneWidget);
    await tester.ensureVisible(find.text('完成'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-Windows builds hide the System page', (tester) async {
    final other = Appearance(
      file: file,
      association: service,
      installed: true,
      windows: false,
    );
    addTearDown(other.dispose);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    other.showSettings(tester.element(find.byType(Scaffold)));
    await tester.pumpAndSettle();
    expect(find.text('系统'), findsNothing);
    expect(service.queries, 0);
    expect(service.launches, 0);
  });
}
