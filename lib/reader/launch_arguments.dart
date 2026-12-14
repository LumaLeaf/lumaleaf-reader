/// Startup command-line parsing. File candidates are not checked synchronously:
/// the reader screen resolves them off the first frame so slow or unreachable
/// paths never block startup.
class LaunchArguments {
  const LaunchArguments({
    this.paths = const [],
    this.tab,
    this.query,
    this.dark = false,
    this.rotate = false,
    this.single = false,
    this.paper = false,
    this.zen = false,
    this.page = 0,
  });

  /// Paths as Windows delivered them, in order. Existence and readability are
  /// decided asynchronously when each candidate is opened.
  final List<String> paths;
  final int? tab;
  final String? query;
  final bool dark;
  final bool rotate;
  final bool single;
  final bool paper;
  final bool zen;
  final int page;

  factory LaunchArguments.parse(List<String> args) {
    final paths = <String>[];
    int? tab;
    String? query;
    var dark = false;
    var rotate = false;
    var single = false;
    var paper = false;
    var zen = false;
    var page = 0;
    for (final arg in args) {
      if (arg.startsWith('--')) {
        if (arg.startsWith('--tab=')) {
          tab = int.tryParse(arg.substring('--tab='.length));
        } else if (arg.startsWith('--search=')) {
          query = arg.substring('--search='.length);
        } else if (arg == '--paper') {
          paper = true;
        } else if (arg == '--single') {
          single = true;
        } else if (arg == '--rotate') {
          rotate = true;
        } else if (arg.startsWith('--page=')) {
          page = int.tryParse(arg.substring('--page='.length)) ?? 0;
        } else if (arg == '--dark') {
          dark = true;
        } else if (arg == '--zen') {
          zen = true;
        }
        // Unknown switches are ignored rather than treated as file paths.
      } else if (arg.isNotEmpty) {
        paths.add(arg);
      }
    }
    return LaunchArguments(
      paths: paths,
      tab: tab,
      query: query,
      dark: dark,
      rotate: rotate,
      single: single,
      paper: paper,
      zen: zen,
      page: page,
    );
  }
}
