import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:engine_quirewise/engine_quirewise.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

/// Visible covers share Flutter's image cache. Never retain native PDF handles.
typedef _CoverKey = ({String path, DateTime modified, int size});

Future<Raster> _rasterizeCover(String path) async {
  final source = QuirewiseDocumentSource(
    repairLevel: QuirewiseRepairLevel.rebuildIndex,
  );
  try {
    await source.open(path);
    final info = await source.pageInfo(0);
    final scale = math.min(390 / info.width, 520 / info.height);
    return await source.rasterize(
      RasterRequest(
        page: 0,
        scale: scale,
        outWidth: (info.width * scale).ceil(),
        outHeight: (info.height * scale).ceil(),
      ),
    );
  } finally {
    if (source.isOpen) await source.close();
  }
}

class _CoverProvider extends ImageProvider<_CoverKey> {
  const _CoverProvider(this.path);

  final String path;
  static Future<void> _queue = Future.value();

  @override
  Future<_CoverKey> obtainKey(ImageConfiguration configuration) async {
    final stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) {
      throw FileSystemException('文件不可用', path);
    }
    return (path: path, modified: stat.modified, size: stat.size);
  }

  @override
  ImageStreamCompleter loadImage(_CoverKey key, ImageDecoderCallback decode) {
    // Limit expensive native renders to a single background job.
    final job = _queue.then((_) => compute(_rasterizeCover, key.path));
    _queue = job.then<void>((_) {}, onError: (Object _) {});
    return OneFrameImageStreamCompleter(
      job.then((raster) async {
        final buffer = await ui.ImmutableBuffer.fromUint8List(raster.rgba);
        final descriptor = ui.ImageDescriptor.raw(
          buffer,
          width: raster.width,
          height: raster.height,
          pixelFormat: ui.PixelFormat.rgba8888,
        );
        try {
          final codec = await descriptor.instantiateCodec();
          try {
            return ImageInfo(image: (await codec.getNextFrame()).image);
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
          buffer.dispose();
        }
      }),
    );
  }
}

class HomeCover extends StatelessWidget {
  const HomeCover({
    super.key,
    required this.path,
    required this.colors,
    required this.grid,
  });

  final String path;
  final InkColors colors;
  final bool grid;

  @override
  Widget build(BuildContext context) {
    final fallback = Center(
      child: Icon(
        Icons.description_outlined,
        size: grid ? 42 : 20,
        color: colors.textSecondary,
      ),
    );
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(grid ? 5 : 3),
        color: colors.chrome,
        border: Border.all(color: colors.chromeLine),
        boxShadow: [
          BoxShadow(
            color: const Color(0x19000000),
            offset: const Offset(0, 2),
            blurRadius: grid ? 8 : 4,
          ),
        ],
      ),
      child: Image(
        image: _CoverProvider(path),
        fit: BoxFit.contain,
        excludeFromSemantics: true,
        frameBuilder: (_, child, frame, _) => frame == null
            ? fallback
            : ColoredBox(color: Colors.white, child: child),
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}
