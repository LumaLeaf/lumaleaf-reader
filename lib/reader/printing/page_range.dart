/// A parsed page selection. Pages are 0-based, unique and in document order.
class PageRangeResult {
  const PageRangeResult.valid(this.pages) : error = null;
  const PageRangeResult.invalid(this.error) : pages = const [];

  final List<int> pages;
  final String? error;
  bool get isValid => error == null;
}

/// Parses user-entered 1-based ranges such as `1, 3-5，8`.
/// Validation happens before expansion so an oversized range or number never
/// allocates a proportional list.
abstract final class PageRangeParser {
  static const maxInputLength = 2048;
  static const maxTokens = 512;

  static PageRangeResult parse(String input, {required int pageCount}) {
    if (pageCount <= 0) {
      return const PageRangeResult.invalid('当前文档没有可打印页面');
    }
    final text = input.trim();
    if (text.isEmpty) return const PageRangeResult.invalid('请输入页码范围');
    if (text.length > maxInputLength) {
      return const PageRangeResult.invalid('页码范围过长');
    }
    final tokens = text.split(RegExp('[,，]'));
    if (tokens.length > maxTokens) {
      return const PageRangeResult.invalid('页码范围项数过多');
    }
    final pages = <int>{};
    for (var index = 0; index < tokens.length; index++) {
      final raw = tokens[index].trim();
      if (raw.isEmpty) {
        return PageRangeResult.invalid('第 ${index + 1} 项为空');
      }
      int? start;
      int? end;
      if (RegExp(r'^\d+$').hasMatch(raw)) {
        start = int.tryParse(raw);
        end = start;
      } else {
        final match = RegExp(r'^(\d+)-(\d+)$').firstMatch(raw);
        if (match == null) {
          return const PageRangeResult.invalid('页码格式应为 1、3-5 这样的数字或范围');
        }
        start = int.tryParse(match.group(1)!);
        end = int.tryParse(match.group(2)!);
      }
      if (start == null || end == null) {
        return const PageRangeResult.invalid('页码数字无效');
      }
      if (start < 1 || end < 1) {
        return const PageRangeResult.invalid('页码从 1 开始，不能为 0 或负数');
      }
      if (start > pageCount || end > pageCount) {
        return PageRangeResult.invalid('页码必须在 1 至 $pageCount 之间');
      }
      if (start > end) {
        return PageRangeResult.invalid('范围起始页不能大于结束页');
      }
      for (var page = start; page <= end; page++) {
        pages.add(page - 1);
      }
    }
    final sorted = pages.toList()..sort();
    return PageRangeResult.valid(List.unmodifiable(sorted));
  }

  /// Resolves the "current page" option; it is the only other selection mode
  /// that does not need the custom parser.
  static PageRangeResult current(int pageIndex, int pageCount) {
    if (pageIndex < 0 || pageIndex >= pageCount) {
      return const PageRangeResult.invalid('当前页不可用');
    }
    return PageRangeResult.valid([pageIndex]);
  }
}
