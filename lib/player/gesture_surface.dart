import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../ui/components.dart';
import 'brightness.dart';

class PlaybackGestureSurface extends StatefulWidget {
  final PlaybackBrightness brightness;
  final double Function() readVolume;
  final Future<void> Function(double) setVolume;
  final double maxVolume;
  final VoidCallback onTap, onDoubleTap, onStart, onEnd;
  final GestureLongPressStartCallback onLongPressStart;
  final GestureLongPressEndCallback onLongPressEnd;
  final VoidCallback onLongPressCancel;
  final void Function(Object) onError;
  const PlaybackGestureSurface({
    super.key,
    required this.brightness,
    required this.readVolume,
    required this.setVolume,
    required this.maxVolume,
    required this.onTap,
    required this.onDoubleTap,
    required this.onStart,
    required this.onEnd,
    required this.onLongPressStart,
    required this.onLongPressEnd,
    required this.onLongPressCancel,
    required this.onError,
  });
  @override
  State<PlaybackGestureSurface> createState() => _PlaybackGestureSurfaceState();
}

class _LevelDrag {
  final bool brightness;
  final double height, maximum;
  double delta = 0;
  double? start, value;
  bool ended = false;
  _LevelDrag(this.brightness, this.height, this.maximum);
}

class _PlaybackGestureSurfaceState extends State<PlaybackGestureSurface> {
  _LevelDrag? gesture;
  Timer? hide;
  double? pendingVolume;
  bool writingVolume = false;

  Future<void> start(DragStartDetails details, Size size) async {
    hide?.cancel();
    final left = details.localPosition.dx < size.width / 2;
    final current = _LevelDrag(left, size.height, left ? 1 : widget.maxVolume);
    setState(() => gesture = current);
    widget.onStart();
    try {
      current.start = left
          ? await widget.brightness.read()
          : widget.readVolume();
      if (!mounted || !identical(gesture, current)) return;
      apply(current);
      if (current.ended) dismissLater();
    } catch (e) {
      failed(current, e);
    }
  }

  void apply(_LevelDrag current) {
    if (current.start == null || current.height <= 0) return;
    final value =
        (current.start! - current.delta / current.height * current.maximum)
            .clamp(current.brightness ? .05 : 0.0, current.maximum);
    setState(() => current.value = value);
    if (current.delta == 0) return;
    if (current.brightness) {
      widget.brightness.set(value).catchError((Object e) => failed(current, e));
    } else {
      pendingVolume = value;
      writeVolume(current);
    }
  }

  Future<void> writeVolume(_LevelDrag current) async {
    if (writingVolume) return;
    writingVolume = true;
    try {
      while (mounted && pendingVolume != null) {
        final value = pendingVolume!;
        pendingVolume = null;
        await widget.setVolume(value);
      }
    } catch (e) {
      failed(current, e);
    } finally {
      writingVolume = false;
    }
  }

  void failed(_LevelDrag current, Object error) {
    if (!mounted || !identical(gesture, current)) return;
    setState(() => gesture = null);
    widget.onEnd();
    widget.onError(error);
  }

  void dismissLater() {
    hide?.cancel();
    hide = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => gesture = null);
    });
  }

  void end() {
    gesture?.ended = true;
    widget.onEnd();
    dismissLater();
  }

  @override
  void dispose() {
    hide?.cancel();
    pendingVolume = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: widget.onTap,
          onDoubleTap: widget.onDoubleTap,
          onLongPressStart: widget.onLongPressStart,
          onLongPressEnd: widget.onLongPressEnd,
          onLongPressCancel: widget.onLongPressCancel,
          onVerticalDragStart: (details) => start(details, constraints.biggest),
          onVerticalDragUpdate: (details) {
            final current = gesture;
            if (current == null) return;
            current.delta += details.primaryDelta ?? 0;
            apply(current);
          },
          onVerticalDragEnd: (_) => end(),
          onVerticalDragCancel: () {
            setState(() => gesture = null);
            end();
          },
        ),
        if (gesture?.value case final double value)
          IgnorePointer(
            child: Center(
              child: Glass(
                dark: true,
                radius: 20,
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 16,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      gesture!.brightness
                          ? CupertinoIcons.sun_max_fill
                          : CupertinoIcons.speaker_2_fill,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '${gesture!.brightness ? context.tr('亮度') : context.tr('音量')} ${(gesture!.brightness ? value * 100 : value).round()}%',
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
