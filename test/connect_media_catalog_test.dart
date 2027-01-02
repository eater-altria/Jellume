import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/connect/media_resolver.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_library_api.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/file_playback.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _video = RemoteFile(
  path: '季一/合辑.mkv',
  isDirectory: false,
  size: 100,
  etag: 'one',
);
const _replaced = RemoteFile(
  path: '季一/合辑.mkv',
  isDirectory: false,
  size: 100,
  etag: 'two',
);
final _server = Server(
  id: 'tv',
  name: 'TV',
  address: 'https://nas.invalid/',
  protocol: 'webdav',
  userId: 'tv',
  userName: '',
  token: '',
  deviceId: 'device',
  fileSource: FileConnection.webDav(address: 'https://nas.invalid/'),
);

class _Provider extends Fake implements FileSystemProvider {
  RemoteFile current = _video;
  int stats = 0;
  @override
  Future<RemoteFile> stat(String path, RequestScope scope) async {
    stats++;
    return current;
  }

  @override
  Future<RemoteFile> resolvePlaybackSource(String path, RequestScope scope) =>
      stat(path, scope);
}

class _Files extends Fake implements FileMediaService {
  _Files(this.catalog);
  @override
  final FileCatalog catalog;
  final providerFixture = _Provider();
  @override
  FileSystemProvider provider(Server s) => providerFixture;
}

class _App extends Fake implements AppState {
  _App(FileCatalog catalog) : files = _Files(catalog);
  @override
  final _Files files;
  @override
  Server get active => _server;
  @override
  List<Server> get servers => [_server];
}

ConnectMediaReference _ref({int? episode}) => ConnectMediaReference.create(
  _server,
  MediaItem({
    'Id': 'other-db-id',
    'Type': episode == null ? 'Movie' : 'Episode',
    'FileDirect': episode == null,
    if (episode != null) ...{'IndexNumber': episode, 'ParentIndexNumber': 1},
    'MediaSources': [
      {'Id': 'other-source', 'Path': _video.path},
    ],
  }),
  'other-source',
  snapshot: _video,
);

void main() {
  sqfliteFfiInit();
  late Database db;
  late FileCatalog catalog;
  late _App app;
  late ConnectMediaResolver resolver;
  late List<String> prompts;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        singleInstance: false,
        version: 1,
        onCreate: (db, _) => FileCatalog.create(db),
      ),
    );
    catalog = FileCatalog(() async => db);
    await catalog.registerVideo('tv', _video);
    app = _App(catalog);
    prompts = [];
    resolver = ConnectMediaResolver(app, (title, choices) async {
      prompts.add(title);
      return choices.length - 1;
    }, RequestScope());
  });
  tearDown(() async => db.close());

  Future<void> scrape() async {
    await catalog.match(
      db,
      'tv',
      _video,
      MediaMatch(
        work: {
          'Type': 'Series',
          'Name': 'Series',
          'ProviderIds': {'Tmdb': '17'},
        },
        episodes: [
          for (final i in [1, 2])
            {
              'Name': 'Repeat',
              'Type': 'Episode',
              'ParentIndexNumber': 1,
              'IndexNumber': i,
            },
        ],
      ),
    );
  }

  test(
    'direct registration resolves repeatedly without a second physical mapping',
    () async {
      expect(await catalog.itemForPath('tv', _video.path), isNull);
      expect(await catalog.linkedVideos('other', _video.path), isNull);
      expect(await catalog.linkedVideos('tv', '季一/合辑.MKV'), isNull);
      final first = await resolver.resolve(_ref());
      expect(first.item.data['FileDirect'], true);
      expect((await resolver.resolve(_ref())).sourceId, first.sourceId);
      expect(prompts, isEmpty);
    },
  );
  test('links select the second same-name episode in the same file', () async {
    await scrape();
    final second = await resolver.resolve(_ref(episode: 2));
    expect(second.item.episodeNumber, 2);
    expect(second.item.id, isNot(await catalog.itemForPath('tv', _video.path)));
    expect(second.sourceId, second.item.sources.single['Id']);
    expect(prompts, isEmpty);
    await expectLater(
      resolver.resolve(_ref(episode: 3)),
      throwsA(isA<ConnectFailure>()),
    );
  });
  test(
    'both directions of direct to scraped require explicit confirmation',
    () async {
      final direct = await resolver.resolve(_ref(episode: 2));
      expect(direct.item.data['FileDirect'], true);
      await scrape();
      final selected = await resolver.resolve(_ref());
      expect(selected.item.episodeNumber, 2);
      expect(prompts, ['确认本机播放条目', '确认本机播放条目']);
    },
  );
  test('a replaced video cannot inherit links or history by path', () async {
    await scrape();
    app.files.providerFixture.current = _replaced;
    await expectLater(
      resolver.resolve(_ref(episode: 1)),
      throwsA(isA<ConnectFailure>()),
    );
    await catalog.observe(db, 'tv', 'next', [
      _replaced,
    ], ScrapeMode.incremental);
    await expectLater(
      catalog.linkedVideos('tv', _video.path),
      throwsA(isA<FileFailure>()),
    );
    expect(prompts, isEmpty);
  });

  test('queued file identity survives a progress patch and uses the normal playback stat', () async {
    final chosen = await resolver.resolve(_ref());
    final item = chosen.item.withUserData({'PlaybackPositionTicks': 42});
    final selected = item.sources.single;
    final api = FileLibraryApi(
      _server,
      identity: const ClientIdentity(),
      catalog: catalog,
      provider: app.files.providerFixture,
    );
    addTearDown(api.close);
    final provider = app.files.providerFixture;
    final before = provider.stats;
    Future<FilePlayback> open(Json source) => FilePlayback.resolve(
      api,
      {
        ...source,
        'MediaStreams': [
          {'Type': 'Video'},
        ],
      },
      RequestScope(),
      rule: 'none',
    );
    final initial = await open(selected);
    expect(provider.stats, before + 1);
    expect(initial.range.file.etag, 'one');
    expect(initial.source.containsKey(connectFileStamp), isFalse);
    expect(selected.containsKey(connectFileStamp), isTrue);
    final reference = ConnectMediaReference.create(
      _server,
      item,
      chosen.sourceId,
      snapshot: _video,
    );
    expect(reference.data, _ref().data);
    expect(reference.data.containsKey(connectFileStamp), isFalse);
    provider.current = _replaced;
    final changed = throwsA(
      isA<FileFailure>().having((e) => e.code, 'code', FileError.changed),
    );
    await expectLater(open(selected), changed);
    expect(provider.stats, before + 2);
    // An intervening catalog update must not let the new cut inherit the row.
    await catalog.registerVideo('tv', _replaced);
    await expectLater(open(selected), changed);
    expect(provider.stats, before + 2);
    final refreshed = (await catalog.item('tv', item.id)).sources.single;
    expect(refreshed.containsKey(connectFileStamp), isFalse);
    expect((await open(refreshed)).range.file.etag, 'two');
    expect(provider.stats, before + 3);
  });
}
