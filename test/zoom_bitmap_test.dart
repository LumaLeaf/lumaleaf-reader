import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/reader_controller.dart';
import 'package:lumaleaf_reader/reader/reader_page.dart';

class _DelayedReader extends ReaderController {
  final requests = <int, Completer<ui.Image?>>{};
  @override
  Future<ui.Image?> imageFor(int page, int widthPx, {bool thumbnail = false}) =>
      (requests[widthPx] = Completer<ui.Image?>()).future;
}

ui.Image frame(int width) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, 10);
  picture.dispose();
  return image;
}

void main() {
  testWidgets(
    'zoom retains a valid frame while coalescing and rejecting stale rasters',
    (t) async {
      final reader = _DelayedReader();
      Future<void> render(double width) => t.pumpWidget(
        MaterialApp(
          home: ReaderPage(
            controller: reader,
            index: 0,
            width: width,
            devicePixelRatio: 1,
            colors: InkColors.light,
          ),
        ),
      );
      int displayed() => t.widget<RawImage>(find.byType(RawImage)).image!.width;
      await render(100);
      final first = frame(100);
      reader.requests[100]!.complete(first);
      await t.pump();
      await t.pump();
      first.dispose();
      await render(110);
      await render(120);
      await render(130);
      expect(displayed(), 100);
      expect(reader.requests.keys, [100]);
      await t.pump(const Duration(milliseconds: 100));
      await render(160);
      await t.pump(const Duration(milliseconds: 100));
      final latest = frame(160);
      reader.requests[160]!.complete(latest);
      await t.pump();
      await t.pump();
      expect(displayed(), 160);
      final late = frame(130);
      reader.requests[130]!.complete(late);
      await t.pump();
      await t.pump();
      expect(displayed(), 160);
      await render(200);
      await t.pump(const Duration(milliseconds: 100));
      reader.requests[200]!.complete(null);
      await t.pump();
      await t.pump();
      expect(displayed(), 160);
      await t.pumpWidget(const SizedBox());
      latest.dispose();
      late.dispose();
      reader.dispose();
    },
  );
}
