import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'tv_mode.dart';

/// Adds glass optics within the rounded clip of the existing artwork.
class MediaArtworkFrame extends StatefulWidget {
  final double radius;
  final Widget child;

  const MediaArtworkFrame({
    super.key,
    required this.radius,
    required this.child,
  });

  static ui.FragmentProgram? _program;

  static Future<void> initialize() async {
    if (_program != null || !ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _program = await ui.FragmentProgram.fromAsset(
        'shaders/media_card_glass.frag',
      );
    } catch (error) {
      debugPrint('Media card glass shader unavailable: ${error.runtimeType}');
    }
  }

  @override
  State<MediaArtworkFrame> createState() => _MediaArtworkFrameState();
}

class _MediaArtworkFrameState extends State<MediaArtworkFrame> {
  ui.FragmentShader? _shader;
  ui.ImageFilter? _filter;
  ({double pixelRatio, double radius})? _filterSize;

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) return widget.child;
    final program = MediaArtworkFrame._program;
    var artwork = widget.child;
    if (program != null &&
        Theme.of(context).platform != TargetPlatform.android) {
      final size = (
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
        radius: widget.radius,
      );
      if (_filterSize != size) {
        _filterSize = size;
        final shader = _shader ??= program.fragmentShader();
        shader
          ..setFloat(2, size.pixelRatio)
          ..setFloat(3, size.radius);
        _filter = ui.ImageFilter.shader(
          shader,
          filterQuality: ui.FilterQuality.low,
        );
      }
      // Sample only this tile. Paint the full bounds for contained artwork
      // whose own draw rect may occupy only part of the tile.
      artwork = ImageFiltered(
        imageFilter: _filter!,
        child: ColoredBox(color: const Color(0x01000000), child: artwork),
      );
    }
    if (TvMode.isTelevision(context)) return artwork;
    return CustomPaint(
      foregroundPainter: _GlassRim(widget.radius),
      child: artwork,
    );
  }
}

class _GlassRim extends CustomPainter {
  final double radius;
  const _GlassRim(this.radius);

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final edge = RRect.fromRectAndRadius(
      bounds.deflate(.6),
      Radius.circular(radius - .6),
    );
    canvas.drawRRect(
      edge.deflate(1.4),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..shader = const LinearGradient(
          colors: [Color(0x00101827), Color(0xb0000814), Color(0x987b9eb5)],
          stops: [0, .56, 1],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(bounds),
    );
    canvas.drawRRect(
      edge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = const LinearGradient(
          colors: [Color(0xe6f0fbff), Color(0x4583a1b7), Color(0xaec7e7fc)],
          stops: [0, .49, 1],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(covariant _GlassRim oldDelegate) =>
      radius != oldDelegate.radius;
}
