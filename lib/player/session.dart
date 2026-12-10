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
import '../core/tvos_playback.dart';
import '../core/truehd_audio.dart';
import 'apple_tv_player.dart';
import 'cache_speed.dart';
import 'hardware_decoding.dart';
import 'native_subtitle.dart';
import 'player_cache.dart';

class _DecoderFailure extends FormatException {
  const _DecoderFailure() : super('视频解码或媒体连接失败，请重试或更换媒体版本');
}

class PlaybackSession extends ChangeNotifier {
  final ValueNotifier<int> progress = ValueNotifier(0);
  late final CacheSpeedMonitor _cacheSpeedMonitor;
  late final NativeSubtitleVisibility _subtitleVisibility;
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
  TvPlaybackPlan? _tvPlan;
  RequestScope? _tvScope;
  Future<Json?>? _tvCapabilities;
  int? _tvAudioIndex;
  bool _tvReported = false;
  Duration _lastDuration = Duration.zero;
  SubtitleTrack? _tvSubtitle;
  ServerSubtitle? _tvPendingSubtitle;
  String? _tvRequestedSource;
  int? _tvRequestedBitrate;
  Duration lastPosition = Duration.zero;
  bool hasValidPosition = false;
  bool? _remotePaused;
  Future<void> _reportQueue = Future.value();
  Future<void>? _stopJob;
  RequestScope? _subtitleScope;
  int _subtitleGeneration = 0;
  StreamSubscription<PlayerLog>? _audioErrors;
  String? _mobileAudioChoice;
  int? _convertedAudioIndex;
  int _audioChoiceRevision = 0;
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
    AppleTvPlayer Function(PlayerConfiguration)? appleTvPlayerFactory,
  }) : _cacheStorage = cacheStorage ?? PlayerCacheStorage.instance {
    _requestedCacheMB = PlayerCachePolicy.clampMB(
      app.value('playerCacheSizeMB').round(),
    );
    final configuration = PlayerConfiguration(
      title: item.localizedDisplayTitle(strings),
      bufferSize: PlayerCachePolicy.initialBufferBytes(_requestedCacheMB),
    );
    appleTvPlayer = appleTv
        ? (appleTvPlayerFactory?.call(configuration) ??
              AppleTvPlayer(configuration: configuration))
        : null;
    player = Player(
      configuration: configuration,
      platformPlayer: appleTvPlayer,
    );
    if (!appleTv) {
      _video = VideoController(
        player,
        configuration: playbackVideoConfiguration(app),
      );
    }
    _cacheSpeedMonitor = CacheSpeedMonitor.forPlayer(player);
    _subtitleVisibility = NativeSubtitleVisibility.forPlayer(player);
    subscriptions.add(
      player.stream.position.listen((position) {
        if (closed) return;
        if (ready &&
            _remotePaused == null &&
            player.state.duration > Duration.zero &&
            position > Duration.zero) {
          lastPosition = position;
          hasValidPosition = true;
          _lastDuration = player.state.duration;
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
        if (ready) {
          unawaited(applyTrackPreferences().catchError((Object _) {}));
          unawaited(_subtitleVisibility.sync().catchError((Object _) {}));
        }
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
    if (appleTvPlayer != null) {
      return _scheduleTvOpen(
        maxBitrate: maxBitrate,
        sourceId: sourceId,
        position: position,
      );
    }
    return _scheduleMobileOpen(maxBitrate, sourceId, position);
  }

  Future<void> _scheduleMobileOpen(
    int? maxBitrate,
    String? sourceId,
    Duration? position, {
    TrueHdRecovery? audioConversion,
    String? audioChoice,
    bool play = true,
  }) {
    final generation = ++_generation;
    return _opening = _opening.then((_) async {
      if (closed || generation != _generation) return;
      await _open(
        generation,
        maxBitrate,
        sourceId,
        position,
        audioConversion,
        audioChoice,
        play,
      );
    });
  }

  Future<void> _open(
    int generation,
    int? maxBitrate,
    String? sourceId,
    Duration? position,
    TrueHdRecovery? audioConversion,
    String? audioChoice,
    bool play,
  ) async {
    await _audioErrors?.cancel();
    _audioErrors = null;
    _errorTimer?.cancel();
    reportTimer?.cancel();
    _cacheSpeedMonitor.reset();
    final previous = reportBody();
    final started = ready, encoded = transcode;
    _convertedAudioIndex = null;
    _mobileAudioChoice = audioChoice;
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
    final max = maxBitrate ?? 1000000000;
    final options = <String, dynamic>{
      'UserId': server.userId,
      'MaxStreamingBitrate': max,
      'IsPlayback': true,
      'EnableDirectPlay': maxBitrate == null && audioConversion == null,
      'EnableDirectStream': maxBitrate == null,
      'EnableTranscoding': true,
      'MediaSourceId': ?selectedId,
      if (audioConversion != null) ...{
        'AudioStreamIndex': audioConversion.serverIndex,
        'SubtitleStreamIndex': -1,
        'AllowVideoStreamCopy': true,
        'AllowAudioStreamCopy': false,
      },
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
              'Name': 'SenPlayer mpv Mobile',
              'MaxStreamingBitrate': max,
              'MaxStaticBitrate': max,
              'DirectPlayProfiles': audioConversion != null
                  ? []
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
                  'Container': audioConversion?.segmentContainer ?? 'ts',
                  'Type': 'Video',
                  'VideoCodec': audioConversion?.videoCodec ?? 'h264',
                  'AudioCodec': audioConversion == null ? 'aac,mp3' : 'aac',
                  'Protocol': 'hls',
                  'Context': 'Streaming',
                  'MaxAudioChannels': '6',
                },
              ],
              'SubtitleProfiles': mobileSubtitleProfiles(
                directPlay: maxBitrate == null && audioConversion == null,
              ),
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
      if (audioConversion != null) {
        if ((selected['SupportsTranscoding'] != true &&
                selected['SupportsDirectStream'] != true) ||
            string(result['PlaySessionId']).isEmpty ||
            transcoding.isEmpty ||
            !audioConversion.accepts(api.resolveMedia(transcoding))) {
          throw const FormatException('服务器无法仅转换 TrueHD 音轨，请选择其他音轨');
        }
        _convertedAudioIndex = audioConversion.serverIndex;
      }
      transcode =
          audioConversion != null ||
          maxBitrate != null ||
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
      if (!await _configureCache(generation)) return;
      await _subtitleVisibility.prepare();
      if (closed || generation != _generation) return;
      _cacheSpeedMonitor.start();
      // Pin the track before loadfile. If mpv already ended the previous
      // item after the decoder failure, setting aid on that item is too late.
      if (audioChoice != null || audioConversion != null) {
        await player.setAudioTrack(
          AudioTrack(audioChoice ?? 'auto', null, null),
        );
        if (closed || generation != _generation) return;
      }
      if (_usesSourceTracks) {
        _listenForTrueHdFailure(generation);
      }
      await player.open(
        Media(mediaUri.toString(), httpHeaders: requiredHeaders, start: resume),
        play: play,
      );
      lastPosition = resume;
      if (closed || generation != _generation) {
        return;
      }
      ready = true;
      loading = false;
      _audioPending = audioConversion == null;
      _subtitlePending = true;
      await applyTrackPreferences();
      if (closed || generation != _generation) return;
      await _subtitleVisibility.sync();
      if (closed || generation != _generation) return;
      _reportStarted();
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

  void _listenForTrueHdFailure(int generation) {
    _audioErrors = player.stream.log.listen((event) {
      // A corrupt individual packet or a transient audio-device error does
      // not establish that the selected TrueHD decoder failed to initialize.
      if (event.level != 'error' ||
          event.prefix != 'ad' ||
          !event.text.contains(
            "Failed to initialize a decoder for codec 'truehd'",
          )) {
        return;
      }
      unawaited(_recoverTrueHd(generation, _audioChoiceRevision));
    });
  }

  Future<void> _recoverTrueHd(int generation, int revision) async {
    bool current() =>
        !closed &&
        ready &&
        generation == _generation &&
        revision == _audioChoiceRevision;
    try {
      await _opening;
      if (!current()) return;
      final choice = _mobileAudioChoice ?? player.state.track.audio.id;
      final recovery = TrueHdRecovery.forTrack(
        source!,
        choice,
        explicit: _mobileAudioChoice != null && _mobileAudioChoice != 'auto',
      );
      if (recovery == null) return;
      final native = player.platform;
      if (native is NativePlayer &&
          (await native.getProperty('audio-out-params/samplerate'))
              .isNotEmpty) {
        return;
      }
      if (!current()) return;
      _audioChoiceRevision++;
      await _scheduleMobileOpen(
        null,
        string(source!['Id']),
        lastPosition,
        audioChoice: recovery.alternateTrack,
        audioConversion: recovery.alternateTrack == null ? recovery : null,
        play: player.state.playing,
      );
    } catch (failure) {
      if (!closed && generation == _generation) {
        error = failure;
        notifyListeners();
      }
    }
  }

  void _reportStarted() {
    queueReport('/Sessions/Playing');
    reportTimer?.cancel();
    reportTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => queueReport('/Sessions/Playing/Progress'),
    );
  }

  void _tvDiagnostic(String message) {
    if (closed) return;
    diagnostics.add(message);
    if (diagnostics.length > 20) diagnostics.removeAt(0);
    debugPrint('Jellume tvOS: $message');
  }

  Future<void> _scheduleTvOpen({
    int? maxBitrate,
    String? sourceId,
    Duration? position,
    TvPlaybackStage? minimumStage = TvPlaybackStage.direct,
    int? audioIndex,
    Object? terminalCause,
  }) {
    if (closed) return Future.value();
    final generation = ++_generation;
    appleTvPlayer?.cancelOpening();
    _tvScope?.cancel();
    final work = _tvScope = RequestScope();
    final target = sourceId ?? (source?['Id'] as String?) ?? requestedSource;
    _tvRequestedSource = target;
    _tvRequestedBitrate = maxBitrate;
    final sameSource = source != null && target == source?['Id'];
    final known = sameSource
        ? source
        : item.sources
              .where((s) => target == null || s['Id'] == target)
              .firstOrNull;
    final resume =
        position ??
        (sameSource
            ? lastPosition
            : (!restart && app.flag('resumeFromLastPosition')
                  ? Duration(
                      microseconds:
                          app.current(server, item).positionTicks ~/ 10,
                    )
                  : Duration.zero));
    final remembered = app.flag('rememberAudioTrack')
        ? app.preferences.getString('audio/${server.id}/${known?['Id']}')
        : null;
    final selectedAudio =
        audioIndex ??
        (sameSource ? _tvAudioIndex : null) ??
        (remembered?.startsWith('server:') == true
            ? int.tryParse(remembered!.substring(7))
            : null);
    final subtitle = sameSource ? _tvSubtitle : null;
    final subIndex = sameSource ? selectedServerSubtitle : null;
    final pendingSub = sameSource ? _tvPendingSubtitle : null;
    final shouldPlay = source == null || appleTvPlayer!.playbackRequested;
    bool current() => !closed && _generation == generation;
    ready = false;
    loading = true;
    error = null;
    reportTimer?.cancel();
    _subtitleScope?.cancel();
    _subtitleGeneration++;
    notifyListeners();
    return _opening = _opening.then((_) async {
      if (!current()) return;
      try {
        await _retireTvRoute();
        if (!current()) return;
        final capabilities = await (_tvCapabilities ??= appleTvPlayer!
            .capabilities());
        var stage = minimumStage;
        var metadata = known;
        var preferredAudio = selectedAudio;
        var pinned = target;
        while (stage != null && current()) {
          final plan = await negotiateTvPlayback(
            api: app.api(server),
            itemId: item.id,
            scope: work,
            sourceId: pinned,
            knownSource: metadata,
            capabilities: capabilities,
            maxBitrate: maxBitrate,
            preferredAudioIndex: preferredAudio,
            preferredAudioLanguage: app.text('preferredAudioLanguage'),
            minimumStage: stage,
            onDiagnostic: (message) {
              if (current()) _tvDiagnostic(message);
            },
          );
          if (!current()) {
            // A manifest validation request can already have started FFmpeg.
            await _finishReport(
              {'PlaySessionId': plan.playSessionId},
              false,
              plan.requiresEncodingCleanup,
            );
            return;
          }
          _tvPlan = plan;
          source = metadata = plan.source;
          pinned = plan.source['Id'] as String?;
          playSessionId = plan.playSessionId;
          transcode = plan.playMethod == 'Transcode';
          bitrate = maxBitrate;
          _tvAudioIndex = preferredAudio = plan.audioIndex;
          _tvSubtitle = subtitle;
          selectedServerSubtitle = subIndex;
          serverSubtitleIndices.clear();
          lastPosition = resume;
          final tv = appleTvPlayer!;
          tv.onDiagnostic = (message) {
            if (current()) _tvDiagnostic('${plan.stage.name} $message');
          };
          tv.onTerminalError = (cause) {
            if (!current() || !identical(_tvPlan, plan)) return;
            unawaited(
              _scheduleTvOpen(
                sourceId: pinned,
                maxBitrate: maxBitrate,
                position: lastPosition,
                minimumStage: cause == null ? plan.nextStage : null,
                terminalCause: cause,
                audioIndex: _tvAudioIndex,
              ),
            );
          };
          _tvDiagnostic(plan.diagnostic);
          try {
            await _openTvPlayer(plan, resume, shouldPlay, current);
          } catch (failure) {
            await _retireTvRoute();
            if (failure is Cancelled ||
                failure is ApiException ||
                failure is SocketException ||
                failure is TimeoutException) {
              rethrow;
            }
            stage = plan.nextStage;
            continue;
          }
          if (!current()) return;
          ready = true;
          _lastDuration = player.state.duration;
          loading = false;
          _tvReported = true;
          _reportStarted();
          _audioPending = false;
          await _restoreTvSubtitle(subtitle, subIndex, pendingSub, current);
          if (current()) notifyListeners();
          return;
        }
        if (current()) throw terminalCause ?? const _DecoderFailure();
      } catch (e) {
        if (current()) {
          error = e;
          loading = false;
          notifyListeners();
        }
      }
    });
  }

  Future<void> _openTvPlayer(
    TvPlaybackPlan plan,
    Duration resume,
    bool shouldPlay,
    bool Function() current,
  ) async {
    final streams = objects(plan.source['MediaStreams'])
        .where((s) => s['Type'] == 'Audio');
    final directAudio =
        plan.stage == TvPlaybackStage.direct && streams.length > 1
        ? plan.audioIndex
        : null;
    await player.open(
      Media(plan.uri.toString(), start: resume),
      play: shouldPlay && directAudio == null,
    );
    if (directAudio == null || !current()) return;
    var selected = directAudio;
    final key = 'audio/${server.id}/${plan.source['Id']}';
    final saved = app.flag('rememberAudioTrack')
        ? app.preferences.getString(key)
        : null;
    if (saved?.startsWith('av:') == true) {
      // Older releases persisted AV selection ordinals. Only migrate a legacy
      // choice when this direct asset independently identifies its source stream.
      for (final stream in streams.where(tvSupportsNativeAudio)) {
        final index = stream['Index'];
        if (index is int &&
            _directAudioTrack(plan.source, index)?.id == saved) {
          selected = index;
          break;
        }
      }
    }
    final track = _directAudioTrack(plan.source, selected);
    if (track == null) {
      _tvDiagnostic(
        'direct audio selection ambiguous; requesting indexed HLS audio',
      );
      throw const _DecoderFailure();
    }
    await player.setAudioTrack(track);
    if (!current()) return;
    _tvAudioIndex = selected;
    if (saved == track.id) {
      await app.preferences.setString(key, 'server:$selected');
    }
    if (shouldPlay && current()) await player.play();
  }

  Future<void> _restoreTvSubtitle(
    SubtitleTrack? cached,
    int? index,
    ServerSubtitle? pending,
    bool Function() current,
  ) async {
    _subtitlePending = cached == null && pending == null;
    if (_subtitlePending) {
      await applyTrackPreferences();
      return;
    }
    if (pending == null && cached != null) {
      try {
        await player.setSubtitleTrack(cached);
        if (current() && index != null) {
          serverSubtitleIndices[cached.id] = index;
        }
        return;
      } catch (_) {
        if (!current()) return;
      }
    }
    // Rebind by source index if the temporary file was evicted or the first
    // download was still in flight at the time of the decoder failure.
    final replacement = serverSubtitles
        .where(
          (s) => s.index != null
              ? s.index == (pending?.index ?? index)
              : s.uri == pending?.uri,
        )
        .firstOrNull;
    if (replacement != null) {
      try {
        await selectServerSubtitle(replacement);
        return;
      } catch (_) {
        if (!current()) return;
      }
    }
    _tvSubtitle = null;
    _tvPendingSubtitle = null;
    selectedServerSubtitle = null;
    _tvDiagnostic('subtitle restore failed');
  }

  AudioTrack? _directAudioTrack(Json source, int index) {
    final streams = objects(source['MediaStreams'])
        .where((s) => s['Type'] == 'Audio' && s['IsExternal'] != true)
        .toList();
    final sourceStream = streams.where((s) => s['Index'] == index).firstOrNull;
    if (sourceStream == null) return null;
    final native = player.state.tracks.audio.where(
      (t) => t.id.startsWith('av:'),
    );
    final title = string(sourceStream['Title']).trim().toLowerCase();
    if (title.isNotEmpty) {
      final candidates = native.where(
        (t) => t.title?.trim().toLowerCase() == title,
      );
      if (candidates.length == 1 &&
          streams
                  .where(
                    (s) => string(s['Title']).trim().toLowerCase() == title,
                  )
                  .length ==
              1) {
        return candidates.single;
      }
    }
    final language = tvAudioLanguage(sourceStream['Language'] as String?);
    if (language.isEmpty ||
        streams
                .where(
                  (s) => tvAudioLanguage(s['Language'] as String?) == language,
                )
                .length !=
            1) {
      return null;
    }
    final candidates = native.where(
      (t) => tvAudioLanguage(t.language) == language,
    );
    return candidates.length == 1 ? candidates.single : null;
  }

  Future<void> retry() => appleTvPlayer == null
      ? open()
      : open(sourceId: _tvRequestedSource, maxBitrate: _tvRequestedBitrate);

  Future<void> _retireTvRoute() async {
    final plan = _tvPlan;
    if (plan == null) return;
    final body = reportBody();
    final started = _tvReported;
    _tvPlan = null;
    _tvReported = false;
    appleTvPlayer!.onTerminalError = null;
    try {
      await player.stop();
    } finally {
      await _finishReport(body, started, plan.requiresEncodingCleanup);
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
    final pinnedAudio =
        _mobileAudioChoice ??
        (app.flag('rememberAudioTrack') ? savedAudio : null);
    final chosenAudio = audio.where((t) => t.id == pinnedAudio).firstOrNull;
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
        if (chosenAudio != null) _mobileAudioChoice = chosenAudio.id;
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
                      (subtitle) => matchesSubtitleLanguage(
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
      if (sub != null) await _applySubtitleTrack(sub);
    } else if (app.text('preferredSubtitleLanguage') == 'off') {
      _subtitlePending = false;
      await _applySubtitleTrack(SubtitleTrack.no());
    } else {
      _subtitlePending = false;
      final preference = app.text('preferredSubtitleLanguage');
      final chosen = preference == 'auto'
          ? null
          : subs
                .where(
                  (track) =>
                      track.id != 'auto' &&
                      track.id != 'no' &&
                      matchesSubtitleLanguage(
                        _subtitleMatchLabel(track),
                        preference,
                      ),
                )
                .firstOrNull;
      if (chosen != null) await _applySubtitleTrack(chosen);
    }
  }

  String _subtitleMatchLabel(SubtitleTrack track) {
    final embedded = embeddedSubtitleStream(track);
    return [
      track.language,
      track.title,
      embedded?['DisplayTitle'],
      embedded?['DisplayLanguage'],
      embedded?['Title'],
      embedded?['Language'],
    ].whereType<String>().join(' ');
  }

  bool _isKnownNonBitmapTrack(SubtitleTrack track) {
    if (track.id == 'no' || track.uri || track.data) return true;
    if (track.codec != null && track.codec!.trim().isNotEmpty) {
      return !isBitmapSubtitleCodec(track.codec);
    }
    return false;
  }

  Future<void> _applySubtitleTrack(SubtitleTrack track) async {
    if (_isKnownNonBitmapTrack(track)) {
      await _subtitleVisibility.hide();
      if (closed) return;
    }
    await player.setSubtitleTrack(track);
    if (closed) return;
    await _subtitleVisibility.sync();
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

  // HLS commonly contains only the chosen rendition. A Jellyfin stream index
  // identifies the same audio even when AVFoundation renumbers its options.
  List<AudioTrack> get audioTracks {
    if (appleTvPlayer == null && _convertedAudioIndex == null) {
      return player.state.tracks.audio;
    }
    final streams = objects(source?['MediaStreams']).where(
      (s) =>
          s['Type'] == 'Audio' &&
          s['Index'] is int &&
          (appleTvPlayer != null || s['IsExternal'] != true),
    );
    if (streams.isEmpty) return player.state.tracks.audio;
    return [
      if (_convertedAudioIndex != null) AudioTrack.no(),
      for (final stream in streams)
        AudioTrack(
          'server:${stream['Index']}',
          stream['DisplayTitle'] as String? ?? stream['Title'] as String?,
          stream['Language'] as String?,
        ),
    ];
  }

  String get audioTrackId => appleTvPlayer != null && _tvAudioIndex != null
      ? 'server:$_tvAudioIndex'
      : _convertedAudioIndex != null && player.state.track.audio.id != 'no'
      ? 'server:$_convertedAudioIndex'
      : player.state.track.audio.id;

  Future<void> selectAudio(AudioTrack track) async {
    if (!ready || closed) return;
    final key = 'audio/${server.id}/${source?['Id']}';
    var savedId = track.id;
    if (appleTvPlayer == null &&
        _convertedAudioIndex != null &&
        track.id.startsWith('server:')) {
      final index = int.parse(track.id.substring(7));
      if (index == _convertedAudioIndex) {
        if (player.state.track.audio.id == 'no') {
          await player.setAudioTrack(AudioTrack.auto());
          if (!closed) notifyListeners();
        }
        return;
      }
      final embedded = objects(source?['MediaStreams'])
          .where((s) => s['Type'] == 'Audio' && s['IsExternal'] != true)
          .toList();
      final ordinal = embedded.indexWhere((s) => s['Index'] == index);
      if (ordinal < 0) return;
      savedId = '${ordinal + 1}';
      final id = string(source?['Id']);
      final reopening = _scheduleMobileOpen(
        null,
        id,
        lastPosition,
        audioChoice: savedId,
        play: player.state.playing,
      );
      final generation = _generation;
      await reopening;
      if (closed || !ready || generation != _generation) return;
    } else if (appleTvPlayer != null && track.id.startsWith('server:')) {
      final index = int.parse(track.id.substring(7));
      if (_tvAudioIndex != index) {
        final generation = _generation;
        final plan = _tvPlan;
        final stream = objects(source?['MediaStreams'])
            .where((s) => s['Type'] == 'Audio' && s['Index'] == index)
            .firstOrNull;
        final option =
            plan?.stage == TvPlaybackStage.direct &&
                stream != null &&
                tvSupportsNativeAudio(stream)
            ? _directAudioTrack(plan!.source, index)
            : null;
        if (option != null) {
          try {
            await player.setAudioTrack(option);
            if (closed || generation != _generation) return;
            _tvAudioIndex = index;
            queueReport('/Sessions/Playing/Progress');
          } catch (_) {
            if (closed || generation != _generation) return;
          }
        }
        if (_tvAudioIndex != index) {
          await _scheduleTvOpen(maxBitrate: bitrate, audioIndex: index);
        }
      }
      if (closed || !ready || _tvAudioIndex != index) return;
    } else {
      _audioChoiceRevision++;
      _mobileAudioChoice = track.id;
      _audioPending = false;
      await player.setAudioTrack(track);
    }
    if (app.flag('rememberAudioTrack')) {
      await app.preferences.setString(key, savedId);
    }
    if (!closed) notifyListeners();
  }

  Future<void> selectSubtitle(SubtitleTrack track) async {
    if (closed || !ready) return;
    _subtitlePending = false;
    _subtitleScope?.cancel();
    final generation = ++_subtitleGeneration;
    if (_isKnownNonBitmapTrack(track)) {
      await _subtitleVisibility.hide();
      if (closed || generation != _subtitleGeneration) return;
    }
    await player.setSubtitleTrack(track);
    if (closed || generation != _subtitleGeneration) return;
    await _subtitleVisibility.sync();
    if (closed || generation != _subtitleGeneration) return;
    _tvPendingSubtitle = null;
    selectedServerSubtitle = serverSubtitleIndices[track.id];
    if (appleTvPlayer != null) _tvSubtitle = track;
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
    if (appleTvPlayer != null) _tvPendingSubtitle = subtitle;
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
      await _subtitleVisibility.hide();
      if (!current()) return;
      await player.setSubtitleTrack(
        SubtitleTrack.uri(
          file.uri.toString(),
          title: title,
          language: subtitle.language,
        ),
      );
      if (!current()) return;
      await _subtitleVisibility.sync();
      // media_kit logs a failed mpv sub-add without throwing. Confirm that mpv
      // really added a track before persisting or dismissing the picker.
      for (var attempt = 0; attempt < 30 && current(); attempt++) {
        final added = player.state.tracks.subtitle
            .where((t) => !previous.contains(t.id) && t.title == title)
            .firstOrNull;
        if (added != null) {
          selectedServerSubtitle = subtitle.index;
          if (appleTvPlayer != null) _tvSubtitle = added;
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
    } finally {
      if (current()) _tvPendingSubtitle = null;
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
    'PlayMethod':
        _tvPlan?.playMethod ?? (transcode ? 'Transcode' : 'DirectPlay'),
    'AudioStreamIndex': appleTvPlayer == null
        ? (player.state.track.audio.id == 'no'
              ? null
              : _convertedAudioIndex ??
                    _streamIndex('Audio', player.state.track.audio.id))
        : _tvAudioIndex,
    'SubtitleStreamIndex':
        selectedServerSubtitle ??
        (appleTvPlayer == null
            ? _streamIndex('Subtitle', player.state.track.subtitle.id)
            : -1),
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
    appleTvPlayer?.cancelOpening();
    _tvScope?.cancel();
    reportTimer?.cancel();
    _errorTimer?.cancel();
    if (hasValidPosition && (wasReady || appleTvPlayer != null)) {
      final duration = player.state.duration > Duration.zero
          ? player.state.duration
          : _lastDuration;
      app.updateUserData(server, item, {
        'PlaybackPositionTicks': lastPosition.inMicroseconds * 10,
        if (duration > Duration.zero)
          'PlayedPercentage':
              lastPosition.inMilliseconds / duration.inMilliseconds * 100,
      });
    }
    try {
      await _audioErrors?.cancel();
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await _opening;
      await _cacheSpeedMonitor.stop();
      await _subtitleVisibility.stop();
      if (appleTvPlayer != null) await _retireTvRoute();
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
      if (appleTvPlayer == null) await _finishReport(body, wasReady, transcode);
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
