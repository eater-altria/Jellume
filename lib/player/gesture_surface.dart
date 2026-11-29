import 'dart:async';
import 'dart:math' as math;
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import '../l10n/strings.dart';
import '../core/models.dart';
import '../ui/components.dart';
import 'brightness.dart';
import 'swipe_seek.dart';

class PlaybackGestureSurface extends StatefulWidget {
  final PlaybackBrightness brightness;
  final FutureOr<double> Function() readVolume;
  final Future<void> Function(double) setVolume;
  final Duration Function()? readPosition, readDuration;
  final Future<void> Function(Duration)? seek;
  final double seekSecondsPerScreen;
  final bool seekEnabled;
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
    this.readPosition,
    this.readDuration,
    this.seek,
    this.seekSecondsPerScreen = 120,
    this.seekEnabled = true,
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
  final Size size;
  final double maximum;
  double delta = 0;
  double? start, value;
  bool ended = false;
  _LevelDrag(this.brightness, this.size) : maximum = brightness ? 1 : 100;
}

class _SeekGesture {
  final SwipeSeekDrag preview;
  final Size size;
  late final LiveSeekDispatcher work;
  bool ended = false, notifiedEnd = false;
  _SeekGesture(this.preview, this.size);
}

class _PlaybackGestureSurfaceState extends State<PlaybackGestureSurface>
    with WidgetsBindingObserver {
  _LevelDrag? gesture;
  _SeekGesture? scrubbing;
  final pointers = <int>{};
  bool multiplePointers = false;
  bool topEdgeOrigin = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(PlaybackGestureSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.seekEnabled) cancelSeek();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      cancelSeek();
      cancelLevel();
    }
  }

  bool get canSeek =>
      widget.seekEnabled &&
      widget.seek != null &&
      widget.readPosition != null &&
      widget.readDuration != null;

  void startSeek(Size size) {
    if (!canSeek ||
        multiplePointers ||
        !size.isFinite ||
        size.isEmpty ||
        (scrubbing != null && !scrubbing!.work.closed)) {
      return;
    }
    final duration = widget.readDuration!();
    if (duration <= Duration.zero) return;
    final current = _SeekGesture(
      SwipeSeekDrag(
        position: widget.readPosition!(),
        duration: duration,
        width: size.width,
        sensitivity: widget.seekSecondsPerScreen,
      ),
      size,
    );
    current.work = LiveSeekDispatcher(
      seek: widget.seek!,
      onError: (error) {
        if (!mounted || !identical(scrubbing, current)) return;
        cancelSeek();
        widget.onError(error);
      },
    );
    hide?.cancel();
    setState(() {
      gesture = null;
      scrubbing = current;
    });
    widget.onStart();
  }

  void moveSeek(DragUpdateDetails details, Size size) {
    final current = scrubbing;
    if (current == null || current.ended) return;
    if (!canSeek || size != current.size) {
      cancelSeek();
      return;
    }
    setState(() => current.preview.move(details.primaryDelta ?? 0));
    current.work.update(current.preview.target);
  }

  void notifySeekEnd(_SeekGesture current) {
    if (current.notifiedEnd) return;
    current.notifiedEnd = true;
    widget.onEnd();
  }

  Future<void> endSeek(Size size) async {
    final current = scrubbing;
    if (current == null || current.ended) return;
    if (!canSeek || size != current.size) {
      cancelSeek();
      return;
    }
    current.ended = true;
    await current.work.finish(current.preview.target);
    if (!mounted || !identical(scrubbing, current)) return;
    notifySeekEnd(current);
    hide?.cancel();
    hide = Timer(const Duration(milliseconds: 900), () {
      if (mounted && identical(scrubbing, current)) {
        setState(() => scrubbing = null);
      }
    });
  }

  void cancelSeek() {
    final current = scrubbing;
    if (current == null) return;
    current.work.cancel();
    hide?.cancel();
    setState(() => scrubbing = null);
    notifySeekEnd(current);
  }

  Timer? hide;
  double? pendingVolume;
  bool writingVolume = false;

  Future<void> start(DragStartDetails details, Size size) async {
    if (topEdgeOrigin ||
        multiplePointers ||
        (scrubbing != null && !scrubbing!.work.closed)) {
      return;
    }
    hide?.cancel();
    scrubbing = null;
    final left = details.localPosition.dx < size.width / 2;
    pendingVolume = null;
    final current = _LevelDrag(left, size);
    setState(() => gesture = current);
    widget.onStart();
    try {
      current.start = left
          ? await widget.brightness.read()
          : await widget.readVolume();
      if (!mounted || !identical(gesture, current)) return;
      apply(current);
      if (current.ended) dismissLater();
    } catch (e) {
      failed(current, e);
    }
  }

  void apply(_LevelDrag current) {
    if (current.start == null || current.size.height <= 0) return;
    final value =
        (current.start! - current.delta / current.size.height * current.maximum)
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
      while (mounted && identical(gesture, current) && pendingVolume != null) {
        final value = pendingVolume!;
        pendingVolume = null;
        await widget.setVolume(value);
        final actual = await widget.readVolume();
        if (mounted && identical(gesture, current) && pendingVolume == null) {
          setState(() => current.value = actual.clamp(0.0, 100.0));
        }
      }
    } catch (e) {
      failed(current, e);
    } finally {
      writingVolume = false;
      if (mounted && pendingVolume != null && gesture != null) {
        unawaited(writeVolume(gesture!));
      }
    }
  }

  void failed(_LevelDrag current, Object error) {
    if (!mounted || !identical(gesture, current)) return;
    pendingVolume = null;
    setState(() => gesture = null);
    if (!current.ended) widget.onEnd();
    widget.onError(error);
  }

  void dismissLater() {
    hide?.cancel();
    hide = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => gesture = null);
    });
  }

  void end() {
    if (gesture == null || gesture!.ended) return;
    gesture!.ended = true;
    widget.onEnd();
    dismissLater();
  }

  void cancelLevel() {
    pendingVolume = null;
    final current = gesture;
    if (current == null) return;
    hide?.cancel();
    setState(() => gesture = null);
    if (!current.ended) widget.onEnd();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    scrubbing?.work.cancel();
    hide?.cancel();
    pendingVolume = null;
    super.dispose();
  }

  Widget _seekHint(BuildContext context, SwipeSeekDrag preview) {
    final seconds =
        preview.delta.inMicroseconds / Duration.microsecondsPerSecond;
    final magnitude = seconds.abs();
    final amount = magnitude == magnitude.roundToDouble()
        ? magnitude.toInt().toString()
        : magnitude.toStringAsFixed(1);
    final label = context.tr('{0}{1} 秒', [seconds < 0 ? '-' : '+', amount]);
    return IgnorePointer(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width - 32,
          ),
          child: Glass(
            effect: GlassEffect.playback,
            dark: true,
            radius: 20,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
            child: Semantics(
              liveRegion: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    key: const ValueKey('swipe-seek-delta'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${clockTime(preview.target)} / ${clockTime(preview.duration)}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final current = scrubbing;
      final level = gesture;
      if (level != null && level.size != constraints.biggest) {
        pendingVolume = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(gesture, level)) cancelLevel();
        });
      }
      if (current != null &&
          current.size != constraints.biggest &&
          !current.work.closed) {
        // Stop queued native work during layout; clear the hint after this frame.
        current.work.cancel();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(scrubbing, current)) cancelSeek();
        });
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) {
              if (pointers.isEmpty) {
                // Use the original global pointer location, before drag slop.
                // Keep this decision for the entire gesture, even after the
                // finger crosses into the video or the status bar disappears.
                topEdgeOrigin =
                    event.position.dy <
                    math.max(
                      64.0,
                      MediaQuery.viewPaddingOf(context).top + 32.0,
                    );
              }
              pointers.add(event.pointer);
              if (pointers.length > 1) {
                multiplePointers = true;
                cancelSeek();
                cancelLevel();
              }
            },
            onPointerUp: (event) {
              pointers.remove(event.pointer);
              if (pointers.isEmpty) multiplePointers = false;
            },
            onPointerCancel: (event) {
              pointers.remove(event.pointer);
              cancelSeek();
              cancelLevel();
              if (pointers.isEmpty) multiplePointers = false;
            },
            child: GestureDetector(
              dragStartBehavior: DragStartBehavior.down,
              onHorizontalDragStart: canSeek
                  ? (_) => startSeek(constraints.biggest)
                  : null,
              onHorizontalDragUpdate: canSeek
                  ? (details) => moveSeek(details, constraints.biggest)
                  : null,
              onHorizontalDragEnd: canSeek
                  ? (_) => endSeek(constraints.biggest)
                  : null,
              onHorizontalDragCancel: canSeek ? cancelSeek : null,
              behavior: HitTestBehavior.translucent,
              onTap: widget.onTap,
              onDoubleTap: widget.onDoubleTap,
              onLongPressStart: widget.onLongPressStart,
              onLongPressEnd: widget.onLongPressEnd,
              onLongPressCancel: widget.onLongPressCancel,
              onVerticalDragStart: (details) =>
                  start(details, constraints.biggest),
              onVerticalDragUpdate: (details) {
                final current = gesture;
                if (current == null ||
                    current.ended ||
                    current.size != constraints.biggest) {
                  return;
                }
                current.delta += details.primaryDelta ?? 0;
                apply(current);
              },
              onVerticalDragEnd: (_) => end(),
              onVerticalDragCancel: cancelLevel,
            ),
          ),
          if (scrubbing case final current?)
            _seekHint(context, current.preview),
          if (gesture?.value case final double value)
            IgnorePointer(
              child: Center(
                child: Glass(
                  effect: GlassEffect.playback,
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
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
