import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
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
    expect(info.encrypted, isFalse);
    expect(info.security.printPermission, PrintPermission.allowed);
    expect(source.isOpen, isTrue);
  });

  test('页面几何是 A4 且未旋转', () async {
    final page = await source.pageInfo(0);
    expect(page.width, closeTo(595.28, 0.01));
    expect(page.height, closeTo(841.89, 0.01));
    expect(page.rotation, 0);
    expect(page.userUnit, 1);
    expect(page.hasCropBox, isFalse);
    expect(page.width / page.height, closeTo(0.707, 0.001));
    expect((await source.pageContentFlags(0)).hasText, isTrue);
  });

  test('光栅尺寸由缩放计算，像素是不透明的', () async {
    final raster = await source.rasterize(
      3,
      const RasterRequest(scale: 1, purpose: RasterPurpose.print),
    );
    expect(raster.width, 596);
    expect(raster.height, 842);
    expect(raster.purpose, RasterPurpose.print);
    expect(raster.pixels.length, raster.width * raster.height * 4);
    expect(raster.completeness, RasterCompleteness.complete);
    for (var i = 3; i < raster.byteLength; i += 4) {
      expect(raster.pixels[i], 255);
    }
  });

  test('同一请求两次输出完全一致（确定性）', () async {
    const request = RasterRequest(scale: 0.5);
    final a = await source.rasterize(1, request);
    final b = await source.rasterize(1, request);
    expect(a.pixels, orderedEquals(b.pixels));
    expect(a.pixels, isNot(same(b.pixels)));
  });

  test('区域、取消与像素预算按契约处理', () async {
    await expectLater(
      source.rasterize(
        0,
        const RasterRequest(scale: 1, region: PdfRect(0, 0, 10, 10)),
      ),
      throwsA(
        isA<EngineException>().having(
          (e) => e.code,
          'code',
          EngineErrorCode.unsupported,
        ),
      ),
    );
    await expectLater(
      source.rasterize(0, const RasterRequest(scale: 1, maxPixels: 100)),
      throwsA(
        isA<EngineException>().having(
          (e) => e.code,
          'code',
          EngineErrorCode.limit,
        ),
      ),
    );
    final truncated = await source.rasterize(
      0,
      const RasterRequest(scale: 1, maxPixels: 596 * 10, allowTruncated: true),
    );
    expect(truncated.truncated, isTrue);
    expect((truncated.width, truncated.height), (596, 10));
    expect(truncated.completeness, RasterCompleteness.incomplete);
  });

  test('越界页与非法缩放抛 EngineException', () async {
    await expectLater(
      source.pageInfo(99),
      throwsA(
        isA<EngineException>().having(
          (e) => e.code,
          'code',
          EngineErrorCode.argument,
        ),
      ),
    );
    await expectLater(
      source.rasterize(0, const RasterRequest(scale: 0)),
      throwsA(isA<EngineException>()),
    );
    await expectLater(
      source.rasterize(0, const RasterRequest(scale: double.nan)),
      throwsA(isA<EngineException>()),
    );
  });

  test('搜索只在请求页返回合成文本且遵循命中上限', () async {
    final hits = await source.searchPage(2, 'mock');
    expect(hits, hasLength(24));
    expect(hits.every((hit) => hit.page == 2), isTrue);
    expect(hits.every((hit) => hit.rect.x0 == 72), isTrue);
    expect(await source.searchPage(2, '不存在'), isEmpty);
    expect(await source.searchPage(2, 'mock', maxHits: 3), hasLength(3));
  });

  test('关闭后不能再取页', () async {
    await source.close();
    expect(source.isOpen, isFalse);
    await expectLater(source.pageInfo(0), throwsA(isA<EngineException>()));
  });

  test('DocumentRaster 校验长度，防止实现方传错缓冲', () {
    expect(
      () => DocumentRaster(
        width: 2,
        height: 2,
        pixels: Uint8List(4),
        purpose: RasterPurpose.view,
        truncated: false,
        opsApplied: 0,
        opsSkipped: 0,
        coverage: 0,
        annotationsMissingAppearance: 0,
        widgetsMissingAppearance: 0,
        needsAppearances: false,
      ),
      throwsA(isA<AssertionError>()),
    );
  });
}
