import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/mock_source.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

void main() {
  late MockDocumentSource source;

  setUp(() async {
    source = MockDocumentSource(pageCount: 12);
    await source.open(r'test://mock.pdf');
  });

  tearDown(() async {
    await source.close();
  });

  test('打开后给出页数与元数据', () async {
    final info = await source.open(r'test://mock.pdf');
    expect(info.pageCount, 12);
    expect(info.title, isNotNull);
    expect(source.isOpen, isTrue);
  });

  test('页面几何是 A4 且未旋转', () async {
    final page = await source.pageInfo(0);
    expect(page.width, closeTo(595.28, 0.01));
    expect(page.height, closeTo(841.89, 0.01));
    expect(page.rotation, 0);
    expect(page.aspectRatio, closeTo(0.707, 0.001));
  });

  test('光栅尺寸与请求一致，像素是不透明的', () async {
    const req = RasterRequest(page: 3, scale: 1, outWidth: 64, outHeight: 90);
    final raster = await source.rasterize(req);
    expect(raster.width, 64);
    expect(raster.height, 90);
    expect(raster.rgba.length, 64 * 90 * 4);
    for (var i = 3; i < raster.byteLength; i += 4) {
      expect(raster.rgba[i], 255);
    }
  });

  test('同一请求两次输出完全一致（确定性）', () async {
    const req = RasterRequest(page: 1, scale: 1, outWidth: 32, outHeight: 45);
    final a = await source.rasterize(req);
    final b = await source.rasterize(req);
    expect(a.rgba, orderedEquals(b.rgba));
  });

  test('越界页与非法尺寸抛 EngineException', () async {
    expect(
      () => source.pageInfo(99),
      throwsA(
        isA<EngineException>().having(
          (e) => e.code,
          'code',
          EngineErrorCode.argument,
        ),
      ),
    );
    expect(
      () => source.rasterize(
        const RasterRequest(page: 0, scale: 1, outWidth: 0, outHeight: 10),
      ),
      throwsA(isA<EngineException>()),
    );
  });

  test('关闭后不能再取页', () async {
    await source.close();
    expect(source.isOpen, isFalse);
    expect(() => source.pageInfo(0), throwsA(isA<EngineException>()));
  });

  test('Raster 校验长度，防止实现方传错缓冲', () {
    expect(
      () => Raster(width: 2, height: 2, rgba: Uint8List(4)),
      throwsA(isA<AssertionError>()),
    );
  });
}
