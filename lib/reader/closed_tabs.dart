import 'open_queue.dart';

/// Metadata needed to restore a closed tab. Deliberately excludes document
/// handles, render caches, images and search state.
class ClosedTab {
  ClosedTab({
    required this.path,
    required this.page,
    required this.pageCount,
    required this.pageFraction,
    required this.zoomFactor,
    required this.fitPage,
    required this.manualZoom,
    required this.rotation,
    required this.singlePage,
    required this.paper,
    required List<int> bookmarks,
  }) : bookmarks = List.unmodifiable(bookmarks);

  final String path;
  final int page;
  final int pageCount;
  final double pageFraction;
  final double zoomFactor;
  final bool fitPage;
  final bool manualZoom;
  final int rotation;
  final bool singlePage;
  final bool paper;
  final List<int> bookmarks;
}

/// In-memory stack, newest first, capped at ten entries.
class ClosedTabHistory {
  ClosedTabHistory({this.maxEntries = 10});

  final int maxEntries;
  final List<ClosedTab> _entries = [];

  bool get isEmpty => _entries.isEmpty;
  bool get isNotEmpty => _entries.isNotEmpty;
  List<ClosedTab> get entries => List.unmodifiable(_entries);

  void add(ClosedTab tab) {
    _entries.insert(0, tab);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
  }

  ClosedTab? pop() {
    if (_entries.isEmpty) return null;
    return _entries.removeAt(0);
  }

  /// Removing a recent record that was explicitly forgotten also removes any
  /// closed-tab entries that could bring it back.
  void removePath(String path) {
    final key = OpenQueueBuilder.pathKey(path);
    _entries.removeWhere((tab) => OpenQueueBuilder.pathKey(tab.path) == key);
  }

  void clear() => _entries.clear();
}
