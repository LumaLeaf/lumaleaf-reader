import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

typedef RasterKey = ({int page, int width});

class _Job {
  _Job(this.key);

  final RasterKey key;
  final result = Completer<ui.Image?>();
  int readers = 0;
  bool thumbnail = true;
  bool speculative = false;
}

/// One in-flight raster per document. Offscreen requests can be removed until
/// the native call starts. A page becoming visible promotes the same job.
class PageRasterCache {
  PageRasterCache({
    required this.render,
    required this.onError,
    this.maxBytes = 96 * 1024 * 1024,
    this.maxImages = 24,
  });

  final Future<ui.Image> Function(RasterKey) render;
  final void Function(int page, Object error) onError;
  final int maxBytes, maxImages;
  final _images = <RasterKey, ui.Image>{};
  final _jobs = <RasterKey, _Job>{};
  int _bytes = 0;
  bool _scheduled = false;
  _Job? _running;
  Timer? _timer;
  List<RasterKey> _neighbors = const [];

  /// Borrowed for immediate use. Persistent views must clone their handle.
  ui.Image? lookup(RasterKey key, {bool preview = false}) {
    if (preview && !_images.containsKey(key)) {
      RasterKey? best;
      for (final other in _images.keys) {
        if (other.page != key.page) continue;
        if (best == null || other.width > best.width) best = other;
      }
      if (best == null) return null;
      key = best;
    }
    final image = _images.remove(key);
    if (image != null) _images[key] = image;
    return image;
  }

  Future<ui.Image?> request(RasterKey key, {bool thumbnail = false}) {
    final hit = lookup(key);
    if (hit != null) return Future.value(hit);
    final job = _jobs.putIfAbsent(key, () => _Job(key));
    job.readers++;
    job.thumbnail &= thumbnail;
    _schedule();
    return job.result.future;
  }

  void release(RasterKey key) {
    final job = _jobs[key];
    if (job == null || job.readers == 0) return;
    job.readers--;
    _dropUnused(job);
  }

  void _dropUnused(_Job job) {
    if (job.speculative || job.readers > 0 || job == _running) return;
    _jobs.remove(job.key);
    job.result.complete(null);
  }

  void prefetch(List<RasterKey> neighbors) {
    if (listEquals(_neighbors, neighbors)) return;
    _timer?.cancel();
    _neighbors = List.unmodifiable(neighbors);
    for (final job in _jobs.values.toList()) {
      if (job.speculative && !_neighbors.contains(job.key)) {
        job.speculative = false;
        _dropUnused(job);
      }
    }
    if (_neighbors.isEmpty) return;
    // Allow display-sized requests to settle before starting extra work.
    _timer = Timer(const Duration(milliseconds: 125), () {
      for (final key in _neighbors) {
        if (_images.containsKey(key)) continue;
        _jobs.putIfAbsent(key, () => _Job(key)).speculative = true;
      }
      _schedule();
    });
  }

  void _schedule() {
    if (_scheduled || _running != null || _jobs.isEmpty) return;
    _scheduled = true;
    scheduleMicrotask(_runNext);
  }

  Future<void> _runNext() async {
    _scheduled = false;
    if (_jobs.isEmpty) return;
    final visible = _jobs.values.where((job) => job.readers > 0);
    final job =
        visible.where((job) => !job.thumbnail).firstOrNull ??
        visible.firstOrNull ??
        _jobs.values.first;
    _running = job;
    ui.Image? result;
    try {
      final image = await render(job.key);
      if (job.result.isCompleted || (job.readers == 0 && !job.speculative)) {
        image.dispose();
      } else {
        _images[job.key] = image;
        _bytes += _cost(image);
        while (_images.length > 1 &&
            (_images.length > maxImages || _bytes > maxBytes)) {
          final old = _images.remove(_images.keys.first)!;
          _bytes -= _cost(old);
          old.dispose();
        }
        result = image;
      }
    } catch (e) {
      // A speculative failure may be retried if the page becomes visible.
      if (!job.result.isCompleted && job.readers > 0 && !job.thumbnail) {
        onError(job.key.page, e);
      }
    } finally {
      if (!job.result.isCompleted) {
        _jobs.remove(job.key);
        job.result.complete(result);
      }
      _running = null;
      _schedule();
    }
  }

  int _cost(ui.Image image) => 4 * image.width * image.height;

  void clear() {
    _timer?.cancel();
    _neighbors = const [];
    for (final job in _jobs.values) {
      job.result.complete(null);
    }
    _jobs.clear();
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _bytes = 0;
  }
}
