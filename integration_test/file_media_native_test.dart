import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/scrape_store.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/hardware_decoding.dart';
import 'package:jellume/player/mpv_metrics.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit, NativePlayer;
import 'package:shared_preferences/shared_preferences.dart';

// tool/file_media_fixture/run.sh up, --dart-define=FILE_TEST_HOST=127.0.0.1
// Android needs adb reverse for both tcp:5268 and tcp:5445.
const _host = String.fromEnvironment('FILE_TEST_HOST');
const _folder = '影片 中文';
const _film = '$_folder/Film.2024.mp4';
const _srt = '$_folder/Film.2024.zh.srt';
const _series = '剧集/Example/Season 01';
// HIGH_BITRATE=1 tool/file_media_fixture/run.sh up
const _stress = bool.fromEnvironment('FILE_NATIVE_STRESS');
const _bandwidth = 'bandwidth/Pattern.2026.mp4';

class _Metadata {
  final entered = Completer<void>();
  final release = Completer<void>();
  final paths = <String>[];
  bool safeRequest = true;

  Future<http.Response> respond(http.Request request) async {
    final path = request.url.path;
    // The mock can run during a guarded WidgetTester.pump in another zone.
    // Record violations here and assert on the driver side of that boundary.
    if (request.url.host != 'api.themoviedb.org' ||
        request.headers['Authorization'] != 'Bearer fixture-token' ||
        request.url.queryParameters.values.join().contains('fixture-pass')) {
      safeRequest = false;
      throw TestFailure('Unexpected metadata destination or headers');
    }
    paths.add(path);
    // Hold the first lookup until the live runner has a durable pause.
    if (path == '/3/search/movie' && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    const movie = {
      'id': 101,
      'title': 'Film',
      'release_date': '2024-01-01',
      'overview': 'Fixture movie',
      'runtime': 1,
    };
    const series = {
      'id': 201,
      'name': 'Example',
      'first_air_date': '2024-01-01',
      'overview': 'Fixture series',
    };
    final Json data = switch (path) {
      '/3/configuration' => {
        'images': {
          'secure_base_url': 'https://image.tmdb.org/t/p/',
          'poster_sizes': ['w500'],
        },
      },
      '/3/search/movie' => {
        'page': 1,
        'total_pages': 1,
        'results': [movie],
      },
      '/3/search/tv' => {
        'page': 1,
        'total_pages': 1,
        'results': [series],
      },
      '/3/movie/101' => movie,
      '/3/movie/102' => {...movie, 'id': 102, 'title': 'Corrected Film'},
      _ when _stress && RegExp(r'^/3/movie/3[0-3]\d\d$').hasMatch(path) => {
        ...movie,
        'id': int.parse(path.split('/').last),
        'title': 'Film ${path.split('/').last}',
      },
      '/3/tv/201' => series,
      '/3/tv/201/season/1' => {
        'id': 301,
        'season_number': 1,
        'name': 'Season 1',
        'overview': 'Fixture season',
        'episodes': [
          for (final n in [1, 2])
            {
              'id': 400 + n,
              'show_id': 201,
              'season_number': 1,
              'episode_number': n,
              'name': 'Episode $n',
              'overview': 'Fixture episode',
              'runtime': 1,
            },
        ],
      },
      _ => throw TestFailure('Unexpected metadata route $path'),
    };
    return http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

Future<void> _wait(
  WidgetTester tester,
  String step,
  bool Function() check, {
  int seconds = 30,
}) async {
  final clock = Stopwatch()..start();
  while (!check()) {
    if (clock.elapsed.inSeconds >= seconds) fail('Timed out waiting for $step');
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<Map<String, String>> _snapshot(
  FileSystemProvider provider,
  RequestScope scope,
) async {
  final contents = <String, String>{};
  for (final dir in [_folder, _series]) {
    final files = await provider.listDirectory(dir, scope);
    for (final file in files.where((f) => !f.isDirectory)) {
      contents[file.path] =
          (await sha256.bind(provider.openRead(file, scope)).single).toString();
    }
  }
  expect(
    contents.keys,
    unorderedEquals([
      _film,
      _srt,
      '$_series/Example.S01E01.mp4',
      '$_series/Example.S01E02.mp4',
    ]),
  );
  return contents;
}

class _Playback {
  _Playback(this.tester, this.app, this.tv, this.samples);
  final WidgetTester tester;
  final AppState app;
  final bool tv;
  final List<Json> samples;
  Finder get route => find.byType(PlayerPage);
  dynamic get page => tester.state(route);
  PlaybackSession get session => page.session as PlaybackSession;
  int get position => session.player.state.position.inMilliseconds;

  Future<void> wait(String label, bool Function() condition) =>
      _wait(tester, label, () {
        if (route.evaluate().isEmpty || page.session == null) return false;
        if (session.error != null) {
          fail('$label failed with ${session.error.runtimeType}');
        }
        return condition();
      });

  Future<void> open(
    Server server,
    MediaItem item, {
    required bool resume,
    String path = _film,
  }) async {
    final launch = Stopwatch()..start();
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push<void>(
        MaterialPageRoute(
          builder: (_) => PlayerPage(
            server: server,
            item: item,
            sourceId: string(item.sources.single['Id']),
          ),
        ),
      ),
    );
    await wait('player session', () => true);
    final s = session;
    int? renderedMs;
    if (!isAppleTv && s.tvSurface == null) {
      unawaited(
        s.video.waitUntilFirstFrameRendered.then((_) {
          renderedMs = launch.elapsedMilliseconds;
        }),
      );
    }
    await wait(
      'player ready',
      () => session.ready && session.player.state.duration.inSeconds >= 59,
    );
    expect(s.transcode, isFalse);
    expect(s.server.id, server.id);
    expect(s.item.id, item.id);
    expect(s.source?['Path'], path);
    expect(s.source?['SupportsDirectPlay'], isTrue);
    expect(app.files.playing, isTrue);
    final state = s.player;
    final nativeSurface = isAppleTv || s.tvSurface?.attached == true;
    if (!nativeSurface && s.tvSurface != null) {
      unawaited(
        s.video.waitUntilFirstFrameRendered.then((_) {
          renderedMs = launch.elapsedMilliseconds;
        }),
      );
    }
    // AVPlayer and direct MediaCodec do not present via a Flutter texture.
    // Record their output/clock signal separately from the texture callback.
    if (!nativeSurface) {
      await wait('first rendered texture', () => renderedMs != null);
    }
    final (width, height) = path == _bandwidth ? (1920, 1080) : (640, 360);
    await wait('${width}x$height video output', () {
      final video = state.state;
      return (video.width ?? video.videoParams.dw) == width &&
          (video.height ?? video.videoParams.dh) == height &&
          video.playing &&
          !video.buffering &&
          s.hasValidPosition;
    });
    final outputMs = launch.elapsedMilliseconds;
    final start = position;
    final expected = item.positionTicks ~/ 10000;
    if (resume) {
      expect(expected, greaterThan(10000));
      expect(start, inInclusiveRange(expected - 2200, expected + 6500));
    } else {
      expect(item.positionTicks, 0);
      expect(start, lessThan(10000));
    }
    var stalls = 0;
    var last = start;
    final watch = Stopwatch()..start();
    await wait('stable video clock', () {
      if (state.state.buffering) stalls++;
      expect(position, greaterThanOrEqualTo(last - 250));
      last = position;
      return position >= start + 1200 && !state.state.buffering;
    });
    final sample = <String, dynamic>{
      'protocol': server.protocol,
      'width': width,
      'matched': item.data['FileDirect'] != true,
      'resume': resume,
      'output': isAppleTv
          ? 'apple-native'
          : nativeSurface
          ? 'mediacodec-surface'
          : 'texture',
      if (!nativeSurface) 'first_rendered_ms': renderedMs,
      'video_and_clock_ms': outputMs,
      'position_ms': start,
      'advance_ms': last - start,
      'wall_ms': watch.elapsedMilliseconds,
      'buffering_samples': stalls,
    };
    samples.add(sample);
    debugPrint('FILE_MEDIA_NATIVE ${jsonEncode(sample)}');
  }

  // Observe playback itself. Streaming Range throughput on its own cannot
  // reveal a stalled decoder, a stopped clock or a lost player surface.
  Future<Json> observe(int seconds) async {
    final player = session.player;
    Future<MpvMetrics?> counters() async {
      if (player.platform case final NativePlayer backend) {
        final readings = <String, String>{};
        for (final name in MpvMetrics.counters.keys) {
          try {
            readings[name] = await backend.getProperty(name);
          } catch (_) {
            // Native outputs may not expose per-frame statistics.
          }
        }
        return MpvMetrics.parse(readings);
      }
      return null;
    }

    final initialCounters = await counters();
    final start = position;
    final wall = Stopwatch()..start();
    final stalled = Stopwatch();
    var buffers = 0;
    var last = start;
    var changed = 0;
    var longest = 0;
    var peak = ProcessInfo.currentRss;
    final events = player.stream.buffering.distinct().listen((waiting) {
      if (waiting) {
        buffers++;
        stalled.start();
      } else {
        stalled.stop();
      }
    });
    try {
      while (wall.elapsed.inSeconds < seconds) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(session.error, isNull);
        expect(player.state.completed, isFalse);
        expect(position, greaterThanOrEqualTo(last - 250));
        final now = wall.elapsedMilliseconds;
        if (now - changed > longest) longest = now - changed;
        if (position > last) changed = now;
        last = position;
        final rss = ProcessInfo.currentRss;
        if (rss > peak) peak = rss;
        if (now - changed > 10000) fail('Playback clock stopped');
      }
    } finally {
      await events.cancel();
      wall.stop();
      stalled.stop();
    }
    final elapsed = wall.elapsedMilliseconds;
    final frameDeltas = (await counters())?.deltas(initialCounters);
    expect(last - start, greaterThan(elapsed * .90));
    return {
      if (frameDeltas != null && frameDeltas.isNotEmpty)
        'frame_counters': frameDeltas,
      'wall_ms': elapsed,
      'advance_ms': last - start,
      'buffer_events': buffers,
      'buffer_ms': stalled.elapsedMilliseconds,
      'max_clock_gap_ms': longest,
      'peak_rss_bytes': peak,
    };
  }

  Future<void> sustained(
    Server server,
    RequestScope scope,
    _Metadata meta,
  ) async {
    final files = app.files;
    await app.select(server);
    await tester.pump();
    final video = await files.provider(server).stat(_bandwidth, scope);
    expect(video.size, greaterThan(800000000));
    final item = await files.registerVideo(server, video, scope);
    await open(server, item, resume: false, path: _bandwidth);
    final sample = samples.last;
    sample['bytes'] = video.size;
    sample['alone'] = await observe(25);
    final requests = meta.paths.length;
    final job = await files.enqueue(
      server,
      'load',
      const ScrapeOptions(
        kind: MediaKind.movie,
        posters: false,
        backdrops: false,
      ),
    );
    sample['scraping'] = await observe(120);
    final running = files.task(job.id)!;
    expect(running.total, 400);
    expect(running.status, ScrapeStatus.scraping);
    expect(running.success, greaterThan(0));
    expect(running.failed + running.pending + running.directoryErrors, 0);
    sample['concurrent_success'] = running.success;
    sample['concurrent_metadata_requests'] = meta.paths.length - requests;
    final seeks = <int>[];
    for (var i = 0; i < 30; i++) {
      final target = 7 + (i * 83 % 151);
      final clock = Stopwatch()..start();
      await seekTo(target);
      await wait(
        'playback clock after seek',
        () =>
            position >= target * 1000 &&
            session.player.state.playing &&
            !session.player.state.buffering,
      );
      seeks.add(clock.elapsedMilliseconds);
    }
    sample['seeks_ms'] = seeks;
    sample['after_seeks'] = await observe(6);
    await leave();
    await _wait(
      tester,
      'concurrent scan completion',
      () => files.task(job.id)!.terminal,
      seconds: 90,
    );
    final finished = files.task(job.id)!;
    expect(finished.success, 400);
    expect(finished.status, ScrapeStatus.completed);
    sample['metadata_requests'] = meta.paths.length - requests;
    debugPrint('FILE_MEDIA_STRESS ${jsonEncode(sample)}');
  }

  Future<void> seekTo(int seconds) async {
    await session.seek(Duration(seconds: seconds));
    await near(seconds * 1000);
  }

  Future<void> near(int target) => wait(
    'seek to $target ms',
    () => (position - target).abs() < 1400 && !session.player.state.buffering,
  );

  // mpv can update its clock before the paused video has actually changed.
  // Keep only the digest of each synthetic decoded frame in memory.
  Future<Digest> _frame({Digest? previous}) async {
    for (var attempt = 0; attempt < 30; attempt++) {
      final bytes = await session.player
          .screenshot(format: null)
          .timeout(const Duration(seconds: 5));
      if (bytes != null && bytes.isNotEmpty) {
        final digest = sha256.convert(bytes);
        if (digest != previous) return digest;
      }
      await tester.pump(const Duration(milliseconds: 60));
    }
    final diagnostics = <String, String>{};
    if (session.player.platform case final NativePlayer backend) {
      for (final key in [
        'current-vo',
        'vo',
        'gpu-context',
        'hwdec-current',
        'video-out-params/w',
        'video-frame-info/picture-type',
        'frame-drop-count',
      ]) {
        try {
          diagnostics[key] = await backend.getProperty(key);
        } catch (_) {}
      }
    }
    throw TestFailure(
      'No ${previous == null ? "initial" : "changed"} decoded frame after live seek $diagnostics',
    );
  }

  Future<void> exercise(RequestScope scope) async {
    final s = session;
    final track = s.serverSubtitles.singleWhere(
      (sub) => sub.title == 'Film.2024.zh.srt',
    );
    expect(track.isExternal, isTrue);
    expect(track.language, 'zh');
    expect(
      utf8.decode(await s.readSubtitle(track, scope)),
      contains('中文字幕测试 01'),
    );
    await s.selectServerSubtitle(track);
    await wait(
      'sidecar selected',
      () => s.selectedServerSubtitle == track.index,
    );
    await seekTo(12);
    if (!isAppleTv && s.tvSurface?.attached != true) {
      await wait(
        'decoded sidecar cue',
        () => s.player.state.subtitle.join().contains('测试信号 440 Hz'),
      );
    }
    await s.player.pause();
    await wait('pause', () => !s.player.state.playing);
    await seekTo(20);
    if (tv) {
      for (final forward in [true, false, true]) {
        final origin = position;
        await tester.sendKeyEvent(
          forward
              ? LogicalKeyboardKey.arrowRight
              : LogicalKeyboardKey.arrowLeft,
          platform: isAppleTv ? 'ios' : 'android',
        );
        await near(origin + (forward ? 15000 : -15000));
      }
    } else {
      final area = tester.getRect(find.byType(PlaybackGestureSurface));
      final origin = position;
      var frame = await _frame();
      final drag = await tester.startGesture(
        Offset(area.left + area.width * .35, area.center.dy),
      );
      try {
        // All three seeks must be applied while this same pointer is held.
        for (final step in [(0.10, 12000), (-0.20, -12000), (0.15, 6000)]) {
          await drag.moveBy(Offset(area.width * step.$1, 0));
          await near(origin + step.$2);
          expect(page.gestureDragging, isTrue);
          frame = await _frame(previous: frame);
        }
      } finally {
        await drag.up();
      }
      await wait('drag released', () => page.gestureDragging == false);
    }
    expect(s.player.state.playing, isFalse);
    for (final seconds in [48, 4, 24]) {
      await seekTo(seconds);
    }
    await s.player.play();
    await wait(
      'decode after seeks',
      () =>
          position >= 25000 &&
          s.player.state.playing &&
          !s.player.state.buffering,
    );
    expect(s.transcode, isFalse);
    expect(s.selectedServerSubtitle, track.index);
  }

  Future<int> leave() async {
    final ms = position;
    final closing = page.exit() as Future<void>;
    await _wait(
      tester,
      'player teardown',
      () => route.evaluate().isEmpty && !app.files.playing,
    );
    await closing;
    expect(tester.takeException(), isNull);
    return ms;
  }
}

Future<void> _catalog(
  WidgetTester tester,
  AppState app,
  Server server,
  Server other,
  RequestScope scope,
  _Metadata metadata,
  ScrapeStore store, {
  required bool pause,
}) async {
  final files = app.files;
  final api = app.api(server);
  Future<ScrapeTask> finish(ScrapeTask job, int expected) async {
    await _wait(
      tester,
      '${server.protocol} scan ${job.root}',
      () => files.task(job.id)?.terminal == true,
      seconds: 60,
    );
    final result = files.task(job.id)!;
    expect(
      result.status,
      ScrapeStatus.completed,
      reason:
          '${result.error} failed=${result.failed}, pending=${result.pending}',
    );
    expect(result.total, expected);
    expect(result.success, expected);
    return result;
  }

  const movies = ScrapeOptions(
    kind: MediaKind.movie,
    posters: false,
    backdrops: false,
  );
  const shows = ScrapeOptions(
    kind: MediaKind.tv,
    posters: false,
    backdrops: false,
  );
  final movieJob = await files.enqueue(server, _folder, movies);
  if (pause) {
    await _wait(
      tester,
      'in-flight movie search',
      () => metadata.entered.isCompleted || files.task(movieJob.id)!.terminal,
    );
    if (!metadata.entered.isCompleted) {
      final t = await store.task(movieJob.id);
      final results = await files.results(t.id, ResultKind.failed);
      final pending = await files.results(t.id, ResultKind.pending);
      fail(
        'Expected TMDB search. ${t.status} ${t.error} '
        'processed=${t.processed}/${t.total}, skipped=${t.skipped}, '
        'directories=${t.directoryErrors}, failed=${results.map((r) => r.error)}, '
        'pending=${pending.map((r) => r.error)}, routes=${metadata.paths}',
      );
    }
    expect(files.task(movieJob.id)!.status, ScrapeStatus.scraping);
    await files.pause(movieJob.id);
    metadata.release.complete();
    await app.select(other);
    await tester.pump(const Duration(milliseconds: 400));
    expect(files.task(movieJob.id)!.status, ScrapeStatus.paused);
    expect(files.task(movieJob.id)!.processed, 0);
    expect((await store.task(movieJob.id)).status, ScrapeStatus.paused);
    expect(await files.catalog.itemForPath(server.id, _film), isNull);
    await files.resume(movieJob.id);
  }
  await finish(movieJob, 1);
  if (pause) {
    expect(app.active?.id, other.id);
    expect(await files.catalog.itemForPath(other.id, _film), isNull);
    await app.select(server);
    await tester.pump();
  }
  final hit = (await files.results(movieJob.id, ResultKind.success)).single;
  expect(hit.path, _film);
  expect(hit.locked, isFalse);
  final movie = await api.item(hit.itemId!, scope);
  expect(movie.type, 'Movie');
  expect(movie.positionTicks, greaterThan(100000000));
  expect(movie.data['ProviderIds']['Tmdb'], '101');
  final corrected = await files.correct(
    hit,
    102,
    MediaKind.movie,
    scope,
    locked: true,
  );
  expect(await files.catalog.itemForPath(server.id, _film), corrected);
  expect(await files.catalog.isLocked(server.id, _film), isTrue);
  final locked = (await files.results(movieJob.id, ResultKind.success)).single;
  expect(locked.locked, isTrue);
  expect(locked.itemId, corrected);
  await finish(await files.enqueue(server, '剧集', shows), 2);
  final views = await api.views(scope);
  expect(views.items.map((i) => i.id), containsAll(['movies', 'tvshows']));
  final films = await api.query({
    'ParentId': 'movies',
    'IncludeItemTypes': 'Movie',
  }, scope);
  final film = films.items.single;
  expect(film.id, corrected);
  expect(film.name, 'Corrected Film');
  expect(film.data['ProviderIds']['Tmdb'], '102');
  expect((await api.item(corrected, scope)).sources.single['Path'], _film);
  final tv = await api.query({
    'ParentId': 'tvshows',
    'IncludeItemTypes': 'Series',
  }, scope);
  final series = tv.items.single;
  expect(series.name, 'Example');
  final season = (await api.seasons(series.id, scope)).items.single;
  final episodes = (await api.episodes(series.id, season.id, 0, scope)).items;
  expect(episodes.map((e) => e.episodeNumber), [1, 2]);
  for (final e in episodes) {
    final detail = await api.item(e.id, scope);
    expect(detail.seasonNumber, 1);
    expect(
      detail.sources.single['Path'],
      '$_series/Example.S01E0${e.episodeNumber}.mp4',
    );
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'WebDAV and SMB native original playback, resume, indexing and deletion',
    (tester) async {
      final androidTv = await TvMode.detectAndroidTv();
      final tv = androidTv || isAppleTv;
      if (!isAppleTv) MediaKit.ensureInitialized();
      if (!androidTv) await Glass.initialize();
      final previous = FocusManager.instance.highlightStrategy;
      if (tv) {
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
      }
      addTearDown(() => FocusManager.instance.highlightStrategy = previous);

      // Never read or replace a user's saved servers or tokens. Only preference
      // stores are isolated in memory. FileDatabase uses platform SQLite on disk.
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp(
        'jellume-native-files-',
      );
      final database = FileDatabase(path: '${temp.path}/fixture.sqlite');
      final metadata = _Metadata();
      final scope = RequestScope();
      final app = AppState(
        await SharedPreferences.getInstance(),
        supportsDirectMediaCodec: await detectDirectMediaCodecSupport(
          androidTv: androidTv,
        ),
        supportsNetworkProxy: tv,
        filesFactory: (owner) => FileMediaService(
          secure: owner.secure,
          servers: () => owner.servers,
          strings: () => AppStrings.source,
          artworkAccount: (server) => owner.api(server).artworkAccount,
          database: database,
          metadataFactory: (token) =>
              TmdbClient(token: token, client: MockClient(metadata.respond)),
        ),
      );
      addTearDown(() async {
        if (!metadata.release.isCompleted) metadata.release.complete();
        scope.cancel();
        app.dispose();
        await database.close();
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await app.load();
      expect(app.settingsWriteError, isNull);
      expect(app.servers, isEmpty);
      app.settings = {
        ...AppState.defaults,
        'preferredSubtitleLanguage': 'off',
        'externalSubtitleRule': 'sameFolderSameName',
        'resumeFromLastPosition': true,
        'swipeSeekSecondsPerScreen': 120,
        'forwardSeconds': 15,
        'rewindSeconds': 15,
        'language': 'zh-Hans',
        'danmakuEnabled': false,
        'showPreviewImage': false,
      };
      final files = app.files;
      final store = ScrapeStore(database, files.catalog);
      final snapshots = <String, Map<String, String>>{};
      final connections = [
        FileConnection.webDav(
          address: 'http://$_host:5268/dav/',
          username: 'fixture',
          password: 'fixture-pass',
        ),
        FileConnection.smb(
          host: _host,
          port: 5445,
          share: 'Media',
          username: 'fixture',
          password: 'fixture-pass',
        ),
      ];
      for (final connection in connections) {
        Future<bool> approve(String origin) async =>
            origin == 'http://127.0.0.1:5268';
        await app.testFileServer(connection, scope, confirmHttp: approve);
        final server = await app.saveFileServer(
          name: 'Fixture ${connection.protocol.name}',
          connection: connection,
          scope: scope,
          confirmHttp: approve,
        );
        expect(app.active?.id, server.id);
        expect(server.token, isEmpty);
        final provider = files.provider(server);
        final roots = await provider.listDirectory('', scope);
        expect(
          roots.where((f) => f.isDirectory).map((f) => f.path),
          containsAll([_folder, '剧集']),
        );
        snapshots[server.id] = await _snapshot(provider, scope);
        final file = await provider.stat(_film, scope);
        expect(file.size, greaterThan(1024));
        expect(
          ascii.decode(await provider.readRange(file, 4, 4, scope)),
          'ftyp',
        );
      }
      expect(app.servers, hasLength(2));
      final restored = AppState(app.preferences);
      try {
        await restored.load();
        expect(restored.servers.map((s) => s.id), app.servers.map((s) => s.id));
        expect(restored.active?.id, app.active?.id);
        for (final saved in restored.servers) {
          expect(
            saved.fileSource?.sameLocation(
              app.servers.singleWhere((s) => s.id == saved.id).fileSource!,
            ),
            isTrue,
          );
          expect(saved.fileSource?.password.isNotEmpty, isTrue);
        }
      } finally {
        restored.dispose();
      }
      final servers = app.servers.toList();
      expect(servers.first.id, isNot(servers.last.id));
      await files.saveToken('fixture-token', scope);
      await tester.pumpWidget(
        JellumeApp(app: app, television: androidTv, appleTv: isAppleTv),
      );
      await tester.pump();
      final samples = <Json>[];
      binding.reportData ??= {};
      binding.reportData!['file_media'] = {
        'tv': tv,
        'os': Platform.operatingSystem,
        'starts': samples,
      };
      final playback = _Playback(tester, app, tv, samples);
      for (final server in servers) {
        await app.select(server);
        await tester.pump();
        expect(app.active?.id, server.id);
        final listing = await files
            .provider(server)
            .listDirectory(_folder, scope);
        final file = listing.singleWhere(
          (file) => file.path == _film && file.isVideo,
        );
        final item = await files.registerVideo(server, file, scope);
        expect(await files.catalog.itemForPath(server.id, _film), isNull);
        expect((await app.api(server).resume(0, scope)).items, isEmpty);
        await playback.open(server, item, resume: false);
        await playback.exercise(scope);
        final exited = await playback.leave();
        final stored = await files.catalog.item(server.id, item.id);
        expect(stored.positionTicks ~/ 10000, closeTo(exited, 2000));
        expect(stored.played, isFalse);
        expect(
          (await app.api(server).resume(0, scope)).items.single.id,
          item.id,
        );
        await playback.open(server, stored, resume: true);
        await playback.leave();
      }
      expect(samples, hasLength(4));
      expect(metadata.safeRequest, isTrue);
      expect(metadata.paths, [
        '/3/configuration',
      ], reason: 'Direct playback must not submit filenames to TMDB.');
      for (final server in servers) {
        await app.select(server);
        await tester.pump();
        final other = servers.singleWhere((s) => s.id != server.id);
        await _catalog(
          tester,
          app,
          server,
          other,
          scope,
          metadata,
          store,
          pause: server == servers.first,
        );
        final indexed = await files.catalog.itemForPath(server.id, _film);
        final film = await app.api(server).item(indexed!, scope);
        expect(film.data['ProviderIds']['Tmdb'], '102');
        await playback.open(server, film, resume: film.positionTicks > 0);
        await playback.seekTo(14);
        await playback.leave();
      }
      expect(samples.where((s) => s['matched'] == true), hasLength(2));
      if (_stress) {
        for (final server in servers) {
          await playback.sustained(server, scope, metadata);
        }
      }
      expect(metadata.safeRequest, isTrue);
      expect(
        metadata.paths,
        containsAll([
          '/3/configuration',
          '/3/movie/101',
          '/3/movie/102',
          '/3/tv/201/season/1',
        ]),
      );
      expect(await database.exists(), isTrue);
      for (final server in servers) {
        await app.saveServers(
          app.servers.where((s) => s.id != server.id).toList(),
        );
        await tester.pump();
        expect(files.server(server.id), isNull);
        expect(
          (await store.tasks()).where((t) => t.serverId == server.id),
          isEmpty,
        );
        expect(files.tasks.where((t) => t.serverId == server.id), isEmpty);
        expect(await files.catalog.itemForPath(server.id, _film), isNull);
        if (app.servers.isNotEmpty) {
          expect(
            await files.catalog.itemForPath(app.servers.single.id, _film),
            isNotNull,
          );
        }
        // Reconnect independently after retirement. No cached directory or
        // playback session can satisfy these complete remote reads.
        final fresh = files.createProvider(server.fileSource!);
        try {
          await fresh.connect(scope);
          expect(await _snapshot(fresh, scope), snapshots[server.id]);
        } finally {
          await fresh.disconnect();
        }
      }
      expect(app.servers, isEmpty);
      expect(tester.takeException(), isNull);
    },
    skip: _host != '127.0.0.1',
    timeout: const Timeout(Duration(minutes: _stress ? 20 : 10)),
  );
}
