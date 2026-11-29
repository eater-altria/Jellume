import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// Text layout is independent of the media clock and lane position. Retain a
/// bounded set of native paragraphs instead of shaping every comment on every
/// frame, including comments replayed only to determine lane occupancy.
class DanmakuTextCache {
  static const capacity = 1024;
  final int maxRasterBytes;
  DanmakuTextCache({this.maxRasterBytes = 24 * 1024 * 1024});
  final _entries = <(String, int), TextPainter>{};
  final _images = <(String, int), ui.Image>{};
  double? _fontSize, _opacity;
  double _pixelRatio = 1;
  var _lastFrame = <(String, int)>{}, _frame = <(String, int)>{};
  void beginFrame() {
    final reused = _lastFrame;
    _lastFrame = _frame;
    _frame = reused..clear();
  }

  int _rasterBytes = 0;
  int get rasterBytes => _rasterBytes;
  int get length => _entries.length;
  int _layouts = 0;
  @visibleForTesting
  int get layouts => _layouts;

  void configure({
    required double fontSize,
    required double opacity,
    double pixelRatio = 1,
  }) {
    if (_fontSize == fontSize && _opacity == opacity) {
      if (_pixelRatio != pixelRatio) _clearImages();
    } else {
      clear();
    }
    _fontSize = fontSize;
    _opacity = opacity;
    _pixelRatio = pixelRatio;
  }

  final _widths = <(String, int), double>{};
  double widthOf(String text, int color) {
    final key = (text, color);
    final width = _widths[key];
    if (width != null) return width;
    if (_widths.length >= 50000) _widths.remove(_widths.keys.first);
    return _widths[key] = resolve(text, color).width;
  }

  TextPainter resolve(String text, int color) {
    final key = (text, color);
    final cached = _entries.remove(key);
    if (cached != null) {
      _entries[key] = cached;
      return cached;
    }
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: _fontSize,
          color: Color(0xff000000 | color).withValues(alpha: _opacity!),
          shadows: const [
            Shadow(
              color: Color(0xdd000000),
              blurRadius: 2,
              offset: Offset(1, 1),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    _layouts++;
    if (_entries.length == capacity) {
      _entries.remove(_entries.keys.first)!.dispose();
    }
    _entries[key] = painter;
    return painter;
  }

  /// Cache only visible text, not the entire replay window. Repainting blurred
  /// glyph shadows at every media-clock update is expensive on mobile GPUs.
  /// Long paragraphs fall back to vector text instead of allocating huge textures.
  void paint(
    Canvas canvas,
    String text,
    int color,
    TextPainter painter,
    Offset offset,
  ) {
    const padding = 8.0; // Includes the shadow's blur and its (1, 1) offset.
    final width = ((painter.width + padding * 2) * _pixelRatio).ceil();
    final height = ((painter.height + padding * 2) * _pixelRatio).ceil();
    final bytes = width * height * 4;
    if (width > 4096 || height > 4096 || bytes > maxRasterBytes) {
      painter.paint(canvas, offset);
      return;
    }
    final key = (text, color);
    _frame.add(key);
    var image = _images.remove(key);
    if (image == null) {
      while (_rasterBytes + bytes > maxRasterBytes && _images.isNotEmpty) {
        final oldest = _images.keys.first;
        if (_frame.contains(oldest) || _lastFrame.contains(oldest)) break;
        final stale = _images.remove(oldest)!;
        _rasterBytes -= stale.width * stale.height * 4;
        stale.dispose();
      }
      if (_rasterBytes + bytes > maxRasterBytes) {
        painter.paint(canvas, offset);
        return;
      }
      final recorder = ui.PictureRecorder();
      final recording = Canvas(recorder)..scale(_pixelRatio);
      painter.paint(recording, const Offset(padding, padding));
      final picture = recorder.endRecording();
      try {
        image = picture.toImageSync(width, height);
      } catch (_) {
        painter.paint(canvas, offset);
        return;
      } finally {
        picture.dispose();
      }
      _rasterBytes += bytes;
    }
    _images[key] = image;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(
        offset.dx - padding,
        offset.dy - padding,
        image.width / _pixelRatio,
        image.height / _pixelRatio,
      ),
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  void _clearImages() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _lastFrame.clear();
    _frame.clear();
    _rasterBytes = 0;
  }

  void clear() {
    for (final painter in _entries.values) {
      painter.dispose();
    }
    _entries.clear();
    _widths.clear();
    _clearImages();
  }
}
