part of 'player_page.dart';

/// A switch owns one playback intent across automatic decoder retries. Its deadline starts before
/// the item lookup and covers teardown, decoder opening and first motion.
final class _ConnectSwitch {
  _ConnectSwitch(this.bridge, RequestScope? parent)
    : scope = RequestScope.linked([?parent]) {
    claim(bridge.s);
    owner.app.addListener(_accountChanged);
    timer = Timer(const Duration(seconds: 45), () {
      timedOut = true;
      scope.cancel();
    });
  }
  final _PlayerConnect bridge;
  final RequestScope scope;
  late final Timer timer;
  late PlaybackSession owner;
  late int intent;
  ConnectPlaybackCheckpoint? checkpoint;
  bool timedOut = false;
  bool get current =>
      bridge._work == this &&
      bridge.live &&
      bridge.s == owner &&
      owner.playbackIntent == intent;
  void claim(PlaybackSession session) {
    owner = session;
    intent = session.playbackIntent;
  }

  void _accountChanged() {
    if (!sameConnectAccount(bridge.server, owner.app.active)) scope.cancel();
  }

  void saveCheckpoint() {
    check();
    checkpoint = owner.connectCheckpoint;
  }

  void check() {
    if (scope.cancelled) {
      throw ConnectFailure(timedOut ? 'timeout' : 'cancelled');
    }
    if (!current) throw const ConnectFailure('stale');
    bridge._checkRoute(duringSwitch: true);
  }

  Future<void> bounded(Future<void> action) =>
      Future.any([action, scope.whenCancelled.then<void>((_) => check())]);
  void dispose() {
    timer.cancel();
    owner.app.removeListener(_accountChanged);
    scope.cancel();
  }
}

final class _PlayerConnect implements ConnectHandoffPlayer {
  _PlayerConnect(this.page);
  final _PlayerPageState page;
  ConnectBus? bus;
  PlaybackSession get s => page.session!;
  PlaybackQueue get queue => page.queue!;
  @override
  Server get server => page.widget.server;
  @override
  MediaItem get item => page.item;
  @override
  String? get sourceId => s.connectSourceId;

  @override
  Duration get position => s.player.state.position;
  @override
  bool get playing => s.player.state.playing;
  @override
  int get seekRevision => s.seekRevision;
  @override
  bool get handoffSeekable =>
      page._canControlPlayback &&
      sourceId?.isNotEmpty == true &&
      page.drag == null &&
      !page.gestureDragging &&
      !s.player.state.completed &&
      connectSeekable(item, s.source, s.player.state.duration);
  String _instance = '';
  int _generation = -1;
  @override
  String get playbackId => '$_instance-${s.mediaGeneration}';

  final _unbind = <VoidCallback>[];
  final _clock = Stopwatch()..start();
  int _last = -1000;
  Json? _publishedPlayback;
  int? _settingsRevision;
  String _sourceKey = '';
  String? _source;
  void _appChanged() {
    if (!valid || _settingsRevision != s.app.settingsRevision) changed();
  }

  bool _disposed = false, _scheduled = false, _reported = false;
  _ConnectSwitch? _work;
  bool get _switching => _work != null;
  PlaybackSession? _watching;
  Completer<bool>? _start;
  Timer? _stats;
  RequestScope? _image;
  String? _imageId;
  Json? _libraryArt;
  int? _publishedRevision;
  List<Json> _markers = const [];
  final _tracks = ConnectTracks();
  int _audioDelay = 0;
  double _unmuted = 50;
  bool _reading = false;
  bool get valid =>
      !_disposed &&
      page.mounted &&
      !page.exiting &&
      sameConnectAccount(server, page._activeServer) &&
      !s.closed &&
      page.casting == null;
  bool get live => valid && bus?.player == this;
  bool get observing => live && bus!.television && bus!.observing.value;

  void attach(ConnectBus? next) {
    if (_disposed) return;
    if (!identical(next, bus)) {
      _detach();
      bus = next;
      if (next != null) {
        _unbind.add(next.attachPlayer(this));
        if (next.television) {
          _unbind.add(next.bind('playback', _receive));
          _unbind.add(next.bind('queue', _receive));
          next.observing.addListener(_observe);
          next.technical.addListener(_observe);
          page.volume.addListener(changed);
          s.app.addListener(_appChanged);
        }
        scheduleMicrotask(() {
          if (live && bus == next) next.setLocalPlayback(true);
        });
      }
    }
    if (!page.switching && _watching != s) watch();
    changed();
  }

  MediaItem? _localTarget;
  bool _replaceOnRetry = false;
  bool _queueStarted = false;
  bool get _waitingForLocalStart =>
      _localTarget != null && (s.error == null || s.loading);

  void watch({MediaItem? localTarget}) {
    if (_disposed || _watching == s) return;
    _instance = const Uuid().v4();
    _sourceKey = '';
    _generation = -1;
    _watching = s;
    _localTarget = localTarget;
    _replaceOnRetry = false;
    _audioDelay = 0;
    _markers = const [];
    _start = Completer<bool>();
    s.progress.addListener(_tick);
    s.connectChanges.addListener(changed);
    changed();
  }

  void unwatch() {
    _watching?.progress.removeListener(_tick);
    _watching?.connectChanges.removeListener(changed);
    _watching = null;
    if (_start?.isCompleted == false) _start!.complete(false);
    _clearMedia(keepQueue: true);
  }

  final _queueImages = ConnectQueueImages();
  void _clearMedia({bool keepQueue = false}) {
    if (!keepQueue) _queueImages.clear();
    _image?.cancel();
    _image = null;
    _imageId = null;
    _libraryArt = null;
    if (!keepQueue) _publishedRevision = null;
    _publishedPlayback = null;
    _stats?.cancel();
    _stats = null;
    if (bus?.player == this && bus!.television) {
      for (final section in [
        'playback',
        if (!keepQueue) 'queue',
        'technical',
        'artwork',
      ]) {
        bus!.publish(section, null);
      }
    }
  }

  void _detach() {
    _work?.scope.cancel();
    final old = bus;
    if (old == null) return;
    _clearMedia();
    if (old.television) {
      old.observing.removeListener(_observe);
      old.technical.removeListener(_observe);
      page.volume.removeListener(changed);
      s.app.removeListener(_appChanged);
    }
    for (final release in _unbind.reversed) {
      release();
    }
    _unbind.clear();
    bus = null;
    scheduleMicrotask(() {
      if (old.player == null) old.setLocalPlayback(false);
    });
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _report(false);
    unwatch();
    _detach();
    finishConnectQueue(page.queue, started: false);
  }

  void _report(bool success) {
    if (_reported) return;
    _reported = true;
    final callback = page.widget.onConnectStarted;
    if (callback != null) scheduleMicrotask(() => callback(success));
  }

  void _checkStart() {
    // Physical playback has no launch callback. A failed first attempt may
    // still start after a local retry or a queue jump to a different item.
    if (valid && s.connectStarted && !_switching) {
      if (!_queueStarted) {
        _queueStarted = true;
        finishConnectQueue(queue, started: true);
      }
      final target = _localTarget;
      if (target != null) {
        _localTarget = null;
        if (_replaceOnRetry) {
          _replaceOnRetry = false;
          queue.replace(item, sourceId, original: target);
          unawaited(queue.load());
        } else {
          queue.select(item, entry: target, sourceId: sourceId);
        }
      }
    }
    if (_start?.isCompleted != false) return;
    if (!valid ||
        s.error != null ||
        s.externalPlaybackFinished ||
        s.connectStarted ||
        s.player.state.completed) {
      final success = valid && s.connectStarted;
      _start!.complete(success);
      _report(success);
    }
  }

  void _observe() {
    if (!observing) {
      _clearMedia();
      return;
    }
    if (!bus!.technical.value) {
      _stats?.cancel();
      _stats = null;
      bus!.publish('technical', null);
    }
    changed();
  }

  void _tick() {
    if (!_queueStarted ||
        _localTarget != null ||
        _start?.isCompleted == false) {
      _checkStart();
    }
    if (!observing || _switching || !page._canControlPlayback) return;
    final previous = _publishedPlayback;
    final state = s.player.state;
    // mpv can resolve seek() before emitting its new time-pos. A paused
    // clock may emit only once, so do not throttle that correction away.
    final oldPosition = previous?['positionMs'] as int?;
    final movement = oldPosition == null
        ? 0
        : (state.position.inMilliseconds - oldPosition).abs();
    final corrected = !state.playing ? movement > 0 : movement > 3500;
    if (!corrected && _clock.elapsedMilliseconds - _last < 1000) return;
    if (previous == null ||
        previous['playbackId'] != playbackId ||
        previous['durationMs'] != state.duration.inMilliseconds) {
      changed();
      return;
    }
    _last = _clock.elapsedMilliseconds;
    final actions = List<String>.of(previous['actions'] as List<String>);
    if (previous['seekable'] == true) {
      actions.removeWhere(
        (e) =>
            e == 'playback.skipIntro' ||
            e == 'playback.skipOutro' ||
            e == 'playback.nextChapter',
      );
      if (_segment case final active?) {
        actions.add(
          active.kind == SegmentKind.intro
              ? 'playback.skipIntro'
              : 'playback.skipOutro',
        );
      }
      if ((previous['chapters'] as List<Json>).any(
        (e) => e['positionMs'] > position.inMilliseconds,
      )) {
        actions.add('playback.nextChapter');
      }
    }
    _publishedPlayback = {
      ...previous,
      'positionMs': position.inMilliseconds,
      'bufferedMs': state.buffer.inMilliseconds,
      'actions': actions,
    };
    bus!.publish('playback', _publishedPlayback);
  }

  void changed() {
    if (_scheduled || _disposed || _watching == null) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (_disposed || _watching == null) return;
      _checkStart();
      if (!valid) {
        _clearMedia();
        return;
      }
      if (!observing || _switching) return;
      if (_publishedRevision != queue.revision) {
        _publishedRevision = queue.revision;
        bus!.publish('queue', connectQueueState(queue));
      }
      if (_generation != s.mediaGeneration) {
        _clearMedia(keepQueue: true);
        _generation = s.mediaGeneration;
      }
      if (!page._canControlPlayback || _localTarget != null) {
        if (s.error != null) _clearMedia(keepQueue: true);
        return;
      }
      _last = _clock.elapsedMilliseconds;
      final id = playbackId;
      if (_imageId != id) {
        _imageId = id;
        _libraryArt = connectLibraryArt(s.app.api(server), item);
        final work = _image = RequestScope();
        unawaited(_loadImage(work, id));
        s.skipMarkers.then((markers) {
          if (observing && id == playbackId) {
            _markers = markers;
            changed();
          }
        });
      }
      _settingsRevision = s.app.settingsRevision;
      _publishedPlayback = _snapshot();
      bus!.publish('playback', _publishedPlayback);
      if (bus!.technical.value && _stats == null) {
        _stats = Timer.periodic(
          const Duration(seconds: 1),
          (_) => _technical(),
        );
        unawaited(_technical());
      }
    });
  }

  Future<void> _loadImage(RequestScope work, String id) async {
    try {
      final data = await connectArtwork(s.app.api(server), item, work);
      if (data != null && !work.cancelled && observing && playbackId == id) {
        bus!.publish('artwork', {
          'playbackId': id,
          'data': data,
          'mime': 'image/jpeg',
        });
      }
    } catch (_) {
      /* Artwork is optional. */
    }
  }

  Future<void> _technical() async {
    if (_reading ||
        !observing ||
        !bus!.technical.value ||
        !page._canControlPlayback) {
      return;
    }
    _reading = true;
    final id = playbackId;
    bool current() =>
        observing &&
        bus!.technical.value &&
        id == playbackId &&
        page._canControlPlayback;
    try {
      final native = s.player.platform;
      final metrics = native is NativePlayer
          ? (await MpvMetrics.read(
              native.getProperty,
              current: current,
              includeClocks: false,
            )).snapshot()
          : <String, Object>{};
      if (!current()) return;
      bus!.publish(
        'technical',
        connectTechnical(
          id,
          s.source,
          s.audioTrackId,
          s.player.state,
          metrics,
          s.cacheSpeed.value,
          s.connectDecoder,
          string(s.reportBody()['PlayMethod']),
          s.connectCompatibility,
        ),
      );
    } finally {
      _reading = false;
    }
  }

  static const _danmaku = {
    'danmaku.opacity': ('danmakuOpacity', '不透明度', .1, 1.0, .05),
    'danmaku.size': ('danmakuFontSize', '字号', 12.0, 48.0, 1.0),
    'danmaku.area': ('danmakuArea', '显示区域', .25, 1.0, .05),
    'danmaku.offset': ('danmakuOffset', '时间偏移', -600.0, 600.0, .1),
    'danmaku.duration': ('danmakuDuration', '显示时长', 4.0, 20.0, 1.0),
  };
  List<Json> get _settings {
    Json slider(
      String id,
      String label,
      num value,
      num min,
      num max,
      num step,
    ) => {
      'id': id,
      'label': label,
      'value': value,
      'min': min,
      'max': max,
      'step': step,
    };
    return [
      if (_systemVolume)
        slider('system.volume', '系统媒体音量', page.volume.value!, 0, 100, 1),
      if (s.connectTextStyle) ...[
        slider('subtitle.size', '字幕字号', page._subtitleSize, 16, 80, 1),
        slider('subtitle.bottom', '字幕底部间距', page._subtitleBottom, 0, 160, 2),
      ],
      for (final e in _danmaku.entries)
        slider(
          e.key,
          e.value.$2,
          s.app.value(e.value.$1),
          e.value.$3,
          e.value.$4,
          e.value.$5,
        ),
      slider('danmaku.density', '弹幕密度', page._density, .1, 1, .1),
    ];
  }

  SkipSegment? get _segment {
    final ms = position.inMilliseconds;
    return resolveSegments(
      item,
      _markers,
      s.player.state.duration.inMilliseconds,
      intro: skipSeconds(s.app.settings, s.seasonKey, SegmentKind.intro),
      outro: skipSeconds(s.app.settings, s.seasonKey, SegmentKind.outro),
    ).where((e) => e.start <= ms && ms < e.end).firstOrNull;
  }

  List<Json> get _chapters => [
    for (final e in item.chapters.take(256))
      if (e['StartPositionTicks'] case final num ticks
          when ticks.isFinite &&
              ticks >= 0 &&
              ticks <= s.player.state.duration.inMicroseconds * 10)
        {
          'positionMs': ticks ~/ 10000,
          'title': connectLabel(e['Name'], '…', server.token),
        },
  ];
  int? get _nextChapter => _chapters
      .map((e) => e['positionMs'] as int)
      .where((ms) => ms > position.inMilliseconds)
      .firstOrNull;
  bool get _systemVolume =>
      !page._appleTv && page.volume.value != null && page.volume.error == null;
  double get _volume => s.player.state.volume.clamp(0.0, 100.0);

  Json _snapshot() {
    final state = s.player.state;
    final seekable = connectSeekable(item, s.source, state.duration);
    final previous = queue.adjacent(-1) != null,
        next = queue.adjacent(1) != null;
    _tracks.refresh(
      audioTracks: s.audioTracks,
      selectedAudio: s.audioTrackId,
      nativeTracks: state.tracks.subtitle.where(
        (t) => !s.serverSubtitleIndices.containsKey(t.id),
      ),
      selectedNative: s.captions == null ? state.track.subtitle.id : null,
      serverTracks: s.serverSubtitles,
      selectedIndex: s.selectedServerSubtitle,
      onAudio: s.selectAudio,
      onSubtitle: s.selectSubtitle,
      onServer: s.selectServerSubtitle,
      secret: server.token,
      source: s.source,
    );
    if (_sourceKey.isEmpty || _source != sourceId) {
      _source = sourceId;
      _sourceKey = const Uuid().v4();
    }
    final native = s.player.platform is NativePlayer;
    final segment = seekable ? _segment : null;
    final title = connectLabel(item.name, '…', server.token);
    final series = connectLabel(item.seriesName, '', server.token);
    final resolution = playbackSourceFields(
      s.source,
      s.audioTrackId,
    ).tags['resolution'];
    return {
      'playbackId': playbackId,
      'mediaId': queue.entryId(queue.currentEntry),
      'libraryArt': ?_libraryArt,
      'sourceId': _sourceKey,
      'title': title,
      'subtitle': [
        series,
        item.episodeCode,
      ].where((v) => v.isNotEmpty).join(' · '),
      'series': series,
      'season': ?item.seasonNumber,
      'episode': ?item.episodeNumber,
      if (item.year > 0) 'year': item.year,
      'resolution': ?resolution,
      'playing': playing,
      'buffering': state.buffering,
      'completed': state.completed,
      'seekable': seekable,
      'positionMs': position.inMilliseconds,
      'durationMs': state.duration.inMilliseconds,
      'bufferedMs': state.buffer.inMilliseconds,
      'rate': state.rate,
      'rates': playbackRates,
      'audioTracks': List.of(_tracks.audio),
      'audioId': ?_tracks.audioId,
      'subtitleTracks': List.of(_tracks.subtitles),
      'subtitleId': ?_tracks.subtitleId,
      'subtitleDelayMs': s.subtitleDelayMs,
      if (native) 'audioDelayMs': _audioDelay,
      'danmaku': s.app.flag('danmakuEnabled'),
      'volume': _volume,
      'volumeKind': 'player',
      'muted': _volume == 0,
      'hasPrevious': previous,
      'hasNext': next,
      'settings': _settings,
      'chapters': _chapters,
      'menus': [
        if (!page.subtitleLoading) 'subtitleSearch',
        if (s.syncTargets.isNotEmpty) 'subtitleSync',
        'danmakuMatch',
        'more',
      ],
      'actions': [
        for (final action in [
          'setPlaying',
          'rate',
          'stop',
          'volume',
          'mute',
          'setting',
          'danmaku',
          'menu',
          'handoff',
          if (seekable) 'seek',
          if (previous) 'previous',
          if (next) 'next',
          if (_tracks.audio.isNotEmpty && !s.transcode) 'audio',
          if (_tracks.subtitles.isNotEmpty) 'subtitle',
          if (native) 'audioDelay',
          'subtitleDelay',
          if (segment != null)
            segment.kind == SegmentKind.intro ? 'skipIntro' : 'skipOutro',
          if (seekable && _nextChapter != null) 'nextChapter',
        ])
          'playback.$action',
      ],
    };
  }

  final _serial = ConnectPlayerCommands();
  Future<Json> _receive(ConnectCommand command) async {
    command.check();
    if (!live) throw const ConnectFailure('stale');
    _checkRoute();
    if (command.action == 'queue.match') {
      final owner = queue;
      final id = playbackId;
      final selected = item.id == owner.currentEntry.id ? sourceId : null;
      final result = await connectQueueMatch(
        bus!,
        owner,
        command,
        currentSource: selected,
      );
      _checkRoute();
      if (!identical(owner, queue) || id != playbackId) {
        throw const ConnectFailure('stale');
      }
      return result;
    }
    if (command.action == 'queue.page' || command.action == 'queue.thumbnail') {
      if (!command.permissions.contains(ConnectPermission.playbackInfo)) {
        throw const ConnectFailure('forbidden');
      }
      final payload = command.payload;
      if (payload.length != 2) throw const ConnectFailure('invalid');
      final owner = queue;
      owner.checkRevision(payload['revision']);
      if (command.action == 'queue.page') {
        return connectQueuePage(owner, payload['offset']);
      }
      final id = playbackId;
      final result = await _queueImages.read(
        owner,
        owner.resolve(payload['id']),
        command.scope,
      );
      command.check();
      _checkRoute();
      if (id != playbackId) throw const ConnectFailure('stale');
      owner.checkRevision(payload['revision']);
      return result;
    }
    final origin = bus;
    return _serial.run(command, () async {
      if (!identical(origin, bus)) throw const ConnectFailure('stale');
      if (!live) throw const ConnectFailure('stale');
      _checkRoute();
      // A failed decoder cannot accept transport commands, but the user can
      // remove the bad entry or start a different one on the same account.
      final recoverable =
          command.action.startsWith('queue.') && s.error != null && !s.loading;
      if (_switching ||
          _waitingForLocalStart ||
          (!page._canControlPlayback && !recoverable)) {
        throw const ConnectFailure('busy');
      }
      final p = command.payload;
      final action = command.action;
      if (action.startsWith('queue.')) {
        queue.checkRevision(p['revision']);
        if (action == 'queue.play') {
          await _switch(queue.resolve(p['id']), scope: command.scope);
        } else {
          // Keep jumps available for recovery from a failed first entry.
          if (connectQueueAwaitingStart(queue)) {
            throw const ConnectFailure('busy');
          }
          queue.edit(action, p);
          if (action == 'queue.mode') page._setStopAfterEpisode(false);
        }
        changed();
        return {'revision': queue.revision};
      }
      if (p['playbackId'] != playbackId) throw const ConnectFailure('stale');
      final snapshot = _snapshot();
      if (!(snapshot['actions'] as List).contains(action)) {
        throw const ConnectFailure('unsupported');
      }
      bool flag(String key) =>
          p[key] is bool ? p[key] : throw const ConnectFailure('invalid');
      num amount(String key, num min, num max) {
        final v = p[key];
        if (v is! num || !v.isFinite || v < min || v > max) {
          throw const ConnectFailure('invalid');
        }
        return v;
      }

      int integer(String key, int min, int max) {
        final v = amount(key, min, max);
        if (v is! int) throw const ConnectFailure('invalid');
        return v;
      }

      int guardedRevision() {
        if (command.browser ||
            !command.permissions.containsAll({
              ConnectPermission.mediaLaunch,
              ConnectPermission.playbackInfo,
              ConnectPermission.playbackControl,
            })) {
          throw const ConnectFailure('forbidden');
        }
        return integer('expectedSeekRevision', 0, 9007199254740991);
      }

      switch (action) {
        case 'playback.setPlaying':
          final play = flag('playing');
          if (play && s.player.state.completed) {
            await s.seek(Duration.zero);
            command.check();
            if (!live || p['playbackId'] != playbackId) {
              throw const ConnectFailure('stale');
            }
          }
          if (play != playing) {
            await (play ? s.player.play() : s.player.pause());
          }
        case 'playback.seek':
          final target = Duration(
            milliseconds: integer(
              'positionMs',
              0,
              s.player.state.duration.inMilliseconds,
            ),
          );
          if (p.length == 2) {
            await s.seek(target);
          } else {
            if (p.length != 4 ||
                !p.containsKey('expectedSeekRevision') ||
                !p.containsKey('expectedPositionMs')) {
              throw const ConnectFailure('invalid');
            }
            await alignForHandoff(
              expectedPlaybackId: playbackId,
              expectedSeekRevision: guardedRevision(),
              expectedPosition: Duration(
                milliseconds: integer('expectedPositionMs', 0, 31536000000),
              ),
              target: target,
              scope: command.scope,
            );
            return {
              'playbackId': playbackId,
              'seekRevision': seekRevision,
              'positionMs': position.inMilliseconds,
              'seekable': handoffSeekable,
              'playing': playing,
            };
          }
        case 'playback.rate':
          await s.selectRate(amount('rate', .5, 3).toDouble());
        case 'playback.audio':
        case 'playback.subtitle':
          if (action == 'playback.audio' && s.transcode) {
            throw const ConnectFailure('unsupported');
          }
          await _tracks.select(p['id'], isAudio: action == 'playback.audio');
          if (!live || s.error != null) throw const ConnectFailure('failed');
        case 'playback.subtitleDelay':
          await s.adjustSubtitleDelay(
            integer('delayMs', -600000, 600000) - s.subtitleDelayMs,
          );
        case 'playback.audioDelay':
          final value = integer('delayMs', -600000, 600000);
          await (s.player.platform as NativePlayer).setProperty(
            'audio-delay',
            '${value / 1000}',
          );
          if (live && p['playbackId'] == playbackId) _audioDelay = value;
        case 'playback.danmaku':
          await page._danmaku.setEnabled(flag('enabled'));
        case 'playback.volume':
        case 'playback.mute':
          final value = action == 'playback.volume'
              ? amount('volume', 0, 100).toDouble()
              : flag('muted')
              ? 0.0
              : _volume == 0
              ? _unmuted
              : _volume;
          if (value == 0 && _volume > 0) _unmuted = _volume;
          await s.player.setVolume(value);
        case 'playback.setting':
          final id = p['id'];
          final spec = _settings.where((e) => e['id'] == id).firstOrNull;
          if (spec == null) throw const ConnectFailure('unsupported');
          final value = amount('value', spec['min'], spec['max']).toDouble();
          final key = _danmaku[id]?.$1;
          if (id == 'system.volume') {
            await page.volume.set(value);
          } else if (key != null) {
            await s.app.setSetting(key, value);
          } else {
            page._changeDisplay(id, value);
          }
        case 'playback.menu':
          _checkRoute();
          if (!(snapshot['menus'] as List).contains(p['menu'])) {
            throw const ConnectFailure('unsupported');
          }
          switch (p['menu']) {
            case 'subtitleSearch':
              unawaited(page.menus.searchFromPlayer());
            case 'subtitleSync':
              unawaited(page.menus.openTiming(page.context));
            case 'danmakuMatch':
              unawaited(page.danmakuMenu());
            case 'more':
              page.more();
            default:
              throw const ConnectFailure('unsupported');
          }
        case 'playback.next':
        case 'playback.previous':
          await _switch(
            queue.adjacent(action == 'playback.next' ? 1 : -1)!,
            scope: command.scope,
          );
        case 'playback.nextChapter':
          await s.seek(Duration(milliseconds: _nextChapter!));
        case 'playback.skipIntro':
        case 'playback.skipOutro':
          await s.seek(Duration(milliseconds: _segment!.end));
        case 'playback.stop':
          await close();
        case 'playback.handoff':
          if (p.keys.any(
            (key) => !const {
              'playbackId',
              'expectedPositionMs',
              'expectedSeekRevision',
            }.contains(key),
          )) {
            throw const ConnectFailure('invalid');
          }
          if (p.containsKey('expectedSeekRevision')) {
            if (!p.containsKey('expectedPositionMs')) {
              throw const ConnectFailure('invalid');
            }
            if (guardedRevision() != seekRevision) {
              throw const ConnectFailure('conflict');
            }
          }
          if (p.containsKey('expectedPositionMs')) {
            final expected = integer('expectedPositionMs', 0, 31536000000);
            if ((position.inMilliseconds - expected).abs() >
                connectHandoffTolerance.inMilliseconds) {
              throw const ConnectFailure('conflict');
            }
          }
          await pauseForHandoff(playbackId);
        default:
          throw const ConnectFailure('unsupported');
      }
      changed();
      return <String, dynamic>{};
    });
  }

  void _checkRoute({bool duringSwitch = false}) {
    if (!live ||
        bus!.blocked ||
        !page._foreground ||
        page.playbackWindow.shouldPause ||
        (!duringSwitch && !page._canChangeMedia) ||
        page.menuOpen ||
        page._timingSession != null ||
        ModalRoute.of(page.context)?.isCurrent != true) {
      throw const ConnectFailure('busy');
    }
  }

  @override
  Future<void> alignForHandoff({
    required String expectedPlaybackId,
    required int expectedSeekRevision,
    required Duration expectedPosition,
    required Duration target,
    required RequestScope scope,
  }) async {
    void check(int revision) {
      scope.check();
      if (!live || playbackId != expectedPlaybackId) {
        throw const ConnectFailure('stale');
      }
      _checkRoute();
      if (!handoffSeekable || !playing || revision != seekRevision) {
        throw const ConnectFailure('conflict');
      }
    }

    check(expectedSeekRevision);
    if (target.isNegative ||
        target >= s.player.state.duration ||
        (expectedPosition - position).abs() > connectHandoffTolerance) {
      throw const ConnectFailure('conflict');
    }
    final work = RequestScope.linked([scope]);
    try {
      await Future.any([
        s.seek(target, handoff: work),
        work.whenCancelled.then<void>((_) => work.check()),
      ]).timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw const ConnectFailure('timeout'),
      );
      // mpv can acknowledge a seek before its playback clock advances. Do
      // not issue another seek or reopen a decoder if calibration fails.
      for (var i = 0; i < 50; i++) {
        check(expectedSeekRevision + 1);
        if (s.connectStarted &&
            (position - target).abs() <= connectHandoffTolerance) {
          s.confirmHandoffSeek();
          changed();
          return;
        }
        await work.delay(const Duration(milliseconds: 100));
      }
      throw const ConnectFailure('timeout');
    } finally {
      work.cancel();
    }
  }

  @override
  Future<void> pauseForHandoff(String expectedPlaybackId) async {
    if (!live ||
        expectedPlaybackId != playbackId ||
        !page._canControlPlayback) {
      throw const ConnectFailure('stale');
    }
    _checkRoute();
    if (page.drag != null || page.gestureDragging) {
      throw const ConnectFailure('busy');
    }
    await s.pauseAfterHandoff();
    changed();
  }

  @override
  Future<void> enqueue(
    MediaItem item, {
    required String? sourceId,
    required bool next,
    required int revision,
  }) async {
    if (!live ||
        _switching ||
        _waitingForLocalStart ||
        !page._canChangeMedia ||
        connectQueueAwaitingStart(queue)) {
      throw const ConnectFailure('busy');
    }
    _checkRoute();
    queue.insert(item, sourceId: sourceId, next: next, expected: revision);
    changed();
  }

  @override
  Future<void> play(
    MediaItem item, {
    required String? sourceId,
    required Duration? position,
    required bool restart,
    RequestScope? scope,
  }) => _switch(
    item,
    replace: true,
    sourceId: sourceId,
    position: position,
    restart: restart,
    scope: scope,
  );

  Future<void> _switch(
    MediaItem target, {
    bool replace = false,
    String? sourceId,
    Duration? position,
    bool restart = false,
    RequestScope? scope,
    bool restoring = false,
    bool paused = false,
    bool restoreProgress = false,
  }) async {
    _checkRoute();
    if (_switching) throw const ConnectFailure('busy');
    final work = _work = _ConnectSwitch(this, scope);
    final old = s;
    final previous = item;
    final canRestore = page._canControlPlayback && _localTarget == null;
    int? rollbackGeneration;
    try {
      work.check();
      await work.bounded(
        page._switchTo(
          target,
          work: work,
          replace: replace,
          sourceId: sourceId,
          position: position,
          prepareBeforeSwitch:
              canRestore && !restoring && !old.player.state.completed,
          restart:
              restart ||
              (!replace &&
                  target.id == previous.id &&
                  identical(target, queue.currentEntry) &&
                  old.error == null),
          paused: paused,
        ),
      );
      work.check();
      if (item.id != target.id || s == old) {
        throw const ConnectFailure('failed');
      }
      if (!restoring) {
        await work.bounded(
          _start!.future.then((started) {
            if (!started) throw const ConnectFailure('failed');
          }),
        );
        work.check();
        if (!s.connectStarted) throw const ConnectFailure('failed');
        if (replace) {
          queue.replace(item, this.sourceId, original: target);
          unawaited(queue.load());
        } else {
          queue.select(item, sourceId: this.sourceId, entry: target);
        }
      }
      s.commitConnectReport(
        restorePaused: restoring && paused && restoreProgress,
      );
    } catch (e) {
      if (work.current && s != old) {
        s.cancelConnectOpen();
        if (!canRestore && !restoring) {
          _localTarget = target;
          _replaceOnRetry = replace;
        }
        if (!restoring && canRestore) rollbackGeneration = s.mediaGeneration;
      }
      if (e is ConnectFailure) rethrow;
      if (work.scope.cancelled) {
        throw ConnectFailure(work.timedOut ? 'timeout' : 'cancelled');
      }
      throw const ConnectFailure('failed');
    } finally {
      work.dispose();
      if (_work == work) {
        _work = null;
        // A local player can remain valid under its own login checks after
        // an upstream identity change. Release only the local UI lock in
        // that case. No remote operation or rollback may cross identities.
        final keepLocal =
            !_disposed &&
            page.mounted &&
            !page.exiting &&
            identical(s, old) &&
            !old.closed &&
            page._activeServer != null;
        if ((valid || keepLocal) && s == work.owner) {
          page._finishConnectSwitch();
          final checkpoint = work.checkpoint;
          if (valid &&
              checkpoint != null &&
              s.mediaGeneration == rollbackGeneration) {
            // A rollback is local cleanup. It never waits on the cancelled
            // command, and it cannot recursively replace another session.
            unawaited(
              _switch(
                previous,
                replace: true,
                sourceId: checkpoint.source,
                position: checkpoint.position,
                restoring: true,
                paused: checkpoint.paused,
                restoreProgress: checkpoint.ownedProgress,
              ).catchError((Object _) {}),
            );
          }
        }
        changed();
      }
    }
  }

  @override
  Future<void> close() => page.exit();
}
