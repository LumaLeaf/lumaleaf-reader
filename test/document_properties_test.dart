import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
import 'package:lumaleaf_reader/reader/file_operations.dart';
import 'package:lumaleaf_reader/reader/properties/document_properties.dart';
import 'package:lumaleaf_reader/reader/properties/document_properties_dialog.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

class _FakeFiles implements DocumentFileService {
  _FakeFiles({this.info});
  DiskFileInfo? info;
  bool fail = false;
  bool revealResult = true;
  RevealResult revealOutcome = RevealResult.selected;
  bool openFolderResult = true;
  String? openedFolder;
  Completer<DiskFileInfo?>? pending;
  int stats = 0;
  int reveals = 0;
  String? revealed;

  @override
  Future<DiskFileInfo?> stat(String path) {
    stats++;
    if (fail) throw FileSystemException('denied', path);
    final waiting = pending;
    if (waiting != null) return waiting.future;
    return Future.value(info);
  }

  @override
  Future<bool> revealInFolder(String path) async {
    reveals++;
    revealed = path;
    return revealResult;
  }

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

DocumentInfo _document({
  String path = r'C:\Users\demo\private\report.pdf',
  int pageCount = 3,
  String? title = 'Quarterly report',
  String? author = 'A. Example',
  int repairCount = 2,
  DocumentEncryption encryption = DocumentEncryption.none,
  PrintPermission printPermission = PrintPermission.allowed,
}) => DocumentInfo(
  path: path,
  pageCount: pageCount,
  repairCount: repairCount,
  metadata: DocumentMetadata(
    infoState: MetadataInfoState.present,
    title: title == null
        ? const MetadataField(MetadataFieldState.absent, null)
        : MetadataField(MetadataFieldState.present, title),
    author: author == null
        ? const MetadataField(MetadataFieldState.absent, null)
        : MetadataField(MetadataFieldState.present, author),
    subject: const MetadataField(MetadataFieldState.absent, null),
    keywords: const MetadataField(MetadataFieldState.absent, null),
    creator: const MetadataField(MetadataFieldState.absent, null),
    producer: const MetadataField(MetadataFieldState.absent, null),
    created: const MetadataField(MetadataFieldState.absent, null),
    modified: const MetadataField(MetadataFieldState.absent, null),
  ),
  security: SecurityInfo(
    encryption: encryption,
    lockState: DocumentLockState.unlocked,
    printPermission: printPermission,
    session: DocumentSession.none,
  ),
);

const _a4 = PageGeometry(
  index: 0,
  mediaBox: PdfRect(0, 0, 595.28, 841.89),
  cropBox: PdfRect(0, 0, 595.28, 841.89),
  hasCropBox: false,
  rotation: 0,
  width: 595.28,
  height: 841.89,
  userUnit: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  String? clipboard;

  setUp(() {
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
            return null;
          }
          if (call.method == 'Clipboard.getData') {
            return clipboard == null ? null : {'text': clipboard};
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('A4 geometry is converted to millimetres and inches', () {
    expect(formatPageSize(_a4, inches: false), '210.0 × 297.0 mm · 纵向');
    expect(formatPageSize(_a4, inches: true), '8.27 × 11.69 in · 纵向');
  });

  test('display geometry is not swapped a second time', () {
    const landscape = PageGeometry(
      index: 3,
      mediaBox: PdfRect(0, 0, 595, 842),
      cropBox: PdfRect(0, 0, 595, 842),
      hasCropBox: false,
      rotation: 90,
      width: 842,
      height: 595,
      userUnit: 1,
    );
    expect(formatPageSize(landscape, inches: false), '297.0 × 209.9 mm · 横向');
    // A non-zero crop origin and a 270 degree turn: display is 400 x 300.
    const cropped = PageGeometry(
      index: 1,
      mediaBox: PdfRect(0, 0, 612, 792),
      cropBox: PdfRect(10, 20, 310, 420),
      hasCropBox: true,
      rotation: 270,
      width: 400,
      height: 300,
      userUnit: 1,
    );
    expect(
      cropped.userRectToDisplay(const PdfRect(10, 20, 310, 420)),
      const PdfRect(0, 0, 400, 300),
    );
    expect(cropped.width, greaterThan(cropped.height));
    expect(formatPageSize(cropped, inches: false), '141.1 × 105.8 mm · 横向');
  });

  test('crop, rotation and user unit are already in display geometry', () {
    const scaled = PageGeometry(
      index: 2,
      mediaBox: PdfRect(0, 0, 300, 400),
      cropBox: PdfRect(0, 0, 300, 400),
      hasCropBox: false,
      rotation: 90,
      width: 800,
      height: 600,
      userUnit: 2,
    );
    expect(
      scaled.userRectToDisplay(const PdfRect(0, 0, 300, 400)),
      const PdfRect(0, 0, 800, 600),
    );
    expect(formatPageSize(scaled, inches: false), '282.2 × 211.7 mm · 横向');
    expect(formatPageSize(scaled, inches: true), '11.11 × 8.33 in · 横向');
  });

  test('repair count distinguishes unknown, zero and repaired', () {
    expect(formatRepairCount(null), '未知');
    expect(formatRepairCount(0), '0 次');
    expect(formatRepairCount(4), '4 次（仅本次打开生效，原件未改动）');
    expect(formatFileSize(512), '512 B');
    expect(formatFileSize(1536), '1.5 KB');
    expect(formatFileSize(5 * 1024 * 1024), '5.0 MB');
    expect(formatModifiedTime(DateTime(2026, 1, 2, 3, 4)), '2026-01-02 03:04');
  });

  test('document details stay separate from disk attributes', () async {
    final files = _FakeFiles(
      info: DiskFileInfo(
        path: r'C:\Users\demo\private\report.pdf',
        size: 2048,
        modified: DateTime(2026, 12, 14, 10, 30),
      ),
    );
    final controller = DocumentPropertiesController(
      document: _document(),
      page: _a4,
      pageIndex: 0,
      fileService: files,
    );
    addTearDown(controller.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(controller.hasDocument, isTrue);
    expect(controller.file, isNotNull);
    expect(controller.fileStatus, PropertyFileStatus.available);
    expect(controller.totalPagesLabel, '3 页');
    expect(controller.pageSizeLabel, '210.0 × 297.0 mm · 纵向');
    expect(controller.title, 'Quarterly report');
    expect(controller.author, 'A. Example');
    expect(controller.fileName, 'report.pdf');
    expect(controller.encryptionLabel, '未加密');
    expect(controller.printLabel, '允许');
    expect(controller.summary, contains('页数：3 页'));
    expect(controller.summary, contains('修复：2 次'));
    expect(controller.summary, isNot(contains('report.pdf')));
    expect(controller.summary, isNot(contains('Users')));
    expect(controller.summary, isNot(contains('Quarterly')));
    expect(controller.summary, isNot(contains('Example')));
    expect(files.stats, 1);
  });

  test('unit switching updates the page size and summary', () async {
    final controller = DocumentPropertiesController(
      document: _document(),
      page: _a4,
      pageIndex: 0,
      fileService: _FakeFiles(),
    );
    addTearDown(controller.dispose);
    controller.toggleUnits();
    expect(controller.pageSizeLabel, '8.27 × 11.69 in · 纵向');
    expect(controller.summary, contains('8.27 × 11.69 in'));
    controller.togglePath();
    expect(controller.pathExpanded, isTrue);
  });

  test('null document and empty values are handled without guessing', () async {
    final files = _FakeFiles();
    final controller = DocumentPropertiesController(
      document: null,
      page: null,
      pageIndex: 0,
      fileService: files,
    );
    addTearDown(controller.dispose);
    expect(controller.fileStatus, PropertyFileStatus.notApplicable);
    expect(controller.fileName, '未打开文档');
    expect(controller.totalPagesLabel, '不可用');
    expect(controller.pageSizeLabel, '不可用');
    expect(controller.repairLabel, '未知');
    expect(controller.title, isNull);
    expect(controller.author, isNull);
    expect(controller.summary, '未打开文档');
    expect(files.stats, 0);

    final empty = DocumentPropertiesController(
      document: _document(
        pageCount: 0,
        title: null,
        author: '  ',
        repairCount: 0,
        encryption: DocumentEncryption.unknown,
        printPermission: PrintPermission.unknown,
      ),
      page: null,
      pageIndex: 0,
      fileService: files,
    );
    addTearDown(empty.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(empty.pageSizeLabel, '不可用');
    expect(empty.totalPagesLabel, '0 页');
    expect(empty.repairLabel, '0 次');
    expect(empty.encryptionLabel, '未知');
    expect(empty.printLabel, '未知');
    expect(empty.title, isNull);
    expect(empty.author, isNull);
    expect(empty.summary, contains('页数：0 页'));
    expect(empty.summary, contains('修复：0 次'));
  });

  test('print permission states are distinct and unknown is never allowed', () {
    DocumentPropertiesController controller(
      PrintPermission permission, {
      DocumentEncryption encryption = DocumentEncryption.none,
    }) {
      final instance = DocumentPropertiesController(
        document: _document(
          encryption: encryption,
          printPermission: permission,
        ),
        page: null,
        pageIndex: 0,
        fileService: _FakeFiles(),
      );
      addTearDown(instance.dispose);
      return instance;
    }

    expect(controller(PrintPermission.allowed).printLabel, '允许');
    expect(
      controller(PrintPermission.reducedQuality).printLabel,
      '仅限低质量（最高 150 dpi）',
    );
    expect(controller(PrintPermission.denied).printLabel, '禁止');
    expect(controller(PrintPermission.unknown).printLabel, '未知');
    expect(controller(PrintPermission.unknown).printLabel, isNot('允许'));

    expect(
      controller(
        PrintPermission.allowed,
        encryption: DocumentEncryption.none,
      ).encryptionLabel,
      '未加密',
    );
    expect(
      controller(
        PrintPermission.unknown,
        encryption: DocumentEncryption.encrypted,
      ).encryptionLabel,
      '已加密',
    );
    final unknownEncryption = controller(
      PrintPermission.allowed,
      encryption: DocumentEncryption.unknown,
    );
    expect(unknownEncryption.encryptionLabel, '未知');
    expect(unknownEncryption.encryptionLabel, isNot('未加密'));
  });

  test('a moved or unreadable file keeps the document snapshot', () async {
    final missing = _FakeFiles();
    final controller = DocumentPropertiesController(
      document: _document(author: null),
      page: _a4,
      pageIndex: 0,
      fileService: missing,
    );
    addTearDown(controller.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(controller.fileStatus, PropertyFileStatus.unavailable);
    expect(controller.file, isNull);
    expect(controller.pageSizeLabel, '210.0 × 297.0 mm · 纵向');
    expect(controller.author, isNull);
    expect(controller.summary, contains('页数：3 页'));

    final denied = _FakeFiles()..fail = true;
    final second = DocumentPropertiesController(
      document: _document(),
      page: _a4,
      pageIndex: 0,
      fileService: denied,
    );
    addTearDown(second.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(second.fileStatus, PropertyFileStatus.unavailable);
  });

  test('only the requested page is read, never the whole document', () async {
    final asked = <int>[];
    final controller = DocumentPropertiesController(
      document: _document(pageCount: 100),
      page: null,
      pageIndex: 3,
      fileService: _FakeFiles(),
      pageLoader: (index) async {
        asked.add(index);
        return PageGeometry(
          index: index,
          mediaBox: const PdfRect(0, 0, 400, 300),
          cropBox: const PdfRect(0, 0, 400, 300),
          hasCropBox: false,
          rotation: 0,
          width: 400,
          height: 300,
          userUnit: 1,
        );
      },
    );
    addTearDown(controller.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(asked, [3]);
    expect(controller.page?.index, 3);
    expect(controller.pageSizeLabel, '141.1 × 105.8 mm · 横向');
  });

  test('a late page result cannot overwrite a newly selected page', () async {
    final pending = Completer<PageGeometry?>();
    final controller = DocumentPropertiesController(
      document: _document(),
      page: null,
      pageIndex: 0,
      fileService: _FakeFiles(),
      pageLoader: (_) => pending.future,
    );
    addTearDown(controller.dispose);
    await controller.selectPage(
      5,
      page: const PageGeometry(
        index: 5,
        mediaBox: PdfRect(0, 0, 500, 400),
        cropBox: PdfRect(0, 0, 500, 400),
        hasCropBox: false,
        rotation: 0,
        width: 500,
        height: 400,
        userUnit: 1,
      ),
    );
    pending.complete(
      const PageGeometry(
        index: 0,
        mediaBox: PdfRect(0, 0, 200, 100),
        cropBox: PdfRect(0, 0, 200, 100),
        hasCropBox: false,
        rotation: 0,
        width: 200,
        height: 100,
        userUnit: 1,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.currentPageIndex, 5);
    expect(controller.page?.index, 5);
    expect(controller.pageSizeLabel, contains('176.4 × 141.1 mm'));
  });

  test('a late file result after dispose is ignored', () async {
    final pending = Completer<DiskFileInfo?>();
    final files = _FakeFiles()..pending = pending;
    final controller = DocumentPropertiesController(
      document: _document(),
      page: _a4,
      pageIndex: 0,
      fileService: files,
    );
    var notifications = 0;
    controller.addListener(() => notifications++);
    controller.dispose();
    pending.complete(
      DiskFileInfo(path: 'x', size: 1, modified: DateTime(2026)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 0);
  });

  Future<void> openDialog(
    WidgetTester tester, {
    DocumentInfo? document,
    PageGeometry? page = _a4,
    DocumentFileService? files,
    int pageIndex = 0,
    Widget? app,
    bool useNullDocument = false,
  }) async {
    final service = files ?? _FakeFiles();
    await tester.pumpWidget(
      app ??
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDocumentProperties(
                    context,
                    document: useNullDocument
                        ? null
                        : (document ?? _document()),
                    page: page,
                    pageIndex: pageIndex,
                    fileService: service,
                    colors: InkColors.light,
                    motion: false,
                  ),
                  child: const Text('open-properties'),
                ),
              ),
            ),
          ),
    );
    await tester.tap(find.text('open-properties'));
    await tester.pumpAndSettle();
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('properties dialog shows document and disk facts', (
    tester,
  ) async {
    final files = _FakeFiles(
      info: DiskFileInfo(
        path: r'C:\Users\demo\private\report.pdf',
        size: 2048,
        modified: DateTime(2026, 12, 14, 10, 30),
      ),
    );
    await openDialog(tester, files: files);
    expect(find.text('文档属性'), findsOneWidget);
    expect(find.textContaining('report.pdf'), findsWidgets);
    expect(find.text('210.0 × 297.0 mm · 纵向'), findsOneWidget);
    expect(find.text('2 次（仅本次打开生效，原件未改动）'), findsOneWidget);
    expect(find.text('Quarterly report'), findsOneWidget);
    expect(find.text('A. Example'), findsOneWidget);
    expect(find.text('未加密'), findsOneWidget);
    expect(find.text('允许'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);
    expect(find.text('2026-12-14 10:30'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    await tapVisible(tester, find.text('英寸'));
    expect(find.text('8.27 × 11.69 in · 纵向'), findsOneWidget);
    await tapVisible(tester, find.text('关闭'));
    expect(find.text('文档属性'), findsNothing);
  });

  testWidgets('properties dialog shows unknown security as unknown', (
    tester,
  ) async {
    await openDialog(
      tester,
      document: _document(
        encryption: DocumentEncryption.unknown,
        printPermission: PrintPermission.unknown,
      ),
    );
    expect(find.text('已加密'), findsNothing);
    expect(find.text('未加密'), findsNothing);
    expect(find.text('允许'), findsNothing);
    expect(find.text('禁止'), findsNothing);
    expect(find.text('未知'), findsNWidgets(2));
    await tapVisible(tester, find.text('关闭'));
  });

  testWidgets('copying is explicit and the summary excludes identity', (
    tester,
  ) async {
    clipboard = 'sentinel';
    final files = _FakeFiles(
      info: DiskFileInfo(
        path: r'C:\Users\demo\private\report.pdf',
        size: 2048,
        modified: DateTime(2026, 12, 14, 10, 30),
      ),
    );
    await openDialog(tester, files: files);
    expect(clipboard, 'sentinel');
    await tapVisible(tester, find.text('复制摘要'));
    expect(clipboard, contains('页数：3 页'));
    expect(clipboard, contains('当前页尺寸：210.0 × 297.0 mm · 纵向'));
    expect(clipboard, contains('修复：2 次'));
    expect(clipboard, isNot(contains('report.pdf')));
    expect(clipboard, isNot(contains('Users')));
    expect(clipboard, isNot(contains('Quarterly')));
    expect(clipboard, isNot(contains('Example')));
    await tapVisible(tester, find.byTooltip('复制当前页尺寸'));
    expect(clipboard, '210.0 × 297.0 mm · 纵向');
    await tapVisible(tester, find.text('关闭'));
  });

  testWidgets('path is folded until expanded and can be copied or revealed', (
    tester,
  ) async {
    clipboard = 'sentinel';
    final files = _FakeFiles(
      info: DiskFileInfo(
        path: r'C:\Users\demo\private\report.pdf',
        size: 2048,
        modified: DateTime(2026, 12, 14, 10, 30),
      ),
    );
    await openDialog(tester, files: files);
    expect(find.textContaining(r'C:\Users\demo\private'), findsNothing);
    expect(clipboard, 'sentinel');
    await tapVisible(tester, find.text('展开路径'));
    expect(find.textContaining(r'C:\Users\demo\private'), findsOneWidget);
    expect(clipboard, 'sentinel');
    await tapVisible(tester, find.text('复制完整路径'));
    expect(clipboard, r'C:\Users\demo\private\report.pdf');
    await tapVisible(tester, find.text('在文件夹中定位'));
    expect(files.reveals, 1);
    expect(files.revealed, r'C:\Users\demo\private\report.pdf');
    expect(find.text('已打开所在的文件夹'), findsOneWidget);
  });

  testWidgets('a moved file still shows the opened document details', (
    tester,
  ) async {
    final files = _FakeFiles();
    await openDialog(tester, files: files);
    expect(find.text('原文件已移动或当前不可访问'), findsOneWidget);
    expect(find.text('210.0 × 297.0 mm · 纵向'), findsOneWidget);
    expect(find.text('2.0 KB'), findsNothing);
    await tapVisible(tester, find.text('展开路径'));
    expect(find.textContaining(r'C:\Users\demo\private'), findsOneWidget);
  });

  testWidgets('missing document and a late file read do not throw', (
    tester,
  ) async {
    await openDialog(tester, useNullDocument: true, page: null);
    expect(find.text('未打开文档'), findsWidgets);
    await tapVisible(tester, find.text('关闭'));
    final pending = Completer<DiskFileInfo?>();
    final files = _FakeFiles()..pending = pending;
    await openDialog(tester, files: files);
    expect(find.text('正在读取文件信息…'), findsOneWidget);
    await tapVisible(tester, find.text('关闭'));
    pending.complete(
      DiskFileInfo(path: 'x', size: 1, modified: DateTime(2026)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow window with large text fits a long path', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 430));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final longPath =
        r'C:\Users\demo\' + List.filled(24, 'long folder').join(r'\');
    final longName = 'a_very_long_document_name_that_keeps_going_and_going.pdf';
    final files = _FakeFiles(
      info: DiskFileInfo(
        path: '$longPath\\$longName',
        size: 123456,
        modified: DateTime(2026, 12, 14, 10, 30),
      ),
    );
    final app = MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: const TextScaler.linear(2.0)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDocumentProperties(
              context,
              document: _document(path: '$longPath\\$longName'),
              page: _a4,
              pageIndex: 0,
              fileService: files,
              colors: InkColors.dark,
              motion: false,
            ),
            child: const Text('open-properties'),
          ),
        ),
      ),
    );
    await tester.pumpWidget(app);
    await tester.tap(find.text('open-properties'));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('展开路径'));
    expect(tester.takeException(), isNull);
    await tapVisible(tester, find.text('关闭'));
    expect(find.text('文档属性'), findsNothing);
  });
}
