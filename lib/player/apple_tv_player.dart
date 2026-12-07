import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player/video_player.dart' as av;

import '../core/http_transport.dart';

/// Lets the shared playback session use AVPlayer on tvOS.
class AppleTvPlayer extends PlatformPlayer {
  AppleTvPlayer({required super.configuration});

  av.VideoPlayerController? _controller;
  static const _channel = MethodChannel('app.altriayu.jellume/tvos_playback');
  void Function(String)? onDiagnostic;
  void Function(Object? transportError)? onTerminalError;
  Completer<void>? _cancelOpening;

  void cancelOpening() {
    final work = _cancelOpening;
    if (work != null && !work.isCompleted) work.complete();
  }

  bool playbackRequested = true;
  bool _opened = false, _failed = false;
  Future<Map<String, dynamic>?> capabilities() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('capabilities');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> _display(
    String method,
    av.VideoPlayerController controller,
  ) async {
    try {
      await _channel.invokeMethod<void>(method, {
        // ignore: invalid_use_of_visible_for_testing_member
        'playerId': controller.playerId,
      });
    } on MissingPluginException {
      // Playback continues using the current HDMI mode.
    } on PlatformException {
      // Display criteria depend on the active output and tvOS settings.
    }
  }

  Future<Object?> _diagnose(
    av.VideoPlayerController controller,
    String phase,
  ) async {
    final emit = onDiagnostic;
    if (emit == null) return null;
    try {
      // video_player_tvos keys its diagnostic snapshot by the plugin player ID.
      final data = await _channel
          .invokeMethod<Object?>('diagnostics', {
            // ignore: invalid_use_of_visible_for_testing_member
            'playerId': controller.playerId,
          })
          .timeout(const Duration(seconds: 2));
      emit('AVPlayer $phase ${jsonEncode(data)}');
      if (data is Map) {
        for (final key in [
          'itemError',
          'failedToPlayToEnd',
          'playerError',
          'errorLog',
        ]) {
          final chain = data[key];
          if (chain is! List) continue;
          for (final event in chain.whereType<Map>()) {
            final code = event['code'];
            if (code == 401 || code == 403) return ApiException(code as int);
            if (event['domain'] == 'NSURLErrorDomain') {
              if (code == -1001) return TimeoutException('AVPlayer');
              if (const {
                -1003,
                -1004,
                -1005,
                -1006,
                -1009,
                -1200,
                -1201,
                -1202,
                -1203,
                -1204,
                -1205,
                -1206,
              }.contains(code)) {
                return const SocketException('AVPlayer network failure');
              }
            }
          }
        }
      }
    } catch (_) {
      emit('AVPlayer $phase diagnostics unavailable');
    }
    return null;
  }

  double _rate = 1, _volume = 100;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (playable is! Media) throw ArgumentError.value(playable);
    await stop();
    playbackRequested = play;
    final controller = av.VideoPlayerController.networkUrl(
      Uri.parse(playable.uri),
      viewType: av.VideoViewType.platformView,
      // The shared session handles pauses when the app goes into the background.
      videoPlayerOptions: av.VideoPlayerOptions(allowBackgroundPlayback: true),
    );
    _controller = controller;
    controller.addListener(_publish);
    final cancel = _cancelOpening = Completer<void>();
    try {
      await Future.any<void>([
        controller.initialize().timeout(const Duration(seconds: 25)),
        cancel.future.then((_) => throw const Cancelled()),
      ]);
      if (cancel.isCompleted) throw const Cancelled();
      final start = playable.start;
      if (start != null && start > Duration.zero) {
        await controller.seekTo(start);
      }
      await controller.setVolume(_volume / 100);
      await controller.setPlaybackSpeed(_rate);
      await _loadAudioTracks(controller);
      if (play) await controller.play();
      if (controller.value.hasError) throw StateError('AVPlayerItem failed');
      _opened = true;
      unawaited(_display('matchDisplay', controller));
      unawaited(_diagnose(controller, 'ready'));
    } catch (error) {
      final transportError = cancel.isCompleted
          ? null
          : await _diagnose(
              controller,
              error is TimeoutException ? 'open-timeout' : 'open-failed',
            );
      await stop();
      if (cancel.isCompleted) throw const Cancelled();
      if (transportError != null) throw transportError;
      if (error is TimeoutException) rethrow;
      throw const FormatException('视频解码或媒体连接失败，请重试或更换媒体版本');
    } finally {
      _cancelOpening = null;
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
    if (value.hasError) {
      // video_player replaces the entire value with a zero-duration error.
      // Keep the last valid position, dimensions and track selections.
      if (_opened && !_failed) {
        _failed = true;
        final controller = _controller!;
        unawaited(
          _diagnose(controller, 'playback-failed').then((cause) {
            if (identical(controller, _controller)) {
              onTerminalError?.call(cause);
            }
          }),
        );
      }
      return;
    }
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
  }

  @override
  Future<void> play() async {
    playbackRequested = true;
    await _controller?.play();
  }

  @override
  Future<void> pause() async {
    playbackRequested = false;
    await _controller?.pause();
  }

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
              child: av.VideoPlayer(controller, key: ObjectKey(controller)),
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
    _opened = _failed = false;
    state = PlayerState(rate: _rate, volume: _volume);
    await _display('releaseDisplay', controller);
    // If platform creation throws, video_player's private creation completer
    // may never finish. The listener is already detached from this attempt.
    await controller.dispose().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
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
