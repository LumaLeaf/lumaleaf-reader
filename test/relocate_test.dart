import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/recents.dart';
import 'package:lumaleaf_reader/reader/relocate.dart';

RecentEntry _entry(
  String path, {
  String title = 'doc.pdf',
  int pageCount = 10,
  int page = 2,
  double zoom = 1,
  double pageFraction = 0.25,
  bool starred = false,
  List<int> bookmarks = const [],
  bool fitPage = false,
  bool manualZoom = false,
  DateTime? updatedAt,
}) => RecentEntry(
  path: path,
  title: title,
  pageCount: pageCount,
  page: page,
  zoom: zoom,
  pageFraction: pageFraction,
  starred: starred,
  bookmarks: bookmarks,
  fitPage: fitPage,
  manualZoom: manualZoom,
  updatedAt: updatedAt ?? DateTime(2026, 1, 1),
);

void main() {
  test(
    'rebinding to an unused path keeps reading state and removes the old path',
    () {
      final old = _entry(
        r'C:\Old\report.pdf',
        title: 'report.pdf',
        pageCount: 10,
        page: 4,
        zoom: 1.5,
        pageFraction: 0.6,
        starred: true,
        bookmarks: const [7, 2],
        fitPage: true,
        manualZoom: true,
      );
      final other = _entry(
        r'C:\Other\other.pdf',
        updatedAt: DateTime(2026, 1, 1),
      );
      final now = DateTime(2026, 12, 15);
      final result = mergeRelocatedRecent(
        recents: [old, other],
        oldEntry: old,
        newPath: r'C:\New\renamed.pdf',
        newPageCount: 10,
        now: now,
      );
      final merged = result.merged;
      expect(merged.path, r'C:\New\renamed.pdf');
      expect(merged.title, 'renamed.pdf');
      expect(merged.pageCount, 10);
      expect(merged.page, 4);
      expect(merged.zoom, 1.5);
      expect(merged.pageFraction, 0.6);
      expect(merged.starred, isTrue);
      expect(merged.bookmarks, [2, 7]);
      expect(merged.fitPage, isTrue);
      expect(merged.manualZoom, isTrue);
      expect(merged.updatedAt, now);
      expect(result.recents.map((e) => e.path), [
        r'C:\New\renamed.pdf',
        r'C:\Other\other.pdf',
      ]);
    },
  );

  test(
    'a changed page count clamps the page but keeps out-of-range bookmarks',
    () {
      final old = _entry(
        r'C:\Old\report.pdf',
        pageCount: 20,
        page: 19,
        bookmarks: const [0, 5, 19],
      );
      final result = mergeRelocatedRecent(
        recents: [old],
        oldEntry: old,
        newPath: r'C:\New\short.pdf',
        newPageCount: 4,
      );
      expect(result.merged.page, 3);
      expect(result.merged.pageCount, 4);
      expect(result.merged.bookmarks, [0, 5, 19]);
    },
  );

  test(
    'a target entry wins position while both records contribute bookmarks and stars',
    () {
      final old = _entry(
        r'C:\Old\report.pdf',
        pageCount: 10,
        page: 8,
        zoom: 1.2,
        starred: true,
        bookmarks: const [1, 3],
        fitPage: true,
      );
      final target = _entry(
        r'C:\New\report.pdf',
        pageCount: 12,
        page: 2,
        zoom: 1.8,
        pageFraction: 0.1,
        bookmarks: const [2, 9],
        manualZoom: true,
      );
      final result = mergeRelocatedRecent(
        recents: [old, target],
        oldEntry: old,
        newPath: r'C:\New\report.pdf',
        newPageCount: 12,
      );
      expect(result.merged.path, target.path);
      expect(result.merged.page, 2);
      expect(result.merged.pageCount, 12);
      expect(result.merged.zoom, 1.8);
      expect(result.merged.pageFraction, 0.1);
      expect(result.merged.manualZoom, isTrue);
      expect(result.merged.fitPage, isFalse);
      expect(result.merged.starred, isTrue);
      expect(result.merged.bookmarks, [1, 2, 3, 9]);
      expect(result.recents, hasLength(1));
    },
  );

  test(
    'path normalization identifies old and target variants without rewriting other entries',
    () {
      final old = _entry(r'C:\Old\sub\..\report.pdf', pageCount: 5);
      final target = _entry(r'C:\New\.\report.PDF', pageCount: 5);
      final other = _entry(r'C:\Other\other.pdf', pageCount: 5);
      final result = mergeRelocatedRecent(
        recents: [old, target, other],
        oldEntry: old,
        newPath: r'C:\New\report.pdf',
        newPageCount: 5,
      );
      expect(result.recents.map((e) => e.path), [
        r'C:\New\report.pdf',
        r'C:\Other\other.pdf',
      ]);
    },
  );

  test('relocation notices cover page differences and target conflicts', () {
    expect(
      relocateNotice(oldPageCount: 5, newPageCount: 5, targetExists: false),
      isNull,
    );
    expect(
      relocateNotice(oldPageCount: 0, newPageCount: 5, targetExists: false),
      isNull,
    );
    expect(
      relocateNotice(oldPageCount: 5, newPageCount: 6, targetExists: false),
      contains('新文件页数与原来不同'),
    );
    expect(
      relocateNotice(oldPageCount: 5, newPageCount: 6, targetExists: true),
      contains('页数也不同'),
    );
    expect(
      relocateNotice(oldPageCount: 5, newPageCount: 5, targetExists: true),
      contains('已在最近阅读中'),
    );
  });
}
