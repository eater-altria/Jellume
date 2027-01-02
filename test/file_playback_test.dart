import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_library_api.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/files/smb_provider.dart';
import 'package:jellume/core/files/webdav_provider.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/truehd_audio.dart';
import 'package:jellume/core/tvos_playback.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/file_playback.dart';
import 'package:jellume/player/file_range.dart';
import 'package:jellume/player/file_tracks.dart';
import 'package:jellume/player/media_connection.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/queue.dart';
import 'package:jellume/player/tvos_dolby_subtitles.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _path = '影片 中文/Film.2024.mp4';
const _sub = '影片 中文/Film.2024.zh.srt';
const _host = String.fromEnvironment('FILE_TEST_HOST');

class _Memory extends FileSystemProvider {
  _Memory()
    : super(
        FileConnection.smb(
          host: 'fixture.invalid',
          share: 'Media',
          guest: true,
        ),
      );
  final bytes = <String, List<int>>{
    _path: List.generate(65537, (i) => i % 251),
    _sub: utf8.encode('1\n00:00:00,000 --> 00:00:01,000\n测试\n'),
    '影片 中文/Other.zh.srt': [1],
  };
  final reads = <(String, int, int)>[];
  Completer<RequestScope>? stall;
  bool signalCancellation = false;
  Object? failure;
  bool shortRead = false;
  @override
  Future<void> connect(RequestScope scope) async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<List<RemoteFile>> listDirectory(String path, RequestScope scope) =>
      Future.wait(bytes.keys.map((key) => stat(key, scope)));
  @override
  Future<RemoteFile> stat(String path, RequestScope scope) async =>
      RemoteFile(path: path, isDirectory: false, size: bytes[path]!.length);
  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) async* {
    final stop = endExclusive ?? file.size!;
    reads.add((file.path, start, stop));
    if (stall case final waiter?) {
      waiter.complete(scope);
      await scope.whenCancelled;
      if (signalCancellation) throw const Cancelled();
      return;
    }
    if (failure case final error?) throw error;
    if (shortRead) return;
    for (var i = start; i < stop; i += 503) {
      scope.check();
      yield bytes[file.path]!.sublist(i, (i + 503).clamp(i, stop));
    }
  }
}

FileLibraryApi _api(FileSystemProvider provider, FileCatalog catalog) =>
    FileLibraryApi(
      Server(
        id: 'lab',
        name: 'fixture',
        address: provider.connection.address,
        protocol: provider.connection.protocol.name,
        userId: 'local',
        userName: '',
        token: '',
        deviceId: 'test',
        fileSource: provider.connection,
      ),
      identity: const ClientIdentity(),
      catalog: catalog,
      provider: provider,
    );

class _App extends AppState {
  _App(super.preferences, this.library) {
    servers = [library.server];
    activeId = library.server.id;
    settings['preferredSubtitleLanguage'] = 'off';
    settings['resumeFromLastPosition'] = true;
  }
  final FileLibraryApi library;
  @override
  MediaApi api(Server server) => library;
}

class _Tv extends AppleTvPlayer {
  _Tv(PlayerConfiguration configuration) : super(configuration: configuration);
  late Media input;
  final opens = <bool>[];
  List<AudioTrack> audio = [];
  String? caption;
  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    state = state.copyWith(track: state.track.copyWith(audio: track));
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (track.uri) {
      final text = await File.fromUri(Uri.parse(track.id)).readAsString();
      caption = TvAssCaptionFile(text).captions.single.text;
    }
    state = state.copyWith(
      track: state.track.copyWith(subtitle: track),
      tracks: Tracks(audio: audio, subtitle: [track]),
    );
  }

  @override
  Future<Json?> capabilities() async => {};
  @override
  Future<void> setSubtitleDelay(Duration delay) async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opens.add(useLocalDecoder);
    input = playable as Media;
    playbackRequested = play;
    state = PlayerState(
      tracks: Tracks(audio: audio),
      duration: const Duration(minutes: 10),
      playing: play,
      position: input.start ?? Duration.zero,
    );
  }

  @override
  Future<void> seek(Duration position) async =>
      state = state.copyWith(position: position);
  @override
  Future<void> stop() async => state = PlayerState();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database db;
  late FileCatalog catalog;
  late _Memory memory;
  late FileLibraryApi api;
  late RequestScope scope;
  setUp(() async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        singleInstance: false,
        version: 1,
        onCreate: (db, _) => FileCatalog.create(db),
      ),
    );
    addTearDown(db.close);
    catalog = FileCatalog(() async => db);
    memory = _Memory();
    api = _api(memory, catalog);
    scope = RequestScope();
    addTearDown(scope.cancel);
    addTearDown(api.close);
  });

  Future<Uri> openRelay(FileLibraryApi library) async {
    final file = await library.provider.stat(_path, scope);
    final relay = MediaRelay.file(
      library,
      FileRangeSource(library.provider, file),
      {'Container': 'mp4'},
    );
    addTearDown(relay.close);
    return relay.open();
  }

  test(
    'only the leased URL is readable and seeks return exact bytes',
    () async {
      final url = await openRelay(api);
      expect(url.host, '127.0.0.1');
      expect(url.hasQuery, isFalse);
      expect(url.toString(), isNot(contains('Film')));
      expect(
        (await http.get(url.replace(query: 'path=other'))).statusCode,
        404,
      );
      expect((await http.get(url.replace(path: '/other'))).statusCode, 404);
      expect((await http.post(url)).statusCode, 404);
      final head = await http.head(url);
      expect(head.headers['content-length'], '65537');
      expect(head.headers['accept-ranges'], 'bytes');
      expect(memory.reads, isEmpty);
      final bytes = memory.bytes[_path]!;
      expect((await http.get(url)).bodyBytes, bytes);
      await Future.wait([
        for (final (range, first, end) in [
          ('0-0', 0, 1),
          ('1024-8192', 1024, 8193),
          ('-13', 65524, 65537),
          ('65533-', 65533, 65537),
          ('65534-88888', 65534, 65537),
        ])
          http.get(url, headers: {'Range': 'bytes=$range'}).then((result) {
            expect(result.statusCode, 206);
            expect(
              result.headers['content-range'],
              'bytes $first-${end - 1}/65537',
            );
            expect(result.bodyBytes, bytes.sublist(first, end));
          }),
      ]);
      for (final invalid in [
        '65537-',
        '-0',
        '9-3',
        '0-3,4-9',
        '99999999999999999999999-',
      ]) {
        final response = await http.get(
          url,
          headers: {'Range': 'bytes=$invalid'},
        );
        expect(response.statusCode, 416);
        expect(response.headers['content-range'], 'bytes */65537');
      }
    },
  );

  for (final partial in [false, true]) {
    test(
      'closing the relay cancels a provider stalled before its first byte (range=$partial)',
      () async {
        final range = FileRangeSource(memory, await memory.stat(_path, scope));
        final relay = MediaRelay.file(api, range, {'Container': 'mp4'});
        addTearDown(relay.close);
        final url = await relay.open();
        memory.signalCancellation = partial;
        final stalled = memory.stall = Completer<RequestScope>();
        Future<void> fetch() async {
          try {
            final response = await http.get(
              url,
              headers: {if (partial) 'Range': 'bytes=4096-'},
            );
            expect(response.bodyBytes, isEmpty);
          } on http.ClientException {
            // Force-closing the listener can interrupt the HTTP response.
          }
        }

        final request = fetch();
        final work = await stalled.future;
        relay.close();
        await work.whenCancelled.timeout(const Duration(seconds: 2));
        await request;
        expect(relay.upstreamFailure, isNull);
      },
    );
  }

  test('repeated seeks release pending subscriptions and keep the connection usable', () async {
    final range = FileRangeSource(memory, await memory.stat(_path, scope));
    final connection = MediaConnection();
    addTearDown(connection.close);
    for (var i = 0; i < 64; i++) {
      final stalled = memory.stall = Completer<RequestScope>();
      memory.signalCancellation = i.isOdd;
      final stream = range.open(connection, 'GET', 'bytes=$i-', null);
      final subscription = stream.listen((_) => fail('stalled bytes'));
      final work = await stalled.future;
      await subscription.cancel().timeout(const Duration(seconds: 2));
      expect(work.cancelled, isTrue);
    }
    memory.stall = null;
    expect(
      await range
          .open(connection, 'GET', 'bytes=21-25', null)
          .expand((c) => c)
          .toList(),
      memory.bytes[_path]!.sublist(21, 26),
    );
  });

  test(
    'live provider errors and incomplete ranges are not cancellations',
    () async {
      final range = FileRangeSource(memory, await memory.stat(_path, scope));
      final connection = MediaConnection();
      addTearDown(connection.close);
      Future<void> read() =>
          range.open(connection, 'GET', 'bytes=10-19', null).drain<void>();
      for (final error in [
        const FileFailure(FileError.changed),
        const Cancelled(),
      ]) {
        memory.failure = error;
        await expectLater(read(), throwsA(same(error)));
      }
      memory.failure = null;
      memory.shortRead = true;
      await expectLater(
        read(),
        throwsA(
          isA<FileFailure>().having(
            (e) => e.code,
            'code',
            FileError.invalidRange,
          ),
        ),
      );
    },
  );

  test(
    'Apple TV uses only file bytes and restores persistent progress',
    () async {
      SharedPreferences.setMockInitialValues({});
      final app = _App(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final id = await catalog.registerVideo(
        'lab',
        await memory.stat(_path, scope),
      );
      await catalog.patchUserData('lab', id, {
        'PlaybackPositionTicks': 150000000,
      });
      final item = await catalog.item('lab', id);
      late _Tv player;
      final session = PlaybackSession(
        app: app,
        server: api.server,
        item: item,
        appleTv: true,
        appleTvPlayerFactory: (config) => player = _Tv(config),
      );
      addTearDown(() async {
        await session.stop();
        session.dispose();
      });
      await session.open(maxBitrate: 2000000, useBitratePreset: true);
      expect(session.error, isNull);
      expect(session.ready, isTrue);
      expect(session.transcode, isFalse);
      expect(player.input.start, const Duration(seconds: 15));
      expect(player.input.httpHeaders, isNull);
      final uri = Uri.parse(player.input.uri);
      expect(uri.host, '127.0.0.1');
      expect(
        (await http.get(uri, headers: {'Range': 'bytes=11-18'})).bodyBytes,
        memory.bytes[_path]!.sublist(11, 19),
      );
      final track = session.serverSubtitles.single;
      expect(track.language, 'zh');
      expect(await session.readSubtitle(track, scope), memory.bytes[_sub]);
      await session.seek(const Duration(seconds: 42));
      await session.stop();
      final stored = await catalog.item('lab', id);
      expect(stored.positionTicks, 420000000);
      expect(stored.duration, const Duration(minutes: 10));
      expect(stored.played, isFalse);
      await expectLater(
        http.get(uri),
        throwsA(anyOf(isA<http.ClientException>(), isA<SocketException>())),
      );
    },
  );

  test(
    'a retired session cannot replace progress from its successor',
    () async {
      final id = await catalog.registerVideo(
        'lab',
        await memory.stat(_path, scope),
      );
      final old = FileProgress(catalog, 'lab', id, sourceId: id);
      final active = FileProgress(catalog, 'lab', id, sourceId: id);
      active.save({'PlaybackPositionTicks': 500000000});
      old.save({'PlaybackPositionTicks': 100000000});
      await old.flush();
      await active.flush();
      expect((await catalog.item('lab', id)).positionTicks, 500000000);
    },
  );

  test('first match redirects live progress and completion counts once per playback', () async {
    final file = await memory.stat(_path, scope);
    final direct = await catalog.registerVideo('lab', file);
    final progress = FileProgress(catalog, 'lab', direct, sourceId: direct);
    final matched = (await catalog.match(
      db,
      'lab',
      file,
      const MediaMatch(
        work: {
          'Name': 'Movie',
          'Type': 'Movie',
          'ProviderIds': {'Tmdb': '1'},
        },
      ),
    ))!;
    progress.save({'PlaybackPositionTicks': 90000000, 'Played': false});
    await progress.flush();
    expect((await catalog.item('lab', matched)).positionTicks, 90000000);
    for (var plays = 1; plays <= 2; plays++) {
      final play = FileProgress(catalog, 'lab', matched, sourceId: direct);
      play.save({'Played': true});
      play.bind(direct);
      play.save({'Played': true});
      await play.flush();
      expect((await catalog.item('lab', matched)).userData['PlayCount'], plays);
    }
  });

  test(
    'only automatic continuation skips episodes in the actual version',
    () async {
      Future<String> add(String path, List<int> numbers) async {
        final file = RemoteFile(path: path, isDirectory: false, size: 500);
        await catalog.registerVideo('lab', file);
        return (await catalog.match(
          db,
          'lab',
          file,
          MediaMatch(
            work: {
              'Type': 'Series',
              'Name': 'Show',
              'ProviderIds': {'Tmdb': '1'},
            },
            episodes: [
              for (final n in numbers)
                {
                  'Type': 'Episode',
                  'Name': 'Ep $n',
                  'ParentIndexNumber': 1,
                  'IndexNumber': n,
                },
            ],
          ),
        ))!;
      }

      final first = await add('a.mkv', [1]);
      final single = string(
        (await catalog.item('lab', first)).sources.single['Id'],
      );
      final second = await add('b.mkv', [2]);
      await add('combined.mkv', [1, 2]);
      final third = await add('c.mkv', [3]);
      final items = await Future.wait([
        for (final id in [first, second, third]) catalog.item('lab', id),
      ]);
      final playing = items.first;
      final combined = string(
        playing.sources.singleWhere((e) => e['Id'] != single)['Id'],
      );
      final queue = PlaybackQueue(api, playing, items);
      addTearDown(queue.dispose);
      expect(queue.automaticNext(playing, sourceId: combined)?.id, third);
      expect(queue.automaticNext(playing, sourceId: single)?.id, second);
      expect(queue.adjacent(1)?.id, second);
      final progress = FileProgress(catalog, 'lab', first, sourceId: single);
      progress.save({'Played': false, 'PlaybackPositionTicks': 100});
      progress.bind(combined);
      progress.save({'Played': true});
      await progress.flush();
      expect((await catalog.item('lab', second)).played, isTrue);
      expect((await catalog.item('lab', second)).userData['PlayCount'], 1);
    },
  );

  test(
    'large folders match regional sidecars and ignore accessibility flags',
    () async {
      for (var i = 0; i < 600; i++) {
        memory.bytes['影片 中文/Other$i.zh.srt'] = [1];
      }
      final names = {
        'Film.2024.zh.srt': 'zh',
        'Film.2024.zh-CN.forced.srt': 'zh-Hans',
        'Film.2024.default.CHT.ass': 'zh-Hant',
        'Film.2024.en.sdh.vtt': 'en',
        'Film.2024.jpn.ssa': 'ja',
        'Film.2024.srt': '',
      };
      for (final name in names.keys) {
        memory.bytes['影片 中文/$name'] = [1];
      }
      final id = await catalog.registerVideo(
        'lab',
        await memory.stat(_path, scope),
      );
      final output = await FilePlayback.resolve(
        api,
        {'Id': id},
        scope,
        rule: 'sameFolderSameName',
      );
      expect({
        for (final track in output.tracks(apple: true))
          track.title: track.language,
      }, names);
    },
  );

  test(
    'paired VobSub files stay hidden, independent text sub remains selectable',
    () async {
      memory.bytes.remove(_sub);
      memory.bytes['影片 中文/Film.2024.idx'] = [1];
      memory.bytes['影片 中文/Film.2024.SUB'] = [2];
      memory.bytes['影片 中文/Film.2024.text.sub'] = ascii.encode('{1}{2}Text');
      final id = await catalog.registerVideo(
        'lab',
        await memory.stat(_path, scope),
      );
      final resolved = await FilePlayback.resolve(
        api,
        {'Id': id},
        scope,
        rule: 'sameFolderSameName',
      );
      final only = resolved.tracks(apple: false).single;
      expect(only.title, 'Film.2024.text.sub');
      expect(
        await resolved.readSubtitle(only, scope),
        ascii.encode('{1}{2}Text'),
      );
      expect(resolved.tracks(apple: true), isEmpty);
    },
  );

  test(
    'Apple TV selects Japanese on first MP4 open and installs ASS',
    () async {
      List<int> box(String type, List<int> payload) => [
        ...(ByteData(4)..setUint32(0, payload.length + 8)).buffer.asUint8List(),
        ...ascii.encode(type),
        ...payload,
      ];
      List<int> track(
        String handler,
        String codec, {
        int version = 0,
        String? language,
        String? title,
      }) {
        final packed = language?.codeUnits.fold<int>(
          0,
          (bits, c) => (bits << 5) | (c - 96),
        );
        final entry = handler == 'soun'
            ? [...List.filled(16, 0), 0, 2, ...List.filled(10, 0)]
            : List.filled(78, 0);
        final table = box(
          'stbl',
          box('stsd', [...List.filled(8, 0), ...box(codec, entry)]),
        );
        return box('trak', [
          ...box('mdia', [
            if (packed != null)
              ...box('mdhd', [
                version,
                ...List.filled(version == 0 ? 19 : 31, 0),
                packed >> 8,
                packed & 255,
                0,
                0,
              ]),
            ...box('hdlr', [...List.filled(8, 0), ...ascii.encode(handler)]),
            ...box('minf', table),
          ]),
          if (title != null) ...box('udta', box('name', utf8.encode(title))),
        ]);
      }

      final english = track('soun', 'mp4a', language: 'eng', title: 'English');
      final japanese = track('soun', 'mp4a', version: 1, language: 'jpn');
      final video = track('vide', 'avc1');
      memory.bytes[_path] = box('moov', [...video, ...english, ...japanese]);
      memory.bytes.remove(_sub);
      memory.bytes['影片 中文/Film.2024.ass'] = utf8.encode(
        '[Events]\nDialogue: 0,0:00:01.05,0:00:02.50,Default,,0,0,0,,Line, two',
      );
      final id = await catalog.registerVideo(
        'lab',
        await memory.stat(_path, scope),
      );
      SharedPreferences.setMockInitialValues({});
      final app = _App(await SharedPreferences.getInstance(), api);
      app.settings['preferredAudioLanguage'] = 'ja';
      addTearDown(app.dispose);
      late _Tv player;
      final session = PlaybackSession(
        app: app,
        server: api.server,
        item: await catalog.item('lab', id),
        appleTv: true,
        appleTvPlayerFactory: (config) => player = _Tv(config)
          ..audio = [
            AudioTrack('av:1', null, 'en'),
            AudioTrack('av:2', null, 'ja'),
          ],
      );
      addTearDown(() async {
        await session.stop();
        session.dispose();
      });
      await session.open();
      expect(session.error, isNull);
      expect(player.opens, [false]);
      expect(player.state.track.audio.id, 'av:2');
      final streams = objects(session.source!['MediaStreams']);
      expect(streams[1]['Language'], 'eng');
      expect(streams[1]['Title'], 'English');
      expect(streams[2]['Language'], 'jpn');
      await session.selectServerSubtitle(session.serverSubtitles.single);
      expect(player.caption, 'Line, two');
      player.state = player.state.copyWith(completed: true);
      session.reportProgress();
      session.reportProgress();
      await session.stop();
      expect((await catalog.item('lab', id)).userData['PlayCount'], 1);
      final ambiguous = mp4Tracks(
        Uint8List.fromList([...video, ...japanese, ...japanese]),
      );
      final plan = originalTvPlan(
        {'Container': 'mp4', 'MediaStreams': ambiguous},
        Uri.parse('jellume:original'),
        minimumStage: TvPlaybackStage.direct,
        preferHardware: true,
      );
      expect(plan.stage, TvPlaybackStage.local);
      final fallback = mp4Tracks(
        Uint8List.fromList([
          ...video,
          ...track('soun', 'mlpa', language: 'eng'),
          ...english,
        ]),
      );
      expect(
        TrueHdRecovery.forTrack(
          {'MediaStreams': fallback},
          '1',
          explicit: false,
        )?.alternateTrack,
        '2',
      );
    },
  );

  test(
    'MP4 tail metadata is located by size without downloading mdat',
    () async {
      List<int> box(String type, List<int> payload) => [
        ...(ByteData(4)..setUint32(0, payload.length + 8)).buffer.asUint8List(),
        ...ascii.encode(type),
        ...payload,
      ];
      final sample = box('hvc1', [
        ...List.filled(24, 0),
        7,
        128,
        4,
        56,
        ...List.filled(50, 0),
        ...box('dvvC', [1, 0, 16, 5, 16]),
      ]);
      final table = box('stbl', box('stsd', [...List.filled(8, 0), ...sample]));
      final media = box('mdia', [
        ...box('hdlr', [...List.filled(8, 0), ...ascii.encode('vide')]),
        ...box('minf', table),
      ]);
      final payload = box('mdat', List.filled(300000, 0));
      memory.bytes[_path] = [...payload, ...box('moov', box('trak', media))];
      final file = await memory.stat(_path, scope);
      final tracks = await probeFileTracks(memory, file, scope);
      expect(tracks.single['DvProfile'], 8);
      expect(tracks.single['Width'], 1920);
      expect(memory.reads.last.$2, payload.length);
    },
  );

  test('bounded Matroska metadata keeps Dolby and TrueHD audio ordinals', () {
    List<int> field(List<int> id, List<int> value) => [
      ...id,
      0x80 | value.length,
      ...value,
    ];
    List<int> entry(int type, String codec, [List<int> extra = const []]) =>
        field(
          [0xae],
          [
            ...field([0x83], [type]),
            ...field([0x86], ascii.encode(codec)),
            ...extra,
          ],
        );
    final data = Uint8List.fromList([
      0x18,
      0x53,
      0x80,
      0x67,
      0xff,
      ...field(
        [0x16, 0x54, 0xae, 0x6b],
        [
          ...entry(
            1,
            'V_MPEGH/ISO/HEVC',
            field(
              [0x41, 0xe4],
              [
                ...field([0x41, 0xe7], ascii.encode('dvcC')),
                ...field([0x41, 0xed], [1, 0, 14, 7, 96]),
              ],
            ),
          ),
          ...entry(
            2,
            'A_TRUEHD',
            field([0x22, 0xb5, 0x9c], ascii.encode('eng')),
          ),
          ...entry(2, 'A_AC3', field([0x22, 0xb5, 0x9c], ascii.encode('eng'))),
        ],
      ),
    ]);
    final streams = matroskaTracks(data);
    expect(streams.first['DvProfile'], 7);
    final source = {'MediaStreams': streams, 'Container': 'mkv'};
    expect(
      TrueHdRecovery.forTrack(source, '1', explicit: false)?.alternateTrack,
      '2',
    );
    expect(
      originalTvPlan(
        source,
        Uri.parse('jellume:original'),
        minimumStage: TvPlaybackStage.direct,
        preferHardware: true,
        capabilities: {
          'hevcHardware': true,
          'dolbyVision': true,
          'dolbyHls': true,
        },
      ).dolbyHls,
      isTrue,
    );
  });

  for (final smb in [false, true]) {
    test(
      'fixture ${smb ? 'SMB' : 'WebDAV'} seeks through the player listener',
      () async {
        final FileSystemProvider provider = smb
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
        addTearDown(provider.disconnect);
        final library = _api(provider, catalog);
        addTearDown(library.close);
        final file = await provider.stat(_path, scope);
        final id = await catalog.registerVideo('lab', file);
        final item = await catalog.item('lab', id);
        final resolved = await FilePlayback.resolve(
          library,
          item.sources.single,
          scope,
          rule: 'sameFolderSameName',
        );
        final track = resolved.tracks(apple: false).single;
        final sub = await provider.resolvePlaybackSource(_sub, scope);
        expect(
          await resolved.readSubtitle(track, scope),
          await provider.readRange(sub, 0, sub.size!, scope),
        );
        final url = await openRelay(library);
        for (final start in [0, file.size! ~/ 2, file.size! - 64]) {
          final result = await http.get(
            url,
            headers: {'Range': 'bytes=$start-${start + 63}'},
          );
          expect(result.statusCode, 206);
          expect(
            result.bodyBytes,
            await provider.readRange(file, start, 64, scope),
          );
        }
      },
      skip: _host != '127.0.0.1',
    );
  }
}
