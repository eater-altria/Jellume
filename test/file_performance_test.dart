import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_engine.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/scrape_store.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// flutter test --dart-define=FILE_BENCH=true -r expanded test/file_performance_test.dart
const _enabled = bool.fromEnvironment('FILE_BENCH');
const _episodes = 100;
const _seasons = 10;
String _show(int id) => '合成剧场${id.toString().padLeft(2, '0')}';

// Both layouts represent the same episodes. Only directory transport is
// synthetic. Materialize each listing on demand, including RemotePath checks.
class _Tree extends FileSystemProvider {
  _Tree(this.count, this.nested)
    : super(FileConnection.webDav(address: 'https://fixture.invalid/')) {
    for (var i = 0; i < count; i++) {
      final show = _show(i ~/ (_episodes * _seasons) + 1);
      final season = (i ~/ _episodes % _seasons + 1).toString().padLeft(2, '0');
      final episode = (i % _episodes + 1).toString().padLeft(3, '0');
      var parent = '';
      if (nested) {
        for (final folder in [show, '第${int.parse(season)}季']) {
          final next = RemotePath.join(parent, folder);
          if (!tree.containsKey(next)) {
            tree[parent]!.add(folder);
            tree[next] = [];
          }
          parent = next;
        }
      }
      tree[parent]!.add(
        nested ? '第$episode集.mkv' : '$show.S${season}E$episode.1080p.mkv',
      );
    }
  }

  final int count;
  final bool nested;
  final tree = <String, List<String>>{'': []};
  int calls = 0, totalUs = 0, maxUs = 0, rootUs = 0;
  String? firstVideo, lastVideo;

  @override
  Future<void> connect(RequestScope scope) async => scope.check();
  @override
  Future<void> disconnect() async {}
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async {
    scope.check();
    final watch = Stopwatch()..start();
    final entries = <RemoteFile>[];
    for (final name in tree[RemotePath.validate(path)]!) {
      final child = RemotePath.join(path, name);
      final folder = tree.containsKey(child);
      entries.add(
        RemoteFile(
          path: child,
          isDirectory: folder,
          size: folder ? null : 2000000000,
        ),
      );
      if (!folder) {
        firstVideo ??= child;
        lastVideo = child;
      }
    }
    final us = watch.elapsedMicroseconds;
    if (path.isEmpty) rootUs = us;
    calls++;
    totalUs += us;
    maxUs = max(maxUs, us);
    return entries;
  }

  @override
  Future<RemoteFile> stat(String path, RequestScope scope) =>
      throw UnsupportedError('stat');
  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) => throw UnsupportedError('openRead');
}

class _Fixtures {
  int searches = 0, works = 0, seasons = 0, unexpected = 0;
  Map<String, Object> show(int id) => {
    'id': id,
    'name': _show(id),
    'overview': '中文合成剧集简介',
    'first_air_date': '2024-01-01',
  };
  Future<http.Response> respond(http.Request request) async {
    final url = request.url;
    http.Response json(Object data) => http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    if (url.host == 'api.themoviedb.org' && request.method == 'GET') {
      switch (url.pathSegments) {
        case ['3', 'search', 'tv']:
          searches++;
          final term = url.queryParameters['query'] ?? '';
          final id = int.tryParse(term.replaceFirst('合成剧场', ''));
          if (id != null && term == _show(id)) {
            return json({
              'results': [show(id)],
            });
          }
        case ['3', 'tv', final id]:
          works++;
          return json(show(int.parse(id)));
        case ['3', 'tv', final showId, 'season', final number]:
          seasons++;
          final id = int.parse(showId);
          final sn = int.parse(number);
          final key = id * 100 + sn;
          return json({
            'id': key,
            'season_number': sn,
            'name': '第$sn季',
            'overview': '本季简介',
            'episodes': [
              for (var ep = 1; ep <= _episodes; ep++)
                {
                  'id': key * 1000 + ep,
                  'show_id': id,
                  'season_number': sn,
                  'episode_number': ep,
                  'name': '第$ep集',
                  'overview': '合成剧情简介',
                  'runtime': 45,
                },
            ],
          });
      }
    }
    unexpected++;
    return http.Response('{}', 404);
  }
}

// Measure wall time inside the store's actual write operations, including
// guards, row reads and transaction commits. Do not change SQLite pragmas.
class _TimedStore extends ScrapeStore {
  _TimedStore(super.database, super.catalog);
  final scanWrites = Stopwatch(),
      matchWrites = Stopwatch(),
      progressWrites = Stopwatch();
  Future<T> _time<T>(Stopwatch watch, Future<T> Function() run) async {
    watch.start();
    try {
      return await run();
    } finally {
      watch.stop();
    }
  }

  @override
  Future<void> scanBatch(
    ScrapeTask t,
    List<RemoteFile> entries,
    RequestScope scope,
  ) => _time(scanWrites, () => super.scanBatch(t, entries, scope));
  @override
  Future<ScrapeTask> finishDirectory(
    ScrapeTask t,
    String path,
    int files,
    RequestScope scope, {
    String? error,
  }) => _time(
    scanWrites,
    () => super.finishDirectory(t, path, files, scope, error: error),
  );
  @override
  Future<ScrapeTask> finishScan(ScrapeTask t, RequestScope scope) =>
      _time(scanWrites, () => super.finishScan(t, scope));
  @override
  Future<ScrapeTask> current(String id, String path, RequestScope scope) =>
      _time(progressWrites, () => super.current(id, path, scope));
  @override
  Future<ScrapeTask> commit(
    ScrapeTask t,
    List<ScrapeOutcome> outcomes,
    RequestScope scope,
  ) => _time(matchWrites, () => super.commit(t, outcomes, scope));
}

Future<void> _run(int count, bool nested) async {
  final dir = await Directory.systemTemp.createTemp('jellume-bench-');
  addTearDown(() => dir.delete(recursive: true));
  final db = FileDatabase(
    path: '${dir.path}/index.db',
    factory: databaseFactoryFfi,
  );
  addTearDown(db.close);
  await db.open();
  final catalog = FileCatalog(db.open);
  final store = _TimedStore(db, catalog);
  final scope = RequestScope();
  addTearDown(scope.cancel);
  final provider = _Tree(count, nested);
  addTearDown(provider.disconnect);
  await provider.authenticate(scope);
  final fixtures = _Fixtures();
  final tmdb = TmdbClient(
    token: 'synthetic',
    client: MockClient(fixtures.respond),
  );
  addTearDown(tmdb.close);
  final queued = await store.enqueue(
    'fixture',
    '',
    const ScrapeOptions(posters: false, backdrops: false),
  );
  final task = await store.start(queued.id);
  final elapsed = Stopwatch();
  int? scanUs;
  final engine = ScrapeEngine(
    store: store,
    provider: provider,
    metadata: tmdb,
    playing: () => false,
    publish: (t) {
      if (t.status == ScrapeStatus.scraping) {
        scanUs ??= elapsed.elapsedMicroseconds;
      }
    },
    prefetch: (_, _) async => fail('Artwork disabled'),
  );
  final startRss = ProcessInfo.currentRss;
  var peak = startRss;
  void sample() => peak = max(peak, ProcessInfo.currentRss);
  final timer = Timer.periodic(
    const Duration(milliseconds: 50),
    (_) => sample(),
  );
  late final ScrapeTask result;
  try {
    elapsed.start();
    result = await engine.execute(task, scope);
    elapsed.stop();
    sample();
  } finally {
    timer.cancel();
  }
  final scrapeUs = elapsed.elapsedMicroseconds - scanUs!;
  final expectedSeasons = (count / _episodes).ceil();
  final expectedShows = (expectedSeasons / _seasons).ceil();
  final writes =
      store.scanWrites.elapsedMicroseconds +
      store.matchWrites.elapsedMicroseconds +
      store.progressWrites.elapsedMicroseconds;
  // One line per cold database and cache. Peak is sampled per scenario,
  // since ProcessInfo.maxRss includes earlier scenarios in this process.
  final countsWatch = Stopwatch()..start();
  final counts = await catalog.folderCounts('fixture', '');
  countsWatch.stop();
  final metrics = {
    'layout': nested ? 'nested' : 'flat',
    'files': count,
    'directories': provider.calls,
    'syntheticRootUs': provider.rootUs,
    'syntheticListTotalUs': provider.totalUs,
    'syntheticListMaxUs': provider.maxUs,
    'scanUs': scanUs,
    'scanFilesPerSecond': count * 1000000 / scanUs!,
    'scrapeUs': scrapeUs,
    'scrapeFilesPerSecond': result.success * 1000000 / scrapeUs,
    'success': result.success,
    'failed': result.failed,
    'pending': result.pending,
    'tmdbRequests':
        fixtures.searches +
        fixtures.works +
        fixtures.seasons +
        fixtures.unexpected,
    'searchRequests': fixtures.searches,
    'showRequests': fixtures.works,
    'seasonRequests': fixtures.seasons,
    'startRssBytes': startRss,
    'sampledPeakRssBytes': peak,
    'processPeakRssBytes': ProcessInfo.maxRss,
    'dbWriteUs': writes,
    'dbScanUs': store.scanWrites.elapsedMicroseconds,
    'dbMatchUs': store.matchWrites.elapsedMicroseconds,
    'dbProgressUs': store.progressWrites.elapsedMicroseconds,
    'folderCountsUs': countsWatch.elapsedMicroseconds,
    'unexpectedRequests': fixtures.unexpected,
  };
  // ignore: avoid_print
  print('FILE_BENCH ${jsonEncode(metrics)}');
  expect(counts.values.fold<int>(0, (a, b) => a + b), nested ? count : 0);
  expect(result.directoryErrors, 0);
  expect(provider.calls, nested ? 1 + expectedShows + expectedSeasons : 1);
  expect(result.scanned, count);
  expect(result.total, count);
  expect(result.success, count);
  expect(fixtures.unexpected, 0);
  expect(fixtures.searches, expectedShows);
  expect(fixtures.works, expectedShows);
  expect(fixtures.seasons, expectedSeasons);
  final done = await store.transition(
    task.id,
    ScrapeStatus.completed,
    scope: scope,
  );
  expect(done.success, count);
  final first = await catalog.itemForPath('fixture', provider.firstVideo!);
  final last = await catalog.itemForPath('fixture', provider.lastVideo!);
  expect(first, isNotNull);
  expect(last, isNotNull);
  expect(last, isNot(first));
}

void main() {
  if (_enabled) sqfliteFfiInit();
  for (final count in [100, 1000, 10000]) {
    for (final nested in [false, true]) {
      test(
        'FILE_BENCH $count ${nested ? 'nested' : 'flat'}',
        () => _run(count, nested),
        skip: !_enabled,
        timeout: const Timeout(Duration(minutes: 10)),
      );
    }
  }
}
