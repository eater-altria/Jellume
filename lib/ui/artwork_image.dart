import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import '../core/artwork_cache.dart';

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

/// Shares disk bytes across decode sizes, with separate decoded memory entries
/// for accounts and cache generations. Failures stay retryable.
class CachedArtworkImage extends ImageProvider<CachedArtworkKey> {
  final String url, account;
  final ArtworkCache cache;
  final int generation;
  CachedArtworkImage(this.url, {this.account = '', ArtworkCache? cache})
    : cache = cache ?? ArtworkCache.instance,
      generation = (cache ?? ArtworkCache.instance).generation;

  @override
  Future<CachedArtworkKey> obtainKey(ImageConfiguration configuration) async {
    final digest = await cache.keyFor(url, account);
    unawaited(cache.touch(digest));
    return CachedArtworkKey(cache, digest, generation);
  }

  @override
  bool operator ==(Object other) =>
      other is CachedArtworkImage &&
      url == other.url &&
      account == other.account &&
      identical(cache, other.cache) &&
      generation == other.generation;

  @override
  int get hashCode => Object.hash(url, account, cache, generation);

  @override
  ImageStreamCompleter loadImage(
    CachedArtworkKey key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _decode(key, decode),
      scale: 1,
    );
  }

  Future<ui.Codec> _decode(
    CachedArtworkKey key,
    ImageDecoderCallback decode,
  ) async {
    try {
      final bytes = await cache.load(
        url,
        key.digest,
        generation: key.generation,
      );
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        return await decode(buffer);
      } catch (_) {
        await cache.invalidate(key.digest);
        rethrow;
      }
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }
}

@immutable
class CachedArtworkKey {
  final ArtworkCache cache;
  final String digest;
  final int generation;
  const CachedArtworkKey(this.cache, this.digest, this.generation);
  @override
  bool operator ==(Object other) =>
      other is CachedArtworkKey &&
      identical(cache, other.cache) &&
      digest == other.digest &&
      generation == other.generation;
  @override
  int get hashCode => Object.hash(cache, digest, generation);
}
