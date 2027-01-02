import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_library_api.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/scrape_notifications.dart';
import 'package:jellume/core/files/smb_provider.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/files/webdav_provider.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/player/file_playback.dart';
import 'package:jellume/player/file_range.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// flutter test -r expanded --dart-define=FILE_TEST_HOST=127.0.0.1
//   --dart-define=FILE_RELAY_BENCH=true test/file_relay_performance_test.dart
// Optional FILE_TEST_STRESS=true requires the STRESS=1 fixture. Only the
// sustained stream then uses large.bin. Real MP4 seeks still verify offsets.
const _host = String.fromEnvironment('FILE_TEST_HOST');
const _enabled =
    _host == '127.0.0.1' && bool.fromEnvironment('FILE_RELAY_BENCH');
const _stress = bool.fromEnvironment('FILE_TEST_STRESS');
final _seconds = max(
  30,
  const int.fromEnvironment('FILE_RELAY_SECONDS', defaultValue: 30),
);
const _mib = 1024 * 1024;
const _rate = 12 * _mib;
const _film = '影片 中文/Film.2024.mp4';
const _root = 'relay-bench';
const _show = '合成剧场';
const _idle = Duration(seconds: 25);

class _Notifications extends Fake implements ScrapeNotifications {
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> begin(ScrapeTask task, AppStrings strings) async => false;
  @override
  Future<void> progress(ScrapeTask task, AppStrings strings) async {}
  @override
  Future<void> clear(String id) async {}
  @override
  Future<void> finish(ScrapeTask task, AppStrings strings) async {}
  @override
  void dispose() {}
}

// The fixture contains one movie. Expand each real directory listing into
// one synthetic season while sharing the playback provider and socket pool.
class _Fixture extends FileSystemProvider {
  _Fixture(this.remote) : super(remote.connection);
  final FileSystemProvider remote;
  int directories = 0;
  Future<void>? _closing;

  @override
  Future<void> connect(RequestScope scope) => remote.connect(scope);
  @override
  Future<void> disconnect() => _closing ??= remote.disconnect();
  @override
  Future<RemoteFile> stat(String path, RequestScope scope) =>
      remote.stat(path, scope);
  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) => remote.openRead(file, scope, start: start, endExclusive: endExclusive);
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async {
    if (path == _root) {
      return [
        for (var s = 1; s <= 50; s++)
          RemoteFile(
            path: '$_root/${s.toString().padLeft(2, '0')}',
            isDirectory: true,
          ),
      ];
    }
    if (!path.startsWith('$_root/')) return remote.listDirectory(path, scope);
    final entries = await remote.listDirectory(RemotePath.parent(_film), scope);
    final film = entries.singleWhere((entry) => entry.path == _film);
    directories++;
    final season = RemotePath.name(path);
    return [
      for (var ep = 1; ep <= 20; ep++)
        RemoteFile(
          path: '$path/$_show.S${season}E${ep.toString().padLeft(2, '0')}.mp4',
          isDirectory: false,
          size: film.size,
        ),
    ];
  }
}

class _Metadata {
  int requests = 0, unexpected = 0;
  Future<http.Response> respond(http.Request request) async {
    requests++;
    http.Response json(Json data) => http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    const show = {
      'id': 1,
      'name': _show,
      'overview': _show,
      'first_air_date': '2024-01-01',
    };
    if (request.url.host == 'api.themoviedb.org' && request.method == 'GET') {
      switch (request.url.pathSegments) {
        case ['3', 'search', 'tv']
            when request.url.queryParameters['query'] == _show:
          return json({
            'results': [show],
          });
        case ['3', 'tv', '1']:
          return json(show);
        case ['3', 'tv', '1', 'season', final number]:
          final s = int.parse(number);
          return json({
            'id': 100 + s,
            'season_number': s,
            'name': 'Season $s',
            'overview': _show,
            'episodes': [
              for (var e = 1; e <= 20; e++)
                {
                  'id': s * 100 + e,
                  'show_id': 1,
                  'season_number': s,
                  'episode_number': e,
                  'name': 'Episode $e',
                  'overview': _show,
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

class _Asset {
  _Asset(this.uri, this.size, [this.reference]);
  final Uri uri;
  final int size;
  final Uint8List? reference;

  Future<HttpClientResponse> range(
    HttpClient client,
    int start,
    int length,
  ) async {
    final last = start + length - 1;
    final request = await client.getUrl(uri).timeout(_idle);
    request.followRedirects = false;
    request.headers.set('Range', 'bytes=$start-$last');
    final response = await request.close().timeout(_idle);
    expect(response.statusCode, 206);
    expect(response.headers.value('content-range'), 'bytes $start-$last/$size');
    expect(response.contentLength, length);
    return response;
  }

  void verify(List<int> bytes, int offset) {
    final data = reference;
    if (offset + bytes.length > size) fail('Unexpected extra bytes');
    for (var i = 0; i < bytes.length; i++) {
      final at = offset + i;
      final expected = data != null
          ? data[at]
          : at < (1 << 32)
          ? 0
          : 'end'.codeUnitAt(at - (1 << 32));
      if (bytes[i] != expected) fail('Incorrect relay byte at $at');
    }
  }

  Future<({int first, int total})> seek(
    HttpClient client,
    int start,
    int length,
  ) async {
    final time = Stopwatch()..start();
    final response = await range(client, start, length);
    int? first;
    var received = 0;
    await for (final bytes in response.timeout(_idle)) {
      if (bytes.isEmpty) continue;
      first ??= time.elapsedMicroseconds;
      verify(bytes, start + received);
      received += bytes.length;
    }
    expect(received, length);
    return (first: first!, total: time.elapsedMicroseconds);
  }
}

Future<Json> _seeks(HttpClient client, _Asset movie, Stopwatch time) async {
  final random = Random(5277);
  final first = <int>[], total = <int>[];
  var verified = 0;
  while (time.elapsed.inSeconds < _seconds) {
    final next = time.elapsed + const Duration(seconds: 1);
    await Future.wait(
      List.generate(3, (i) async {
        final length = [4096, 65536, 262144][i];
        final start = random.nextInt(movie.size - length + 1);
        final sample = await movie.seek(client, start, length);
        first.add(sample.first);
        total.add(sample.total);
        verified += length;
      }),
    );
    if (next > time.elapsed) await Future<void>.delayed(next - time.elapsed);
  }
  int percentile(List<int> samples, double q) =>
      samples[(q * samples.length).ceil() - 1];
  first.sort();
  total.sort();
  expect(total.length, greaterThanOrEqualTo(6));
  return {
    'seekConcurrency': 3,
    'seekCount': total.length,
    'seekVerifiedBytes': verified,
    'seekFirstByteP95Us': percentile(first, .95),
    'seekP50Us': percentile(total, .50),
    'seekP95Us': percentile(total, .95),
    'seekMaxUs': total.last,
  };
}

// Use consumption deadlines, not a fixed delay per callback (chunk sizes
// differ across protocols). Never accumulate response bodies or a catch-up
// backlog after a stall. Count the time waiting for data separately from
// intentional pauses, including waits at the start of each new range.
Future<Json> _consume(HttpClient client, _Asset asset, Stopwatch time) async {
  var verified = 0, maxWait = 0, stalls = 0, requests = 0, deadline = 0;
  var waitedFrom = time.elapsedMicroseconds;
  var lastDelivery = waitedFrom, maxDeliveryGap = 0, pacingUs = 0;
  var offset = 0;
  while (time.elapsed.inSeconds < _seconds) {
    final remainingUs = _seconds * 1000000 - time.elapsedMicroseconds;
    final remainingBytes = max(65536, remainingUs * _rate ~/ 1000000);
    final length = min(asset.size - offset, min(64 * _mib, remainingBytes));
    final response = await asset.range(client, offset, length);
    requests++;
    var received = 0;
    await for (final bytes in response.timeout(_idle)) {
      if (bytes.isEmpty) continue;
      final now = time.elapsedMicroseconds;
      maxDeliveryGap = max(maxDeliveryGap, now - lastDelivery);
      lastDelivery = now;
      final gap = now - waitedFrom;
      maxWait = max(maxWait, gap);
      if (gap >= 100000) stalls++;
      asset.verify(bytes, offset + received);
      received += bytes.length;
      verified += bytes.length;
      deadline = max(deadline, now - 20000) + bytes.length * 1000000 ~/ _rate;
      final delay = deadline - time.elapsedMicroseconds;
      if (delay >= 2000) {
        final pausedAt = time.elapsedMicroseconds;
        await Future<void>.delayed(Duration(microseconds: delay));
        pacingUs += time.elapsedMicroseconds - pausedAt;
      }
      waitedFrom = time.elapsedMicroseconds;
    }
    expect(received, length);
    offset = (offset + length) % asset.size;
  }
  final elapsed = time.elapsedMicroseconds;
  expect(verified, greaterThan(0));
  return {
    'streamAsset': asset.reference == null ? 'large.bin' : 'loopedMp4',
    'streamRequests': requests,
    'streamDurationUs': elapsed,
    'streamVerifiedBytes': verified,
    'targetMiBps': _rate / _mib,
    'deliveredMiBps': verified * 1000000 / elapsed / _mib,
    'consumerPacingUs': pacingUs,
    'maxDeliveryGapUs': maxDeliveryGap,
    'maxUnpacedGapUs': maxWait,
    'unpacedGapsAtLeast100ms': stalls,
  };
}

FileSystemProvider _remote(bool smb) => smb
    ? SmbProvider(
        FileConnection.smb(
          host: _host,
          port: 5445,
          share: 'Media',
          username: 'fixture',
          password: 'fixture-pass',
        ),
      )
    : WebDavProvider(
        FileConnection.webDav(
          address: 'http://$_host:5268/dav/',
          username: 'fixture',
          password: 'fixture-pass',
        ),
      );

Future<void> _run(bool smb, bool load) async {
  final dir = await Directory.systemTemp.createTemp('relay-benchmark-');
  addTearDown(() => dir.delete(recursive: true));
  final db = FileDatabase(
    path: '${dir.path}/fixture.db',
    factory: databaseFactoryFfi,
  );
  final fixture = _Fixture(_remote(smb));
  final connection = fixture.connection;
  final server = Server(
    id: 'fixture',
    name: 'fixture',
    address: connection.address,
    protocol: connection.protocol.name,
    userId: 'local',
    userName: '',
    token: '',
    deviceId: 'test',
    fileSource: connection,
  );
  final metadata = _Metadata();
  FlutterSecureStorage.setMockInitialValues({
    'media.tmdb.read.v1': 'synthetic',
  });
  addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
  final service = FileMediaService(
    secure: const FlutterSecureStorage(),
    servers: () => [server],
    strings: () => AppStrings.source,
    artworkAccount: (_) => 'fixture',
    database: db,
    notifications: _Notifications(),
    providerFactory: (_) => fixture,
    metadataFactory: (token) =>
        TmdbClient(token: token, client: MockClient(metadata.respond)),
  );
  ScrapeTask? job;
  addTearDown(() async {
    try {
      if (job != null && service.task(job.id)?.active == true) {
        await service.cancel(job.id);
      }
      await service.settled;
    } finally {
      service.setPlaying(false);
      await fixture.disconnect();
      await db.close();
      service.dispose();
    }
  });
  await service.ready();
  final scope = RequestScope();
  addTearDown(scope.cancel);
  final api = FileLibraryApi(
    server,
    identity: const ClientIdentity(),
    catalog: service.catalog,
    provider: service.provider(server),
  );
  addTearDown(api.close);
  final file = await fixture.resolvePlaybackSource(_film, scope);
  expect(file.size, inInclusiveRange(262144, 16 * _mib));
  final item = await service.registerVideo(server, file, scope);
  // Bounded independent reference read outside timed sections. This is a
  // warm connection benchmark and does not measure the first NAS login.
  final reference = await fixture.readRange(file, 0, file.size!, scope);
  expect(ascii.decode(reference.sublist(4, 8)), 'ftyp');
  service.setPlaying(true);
  if (load) {
    job = await service.enqueue(
      server,
      _root,
      const ScrapeOptions(kind: MediaKind.tv, posters: false, backdrops: false),
    );
  }
  final startup = Stopwatch()..start();
  final filePlayback = await FilePlayback.resolve(
    api,
    item.sources.single,
    scope,
    rule: 'sameFolderSameName',
  );
  final resolveUs = startup.elapsedMicroseconds;
  final relay = MediaRelay.file(api, filePlayback.range, filePlayback.source);
  addTearDown(relay.close);
  final movie = _Asset(await relay.open(), file.size!, reference);
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  addTearDown(() => client.close(force: true));
  expect(movie.uri.host, _host);
  final openUs = startup.elapsedMicroseconds;
  final first = await movie.seek(client, 0, 65536);
  var stream = movie;
  if (_stress) {
    final sparse = await fixture.resolvePlaybackSource('large.bin', scope);
    expect(sparse.size, (1 << 32) + 3);
    final largeRelay = MediaRelay.file(api, FileRangeSource(fixture, sparse), {
      'Container': 'bin',
    });
    addTearDown(largeRelay.close);
    stream = _Asset(await largeRelay.open(), sparse.size!);
    await stream.seek(client, (1 << 32) - 4096, 4099);
  }
  final baseline = ProcessInfo.currentRss;
  var peak = baseline;
  final rss = Timer.periodic(const Duration(milliseconds: 250), (_) {
    peak = max(peak, ProcessInfo.currentRss);
  });
  final elapsed = Stopwatch()..start();
  final before = job == null ? null : service.task(job.id);
  late final List<Json> measured;
  try {
    measured = await Future.wait([
      _consume(client, stream, elapsed),
      _seeks(client, movie, elapsed),
    ]);
  } finally {
    elapsed.stop();
    rss.cancel();
  }
  final after = job == null ? null : service.task(job.id);
  final metrics = {
    'protocol': server.protocol,
    'mode': load ? 'scraping' : 'alone',
    'measurement': 'warm-provider-loopback-relay',
    'nativeDecode': false,
    'movieBytes': movie.size,
    'resolveUs': resolveUs,
    'requestFirstByteUs': first.first,
    'resolveToFirstByteUs': openUs + first.first,
    ...measured.first,
    ...measured.last,
    'startRssBytes': baseline,
    'sampledPeakRssBytes': peak,
    'scrapeEpisodes': load ? 1000 : 0,
    'scrapeStatus': after?.status.name,
    'scrapeStatusAtStart': before?.status.name,
    'directoryReads': fixture.directories,
    'tmdbMockRequests': metadata.requests,
    'scanned': after?.scanned,
    'processedAtStart': before?.processed,
    'success': after?.success,
    'failed': after?.failed,
    'pending': after?.pending,
  };
  // ignore: avoid_print
  print('FILE_RELAY_BENCH ${jsonEncode(metrics)}');
  expect(metadata.unexpected, 0);
  if (load) {
    expect(after!.status, anyOf(ScrapeStatus.scraping, ScrapeStatus.completed));
    expect(fixture.directories, greaterThanOrEqualTo(50));
    expect(after.scanned, 1000);
    expect(after.total, 1000);
    expect(after.directoryErrors, 0);
    expect(after.failed + after.pending, 0);
    expect(after.success, greaterThan(before!.success));
    expect(metadata.requests, greaterThan(0));
  } else {
    expect(metadata.requests, 0);
    expect(fixture.directories, 0);
  }
}

void main() {
  if (_enabled) sqfliteFfiInit();
  for (final smb in [false, true]) {
    for (final load in [false, true]) {
      test(
        'FILE_RELAY_BENCH ${smb ? 'SMB' : 'WebDAV'} ${load ? 'scraping' : 'alone'}',
        () => _run(smb, load),
        skip: !_enabled,
        timeout: Timeout(Duration(seconds: _seconds + 150)),
      );
    }
  }
}
