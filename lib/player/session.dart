import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/subtitles.dart';

class _DecoderFailure extends FormatException {
  const _DecoderFailure() : super('视频解码或媒体连接失败，请重试或更换媒体版本');
}

class PlaybackSession extends ChangeNotifier {
  final AppState app;
  final Server server;
  final MediaItem item;
  final String? requestedSource;
  final bool restart;
  late final Player player;
  late final VideoController video;
  final RequestScope scope = RequestScope();
  final List<StreamSubscription<dynamic>> subscriptions = [];
  Timer? reportTimer;
  Timer? _errorTimer;
  final List<String> diagnostics = [];
  bool closed = false, ready = false, loading = true, transcode = false;
  Object? error;
  Json? source;
  String? playSessionId;
  int? bitrate;
  int _generation = 0;
  Duration lastPosition = Duration.zero;
  bool hasValidPosition = false;
  Future<void> _reportQueue = Future.value();
  Future<void>? _stopJob;
  RequestScope? _subtitleScope;
  int _subtitleGeneration = 0;
  int? selectedServerSubtitle;
  final _subtitleDirectories = <Directory>[];
  final serverSubtitleIndices = <String, int>{};
  PlaybackSession({
    required this.app,
    required this.server,
    required this.item,
    this.requestedSource,
    this.restart = false,
  }) {
    player = Player(
      configuration: PlayerConfiguration(
        title: item.displayTitle,
        bufferSize:
            app.value('playerCacheSizeMB').round().clamp(1, 8192) * 1000000,
      ),
    );
    video = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: app.flag('preferHwDecode'),
      ),
    );
    subscriptions.add(
      player.stream.position.listen((position) {
        if (closed) return;
        if (ready &&
            player.state.duration > Duration.zero &&
            position > Duration.zero) {
          lastPosition = position;
          hasValidPosition = true;
          if (error is _DecoderFailure) error = null;
        }
        notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.playing.listen((_) {
        if (!closed) notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.buffering.listen((_) {
        if (!closed) notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.buffer.listen((_) {
        if (!closed) notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.tracks.listen((_) {
        if (!closed) notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.error.listen((message) {
        if (closed) return;
        // libmpv can emit an error while falling back from a hardware decoder.
        // A log line alone is not evidence that playback has terminated.
        diagnostics.add(
          message
              .replaceAll(RegExp(r'https?://\S+'), '[media]')
              .replaceAll(
                server.token.isEmpty ? '\u0000' : server.token,
                '[credential]',
              ),
        );
        if (diagnostics.length > 20) diagnostics.removeAt(0);
        final position = player.state.position;
        _errorTimer?.cancel();
        _errorTimer = Timer(const Duration(seconds: 2), () {
          if (!closed &&
              !player.state.completed &&
              player.state.position <= position &&
              (!ready || player.state.playing)) {
            error = const _DecoderFailure();
            loading = false;
            notifyListeners();
          }
        });
      }),
    );
  }
  Future<void> open({
    int? maxBitrate,
    String? sourceId,
    Duration? position,
  }) async {
    final generation = ++_generation;
    _subtitleScope?.cancel();
    _subtitleGeneration++;
    selectedServerSubtitle = null;
    serverSubtitleIndices.clear();
    loading = true;
    error = null;
    ready = false;
    notifyListeners();
    final api = app.api(server);
    final selectedId = sourceId ?? requestedSource;
    final max = maxBitrate ?? 1000000000;
    final options = <String, dynamic>{
      'UserId': server.userId,
      'MaxStreamingBitrate': max,
      'IsPlayback': true,
      'EnableDirectPlay': maxBitrate == null,
      'EnableDirectStream': maxBitrate == null,
      'EnableTranscoding': true,
      'MediaSourceId': ?selectedId,
      if (maxBitrate != null) ...{
        'AllowVideoStreamCopy': false,
        'AllowAudioStreamCopy': false,
      },
    };
    try {
      final result = object(
        await api.post(
          '/Items/${Uri.encodeComponent(item.id)}/PlaybackInfo',
          params: server.protocol == 'emby' ? options : const {},
          body: {
            ...options,
            'DeviceProfile': {
              'Name': 'SenPlayer mpv Mobile',
              'MaxStreamingBitrate': max,
              'MaxStaticBitrate': max,
              'DirectPlayProfiles': [
                {
                  'Container': 'mp4,m4v,mkv,avi,mov,wmv,ts,m2ts,webm',
                  'Type': 'Video',
                },
                {'Container': 'mp3,aac,flac,wav,ogg,m4a', 'Type': 'Audio'},
              ],
              'TranscodingProfiles': [
                {
                  'Container': 'ts',
                  'Type': 'Video',
                  'VideoCodec': 'h264',
                  'AudioCodec': 'aac,mp3',
                  'Protocol': 'hls',
                  'Context': 'Streaming',
                  'MaxAudioChannels': '6',
                },
              ],
              'SubtitleProfiles': [
                for (final format in ['srt', 'ass', 'ssa', 'vtt'])
                  {'Format': format, 'Method': 'External'},
              ],
            },
          },
          scope: scope,
        ),
      );
      scope.check();
      if (closed || generation != _generation) return;
      final sources = objects(result['MediaSources']);
      final selected = sources
          .where((s) => selectedId == null || s['Id'] == selectedId)
          .firstOrNull;
      if (selected == null) throw const FormatException('服务器没有返回可用的媒体版本');
      if (maxBitrate != null &&
          (selected['SupportsTranscoding'] != true ||
              string(selected['TranscodingUrl']).isEmpty)) {
        throw const FormatException('服务器无法提供所选码率，请检查转码权限');
      }
      source = selected;
      playSessionId = string(result['PlaySessionId']);
      bitrate = maxBitrate;
      transcode =
          maxBitrate != null ||
          (selected['SupportsDirectPlay'] == false &&
              selected['SupportsDirectStream'] == false &&
              string(selected['TranscodingUrl']).isNotEmpty);
      final direct = string(selected['DirectStreamUrl']);
      final transcoding = string(selected['TranscodingUrl']);
      final mediaUri = transcode
          ? api.resolveMedia(transcoding)
          : direct.isNotEmpty
          ? api.resolveMedia(
              direct,
              authenticate: selected['AddApiKeyToDirectStreamUrl'] != false,
            )
          : api.url('/Videos/${Uri.encodeComponent(item.id)}/stream', {
              'Static': true,
              'MediaSourceId': selected['Id'],
              'PlaySessionId': playSessionId,
              'DeviceId': server.deviceId,
              'api_key': server.token,
            });
      final requiredHeaders = <String, String>{
        for (final entry in object(selected['RequiredHttpHeaders']).entries)
          if (entry.value is String) entry.key: entry.value,
      };
      final resume =
          position ??
          (!restart && app.flag('resumeFromLastPosition')
              ? Duration(
                  microseconds: app.current(server, item).positionTicks ~/ 10,
                )
              : Duration.zero);
      await player.setVolume(100);
      await player.open(
        Media(mediaUri.toString(), httpHeaders: requiredHeaders, start: resume),
        play: true,
      );
      lastPosition = resume;
      if (closed || generation != _generation) {
        if (!closed) await player.stop();
        return;
      }
      ready = true;
      loading = false;
      await applyTrackPreferences();
      if (closed) return;
      queueReport('/Sessions/Playing');
      reportTimer?.cancel();
      reportTimer = Timer.periodic(
        const Duration(seconds: 10),
        (_) => queueReport('/Sessions/Playing/Progress'),
      );
      notifyListeners();
    } catch (e) {
      if (!closed && !scope.cancelled && generation == _generation) {
        error = e;
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> applyTrackPreferences() async {
    if (closed) return;
    final savedAudio = app.preferences.getString(
      'audio/${server.id}/${source?['Id']}',
    );
    final savedSub = app.preferences.getString(
      'subtitle/${server.id}/${source?['Id']}',
    );
    final audio = player.state.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final subs = player.state.tracks.subtitle;
    final preferredAudio = app.text('preferredAudioLanguage');
    final chosenAudio = app.flag('rememberAudioTrack')
        ? audio.where((t) => t.id == savedAudio).firstOrNull
        : null;
    final languageAudio = audio
        .where(
          (t) => '${t.language} ${t.title}'.toLowerCase().contains(
            preferredAudio.toLowerCase(),
          ),
        )
        .firstOrNull;
    if (chosenAudio != null ||
        (preferredAudio != '默认' && languageAudio != null)) {
      await player.setAudioTrack(chosenAudio ?? languageAudio!);
    }
    if (app.flag('rememberSubtitle') && savedSub != null) {
      final external = externalSubtitles
          .where((s) => s.preference == savedSub)
          .firstOrNull;
      if (external != null) {
        // A subtitle failure must not turn otherwise working video into an error.
        try {
          await selectServerSubtitle(external);
        } catch (_) {}
        return;
      }
      final sub = subs.where((t) => t.id == savedSub).firstOrNull;
      if (sub != null) await player.setSubtitleTrack(sub);
    } else if (app.text('preferredSubtitleLanguage') == '关闭') {
      await player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      final preference = app.text('preferredSubtitleLanguage');
      bool matches(SubtitleTrack t) {
        final text = '${t.language} ${t.title}'.toLowerCase();
        if (preference == '简体中文') {
          return RegExp(r'简|简体|简中|chs|hans|sc\b').hasMatch(text);
        }
        if (preference == '繁体中文') {
          return RegExp(r'繁|繁体|繁中|cht|hant|tc\b').hasMatch(text);
        }
        return text.contains(preference.toLowerCase());
      }

      final chosen = preference == '默认'
          ? null
          : subs.where(matches).firstOrNull;
      if (chosen != null) await player.setSubtitleTrack(chosen);
    }
  }

  List<ServerSubtitle> get externalSubtitles => app
      .api(server)
      .externalSubtitles(
        item.id,
        source ?? {},
        rule: app.text('externalSubtitleRule'),
      );

  Future<void> selectSubtitle(SubtitleTrack track) async {
    if (closed || !ready) return;
    _subtitleScope?.cancel();
    final generation = ++_subtitleGeneration;
    await player.setSubtitleTrack(track);
    if (closed || generation != _subtitleGeneration) return;
    selectedServerSubtitle = serverSubtitleIndices[track.id];
    if (app.flag('rememberSubtitle') && !track.data && !track.uri) {
      await app.preferences.setString(
        'subtitle/${server.id}/${source?['Id']}',
        selectedServerSubtitle == null
            ? track.id
            : 'server:$selectedServerSubtitle',
      );
    }
    notifyListeners();
  }

  Future<void> selectServerSubtitle(ServerSubtitle subtitle) async {
    if (closed || !ready) return;
    final cached = subtitle.index == null
        ? null
        : player.state.tracks.subtitle
              .where((t) => serverSubtitleIndices[t.id] == subtitle.index)
              .firstOrNull;
    if (cached != null) return selectSubtitle(cached);
    _subtitleScope?.cancel();
    final work = _subtitleScope = RequestScope();
    final generation = ++_subtitleGeneration;
    final mediaGeneration = _generation;
    bool current() =>
        !closed &&
        generation == _subtitleGeneration &&
        mediaGeneration == _generation &&
        !work.cancelled;
    try {
      final bytes = await app.api(server).subtitleBytes(subtitle.uri, work);
      if (!current()) return;
      if (bytes.isEmpty) throw const FormatException('字幕文件为空');
      // Preserve the server's bytes so mpv can detect BOMs/encodings and ASS
      // styling, just as for a network subtitle. Never store the delivery URL.
      final directory = await Directory.systemTemp.createTemp(
        'jellume-subtitle-',
      );
      if (!current()) {
        await directory.delete(recursive: true);
        return;
      }
      _subtitleDirectories.add(directory);
      final file = File('${directory.path}/subtitle');
      await file.writeAsBytes(bytes, flush: true);
      if (!current()) return;
      final previous = player.state.tracks.subtitle.map((t) => t.id).toSet();
      final title = subtitle.title.isEmpty
          ? 'Subtitle ${subtitle.index ?? ''}'
          : subtitle.title;
      await player.setSubtitleTrack(
        SubtitleTrack.uri(
          file.uri.toString(),
          title: title,
          language: subtitle.language,
        ),
      );
      // media_kit logs a failed mpv sub-add without throwing. Confirm that mpv
      // really added a track before persisting or dismissing the picker.
      for (var attempt = 0; attempt < 30 && current(); attempt++) {
        final added = player.state.tracks.subtitle
            .where((t) => !previous.contains(t.id) && t.title == title)
            .firstOrNull;
        if (added != null) {
          selectedServerSubtitle = subtitle.index;
          if (subtitle.index != null) {
            serverSubtitleIndices[added.id] = subtitle.index!;
          }
          if (app.flag('rememberSubtitle') && subtitle.preference != null) {
            await app.preferences.setString(
              'subtitle/${server.id}/${source?['Id']}',
              subtitle.preference!,
            );
          }
          if (current()) notifyListeners();
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (current()) throw const FormatException('字幕加载失败，请重试');
    } catch (_) {
      if (!current()) return;
      rethrow;
    }
  }

  Json reportBody() => {
    'ItemId': item.id,
    'MediaSourceId': source?['Id'],
    'PlaySessionId': playSessionId,
    'PositionTicks': lastPosition.inMicroseconds * 10,
    'IsPaused': !player.state.playing,
    'CanSeek': true,
    'PlayMethod': transcode ? 'Transcode' : 'DirectPlay',
    'AudioStreamIndex': int.tryParse(player.state.track.audio.id),
    'SubtitleStreamIndex':
        selectedServerSubtitle ?? int.tryParse(player.state.track.subtitle.id),
  };
  void queueReport(String path) {
    if (!ready || closed) return;
    final body = reportBody();
    _reportQueue = _reportQueue.then((_) async {
      try {
        await app.api(server).post(path, body: body);
      } catch (_) {}
    });
  }

  Future<void> seek(Duration position) async {
    if (closed || !ready || player.state.duration <= Duration.zero) return;
    final generation = _generation;
    final bounded = Duration(
      milliseconds: position.inMilliseconds.clamp(
        0,
        player.state.duration.inMilliseconds,
      ),
    );
    await player.seek(bounded);
    if (closed || generation != _generation) return;
    lastPosition = bounded;
    hasValidPosition = true;
  }

  Future<void> stop() => _stopJob ??= _stop();

  Future<void> _stop() async {
    if (closed) return;
    final wasReady = ready;
    final body = reportBody();
    closed = true;
    _subtitleScope?.cancel();
    _subtitleGeneration++;
    _generation++;
    scope.cancel();
    reportTimer?.cancel();
    _errorTimer?.cancel();
    if (hasValidPosition && wasReady) {
      final duration = player.state.duration;
      app.updateUserData(server, item, {
        'PlaybackPositionTicks': lastPosition.inMicroseconds * 10,
        if (duration > Duration.zero)
          'PlayedPercentage':
              lastPosition.inMilliseconds / duration.inMilliseconds * 100,
      });
    }
    for (final s in subscriptions) {
      await s.cancel();
    }
    await player.dispose();
    for (final directory in _subtitleDirectories) {
      try {
        await directory.delete(recursive: true);
      } catch (_) {}
    }
    _subtitleDirectories.clear();
    if ((wasReady && hasValidPosition) || transcode) {
      _reportQueue = _reportQueue.then((_) async {
        if (wasReady && hasValidPosition) {
          try {
            await app.api(server).post('/Sessions/Playing/Stopped', body: body);
          } catch (_) {}
        }
        if (transcode) {
          try {
            await app
                .api(server)
                .request(
                  'DELETE',
                  '/Videos/ActiveEncodings',
                  params: {
                    'DeviceId': server.deviceId,
                    'PlaySessionId': playSessionId,
                  },
                );
          } catch (_) {}
        }
      });
    }
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
