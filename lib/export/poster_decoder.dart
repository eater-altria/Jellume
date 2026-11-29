import 'dart:math' as math;
import 'dart:ui' as ui;

import 'dart:typed_data';

import '../core/api.dart';

Future<ui.Image> decodePoster(Uint8List original, RequestScope scope) async {
  scope.check();
  final buffer = await ui.ImmutableBuffer.fromUint8List(original);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;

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
    final image = (await codec.getNextFrame()).image;
    if (scope.cancelled) image.dispose();
    scope.check();
    return image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}
