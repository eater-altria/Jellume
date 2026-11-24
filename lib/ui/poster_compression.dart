import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import '../core/api.dart';

/// The server's resize/quality query is only a bandwidth hint. Every received
/// image is resized and JPEG-encoded locally before it is used in an export.
class CompressedPoster {
  final Uint8List bytes;
  final int width, height;
  const CompressedPoster(this.bytes, this.width, this.height);
}

Future<CompressedPoster> compressPoster(
  Uint8List original,
  RequestScope scope,
) async {
  scope.check();
  final buffer = await ui.ImmutableBuffer.fromUint8List(original);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    // Preserve aspect ratio, never upscale, and also bound pathological tall
    // images. Ordinary 2:3 posters become at most 720 x 1080.
    final scale = math.min(
      1.0,
      math.min(720 / descriptor.width, 2160 / descriptor.height),
    );
    final width = math.max(1, (descriptor.width * scale).floor());
    final height = math.max(1, (descriptor.height * scale).floor());
    codec = await descriptor.instantiateCodec(
      targetWidth: width,
      targetHeight: height,
    );
    image = (await codec.getNextFrame()).image;
    scope.check();
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (data == null) throw const FormatException('海报下载失败');
    scope.check();
    final bytes = await compute(_jpeg, (
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      image.width,
      image.height,
    ));
    scope.check();
    return CompressedPoster(bytes, image.width, image.height);
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

Uint8List _jpeg((Uint8List, int, int) input) {
  final (rgba, width, height) = input;
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
    backgroundColor: const img.ConstColorRgb8(36, 51, 66),
  );
  // No source EXIF, location, URL or other metadata is copied.
  return img.encodeJpg(image, quality: 90, chroma: img.JpegChroma.yuv420);
}
