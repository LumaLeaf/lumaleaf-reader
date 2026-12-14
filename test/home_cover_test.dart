import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:lumaleaf_reader/reader/home_cover.dart';

void main() {
  testWidgets('cover loads first page and falls back for missing files', (
    tester,
  ) async {
    Future<void> check(String path, {required bool exists}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: HomeCover(path: path, colors: InkColors.light, grid: false),
        ),
      );
      final provider = tester.widget<Image>(find.byType(Image)).image;
      final loaded = await tester.runAsync(() async {
        final stream = provider.resolve(ImageConfiguration.empty);
        final result = Completer<bool>();
        final listener = ImageStreamListener(
          (image, _) {
            image.dispose();
            result.complete(true);
          },
          onError: (Object error, StackTrace? stack) {
            if (exists) {
              result.completeError(error, stack);
            } else {
              result.complete(false);
            }
          },
        );
        stream.addListener(listener);
        try {
          return await result.future.timeout(const Duration(seconds: 8));
        } finally {
          stream.removeListener(listener);
        }
      });
      await tester.pumpAndSettle();
      expect(loaded, exists);
      expect(
        find.byIcon(Icons.description_outlined),
        exists ? findsNothing : findsOneWidget,
      );
    }

    await check('missing.pdf', exists: false);
    if (Platform.environment.containsKey('QUIREWISE_DLL')) {
      await check(File('testdata/mixed-sizes.pdf').absolute.path, exists: true);
    }
  });
}
