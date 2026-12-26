import 'package:quirewise_pdf/quirewise_pdf.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
import 'package:lumaleaf_reader/reader/reader_controller.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';
import 'package:lumaleaf_reader/reader/reader_sidebar.dart';

class _Document extends ReaderController {
  @override
  bool get hasDocument => true;
  @override
  int get pageCount => 3;
  @override
  PageGeometry cachedPageInfo(int page) => PageGeometry(
    index: page,
    mediaBox: const PdfRect(0, 0, 200, 100),
    cropBox: const PdfRect(0, 0, 200, 100),
    hasCropBox: false,
    rotation: 0,
    width: 200,
    height: 100,
    userUnit: 1,
  );
  @override
  Future<List<SearchHit>> search(String query, {int maxHits = 300}) async {
    if (query == 'missing') return [];
    return [
      for (int i = 0; i < 3; i++)
        SearchHit(
          page: i,
          snippet: query,
          rect: const PdfRect(0, 0, 1, 1),
        ),
    ];
  }
}

class _OutlineDocument extends _Document {
  @override
  List<OutlineEntry> get outline => const [
    OutlineEntry(
      title: '第一章 引言',
      pageIndex: 0,
      depth: 0,
      hasDestination: true,
      hasXy: false,
      x: 0,
      y: 0,
    ),
    OutlineEntry(
      title: null,
      pageIndex: 1,
      depth: 1,
      hasDestination: true,
      hasXy: false,
      x: 0,
      y: 0,
    ),
    OutlineEntry(
      title: '',
      pageIndex: 2,
      depth: 1,
      hasDestination: false,
      hasXy: false,
      x: 0,
      y: 0,
    ),
  ];
}

void main() {
  testWidgets(
    'Find shortcuts wrap in either direction, clear and show no matches',
    (t) async {
      final doc = _Document();
      addTearDown(doc.dispose);
      final pages = <int>[];
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: SearchPane(
              controller: doc,
              colors: InkColors.light,
              initialQuery: 'ridge',
              onQuery: (_) {},
              onJumpHit: (hit) => pages.add(hit.page),
              onClose: () {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(pages, [0]);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      expect(pages, [0, 2]);
      // Forward wrapping is still the same pane action; F3 is dispatched by
      // the shared command table from the reader screen.
      t.state<SearchPaneState>(find.byType(SearchPane)).next();
      await t.pump();
      expect(pages, [0, 2, 0]);
      await t.enterText(find.byType(TextField), 'missing');
      await t.pump(const Duration(milliseconds: 250));
      await t.pump();
      expect(find.text('未找到'), findsOneWidget);
      await t.tap(find.byTooltip('清空查找'));
      await t.pump();
      expect(find.text('未找到'), findsNothing);
      expect(find.text('在文档中查找'), findsOneWidget);
    },
  );
  testWidgets(
    'Side panel fits landscape pages and removes bookmarks without jumping',
    (t) async {
      final doc = _Document();
      addTearDown(doc.dispose);
      final toggled = <int>[];
      Widget pane(int tab, Set<int> marks) => MaterialApp(
        home: Material(
          child: ReaderSidebarBody(
            controller: doc,
            colors: InkColors.light,
            tab: tab,
            bookmarks: marks,
            onJump: (_) => fail('Unexpected jump'),
            onToggleBookmark: toggled.add,
          ),
        ),
      );
      await t.pumpWidget(pane(0, {}));
      await t.pumpAndSettle();
      expect(
        t.getCenter(find.text('2').last).dy -
            t.getCenter(find.text('1').last).dy,
        lessThan(110),
      );
      await t.pumpWidget(pane(2, {1}));
      await t.tap(find.byTooltip('移除第 2 页书签'));
      await t.pumpWidget(pane(2, {}));
      await t.tap(find.text('添加当前页'));
      expect(toggled, [1, 0]);
    },
  );

  testWidgets('bookmarks beyond the new page count are kept and marked', (
    t,
  ) async {
    final doc = _Document();
    addTearDown(doc.dispose);
    final jumped = <int>[];
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: ReaderSidebarBody(
            controller: doc,
            colors: InkColors.light,
            tab: 2,
            bookmarks: {0, 7},
            onJump: jumped.add,
          ),
        ),
      ),
    );
    expect(find.text('第 8 页 · 超出当前页数'), findsOneWidget);
    await t.tap(find.text('第 8 页 · 超出当前页数'));
    await t.pump();
    expect(jumped, isEmpty);
    await t.tap(find.text('第 1 页'));
    await t.pump();
    expect(jumped, [0]);
  });

  testWidgets('outline entries with a null or empty title still render', (
    t,
  ) async {
    final doc = _OutlineDocument();
    addTearDown(doc.dispose);
    final jumped = <int>[];
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: ReaderSidebarBody(
            controller: doc,
            colors: InkColors.light,
            tab: 1,
            bookmarks: const {},
            onJump: jumped.add,
          ),
        ),
      ),
    );
    expect(find.text('第一章 引言'), findsOneWidget);
    expect(find.text('（无标题）'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('（无标题）'));
    await t.pump();
    expect(jumped, [1]);
    await t.tap(find.text('第一章 引言'));
    await t.pump();
    expect(jumped, [1, 0]);
  });

  test('highlight maps PDF user space once through crop, rotate and user unit', () {
    // Raw crop is 300 x 400 user units at (10, 20), turned 270 degrees and
    // scaled by a user unit of 2: display geometry is 800 x 600 points.
    const page = PageGeometry(
      index: 0,
      mediaBox: PdfRect(0, 0, 612, 792),
      cropBox: PdfRect(10, 20, 310, 420),
      hasCropBox: true,
      rotation: 270,
      width: 800,
      height: 600,
      userUnit: 2,
    );
    expect(
      page.userRectToDisplay(const PdfRect(10, 20, 310, 420)),
      const PdfRect(0, 0, 800, 600),
    );
    // User space (10, 20)..(110, 70) maps through crop, 270 degrees and the
    // user unit to display (700, 400)..(800, 600); the bitmap is half size.
    final rect = highlightRectInPage(
      page,
      const PdfRect(10, 20, 110, 70),
      width: 400,
      height: 300,
    );
    expect(rect.left, closeTo(350, 1e-9));
    expect(rect.top, closeTo(200, 1e-9));
    expect(rect.width, closeTo(50, 1e-9));
    expect(rect.height, closeTo(100, 1e-9));
  });

  test('highlight mapping keeps an unrotated page identical to width scaling', () {
    const page = PageGeometry(
      index: 0,
      mediaBox: PdfRect(0, 0, 200, 100),
      cropBox: PdfRect(0, 0, 200, 100),
      hasCropBox: false,
      rotation: 0,
      width: 200,
      height: 100,
      userUnit: 1,
    );
    final rect = highlightRectInPage(
      page,
      const PdfRect(20, 30, 60, 50),
      width: 400,
      height: 200,
    );
    expect(rect.left, closeTo(40, 1e-9));
    expect(rect.top, closeTo(100, 1e-9));
    expect(rect.width, closeTo(80, 1e-9));
    expect(rect.height, closeTo(40, 1e-9));
  });
}
