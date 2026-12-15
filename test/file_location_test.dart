import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/file_operations.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/start_screen.dart';

class _FakeFiles implements DocumentFileService {
  RevealResult revealOutcome = RevealResult.selected;
  bool openFolderResult = true;
  int reveals = 0;
  String? revealed;
  String? openedFolder;

  @override
  Future<DiskFileInfo?> stat(String path) async => null;

  @override
  Future<bool> revealInFolder(String path) async =>
      revealOutcome == RevealResult.selected;

  @override
  Future<RevealResult> reveal(String path) async {
    reveals++;
    revealed = path;
    return revealOutcome;
  }

  @override
  Future<bool> openFolder(String path) async {
    openedFolder = path;
    return openFolderResult;
  }
}

void main() {
  const path = r'C:\Docs\Moon.pdf';
  late _FakeFiles files;
  late FocusNode search;
  late String? relocated;

  setUp(() {
    files = _FakeFiles();
    search = FocusNode();
    relocated = null;
  });
  tearDown(() => search.dispose());

  Widget home() {
    final entries = [
      RecentEntry(
        path: path,
        title: 'Moon.pdf',
        pageCount: 48,
        page: 11,
        zoom: 1,
        updatedAt: DateTime(2026, 1, 2),
      ),
    ];
    return MaterialApp(
      home: Scaffold(
        body: Focus(
          autofocus: true,
          child: StartScreen(
            recents: entries,
            colors: InkColors.light,
            searchFocus: search,
            density: 1,
            grid: false,
            onGrid: (_) {},
            onRemove: (_) {},
            onStar: (_) {},
            onOpenPath: (_) {},
            onChooseFile: () {},
            fileService: files,
            onRelocate: (value) => relocated = value,
          ),
        ),
      ),
    );
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
  }

  testWidgets('copy file name and full path are distinct actions', (
    tester,
  ) async {
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(home());
    await openMenu(tester);
    await tester.tap(find.text('复制完整路径'));
    await tester.pumpAndSettle();
    expect(copied, path);
    expect(find.text('已复制完整路径'), findsOneWidget);
    await openMenu(tester);
    await tester.tap(find.text('复制文件名'));
    await tester.pumpAndSettle();
    expect(copied, 'Moon.pdf');
    expect(find.text('已复制文件名'), findsOneWidget);
  });

  testWidgets(
    'reveal selects the file and a moved file offers its parent folder',
    (tester) async {
      await tester.pumpWidget(home());
      await openMenu(tester);
      await tester.tap(find.text('在文件夹中显示'));
      await tester.pumpAndSettle();
      expect(files.revealed, path);
      expect(find.text('已在文件夹中选中该文件'), findsOneWidget);

      files.revealOutcome = RevealResult.parentAvailable;
      await openMenu(tester);
      await tester.tap(find.text('在文件夹中显示'));
      await tester.pumpAndSettle();
      expect(find.text('原文件已移动或不可访问'), findsOneWidget);
      expect(files.openedFolder, isNull);
      await tester.tap(find.text('打开文件夹'));
      await tester.pumpAndSettle();
      expect(files.openedFolder, r'C:\Docs');
      expect(find.text('已打开文件夹'), findsOneWidget);
    },
  );

  testWidgets('a failed reveal reports the failure without scanning', (
    tester,
  ) async {
    files.revealOutcome = RevealResult.failed;
    await tester.pumpWidget(home());
    await openMenu(tester);
    await tester.tap(find.text('在文件夹中显示'));
    await tester.pumpAndSettle();
    expect(files.reveals, 1);
    expect(find.text('未能打开所在的文件夹'), findsOneWidget);
  });

  testWidgets('relocate asks the owner to bind a user-chosen path', (
    tester,
  ) async {
    await tester.pumpWidget(home());
    await openMenu(tester);
    await tester.tap(find.text('重新定位…'));
    await tester.pumpAndSettle();
    expect(relocated, path);
  });
}
