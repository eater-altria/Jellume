import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// Decode only the pixels needed to paint the artwork, preserving its aspect
/// ratio. Unlike fitting into a decode bounding box, cover must retain enough
/// pixels in the cropped direction too (e.g. a landscape image on a poster).
class ArtworkImage extends ImageProvider<ArtworkImageKey> {
  final ImageProvider source;
  final int width, height;
  final BoxFit fit;

  const ArtworkImage(
    this.source, {
    required this.width,
    required this.height,
    required this.fit,
  });

  @override
  Future<ArtworkImageKey> obtainKey(ImageConfiguration configuration) => source
      .obtainKey(configuration)
      .then((key) => ArtworkImageKey(key, width, height, fit));

  @override
  bool operator ==(Object other) =>
      other is ArtworkImage &&
      source == other.source &&
      width == other.width &&
      height == other.height &&
      fit == other.fit;

  @override
  int get hashCode => Object.hash(source, width, height, fit);

  @override
  ImageStreamCompleter loadImage(
    ArtworkImageKey key,
    ImageDecoderCallback decode,
  ) {
    final completer = source.loadImage(key.source, (buffer, {getTargetSize}) {
      return decode(
        buffer,
        getTargetSize: (intrinsicWidth, intrinsicHeight) {
          final original = ui.Size(
            intrinsicWidth.toDouble(),
            intrinsicHeight.toDouble(),
          );
          final fitted = applyBoxFit(
            key.fit,
            original,
            ui.Size(key.width.toDouble(), key.height.toDouble()),
          );
          final scale = math.min(
            1.0,
            math.max(
              fitted.destination.width / fitted.source.width,
              fitted.destination.height / fitted.source.height,
            ),
          );
          return ui.TargetImageSize(
            width: math.max(1, (intrinsicWidth * scale).ceil()),
            height: math.max(1, (intrinsicHeight * scale).ceil()),
          );
        },
      );
    });
    completer.addEphemeralErrorListener((error, stack) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return completer;
  }
}

@immutable
class ArtworkImageKey {
  final Object source;
  final int width, height;
  final BoxFit fit;
  const ArtworkImageKey(this.source, this.width, this.height, this.fit);

  @override
  bool operator ==(Object other) =>
      other is ArtworkImageKey &&
      source == other.source &&
      width == other.width &&
      height == other.height &&
      fit == other.fit;

  @override
  int get hashCode => Object.hash(source, width, height, fit);
}
