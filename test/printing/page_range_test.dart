import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/printing/page_range.dart';

void main() {
  test('P01 parses 1-based ranges, deduplicates and orders by document', () {
    expect(PageRangeParser.parse('17', pageCount: 200).pages, [16]);
    expect(PageRangeParser.parse('3, 5-8, 8', pageCount: 200).pages, [
      2,
      4,
      5,
      6,
      7,
    ]);
    expect(PageRangeParser.parse('3,1-3', pageCount: 200).pages, [0, 1, 2]);
    expect(PageRangeParser.parse('1，3-5，8', pageCount: 200).pages, [
      0,
      2,
      3,
      4,
      7,
    ]);
    expect(PageRangeParser.current(16, 200).pages, [16]);
  });

  test('P02 invalid ranges are rejected without oversized expansion', () {
    const invalid = [
      '',
      '0',
      '2-',
      '7-4',
      '1,,2',
      '201',
      '-1',
      '1-2-3',
      'abc',
      '1 2',
      '1-201',
      '999999999999999999999999999999',
    ];
    for (final input in invalid) {
      final result = PageRangeParser.parse(input, pageCount: 200);
      expect(result.isValid, isFalse, reason: input);
      expect(result.error, isNotNull, reason: input);
      expect(result.pages, isEmpty, reason: input);
    }
    final huge = PageRangeParser.parse('1-999999999', pageCount: 200);
    expect(huge.isValid, isFalse);
    final long = PageRangeParser.parse('1' * 5000, pageCount: 200);
    expect(long.isValid, isFalse);
    final many = PageRangeParser.parse(
      List.filled(600, '1').join(','),
      pageCount: 200,
    );
    expect(many.isValid, isFalse);
  });

  test('a full document range expands only to the document page count', () {
    final result = PageRangeParser.parse('1-200', pageCount: 200);
    expect(result.isValid, isTrue);
    expect(result.pages.length, 200);
    expect(result.pages.first, 0);
    expect(result.pages.last, 199);
  });

  test('zero-page documents and out-of-range current pages report errors', () {
    expect(PageRangeParser.parse('1', pageCount: 0).isValid, isFalse);
    expect(PageRangeParser.current(0, 0).isValid, isFalse);
    expect(PageRangeParser.current(3, 3).isValid, isFalse);
  });
}
