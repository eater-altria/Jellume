import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/scrape_notifications.dart';
import 'package:jellume/core/files/scrape_store.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _options = ScrapeOptions(posters: false, backdrops: false);
const _incremental = ScrapeOptions(
  mode: ScrapeMode.incremental,
  posters: false,
  backdrops: false,
);
const _replace = ScrapeOptions(
  mode: ScrapeMode.all,
  posters: false,
  backdrops: false,
);
final _profile = FileConnection.webDav(address: 'https://test.invalid/dav/');
Server _server(String id) => Server(
  id: id,
  name: id,
  address: _profile.address,
  protocol: 'webdav',
  userId: id,
  userName: '',
  token: '',
  deviceId: 'login-$id',
  fileSource: _profile,
);
RemoteFile _video(String path, {int size = 100}) =>
    RemoteFile(path: path, isDirectory: false, size: size, etag: '"$size"');
RemoteFile _dir(String path) => RemoteFile(path: path, isDirectory: true);
MediaMatch _movie(int id) => MediaMatch(
  work: {
    'Name': 'Film $id',
    'ProviderIds': {'Tmdb': '$id'},
    'Type': 'Movie',
    'ProductionYear': 2024,
  },
);

class _Tree extends FileSystemProvider {
  _Tree() : super(_profile);
  final paths = <String, List<RemoteFile>>{'': []};
  final denied = <String>{};
  final calls = <String>[];
  int unavailable = 0;
  int inFlight = 0, peak = 0;
  bool closed = false;
  Future<void> Function(String path, RequestScope scope)? before;
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async {
    scope.check();
    calls.add(path);
    inFlight++;
    if (inFlight > peak) peak = inFlight;
    try {
      await before?.call(path, scope);
      if (denied.contains(path)) throw const FileFailure(FileError.permission);
      if (unavailable-- > 0) throw const FileFailure(FileError.disconnected);
      return paths[path] ?? (throw const FileFailure(FileError.notFound));
    } finally {
      inFlight--;
    }
  }

  @override
  Future<void> connect(RequestScope scope) async => scope.check();
  @override
  Future<void> disconnect() async {
    closed = true;
  }

  @override
  Future<RemoteFile> stat(String path, RequestScope scope) async =>
      throw TestFailure('Scanner must not open video files');
  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) => throw TestFailure('Scanning must not read media bytes');
}

class _Metadata extends Fake implements TmdbClient {
  final calls = <String>[];
  final issues = <String, MatchIssue>{};
  int active = 0, peak = 0;
  @override
  Duration retryAfter = Duration.zero;
  Future<void> Function(ParsedMedia, RequestScope)? before;
  @override
  Future<void> testConnection(RequestScope scope) async => scope.check();
  @override
  Future<MediaMatch> identify(
    ParsedMedia media,
    String language,
    RequestScope scope,
  ) async {
    active++;
    if (active > peak) peak = active;
    calls.add(media.title);
    try {
      await before?.call(media, scope);
      if (issues[media.title] case final problem?) {
        throw MetadataFailure(problem);
      }
      return _movie(media.tmdbId ?? media.title.hashCode + 1);
    } finally {
      active--;
    }
  }

  @override
  Future<MediaMatch> details(
    int id,
    MediaKind kind,
    String language,
    RequestScope scope, {
    int? season,
    List<int> episodes = const [],
  }) async => _movie(id);
  @override
  void close() {}
}

class _Alerts extends Fake implements ScrapeNotifications {
  final beginIds = <String>[], cleared = <String>[];
  final finished = <ScrapeTask>[], updates = <ScrapeTask>[];
  bool background = false;
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> begin(ScrapeTask task, AppStrings strings) async {
    beginIds.add(task.id);
    return background;
  }

  @override
  Future<void> progress(ScrapeTask task, AppStrings strings) async {
    updates.add(task);
  }

  @override
  Future<void> finish(ScrapeTask task, AppStrings strings) async {
    finished.add(task);
  }

  @override
  Future<void> clear(String id) async {
    cleared.add(id);
  }

  @override
  void dispose() {}
}

Future<void> _until(bool Function() test) async {
  final start = Stopwatch()..start();
  while (!test()) {
    if (start.elapsed > const Duration(seconds: 6)) {
      fail('Task did not reach the expected checkpoint');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final a = _server('a'), b = _server('b');
  late List<Server> accounts;
  late _Tree source;
  late _Alerts alerts;
  late _Metadata metadata;
  late FileMediaService files;
  late FileDatabase db;
  late ScrapeStore store;
  late Directory dir;

  FileDatabase openDatabase() =>
      FileDatabase(path: '${dir.path}/media.db', factory: databaseFactoryFfi);
  FileMediaService makeService() => FileMediaService(
    secure: const FlutterSecureStorage(),
    servers: () => accounts,
    strings: () => AppStrings.source,
    artworkAccount: (s) => 'file:${s.id}',
    database: db,
    notifications: alerts,
    providerFactory: (_) => source,
    metadataFactory: (_) => metadata,
  );

  Future<ScrapeTask> finish(ScrapeTask task) async {
    await _until(() => files.task(task.id)?.terminal == true);
    await files.settled;
    final saved = await store.task(task.id);
    expect(
      saved.processed,
      saved.success + saved.failed + saved.skipped + saved.pending,
    );
    if (saved.status != ScrapeStatus.cancelled) {
      expect(saved.processed, saved.total);
    }
    expect(files.task(task.id)!.status, saved.status);
    return saved;
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('jellume-scrape-');
    db = openDatabase();
    accounts = [a, b];
    source = _Tree();
    alerts = _Alerts();
    metadata = _Metadata();
    files = makeService();
    store = ScrapeStore(db, files.catalog);
    await files.saveToken('synthetic', RequestScope());
  });
  tearDown(() async {
    files.dispose();
    await files.settled;
    await db.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test(
    'a personal token overrides the build without storing its fallback',
    () async {
      files.dispose();
      await db.close();
      db = openDatabase();
      FlutterSecureStorage.setMockInitialValues({});
      const secure = FlutterSecureStorage();
      final created = <String>[];
      FileMediaService instance(String bundled) => FileMediaService(
        secure: secure,
        servers: () => accounts,
        strings: () => AppStrings.source,
        artworkAccount: (s) => 'file:${s.id}',
        database: db,
        notifications: alerts,
        providerFactory: (_) => source,
        bundledToken: bundled,
        metadataFactory: (value) {
          created.add(value);
          return _Metadata();
        },
      );
      files = instance('  fixture-bundle  ');
      await files.ready();
      expect(files.hasBundledToken, isTrue);
      expect(files.hasToken, isTrue);
      expect(files.hasPersonalToken, isFalse);
      expect(await secure.readAll(), isEmpty);
      await files.saveToken('fixture-personal', RequestScope());
      expect(files.hasPersonalToken, isTrue);
      expect((await secure.readAll()).values, ['fixture-personal']);
      files.dispose();
      await db.close();
      db = openDatabase();
      files = instance('fixture-rotated');
      await files.ready();
      expect(files.hasPersonalToken, isTrue);
      await files.saveToken('', RequestScope());
      expect(files.hasPersonalToken, isFalse);
      expect(files.hasToken, isTrue);
      expect(await secure.readAll(), isEmpty);
      expect(created, [
        'fixture-bundle',
        'fixture-personal',
        'fixture-personal',
        'fixture-rotated',
      ]);
      files.dispose();
      await db.close();
      db = openDatabase();
      files = instance('');
      await files.ready();
      expect(files.hasToken, isFalse);
      expect(files.hasBundledToken, isFalse);
    },
  );

  for (final correct in [true, false]) {
    test(
      'completion reflects a last-batch manual edit (correct=$correct)',
      () async {
        source.paths[''] = [_video('Last.mp4')];
        if (correct) metadata.issues['Last'] = MatchIssue.noMatch;
        files.setPlaying(true);
        final job = await files.enqueue(a, '', _options);
        await _until(() => files.task(job.id)?.processed == 1);
        expect(files.task(job.id)?.status, ScrapeStatus.scraping);
        final result = (await files.results(
          job.id,
          correct ? ResultKind.pending : ResultKind.success,
        )).single;
        if (correct) {
          await files.correct(result, 51, MediaKind.movie, RequestScope());
        } else {
          await files.unmatch(result);
        }
        final done = await finish(job);
        final expected = correct
            ? ScrapeStatus.completed
            : ScrapeStatus.partiallyCompleted;
        expect(done.status, expected);
        expect(done.success, correct ? 1 : 0);
        expect(done.pending, correct ? 0 : 1);
        expect(alerts.finished.single.status, expected);
        expect(alerts.finished.single.success, done.success);
      },
    );
  }

  test('replaying a partial batch reclaims its directory budget', () async {
    final queued = await store.enqueue('a', '', _options);
    final started = await store.start(queued.id);
    final scope = RequestScope();
    await store.beginDirectory(started, '', scope);
    final database = await db.open();
    // A full checkpoint just below the limit, inserted with a single
    // statement to avoid 99,899 individual platform calls.
    await database.rawInsert(
      '''
      WITH RECURSIVE ids(n) AS (
        SELECT 1 UNION ALL SELECT n+1 FROM ids WHERE n < 99899
      )
      INSERT INTO scrape_directory(task,path,done)
      SELECT ?, 'done-' || n, 1 FROM ids''',
      [started.id],
    );
    final children = List.generate(100, (i) => _dir('child-$i'));
    await store.scanBatch(started, children.take(96).toList(), scope);
    expect(await store.directoryCount(started.id), 99996);
    files.dispose();
    await db.close();
    db = openDatabase();
    source.paths[''] = children;
    for (final dir in children) {
      source.paths[dir.path] = [];
    }
    files = makeService();
    store = ScrapeStore(db, files.catalog);
    await files.ready();
    final done = await finish(started);
    expect(done.status, ScrapeStatus.completed);
    expect(done.directoryErrors, 0);
    expect(source.calls, hasLength(101));
    expect(await store.directoryCount(started.id), 100000);
  });

  test('physical videos have exclusive outcomes, pagination and an independent directory error', () async {
    source.paths[''] = [
      _dir('A'),
      _dir('B'),
      _video('art.jpg'),
      _video('readme.nfo'),
    ];
    source.paths['A'] = [
      _video('A/Yes.mkv'),
      _video('A/Unknown.mp4'),
      _video('A/Bad.mkv'),
      _video('A/Yes.srt'),
    ];
    source.denied.add('B');
    metadata.issues.addAll({
      'Unknown': MatchIssue.ambiguous,
      'Bad': MatchIssue.server,
    });
    final job = await finish(await files.enqueue(a, '', _options));
    expect(job.status, ScrapeStatus.partiallyCompleted);
    expect(
      [
        job.total,
        job.success,
        job.failed,
        job.skipped,
        job.pending,
        job.scanned,
        job.directoryErrors,
      ],
      [3, 1, 1, 0, 1, 6, 1],
    );
    expect(job.progress, 1);
    expect(alerts.beginIds, [job.id]);
    expect(alerts.finished.single.id, job.id);
    expect(
      alerts.updates
          .where((t) => t.status == ScrapeStatus.scanning)
          .every((t) => t.progress == null),
      isTrue,
    );
    expect(metadata.peak, inInclusiveRange(1, 3));
    expect(source.peak, inInclusiveRange(1, 2));
    final failed = await files.results(job.id, ResultKind.failed);
    expect(failed.map((r) => r.directory), [true, false]);
    expect(failed.first.error, const FileFailure(FileError.permission).message);
    expect(
      (await files.results(
        job.id,
        ResultKind.failed,
        offset: 1,
        limit: 1,
      )).single.path,
      'A/Bad.mkv',
    );
    expect(
      (await files.results(job.id, ResultKind.pending)).single.error,
      const MetadataFailure(MatchIssue.ambiguous).message,
    );
    expect(
      (await files.results(job.id, ResultKind.success)).single.itemId,
      isNotNull,
    );
    expect(await files.folderCounts(a, ''), {'A': 1});
    expect(files.libraryVersion(a.id), greaterThan(0));
    expect(files.libraryVersion(b.id), 0);
    expect(await files.folderCounts(b, ''), isEmpty);
    expect(await files.roots(a), ['']);
    expect(await files.roots(b), isEmpty);
  });

  test('nonrecursive boundaries, incremental replacement and missing files require a complete scan', () async {
    source.paths[''] = [_dir('A'), _dir('AB')];
    source.paths['A'] = [_video('A/Alpha.mp4'), _dir('A/Child')];
    source.paths['A/Child'] = [_video('A/Child/Inner.mp4')];
    source.paths['AB'] = [_video('AB/Beta.mp4')];
    expect((await finish(await files.enqueue(a, '', _options))).success, 3);
    source.paths['A'] = [_video('A/Alpha.mp4', size: 101), _dir('A/Child')];
    expect((await finish(await files.enqueue(a, 'A', _options))).skipped, 2);
    final next = await finish(await files.enqueue(a, 'A', _incremental));
    expect([next.success, next.skipped], [1, 1]);
    source.paths['A'] = [_dir('A/Child')];
    source.denied.add('A/Child');
    final failed = await finish(await files.enqueue(a, 'A', _incremental));
    expect(failed.directoryErrors, 1);
    expect(await files.catalog.itemForPath('a', 'A/Alpha.mp4'), isNotNull);
    await finish(
      await files.enqueue(a, 'A', const ScrapeOptions(recursive: false)),
    );
    expect(await files.catalog.itemForPath('a', 'A/Alpha.mp4'), isNull);
    expect(
      await files.catalog.itemForPath('a', 'A/Child/Inner.mp4'),
      isNotNull,
    );
    expect(await files.catalog.itemForPath('a', 'AB/Beta.mp4'), isNotNull);
    source.denied.clear();
    source.paths['A/Child'] = [];
    final retry = await finish(await files.retry(failed.id));
    expect(retry.status, ScrapeStatus.completed);
    expect(await files.catalog.itemForPath('a', 'A/Child/Inner.mp4'), isNull);
    expect(await files.catalog.itemForPath('a', 'AB/Beta.mp4'), isNotNull);
  });

  test(
    'manual repair, unlock, unmatch and metadata locks survive every scan mode',
    () async {
      source.paths[''] = [_video('Guess.mp4')];
      metadata.issues['Guess'] = MatchIssue.noMatch;
      final original = await finish(await files.enqueue(a, '', _options));
      final pending = (await files.results(
        original.id,
        ResultKind.pending,
      )).single;
      final id = await files.correct(
        pending,
        123,
        MediaKind.movie,
        RequestScope(),
      );
      expect(files.task(original.id)!.success, 1);
      expect(files.task(original.id)!.pending, 0);
      expect(files.task(original.id)!.status, ScrapeStatus.completed);
      expect(await files.catalog.itemForPath('a', pending.path), id);
      for (final options in [_options, _incremental, _replace]) {
        final next = await finish(await files.enqueue(a, '', options));
        expect([next.success, next.skipped], [0, 1]);
      }
      expect(metadata.calls, ['Guess']);
      final result = (await files.results(
        original.id,
        ResultKind.success,
      )).single;
      expect(result.locked, isTrue);
      await files.unlock(result);
      expect(await files.catalog.isLocked('a', result.path), isFalse);
      await files.unmatch(result);
      expect(files.task(original.id)!.pending, 1);
      expect(await files.catalog.itemForPath('a', pending.path), isNull);
      metadata.issues.clear();
      final after = await finish(await files.enqueue(a, '', _options));
      expect(after.success, 1);
      expect(alerts.finished.where((t) => t.id == original.id), hasLength(1));
    },
  );

  test(
    'retry never overwrites a newer match or re-fetches successes',
    () async {
      source.paths[''] = [
        _video('Ok.mkv'),
        _video('Old.mp4'),
        _video('Failed.mp4'),
      ];
      metadata.issues.addAll({
        'Old': MatchIssue.server,
        'Failed': MatchIssue.network,
      });
      final bad = await finish(await files.enqueue(a, '', _options));
      expect([bad.failed, bad.success], [2, 1]);
      metadata.issues.remove('Old');
      await finish(await files.enqueue(a, '', _options));
      final before = await files.catalog.itemForPath('a', 'Old.mp4');
      metadata.issues.clear();
      metadata.calls.clear();
      final job = await finish(await files.retry(bad.id));
      expect([job.total, job.success, job.skipped], [2, 1, 1]);
      expect(metadata.calls, ['Failed']);
      expect(await files.catalog.itemForPath('a', 'Old.mp4'), before);
    },
  );

  test('duplicate, overlapping and independent queued requests have explicit semantics', () async {
    files.setForeground(false);
    final root = await files.enqueue(a, 'A', _options);
    expect((await files.enqueue(a, 'A', _options)).id, root.id);
    await expectLater(files.enqueue(a, 'A/B', _options), throwsFormatException);
    await expectLater(files.enqueue(a, '', _options), throwsFormatException);
    final other = await files.enqueue(b, 'A', _options);
    final sibling = await files.enqueue(a, 'AB', _options);
    expect(files.tasks, hasLength(3));
    expect(root.progress, isNull);
    expect(source.calls, isEmpty);
    await files.pause(root.id);
    await files.cancel(root.id);
    await files.cancel(sibling.id);
    expect(files.task(root.id)!.status, ScrapeStatus.cancelled);
    await expectLater(files.resume(root.id), throwsA(isA<Cancelled>()));
    final shallow = await files.enqueue(
      a,
      'A',
      const ScrapeOptions(recursive: false),
    );
    final child = await files.enqueue(a, 'A/B', _options);
    source.paths['A'] = [_dir('A/B')];
    source.paths['A/B'] = [_video('A/B/Show.mkv')];
    files.setForeground(true);
    await finish(child);
    expect(alerts.beginIds, [other.id, shallow.id, child.id]);
    expect(files.task(other.id)!.success, 1);
    expect(files.task(shallow.id)!.total, 0);
  });

  test('pause and immediate resume ignore the interrupted reader that finishes late', () async {
    final gate = Completer<void>();
    source.paths[''] = [_video('New.mp4')];
    source.before = (path, _) async {
      if (source.calls.length == 1) await gate.future;
    };
    final job = await files.enqueue(a, '', _options);
    await _until(() => source.inFlight == 1);
    await files.pause(job.id);
    expect((await store.task(job.id)).status, ScrapeStatus.paused);
    await files.resume(job.id);
    gate.complete();
    final done = await finish(job);
    expect(done.success, 1);
    expect(source.calls, ['', '']);
    expect(alerts.finished, hasLength(1));
    expect(alerts.cleared, contains(job.id));
  });

  test('a cancelled metadata result cannot commit into the library', () async {
    source.paths[''] = [_video('Late.mp4')];
    final gate = Completer<void>();
    metadata.before = (_, _) => gate.future;
    final job = await files.enqueue(a, '', _options);
    await _until(() => metadata.active > 0);
    await files.cancel(job.id);
    gate.complete();
    await files.settled;
    expect((await store.task(job.id)).status, ScrapeStatus.cancelled);
    expect(await files.catalog.itemForPath('a', 'Late.mp4'), isNull);
    expect(alerts.cleared, contains(job.id));
    expect(alerts.finished, isEmpty);
  });

  test('foreground-only work resumes after suspension and respects active playback', () async {
    source.paths[''] = [
      _video('One.mp4'),
      _video('Two.mp4'),
      _video('Three.mp4'),
    ];
    source.before = (_, scope) async {
      if (source.calls.length == 1) await scope.whenCancelled;
    };
    final job = await files.enqueue(a, '', _options);
    await _until(() => source.inFlight == 1);
    files.setForeground(false);
    await _until(() => files.task(job.id)!.status == ScrapeStatus.interrupted);
    await files.settled;
    expect(alerts.cleared, contains(job.id));
    files.setPlaying(true);
    files.setForeground(true);
    final result = await finish(job);
    files.setPlaying(false);
    expect(result.success, 3);
    expect(metadata.peak, 1);
  });

  test('an active platform background lease allows continued work, another server stays isolated', () async {
    alerts.background = true;
    final gate = Completer<void>();
    source.paths[''] = [_video('First.mkv')];
    source.before = (_, _) => gate.future;
    final job = await files.enqueue(a, '', _options);
    await _until(() => source.inFlight == 1);
    files.setForeground(false);
    accounts = [b, a];
    gate.complete();
    final result = await finish(job);
    expect(result.success, 1);
    expect(await files.catalog.itemForPath('a', 'First.mkv'), isNotNull);
    expect(await files.catalog.itemForPath('b', 'First.mkv'), isNull);
    expect(alerts.finished, hasLength(1));
    files.openTask.value = job.id;
    accounts = [b];
    await files.reconcile([a, b]);
    expect(source.closed, isTrue);
    expect(files.tasks, isEmpty);
    expect(files.openTask.value, isNull);
    expect(files.completed.value, isNull);
    expect(alerts.cleared, contains(job.id));
    expect(await files.catalog.itemForPath('a', 'First.mkv'), isNull);
    expect(await store.tasks(), isEmpty);
  });

  for (final issue in [MatchIssue.credentials, MatchIssue.rateLimit]) {
    test(
      'global ${issue.name} preserves unprocessed videos and pauses the batch',
      () async {
        source.paths[''] = [
          for (int i = 0; i < 20; i++) _video('Movie $i.mp4'),
        ];
        metadata.retryAfter = const Duration(minutes: 5);
        metadata.before = (_, _) async => throw MetadataFailure(issue);
        final job = await files.enqueue(a, '', _options);
        await _until(() => files.task(job.id)!.status == ScrapeStatus.paused);
        await files.settled;
        final saved = await store.task(job.id);
        expect(saved.failed, 0);
        expect(saved.processed, 0);
        expect(saved.total, 20);
        expect(saved.error, MetadataFailure(issue).message);
        expect(metadata.calls.length, lessThanOrEqualTo(3));
        metadata.before = null;
        await files.resume(job.id);
        expect((await finish(job)).success, 20);
      },
    );
  }

  test(
    'a new login never borrows an old provider during reconciliation',
    () async {
      final first = files.provider(a);
      expect(files.provider(a.renamed('Label')), same(first));
      final replacement = Server.fromStorage({
        ...a.toStorageJson(),
        'deviceId': 'new-login',
      });
      source = _Tree();
      accounts = [replacement, b];
      expect(files.provider(replacement), same(source));
      expect((first as _Tree).closed, isTrue);
      expect(() => files.provider(a), throwsA(isA<Cancelled>()));
      await files.reconcile([a, b]);
      expect(source.closed, isFalse);
    },
  );

  test(
    'deep Chinese folders without stable IDs stop at the depth bound',
    () async {
      source.paths[''] = [_video('Existing.mp4')];
      await finish(await files.enqueue(a, '', _options));
      source.calls.clear();
      var path = '';
      for (var depth = 1; depth <= 128; depth++) {
        final next = RemotePath.join(path, '目录 $depth');
        source.paths[path] = [_dir(next)];
        path = next;
      }
      final playable = RemotePath.join(path, '星际穿越 (2014).mkv');
      final pastLimit = RemotePath.join(path, '超限');
      source.paths[path] = [_video(playable), _dir(pastLimit)];
      final result = await finish(await files.enqueue(a, '', _incremental));
      expect(source.calls, hasLength(129));
      expect(source.calls.last, path);
      expect(source.peak, 1);
      expect(result.status, ScrapeStatus.partiallyCompleted);
      expect([result.total, result.success, result.directoryErrors], [1, 1, 1]);
      final failure = (await files.results(
        result.id,
        ResultKind.failed,
      )).single;
      expect(failure.directory, isTrue);
      expect(failure.path, pastLimit);
      expect(await files.catalog.itemForPath('a', playable), isNotNull);
      expect(await files.catalog.itemForPath('a', 'Existing.mp4'), isNotNull);
    },
  );

  test(
    'non-media entries contribute to scanned count without per-batch alerts',
    () async {
      source.paths[''] = List.generate(10000, (i) => _video('图片 $i.jpg'));
      final result = await finish(await files.enqueue(a, '', _options));
      expect(result.status, ScrapeStatus.completed);
      expect(result.scanned, 10000);
      expect(result.total, 0);
      expect(result.processed, 0);
      expect(metadata.calls, isEmpty);
      expect(alerts.updates, hasLength(lessThan(10)));
      expect(alerts.finished.single.id, result.id);
    },
  );

  test('alias loops stop at a repeated ancestor ID and prevent a destructive sweep', () async {
    RemoteFile folder(String path) =>
        RemoteFile(path: path, isDirectory: true, remoteId: '1000');
    source.paths[''] = [_video('Prior.mp4')];
    expect((await finish(await files.enqueue(a, '', _options))).success, 1);
    source.paths[''] = [folder('A'), folder('B')];
    source.paths['A'] = [_video('A/New.mp4'), folder('A/again')];
    source.paths['B'] = [_video('B/New.mp4')];
    final result = await finish(await files.enqueue(a, '', _incremental));
    expect(result.directoryErrors, 1);
    expect(result.status, ScrapeStatus.partiallyCompleted);
    expect(result.success, 2);
    expect(source.calls, isNot(contains('A/again')));
    expect(
      (await files.results(result.id, ResultKind.failed)).single.path,
      'A',
    );
    expect(await files.catalog.itemForPath('a', 'Prior.mp4'), isNotNull);
  });

  test('an interrupted directory replays its batches, not removed or changed entries', () async {
    final queued = await store.enqueue('a', '', _options);
    final old = await store.start(queued.id);
    final scope = RequestScope();
    await store.beginDirectory(old, '', scope);
    final first = [_video('Gone.mp4'), _video('Changed.mp4'), _dir('Removed')];
    await store.scanBatch(old, first, scope);
    expect((await store.task(old.id)).total, 2);
    files.dispose();
    await db.close();
    source = _Tree()
      ..paths[''] = [_video('Changed.mp4', size: 202), _video('New.mp4')];
    db = openDatabase();
    files = makeService();
    store = ScrapeStore(db, files.catalog);
    files.setForeground(false);
    await files.ready();
    expect(files.task(old.id)!.status, ScrapeStatus.interrupted);
    expect(source.calls, isEmpty);
    files.setForeground(true);
    final result = await finish(old);
    expect([result.total, result.success, result.scanned], [2, 2, 2]);
    expect(source.calls, ['']);
    expect(await files.catalog.itemForPath('a', 'Gone.mp4'), isNull);
    final item = await files.catalog.item(
      'a',
      (await files.catalog.itemForPath('a', 'Changed.mp4'))!,
    );
    expect(item.sources.single['Size'], 202);
  });

  test('metadata checkpoint survives process replacement and paused tasks stay paused', () async {
    final paused = await store.enqueue('b', '', _options);
    await store.transition(paused.id, ScrapeStatus.paused);
    final t = await store.start((await store.enqueue('a', '', _options)).id);
    final scope = RequestScope();
    final one = _video('Done.mkv');
    await store.scanBatch(t, [one, _video('Todo.mp4')], scope);
    await store.finishDirectory(t, '', 2, scope);
    final started = await store.finishScan(t, scope);
    await store.commit(started, [
      (file: one, match: _movie(11), result: ResultKind.success, error: null),
    ], scope);
    files.dispose();
    await db.close();
    db = openDatabase();
    files = makeService();
    store = ScrapeStore(db, files.catalog);
    await files.ready();
    final done = await finish(t);
    expect(done.success, 2);
    expect(source.calls, isEmpty);
    expect(metadata.calls, ['Todo']);
    expect(files.task(paused.id)!.status, ScrapeStatus.paused);
  });

  test(
    'transient disconnect retries a single directory without duplicate results',
    () async {
      source.paths[''] = [_video('Movie.mkv')];
      source.unavailable = 1;
      final t = await finish(await files.enqueue(a, '', _options));
      expect(source.calls, ['', '']);
      expect(t.success, 1);
    },
  );

  test('cancelling alone bounds history, including on relaunch', () async {
    files.setForeground(false);
    final paused = await files.enqueue(a, 'saved', _options);
    await files.pause(paused.id);
    for (var i = 0; i < 52; i++) {
      final pending = await files.enqueue(a, 'cancelled', _options);
      await files.cancel(pending.id);
    }
    expect(files.tasks, hasLength(51));
    expect(await store.tasks(), hasLength(51));
    expect(alerts.finished, isEmpty);
    for (var i = 0; i < 3; i++) {
      final old = await store.enqueue('a', 'old', _options);
      await store.transition(old.id, ScrapeStatus.cancelled);
    }
    files.dispose();
    await files.settled;
    await db.close();
    db = openDatabase();
    files = makeService();
    store = ScrapeStore(db, files.catalog);
    await files.ready();
    expect(files.tasks, hasLength(51));
    expect(await store.tasks(), hasLength(51));
    expect(files.task(paused.id)?.status, ScrapeStatus.paused);
    expect(source.calls, isEmpty);
  });

  test('retention does not evict a paused task', () async {
    final paused = await store.enqueue('a', 'saved', _options);
    await store.transition(paused.id, ScrapeStatus.paused);
    for (int i = 0; i < 56; i++) {
      final item = await store.enqueue('a', 'test', _options);
      await store.transition(item.id, ScrapeStatus.cancelled);
    }
    final pruned = await store.prune('a');
    expect(pruned, hasLength(6));
    expect(await store.tasks(), hasLength(51));
    expect((await store.task(paused.id)).status, ScrapeStatus.paused);
  });

  test('rollback restores catalog and checkpoints together', () async {
    final item = await store.enqueue('a', '', _options);
    final t = await store.start(item.id);
    final database = await db.open();
    await database.execute(
      """CREATE TRIGGER fail_checkpoint BEFORE INSERT ON scrape_video
      BEGIN SELECT RAISE(ABORT, 'test checkpoint failure'); END""",
    );
    await expectLater(
      store.scanBatch(t, [_video('Never.mp4')], RequestScope()),
      throwsA(isA<DatabaseException>()),
    );
    expect((await database.query('fc_file')), isEmpty);
    expect((await store.task(t.id)).total, 0);
    await database.execute('DROP TRIGGER fail_checkpoint');
    await store.recover(t.id);
    expect((await store.start(t.id)).status, ScrapeStatus.scanning);
  });

  test('v1 migration preserves the queue and enables stable directory IDs', () async {
    final path = '${dir.path}/older.db';
    final old = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE scrape_directory(task TEXT, path TEXT, done INTEGER)',
          );
          await db.insert('scrape_directory', {
            'task': 'scan',
            'path': '已有目录',
            'done': 0,
          });
          await db.execute(
            'CREATE TABLE scrape_video(task TEXT,path TEXT,result TEXT)',
          );
          await db.insert('scrape_video', {'task': 'scan', 'path': '电影.mkv'});
          await db.execute(
            'CREATE TABLE fc_file(fingerprint TEXT,matched TEXT)',
          );
          await db.execute('CREATE TABLE fc_item(userdata TEXT)');
          await db.insert('fc_file', {'fingerprint': 'original'});
          await db.insert('fc_item', {'userdata': '{"RunTimeTicks":1234}'});
        },
      ),
    );
    await old.close();
    final upgraded = FileDatabase(path: path, factory: databaseFactoryFfi);
    try {
      final db = await upgraded.open();
      expect(await db.getVersion(), 2);
      expect((await db.query('scrape_directory')).single, {
        'task': 'scan',
        'path': '已有目录',
        'done': 0,
        'remote_id': null,
      });
      expect((await db.query('scrape_video')).single, {
        'task': 'scan',
        'path': '电影.mkv',
        'result': null,
        'revision': 0,
      });
      final file = (await db.query('fc_file')).single;
      expect(file['direct_fingerprint'], 'original');
      expect(file['revision'], 0);
      expect((await db.query('fc_item')).single['measured'], 1234);
      expect(await db.query('fc_playback'), isEmpty);
      expect(
        (await db.rawQuery('PRAGMA secure_delete')).single.values.single,
        1,
      );
      expect(
        (await db.rawQuery('PRAGMA foreign_keys')).single.values.single,
        1,
      );
    } finally {
      await upgraded.close();
    }
  });

  test(
    'database refuses an unknown future schema without destructive downgrade',
    () async {
      final path = '${dir.path}/later.db';
      final newer = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 19,
          onCreate: (db, _) => db.execute('CREATE TABLE unchanged(x INTEGER)'),
        ),
      );
      await newer.close();
      final old = FileDatabase(path: path, factory: databaseFactoryFfi);
      await expectLater(old.open(), throwsA(isA<FileFailure>()));
      final fresh = await databaseFactoryFfi.openDatabase(path);
      expect(await fresh.getVersion(), 19);
      expect(await fresh.query('unchanged'), isEmpty);
      await fresh.close();
    },
  );
}
