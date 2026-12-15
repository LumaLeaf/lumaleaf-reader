import 'open_queue.dart';
import 'recents.dart';

class RelocateMerge {
  const RelocateMerge({required this.recents, required this.merged});
  final List<RecentEntry> recents;
  final RecentEntry merged;
}

/// Binds an old recent entry to a new path after the user explicitly chose it.
/// Both records' bookmarks and the starred flag are preserved; if the target
/// already had a recent entry its reading position wins. Only the page index
/// is clamped to the new page count; out-of-range bookmarks are kept for the
/// reader's sidebar to mark.
RelocateMerge mergeRelocatedRecent({
  required List<RecentEntry> recents,
  required RecentEntry oldEntry,
  required String newPath,
  required int newPageCount,
  DateTime? now,
}) {
  final oldKey = OpenQueueBuilder.pathKey(oldEntry.path);
  final newKey = OpenQueueBuilder.pathKey(newPath);
  final existing = recents
      .where((entry) => OpenQueueBuilder.pathKey(entry.path) == newKey)
      .firstOrNull;
  final bookmarks = <int>{
    ...oldEntry.bookmarks,
    ...?existing?.bookmarks,
  }.toList()..sort();
  final sourcePage = existing?.page ?? oldEntry.page;
  final page = newPageCount <= 0 ? 0 : sourcePage.clamp(0, newPageCount - 1);
  final merged = RecentEntry(
    path: newPath,
    title: _fileName(newPath),
    pageCount: newPageCount,
    page: page,
    zoom: existing?.zoom ?? oldEntry.zoom,
    updatedAt: now ?? DateTime.now(),
    starred: oldEntry.starred || (existing?.starred ?? false),
    bookmarks: List.unmodifiable(bookmarks),
    fitPage: existing?.fitPage ?? oldEntry.fitPage,
    manualZoom: existing?.manualZoom ?? oldEntry.manualZoom,
    pageFraction: existing?.pageFraction ?? oldEntry.pageFraction,
  );
  final others = <RecentEntry>[];
  for (final entry in recents) {
    final key = OpenQueueBuilder.pathKey(entry.path);
    if (key == oldKey || key == newKey) continue;
    others.add(entry);
  }
  return RelocateMerge(
    recents: List.unmodifiable([merged, ...others]),
    merged: merged,
  );
}

String _fileName(String path) {
  final index = path.lastIndexOf(RegExp(r'[\\/]'));
  return index < 0 ? path : path.substring(index + 1);
}

/// Prompt text for rebinding, or null when the user can bind without a
/// warning. A page-count difference and an existing target record are both
/// explained before anything is written.
String? relocateNotice({
  required int oldPageCount,
  required int newPageCount,
  required bool targetExists,
}) {
  final differs = oldPageCount > 0 && oldPageCount != newPageCount;
  if (targetExists) {
    return differs
        ? '所选文件已在最近阅读中，页数也不同（原 $oldPageCount 页，新 $newPageCount 页）。继续会把原记录合并到该文件，并保留双方的收藏和书签。'
        : '所选文件已在最近阅读中。继续会把原记录合并到该文件，并保留双方的收藏和书签。';
  }
  if (differs) {
    return '新文件页数与原来不同（原 $oldPageCount 页，新 $newPageCount 页）。仍要将原记录绑定到新文件吗？';
  }
  return null;
}
