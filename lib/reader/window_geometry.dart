import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'recents.dart';

class WindowGeometry {
  const WindowGeometry({required this.bounds, required this.maximized});

  final Rect bounds;
  final bool maximized;

  Map<String, Object?> toJson() => {
    'left': bounds.left,
    'top': bounds.top,
    'width': bounds.width,
    'height': bounds.height,
    'maximized': maximized,
  };

  static WindowGeometry? fromJson(Object? value) {
    if (value is! Map) return null;
    final left = value['left'];
    final top = value['top'];
    final width = value['width'];
    final height = value['height'];
    if (left is! num ||
        top is! num ||
        width is! num ||
        height is! num ||
        width <= 0 ||
        height <= 0) {
      return null;
    }
    return WindowGeometry(
      bounds: Rect.fromLTWH(
        left.toDouble(),
        top.toDouble(),
        width.toDouble(),
        height.toDouble(),
      ),
      maximized: value['maximized'] == true,
    );
  }
}

class WindowPlan {
  const WindowPlan({
    required this.bounds,
    required this.maximized,
    required this.center,
    required this.minimumSize,
  });

  final Rect bounds;
  final bool maximized;
  final bool center;
  final Size minimumSize;
}

/// Resolves saved geometry against the currently connected visible display
/// areas. A window on an unplugged display (or beyond a smaller resolution) is
/// moved into the primary display and its size is bounded by that display.
WindowPlan planWindowStart({
  WindowGeometry? saved,
  required List<Rect> displayAreas,
  required Rect primaryArea,
  Size defaultSize = const Size(1280, 820),
  Size minimumSize = const Size(900, 600),
}) {
  if (primaryArea.width <= 0 || primaryArea.height <= 0) {
    return WindowPlan(
      bounds: Rect.fromLTWH(0, 0, defaultSize.width, defaultSize.height),
      maximized: false,
      center: true,
      minimumSize: minimumSize,
    );
  }
  final areas = [
    for (final area in displayAreas)
      if (area.width > 0 && area.height > 0) area,
    if (!displayAreas.any((area) => area == primaryArea)) primaryArea,
  ];
  final primaryMinSize = Size(
    math.min(minimumSize.width, primaryArea.width),
    math.min(minimumSize.height, primaryArea.height),
  );
  if (saved == null) {
    final size = _fitSize(defaultSize, primaryArea);
    return WindowPlan(
      bounds: _center(size, primaryArea),
      maximized: false,
      center: true,
      minimumSize: primaryMinSize,
    );
  }

  Rect target = primaryArea;
  var bestOverlap = 0.0;
  for (final area in areas) {
    final overlap = _intersectionArea(saved.bounds, area);
    if (overlap > bestOverlap) {
      bestOverlap = overlap;
      target = area;
    }
  }
  final minSize = Size(
    math.min(minimumSize.width, target.width),
    math.min(minimumSize.height, target.height),
  );
  final width = saved.bounds.width
      .clamp(minSize.width, target.width)
      .toDouble();
  final height = saved.bounds.height
      .clamp(minSize.height, target.height)
      .toDouble();
  Rect bounds;
  if (bestOverlap <= 0) {
    bounds = _center(Size(width, height), target);
  } else {
    final left = saved.bounds.left
        .clamp(target.left, math.max(target.left, target.right - width))
        .toDouble();
    final top = saved.bounds.top
        .clamp(target.top, math.max(target.top, target.bottom - height))
        .toDouble();
    bounds = Rect.fromLTWH(left, top, width, height);
  }
  return WindowPlan(
    bounds: bounds,
    maximized: saved.maximized,
    center: false,
    minimumSize: minSize,
  );
}

Size _fitSize(Size desired, Rect area) {
  return Size(
    math.min(desired.width, area.width),
    math.min(desired.height, area.height),
  );
}

Rect _center(Size size, Rect area) => Rect.fromLTWH(
  area.left + (area.width - size.width) / 2,
  area.top + (area.height - size.height) / 2,
  size.width,
  size.height,
);

double _intersectionArea(Rect a, Rect b) {
  final left = math.max(a.left, b.left);
  final top = math.max(a.top, b.top);
  final right = math.min(a.right, b.right);
  final bottom = math.min(a.bottom, b.bottom);
  if (right <= left || bottom <= top) return 0;
  return (right - left) * (bottom - top);
}

class WindowGeometryStore {
  static File get _file => File('${RecentsStore.directory.path}/window.json');

  static Future<WindowGeometry?> load() async {
    try {
      final file = _file;
      if (!await file.exists()) return null;
      return WindowGeometry.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(WindowGeometry geometry) async {
    try {
      final file = _file;
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.$pid.tmp');
      await temp.writeAsString(jsonEncode(geometry.toJson()), flush: true);
      await temp.rename(file.path);
    } on FileSystemException {
      // Geometry is a convenience; a read-only profile must not block closing.
    }
  }

  /// Used from the window-close callback where the process may exit before an
  /// asynchronous write finishes.
  static void saveSync(WindowGeometry geometry) {
    try {
      final file = _file;
      file.parent.createSync(recursive: true);
      final temp = File('${file.path}.$pid.sync.tmp');
      temp.writeAsStringSync(jsonEncode(geometry.toJson()), flush: true);
      temp.renameSync(file.path);
    } on FileSystemException {
      // Ignore a read-only profile.
    }
  }
}
