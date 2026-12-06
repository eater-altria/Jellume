import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/api.dart';
import '../l10n/strings.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/subtitles.dart';
import 'apple_tv_player.dart';
import 'cache_speed.dart';
import 'player_cache.dart';

class _DecoderFailure extends FormatException {
  const _DecoderFailure() : super('视频解码或媒体连接失败，请重试或更换媒体版本');
}

class PlaybackSession extends ChangeNotifier {
  final ValueNotifier<int> progress = ValueNotifier(0);
  late final CacheSpeedMonitor _cacheSpeedMonitor;
  ValueListenable<int> get cacheSpeed => _cacheSpeedMonitor.bytesPerSecond;
  final AppStrings strings;
  final AppState app;
  final Server server;
  final MediaItem item;
  final String? requestedSource;
  final bool restart;
  late final Player player;
  VideoController get video => _video!;
  VideoController? _video;
  late final AppleTvPlayer? appleTvPlayer;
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
  bool? _remotePaused;
  Future<void> _reportQueue = Future.value();
  Future<void>? _stopJob;
  RequestScope? _subtitleScope;
  int _subtitleGeneration = 0;
  bool _audioPending = false, _subtitlePending = false;
  Future<void> _opening = Future.value();
  int? selectedServerSubtitle;
  final _subtitleDirectories = <Directory>[];
  final serverSubtitleIndices = <String, int>{};
  final PlayerCacheStorage _cacheStorage;
  late final int _requestedCacheMB;
  PlayerCacheLease? _cacheLease;
  PlaybackSession({
    required this.app,
    required this.server,
    required this.item,
    this.requestedSource,
    this.restart = false,
    this.strings = AppStrings.source,
    PlayerCacheStorage? cacheStorage,
    bool appleTv = false,
  }) : _cacheStorage = cacheStorage ?? PlayerCacheStorage.instance {
    _requestedCacheMB = PlayerCachePolicy.clampMB(
      app.value('playerCacheSizeMB').round(),
    );
    final configuration = PlayerConfiguration(
      title: item.localizedDisplayTitle(strings),
      bufferSize: PlayerCachePolicy.initialBufferBytes(_requestedCacheMB),
    );
    appleTvPlayer = appleTv
        ? AppleTvPlayer(configuration: configuration)
        : null;
    player = Player(
      configuration: configuration,
      platformPlayer: appleTvPlayer,
    );
    if (!appleTv) {
      _video = VideoController(
        player,
        configuration: VideoControllerConfiguration(
          enableHardwareAcceleration: app.flag('preferHwDecode'),
        ),
      );
    }
    _cacheSpeedMonitor = CacheSpeedMonitor.forPlayer(player);
    subscriptions.add(
      player.stream.position.listen((position) {
        if (closed) return;
        if (ready &&
            _remotePaused == null &&
            player.state.duration > Duration.zero &&
            position > Duration.zero) {
          lastPosition = position;
          hasValidPosition = true;
          if (error is _DecoderFailure) {
            error = null;
            notifyListeners();
          }
        }
        progress.value++;
      }),
    );
    subscriptions.add(
      player.stream.completed.listen((done) {
        if (done) queueReport('/Sessions/Playing/Progress');
      }),
    );
    subscriptions.add(
      player.stream.playing.listen((playing) {
        if (!playing) queueReport('/Sessions/Playing/Progress');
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
        if (!closed) progress.value++;
      }),
    );
    subscriptions.add(
      player.stream.tracks.listen((_) {
        if (closed) return;
        if (ready) unawaited(applyTrackPreferences().catchError((Object _) {}));
        notifyListeners();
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
        if (appleTvPlayer != null) {
          error = const _DecoderFailure();
          loading = false;
          notifyListeners();
          return;
        }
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
  Future<void> open({int? maxBitrate, String? sourceId, Duration? position}) {
    final generation = ++_generation;
    return _opening = _opening.then((_) async {
      if (closed || generation != _generation) return;
      await _open(generation, maxBitrate, sourceId, position);
    });
  }

  Future<void> _open(
    int generation,
    int? maxBitrate,
    String? sourceId,
    Duration? position,
  ) async {
    reportTimer?.cancel();
    _cacheSpeedMonitor.reset();
    final previous = reportBody();
    final started = ready, encoded = transcode;
    transcode = false;
    playSessionId = null;
    _subtitleScope?.cancel();
    _subtitleGeneration++;
    selectedServerSubtitle = null;
    serverSubtitleIndices.clear();
    loading = true;
    error = null;
    ready = false;
    notifyListeners();
    final api = app.api(server);
    final candidate = sourceId ?? requestedSource;
    final selectedId = candidate == null || candidate.isEmpty
        ? null
        : candidate;
    final appleTv = appleTvPlayer != null;
    final max = maxBitrate ?? 1000000000;
    final options = <String, dynamic>{
      'UserId': server.userId,
      'MaxStreamingBitrate': max,
      'IsPlayback': true,
      'EnableDirectPlay': maxBitrate == null,
      'EnableDirectStream': maxBitrate == null && !appleTv,
      'EnableTranscoding': true,
      'MediaSourceId': ?selectedId,
      if (maxBitrate != null) ...{
        'AllowVideoStreamCopy': false,
        'AllowAudioStreamCopy': false,
      },
    };
    try {
      if (started || encoded) {
        try {
          await player.stop();
        } finally {
          await _finishReport(previous, started, encoded);
        }
        if (closed || generation != _generation) return;
      }
      final result = object(
        await api.post(
          '/Items/${Uri.encodeComponent(item.id)}/PlaybackInfo',
          params: server.protocol == 'emby' ? options : const {},
          body: {
            ...options,
            'DeviceProfile': {
              'Name': appleTv ? 'Jellume Apple TV' : 'SenPlayer mpv Mobile',
              'MaxStreamingBitrate': max,
              'MaxStaticBitrate': max,
              'DirectPlayProfiles': appleTv
                  ? [
                      {
                        'Container': 'mp4,m4v,mov',
                        'Type': 'Video',
                        'VideoCodec': 'h264,hevc',
                        'AudioCodec': 'aac,ac3,eac3,alac,mp3',
                      },
                    ]
                  : [
                      {
                        'Container': 'mp4,m4v,mkv,avi,mov,wmv,ts,m2ts,webm',
                        'Type': 'Video',
                      },
                      {
                        'Container': 'mp3,aac,flac,wav,ogg,m4a',
                        'Type': 'Audio',
                      },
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
                for (final format
                    in appleTv ? ['srt', 'vtt'] : ['srt', 'ass', 'ssa', 'vtt'])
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
      final direct = string(selected['DirectStreamUrl']);
      final transcoding = string(selected['TranscodingUrl']);
      final requiredHeaders = <String, String>{
        for (final entry in object(selected['RequiredHttpHeaders']).entries)
          if (entry.value is String) entry.key: entry.value,
      };
      // AVPlayer may reuse HTTP headers for redirects and HLS segments.
      // Use the server's transcode URL when direct play requires custom headers.
      final needsAppleTvTranscode =
          appleTv &&
          (selected['SupportsDirectPlay'] == false ||
              requiredHeaders.isNotEmpty);
      if (needsAppleTvTranscode && transcoding.isEmpty) {
        throw const FormatException('服务器无法提供所选码率，请检查转码权限');
      }
      transcode =
          maxBitrate != null ||
          needsAppleTvTranscode ||
          (selected['SupportsDirectPlay'] == false &&
              selected['SupportsDirectStream'] == false &&
              transcoding.isNotEmpty);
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
      final resume =
          position ??
          (!restart && app.flag('resumeFromLastPosition')
              ? Duration(
                  microseconds: app.current(server, item).positionTicks ~/ 10,
                )
              : Duration.zero);
      await player.setVolume(100);
      if (closed || generation != _generation) return;
      if (!appleTv && !await _configureCache(generation)) return;
      _cacheSpeedMonitor.start();
      await player.open(
        Media(
          mediaUri.toString(),
          httpHeaders: appleTv ? null : requiredHeaders,
          start: resume,
        ),
        play: true,
      );
      lastPosition = resume;
      if (closed || generation != _generation) {
        return;
      }
      ready = true;
      loading = false;
      _audioPending = _subtitlePending = true;
      await applyTrackPreferences();
      if (closed || generation != _generation) return;
      queueReport('/Sessions/Playing');
      reportTimer?.cancel();
      reportTimer = Timer.periodic(
        const Duration(seconds: 10),
        (_) => queueReport('/Sessions/Playing/Progress'),
      );
      notifyListeners();
    } catch (e) {
      if (!closed && !scope.cancelled && generation == _generation) {
        _cacheSpeedMonitor.reset();
        error = e;
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _configureCache(int generation) async {
    final current = _cacheLease;
    final reusable =
        current != null &&
        (!current.plan.onDisk ||
            (current.directory != null && await current.directory!.exists()));
    if (closed || generation != _generation) return false;
    PlayerCacheLease lease;
    if (reusable) {
      lease = current;
    } else {
      final prepared = await _cacheStorage.prepare(
        requestedMB: _requestedCacheMB,
      );
      if (closed || generation != _generation) {
        await prepared.release();
        return false;
      }
      _cacheLease = prepared;
      if (current != null) await current.release();
      lease = prepared;
    }
    await applyPlayerCachePlan(player, lease.plan);
    return !closed && generation == _generation;
  }

  Future<void> applyTrackPreferences() async {
    if (closed || (!_audioPending && !_subtitlePending)) return;
    final generation = _generation;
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
    if (_audioPending && audio.isNotEmpty) {
      _audioPending = false;
      if (chosenAudio != null ||
          (preferredAudio != 'auto' && languageAudio != null)) {
        await player.setAudioTrack(chosenAudio ?? languageAudio!);
      }
    }
    if (!_subtitlePending || generation != _generation || closed) return;
    if (appleTvPlayer != null) {
      _subtitlePending = false;
      final language = app.text('preferredSubtitleLanguage');
      final remembered = app.flag('rememberSubtitle') ? savedSub : null;
      if (remembered == 'no' || language == 'off') return;
      final available = serverSubtitles;
      final selected =
          available
              .where(
                (subtitle) =>
                    subtitle.preference == remembered && remembered != null,
              )
              .firstOrNull ??
          (language == 'auto'
              ? null
              : available
                    .where(
                      (subtitle) => _matchesSubtitleLanguage(
                        '${subtitle.language} ${subtitle.title}',
                        language,
                      ),
                    )
                    .firstOrNull);
      if (selected != null) {
        try {
          await selectServerSubtitle(selected);
        } catch (_) {
          // A failed subtitle load leaves the video available.
        }
      }
      return;
    }
    if (savedSub?.startsWith('server:') != true &&
        savedSub != 'no' &&
        app.text('preferredSubtitleLanguage') != 'off' &&
        !subs.any((s) => s.id != 'auto' && s.id != 'no')) {
      return;
    }
    if (app.flag('rememberSubtitle') && savedSub != null) {
      final delivered = serverSubtitles
          .where((s) => s.preference == savedSub)
          .firstOrNull;
      if (delivered != null) {
        _subtitlePending = false;
        // A subtitle failure must not turn otherwise working video into an error.
        try {
          await selectServerSubtitle(delivered);
        } catch (_) {}
        return;
      }
      // Older builds saved downloaded copies of embedded streams as server:N.
      final rememberedIndex = savedSub.startsWith('server:')
          ? int.tryParse(savedSub.substring(7))
          : null;
      final sub = subs
          .where(
            (t) =>
                t.id == savedSub ||
                (rememberedIndex != null &&
                    embeddedSubtitleStream(t)?['Index'] == rememberedIndex),
          )
          .firstOrNull;
      if (rememberedIndex != null && sub == null) return;
      _subtitlePending = false;
      if (sub != null) await player.setSubtitleTrack(sub);
    } else if (app.text('preferredSubtitleLanguage') == 'off') {
      _subtitlePending = false;
      await player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      _subtitlePending = false;
      final preference = app.text('preferredSubtitleLanguage');
      final chosen = preference == 'auto'
          ? null
          : subs
                .where(
                  (track) => _matchesSubtitleLanguage(
                    '${track.language} ${track.title}',
                    preference,
                  ),
                )
                .firstOrNull;
      if (chosen != null) await player.setSubtitleTrack(chosen);
    }
  }

  bool _matchesSubtitleLanguage(String label, String preference) {
    final text = label.toLowerCase();
    return switch (preference) {
      'zh-Hans' => RegExp(r'简|简体|简中|chs|hans|sc\b').hasMatch(text),
      'zh-Hant' => RegExp(r'繁|繁体|繁中|cht|hant|tc\b').hasMatch(text),
      _ => text.contains(preference.toLowerCase()),
    };
  }

  // A remux or transcode may omit tracks that exist in the original file.
  bool get _usesSourceTracks =>
      appleTvPlayer == null &&
      !transcode &&
      source?['SupportsDirectPlay'] != false;

  Json? embeddedSubtitleStream(SubtitleTrack track) {
    if (!_usesSourceTracks ||
        track.data ||
        track.uri ||
        serverSubtitleIndices.containsKey(track.id)) {
      return null;
    }
    final stream = _sourceStream('Subtitle', track.id);
    return stream?['IsExternal'] == false ? stream : null;
  }

  List<ServerSubtitle> get serverSubtitles => app
      .api(server)
      .serverSubtitles(
        item.id,
        source ?? {},
        rule: app.text('externalSubtitleRule'),
        includeEmbedded: !_usesSourceTracks,
        supportedFormats: appleTvPlayer != null ? const {'srt', 'vtt'} : null,
      );

  Future<void> selectSubtitle(SubtitleTrack track) async {
    if (closed || !ready) return;
    _subtitlePending = false;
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
    _subtitlePending = false;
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

  Json? _sourceStream(String type, String trackId) {
    final ordinal = int.tryParse(trackId);
    if (ordinal == null || ordinal < 1) return null;
    final streams = objects(source?['MediaStreams'])
        .where((s) => s['Type'] == type && s['IsExternal'] != true);
    return streams.elementAtOrNull(ordinal - 1);
  }

  int? _streamIndex(String type, String trackId) {
    final index = _sourceStream(type, trackId)?['Index'];
    return index is int ? index : null;
  }

  Json reportBody() => {
    'ItemId': item.id,
    'MediaSourceId': source?['Id'],
    'PlaySessionId': playSessionId,
    'PositionTicks': lastPosition.inMicroseconds * 10,
    'IsPaused': _remotePaused ?? !player.state.playing,
    'CanSeek': true,
    'PlayMethod': transcode ? 'Transcode' : 'DirectPlay',
    'AudioStreamIndex': _streamIndex('Audio', player.state.track.audio.id),
    'SubtitleStreamIndex':
        selectedServerSubtitle ??
        _streamIndex('Subtitle', player.state.track.subtitle.id),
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

  void recordRemotePosition(Duration position, {required bool paused}) {
    if (closed || !ready || position.isNegative) return;
    final duration = player.state.duration;
    if (duration > Duration.zero &&
        position > duration + const Duration(seconds: 2)) {
      return;
    }
    _remotePaused = paused;
    lastPosition = duration > Duration.zero && position > duration
        ? duration
        : position;
    hasValidPosition = true;
  }

  void releaseCastPosition() => _remotePaused = null;

  Future<void> returnFromCast() async {
    if (_remotePaused == null || closed) return;
    _remotePaused = true;
    try {
      await seek(lastPosition);
    } finally {
      releaseCastPosition();
    }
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
    queueReport('/Sessions/Playing/Progress');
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
    try {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await _opening;
      await _cacheSpeedMonitor.stop();
      await player.dispose();
    } finally {
      for (final directory in _subtitleDirectories) {
        try {
          await directory.delete(recursive: true);
        } on FileSystemException {
          // The temporary subtitle directory may already have been evicted.
        }
      }
      _subtitleDirectories.clear();
      final cacheLease = _cacheLease;
      _cacheLease = null;
      if (cacheLease != null) {
        await cacheLease.release();
      }
      await _finishReport(body, wasReady, transcode);
    }
  }

  Future<void> _finishReport(Json body, bool started, bool encoded) {
    final api = app.api(server);
    return _reportQueue = _reportQueue.then((_) async {
      if (started) {
        try {
          await api.post('/Sessions/Playing/Stopped', body: body);
        } catch (_) {}
      }
      if (encoded && string(body['PlaySessionId']).isNotEmpty) {
        try {
          await api.request(
            'DELETE',
            '/Videos/ActiveEncodings',
            params: {
              'DeviceId': server.deviceId,
              'PlaySessionId': body['PlaySessionId'],
            },
          );
        } catch (_) {}
      }
    });
  }

  @override
  void dispose() {
    stop();
    progress.dispose();
    _cacheSpeedMonitor.dispose();
    super.dispose();
  }
}
