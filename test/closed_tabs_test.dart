import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/closed_tabs.dart';

ClosedTab _tab(int index, {String? path}) => ClosedTab(
  path: path ?? r'C:\Docs\file$index.pdf',
  page: index,
  pageCount: 10,
  pageFraction: 0.25,
  zoomFactor: 1.25,
  fitPage: index.isEven,
  manualZoom: index.isOdd,
  rotation: 90,
  singlePage: true,
  paper: false,
  bookmarks: [index, index + 1],
);

void main() {
  test('closed-tab history keeps the newest ten entries', () {
    final history = ClosedTabHistory();
    for (var index = 0; index < 12; index++) {
      history.add(_tab(index));
    }
    expect(history.entries, hasLength(10));
    expect(history.entries.first.page, 11);
    expect(history.entries.last.page, 2);
    final first = history.pop()!;
    expect(first.page, 11);
    expect(first.pageCount, 10);
    expect(first.pageFraction, 0.25);
    expect(first.zoomFactor, 1.25);
    expect(first.fitPage, isFalse);
    expect(first.manualZoom, isTrue);
    expect(first.rotation, 90);
    expect(first.singlePage, isTrue);
    expect(first.paper, isFalse);
    expect(first.bookmarks, [11, 12]);
    expect(history.entries, hasLength(9));
  });

  test('removing a forgotten path uses normalized identity', () {
    final history = ClosedTabHistory();
    history.add(_tab(0, path: r'C:\Docs\report.pdf'));
    history.add(_tab(1, path: r'C:\Docs\sub\..\report.PDF'));
    history.add(_tab(2, path: r'C:\Docs\other.pdf'));
    history.removePath(r'c:\docs\report.pdf');
    expect(history.entries.map((tab) => tab.page), [2]);
  });

  test('clearing removes all undo entries', () {
    final history = ClosedTabHistory();
    history.add(_tab(0));
    history.clear();
    expect(history.isEmpty, isTrue);
    expect(history.pop(), isNull);
  });
}
