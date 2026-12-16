import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/main.dart';
import 'package:lumaleaf_reader/reader/file_operations.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_shell/shell.dart';

class _FakeFiles implements DocumentFileService {
  final revealed = <String>[];
  bool selected = true;

  @override
  Future<DiskFileInfo?> stat(String path) async => null;

  @override
  Future<bool> revealInFolder(String path) async {
    revealed.add(path);
    return selected;
  }

  @override
  Future<RevealResult> reveal(String path) async {
    revealed.add(path);
    return selected ? RevealResult.selected : RevealResult.failed;
  }

  @override
  Future<bool> openFolder(String path) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File a;
  late File b;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lumaleaf_tab_menu_');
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

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    var saved = false;
    RecentsStore.saved.then((_) => saved = true);
    await waitFor(tester, () => saved);
    expect(saved, isTrue, reason: 'Recent files were still being saved');
  }

  Future<void> settle(WidgetTester tester, {int turns = 6}) async {
    for (var turn = 0; turn < turns; turn++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpApp(
    WidgetTester tester, {
    required List<String> paths,
    DocumentFileService? files,
  }) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ReaderApp(initialPaths: paths, fileService: files ?? _FakeFiles()),
    );
    await waitFor(
      tester,
      () =>
          find.byType(ReaderTitleBar).evaluate().isNotEmpty &&
          tester
                  .widget<ReaderTitleBar>(find.byType(ReaderTitleBar))
                  .paths
                  ?.length ==
              paths.length &&
          find.byType(ReaderPage).evaluate().isNotEmpty,
    );
    await settle(tester);
  }

  Future<void> openTabMenu(WidgetTester tester, String path) async {
    final tab = find.byTooltip(path);
    expect(tab, findsOneWidget);
    final pointer = await tester.startGesture(
      tester.getCenter(tab),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await pointer.up();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'tab context menu acts on the right-clicked tab without activating it',
    (tester) async {
      final files = _FakeFiles();
      final clipboard = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          final arguments = call.arguments as Map<Object?, Object?>;
          clipboard.add(arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await pumpApp(tester, paths: [a.path, b.path], files: files);
      var bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
      expect(bar.paths, [a.path, b.path]);
      final activeBefore = bar.active;
      final inactiveIndex = activeBefore == 0 ? 1 : 0;
      final inactivePath = inactiveIndex == 0 ? a.path : b.path;

      await openTabMenu(tester, inactivePath);
      for (final label in ['复制文件名', '复制完整路径', '在文件夹中显示', '关闭标签', '关闭其他标签']) {
        expect(find.text(label), findsOneWidget);
      }
      await tester.tap(find.text('复制文件名'));
      await tester.pumpAndSettle();
      expect(clipboard, [inactivePath.split(RegExp(r'[\\/]')).last]);
      expect(find.text('已复制文件名'), findsOneWidget);
      bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
      expect(bar.active, activeBefore);

      await openTabMenu(tester, inactivePath);
      await tester.tap(find.text('复制完整路径'));
      await tester.pumpAndSettle();
      expect(clipboard.last, inactivePath);
      expect(find.text('已复制完整路径'), findsOneWidget);

      await openTabMenu(tester, inactivePath);
      await tester.tap(find.text('在文件夹中显示'));
      await tester.pumpAndSettle();
      expect(files.revealed, [inactivePath]);
      expect(find.text('已在文件夹中选中该文件'), findsOneWidget);
      bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
      expect(bar.active, activeBefore);
      await closeApp(tester);
    },
  );

  testWidgets('closing the target tab or every other tab keeps the right one', (
    tester,
  ) async {
    await pumpApp(tester, paths: [a.path, b.path]);
    var bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.paths, [a.path, b.path]);
    expect(bar.active, 1);

    await openTabMenu(tester, a.path);
    await tester.tap(find.text('关闭标签'));
    await settle(tester);
    bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.paths, [b.path]);
    expect(bar.active, 0);
    expect(find.byType(ReaderPage), findsWidgets);

    await closeApp(tester);

    await pumpApp(tester, paths: [a.path, b.path]);
    bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.active, 1);
    await openTabMenu(tester, a.path);
    await tester.tap(find.text('关闭其他标签'));
    await settle(tester);
    bar = tester.widget<ReaderTitleBar>(find.byType(ReaderTitleBar));
    expect(bar.paths, [a.path]);
    expect(bar.active, 0);
    expect(bar.home, isFalse);
    expect(find.byType(ReaderPage), findsWidgets);
    await closeApp(tester);
  });
}
