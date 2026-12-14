import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/page_raster_cache.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';

ui.Image _image(int size) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(size, size);
  picture.dispose();
  return image;
}

void main() {
  const page = (page: 1, width: 10);
  const next = (page: 2, width: 10);
  const previous = (page: 0, width: 10);
  const thumb = (page: 0, width: 5);
  const zoomed = (page: 1, width: 20);
  const delay = Duration(milliseconds: 150);
  late List<RasterKey> draws;
  late List<int> errors;
  late PageRasterCache cache;

  setUp(() {
    errors = [];
    draws = [];
    cache = PageRasterCache(
      maxBytes: 800,
      render: (key) async {
        draws.add(key);
        return _image(key.width);
      },
      onError: (page, error) => errors.add(page),
    );
  });
  tearDown(() => cache.clear());

  testWidgets(
    'visible pages beat thumbnails, duplicate requests share one raster',
    (t) async {
      final small = cache.request(thumb, thumbnail: true);
      final first = cache.request(page);
      final second = cache.request(page);
      expect(identical(first, second), isTrue);
      cache.release(page);
      await t.pump();
      expect(draws, [page, thumb]);
      expect(await first, same(await second));
      expect((await small)!.width, 5);
      expect(cache.lookup(page), isNotNull);
    },
  );

  testWidgets(
    'prefetch waits for idle, drops superseded work and promotes visible pages',
    (t) async {
      cache.prefetch([next, previous]);
      await t.pump(const Duration(milliseconds: 90));
      expect(draws, isEmpty);
      cache.prefetch([zoomed]);
      await t.pump(const Duration(milliseconds: 90));
      expect(draws, isEmpty);
      cache.prefetch([]);
      await t.pump(delay);
      expect(draws, isEmpty);
      final inFlight = Completer<ui.Image>();
      cache = PageRasterCache(
        render: (key) async {
          draws.add(key);
          if (key == next) return inFlight.future;
          return _image(key.width);
        },
        onError: (page, _) => errors.add(page),
      );
      cache.prefetch([next, previous]);
      await t.pump(delay);
      expect(draws, [next]);
      final promoted = cache.request(next);
      cache.prefetch([]);
      final discard = cache.request(zoomed);
      cache.release(zoomed);
      inFlight.complete(_image(10));
      await t.pump();
      expect(await discard, isNull);
      expect(await promoted, isNotNull);
      expect(draws, [next]);
      expect(errors, isEmpty);
    },
  );

  testWidgets('memory eviction is LRU and a retained view survives eviction', (
    t,
  ) async {
    cache.prefetch([page, next]);
    await t.pump(delay);
    final retained = cache.lookup(page)!.clone();
    final victim = cache.lookup(next)!;
    expect(cache.lookup(zoomed, preview: true), same(cache.lookup(page)));
    final load = cache.request(previous);
    await t.pump();
    expect(await load, isNotNull);
    expect(cache.lookup(next), isNull);
    expect(victim.debugDisposed, isTrue);
    expect(cache.lookup(page), isNotNull);
    cache.clear();
    expect(retained.debugDisposed, isFalse);
    retained.dispose();
  });

  testWidgets(
    'clearing in flight releases late frames and suppresses speculative errors',
    (t) async {
      final pending = Completer<ui.Image>();
      cache = PageRasterCache(
        render: (key) async {
          if (key == page) return pending.future;
          throw StateError('unreadable');
        },
        onError: (page, _) => errors.add(page),
      );
      cache.prefetch([next]);
      await t.pump(delay);
      expect(errors, isEmpty);
      final failed = cache.request(next);
      await t.pump();
      expect(await failed, isNull);
      expect(errors, [2]);
      final active = cache.request(page);
      await t.pump();
      cache.clear();
      final late = _image(10);
      pending.complete(late);
      await t.pump();
      expect(await active, isNull);
      expect(late.debugDisposed, isTrue);
      expect(cache.lookup(page), isNull);
    },
  );

  test('DPI and rotation use unrotated width with size and pixel limits', () {
    int width(double w, double aspect, int rotation) => pagePixelWidth(
      width: w,
      naturalAspect: aspect,
      rotation: rotation,
      devicePixelRatio: 2,
    );
    expect(width(600, 1.5, 90), 800);
    expect(width(600, 1.5, 180), 1200);
    expect(width(8000, 2, 0), 2000);
    expect(width(5000, 32, 0), 256);
  });
}
