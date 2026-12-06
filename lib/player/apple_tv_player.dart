import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player/video_player.dart' as av;

/// Lets the shared playback session use AVPlayer on tvOS.
class AppleTvPlayer extends PlatformPlayer {
  AppleTvPlayer({required super.configuration});

  av.VideoPlayerController? _controller;
  String? _error;
  double _rate = 1, _volume = 100;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (playable is! Media) throw ArgumentError.value(playable);
    await stop();
    final controller = av.VideoPlayerController.networkUrl(
      Uri.parse(playable.uri),
      // The shared session handles pauses when the app goes into the background.
      videoPlayerOptions: av.VideoPlayerOptions(allowBackgroundPlayback: true),
    );
    _controller = controller;
    controller.addListener(_publish);
    try {
      await controller.initialize().timeout(const Duration(seconds: 25));
      final start = playable.start;
      if (start != null && start > Duration.zero) {
        await controller.seekTo(start);
      }
      await controller.setVolume(_volume / 100);
      await controller.setPlaybackSpeed(_rate);
      await _loadAudioTracks(controller);
      if (play) await controller.play();
    } catch (_) {
      await stop();
      throw const FormatException('视频解码或媒体连接失败，请重试或更换媒体版本');
    }
  }

  Future<void> _loadAudioTracks(av.VideoPlayerController controller) async {
    if (!controller.isAudioTrackSupportAvailable()) return;
    try {
      final native = await controller.getAudioTracks();
      final tracks = [
        for (final track in native)
          AudioTrack('av:${track.id}', track.label, track.language),
      ];
      final selected = native.indexWhere((track) => track.isSelected);
      state = state.copyWith(
        tracks: Tracks(audio: tracks, subtitle: [SubtitleTrack.no()]),
        track: state.track.copyWith(
          audio: selected < 0 ? null : tracks[selected],
        ),
      );
      tracksController.add(state.tracks);
      trackController.add(state.track);
    } on PlatformException {
      // AVPlayer can still play an asset with no selectable audio tracks.
    }
  }

  void _publish() {
    final value = _controller!.value;
    final previous = state;
    final buffered = value.buffered
        .where((range) => range.start <= value.position)
        .lastOrNull;
    state = state.copyWith(
      playing: value.isPlaying,
      completed: value.isCompleted,
      buffering: value.isBuffering,
      position: value.position,
      duration: value.duration,
      buffer: buffered?.end ?? Duration.zero,
      width: value.size.width.round(),
      height: value.size.height.round(),
    );
    if (state.position != previous.position) {
      positionController.add(state.position);
    }
    if (state.playing != previous.playing) playingController.add(state.playing);
    if (state.completed != previous.completed) {
      completedController.add(state.completed);
    }
    if (state.buffering != previous.buffering) {
      bufferingController.add(state.buffering);
    }
    if (state.duration != previous.duration) {
      durationController.add(state.duration);
    }
    if (state.buffer != previous.buffer) bufferController.add(state.buffer);
    if (state.width != previous.width) widthController.add(state.width);
    if (state.height != previous.height) heightController.add(state.height);
    if (value.errorDescription != _error) {
      _error = value.errorDescription;
      if (_error != null) {
        errorController.add('视频解码或媒体连接失败，请重试或更换媒体版本');
      }
    }
  }

  @override
  Future<void> play() async => _controller?.play();

  @override
  Future<void> pause() async => _controller?.pause();

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> seek(Duration duration) async => _controller?.seekTo(duration);

  @override
  Future<void> setRate(double rate) async {
    await _controller?.setPlaybackSpeed(rate);
    _rate = rate;
    state = state.copyWith(rate: rate);
    rateController.add(rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    await _controller?.setVolume(volume / 100);
    _volume = volume;
    state = state.copyWith(volume: volume);
    volumeController.add(volume);
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    final controller = _controller;
    if (controller == null || !track.id.startsWith('av:')) return;
    await controller.selectAudioTrack(track.id.substring(3));
    if (_controller != controller) return;
    state = state.copyWith(track: state.track.copyWith(audio: track));
    trackController.add(state.track);
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    final controller = _controller;
    if (controller == null) return;
    av.ClosedCaptionFile? captions;
    if (track.uri) {
      final file = File.fromUri(Uri.parse(track.id));
      final content = (await file.readAsString()).trimLeft();
      captions = content.startsWith('WEBVTT')
          ? av.WebVTTCaptionFile(content)
          : av.SubRipCaptionFile(content);
      if (captions.captions.isEmpty) throw const FormatException('字幕加载失败，请重试');
    }
    if (_controller != controller) return;
    await controller.setClosedCaptionFile(
      captions == null ? null : Future.value(captions),
    );
    if (_controller != controller) return;
    state = state.copyWith(
      track: state.track.copyWith(subtitle: track),
      tracks: Tracks(
        audio: state.tracks.audio,
        subtitle: [
          SubtitleTrack.no(),
          ...state.tracks.subtitle.where((item) => item.uri && item != track),
          if (track.uri) track,
        ],
      ),
    );
    tracksController.add(state.tracks);
    trackController.add(state.track);
  }

  Widget video(BoxFit fit) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    final size = controller.value.size;
    if (size.isEmpty) return const SizedBox.shrink();
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: FittedBox(
            fit: fit,
            child: SizedBox.fromSize(
              size: size,
              child: av.VideoPlayer(controller),
            ),
          ),
        ),
        Align(
          alignment: const Alignment(0, .75),
          child: ListenableBuilder(
            listenable: controller,
            builder: (_, _) => av.ClosedCaption(
              text: controller.value.caption.text,
              textStyle: const TextStyle(
                fontSize: 46,
                color: Color(0xffffffff),
                shadows: [Shadow(color: Color(0xff000000), blurRadius: 4)],
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Future<void> stop() async {
    final controller = _controller;
    if (controller == null) return;
    _controller = null;
    controller.removeListener(_publish);
    _error = null;
    state = PlayerState(rate: _rate, volume: _volume);
    await controller.dispose();
  }

  @override
  Future<void> dispose() async {
    try {
      await stop();
    } finally {
      await super.dispose();
    }
  }
}
