import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/artwork_cache.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_library_api.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_policy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/top_shelf.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/files/file_browser.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/mobile_shell.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart' show drain;
import 'support/player_route.dart';

Server _server(String id, [String device = 'test']) => Server(
  id: id,
  name: 'NAS',
  deviceId: device,
  userId: '',
  userName: '',
  token: '',
  protocol: 'webdav',
  address: 'https://fixture.invalid/dav/',
  fileSource: FileConnection.webDav(address: 'https://fixture.invalid/dav/'),
);
final _source = _server('library');
final _movie = MediaItem({
  'Id': 'movie',
  'Type': 'Movie',
  'Name': 'Feature',
  'MediaSources': [
    for (final id in ['A', 'B'])
      {'Id': id, 'Name': '$id.mkv', 'Path': '$id.mkv'},
  ],
});

class _Provider extends Fake implements FileSystemProvider {
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async => [
    for (final name in ['A.mkv', 'B.mkv'])
      RemoteFile(path: name, isDirectory: false, size: 12345),
  ];
}

class _Files extends ChangeNotifier with Fake implements FileMediaService {
  final versions = <String, int>{};
  @override
  int libraryVersion(String serverId) => versions[serverId] ?? 0;

  void update(String id) {
    versions[id] = libraryVersion(id) + 1;
    notifyListeners();
  }

  @override
  Future<MediaItem> registerVideo(
    Server server,
    RemoteFile file,
    RequestScope scope,
  ) async => _movie;
  @override
  Future<void> ready() async {}
  @override
  List<ScrapeTask> get tasks => [];
  @override
  FileSystemProvider provider(Server server) => _Provider();
  @override
  Future<Map<String, int>> folderCounts(
    Server s,
    String parent, {
    bool includeParent = false,
  }) async => {};
  @override
  Future<List<String>> roots(Server s) async => [];
}

class _Api extends FileLibraryApi {
  _Api(super.server)
    : super(
        identity: const ClientIdentity(),
        catalog: FileCatalog(
          () => throw StateError('unexpected database access'),
        ),
        provider: _Provider(),
      );
  bool failItem = false;
  final searches = <RequestScope>[];
  Future<MediaPage> Function()? results;

  @override
  Future<MediaItem> item(String id, RequestScope scope) async {
    if (failItem) throw const FileFailure(FileError.unavailable);
    return _movie;
  }

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
  @override
  Future<MediaPage> query(Json params, RequestScope scope) async {
    if (params['SearchTerm'] == 'Feature' &&
        params['IncludeItemTypes'] == 'Movie,Series,BoxSet') {
      searches.add(scope);
      if (results != null) return results!();
    }
    return MediaPage([], 0);
  }
}

class _App extends AppState {
  _App(super.preferences) {
    settings['showPreviewImage'] = false;
    selectSource(_source);
  }
  @override
  final _Files files = _Files();
  final apis = <Server, _Api>{};
  @override
  _Api api(Server server) => apis.putIfAbsent(server, () => _Api(server));
  void selectSource(Server server) {
    servers = [server];
    activeId = server.id;
    notifyListeners();
  }

  void previews(bool enabled) {
    settings['showPreviewImage'] = enabled;
    notifyListeners();
  }

  @override
  void dispose() {
    files.dispose();
    for (final api in apis.values) {
      api.close();
    }
    super.dispose();
  }
}

class _Cache extends ArtworkCache {
  final pending = Completer<Uint8List>();
  @override
  Future<String> keyFor(String url, String account) async => url;
  @override
  Future<Uint8List> load(
    String url,
    String key, {
    int? generation,
    Map<String, String> headers = const {},
    MediaHttpApproval? approvedServer,
    RequestScope? scope,
  }) async {
    expect(headers, isEmpty);
    return url.endsWith('/old.jpg')
        ? await pending.future
        : Uint8List.fromList([1]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _App app;
  late _Api api;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    app = _App(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    api = app.api(_source);
  });

  Future<void> mount(
    WidgetTester tester,
    Widget page, {
    bool tv = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = tv
        ? const Size(1280, 720)
        : const Size(480, 1000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: tv,
          appleTv: tv,
          child: MaterialApp(home: Scaffold(body: page)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('file detail opens and plays the requested second version', (
    tester,
  ) async {
    await mount(
      tester,
      FileBrowserPage(
        server: _source,
        active: true,
        bottomInset: 0,
        search: () {},
      ),
    );
    await tester.longPress(find.text('B.mkv'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('播放'));
    await tester.idle();
    expect(
      popPlayerRoute(tester.element(find.byType(DetailPage))).sourceId,
      'B',
    );
    await tester.pumpAndSettle();
  });

  testWidgets(
    'detail retry keeps a new selection instead of restoring the initial source',
    (tester) async {
      api.failItem = true;
      await mount(
        tester,
        DetailPage(server: _source, initial: _movie, initialSourceId: 'A'),
      );
      final second = find.widgetWithText(PressableCard, 'B.mkv');
      await tester.ensureVisible(second);
      await tester.pumpAndSettle();
      await tester.tap(second);
      await tester.pumpAndSettle();
      api.failItem = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsNothing);
      await tester.tap(find.text('播放'));
      await tester.idle();
      expect(
        popPlayerRoute(tester.element(find.byType(DetailPage))).sourceId,
        'B',
      );
      await tester.pumpAndSettle();
    },
  );

  Future<void> submit(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField), 'Feature');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'search refreshes an empty result and coalesces hidden index updates',
    (tester) async {
      Widget page(bool active) =>
          SearchHistoryPage(server: _source, active: active);
      await mount(tester, page(true));
      await submit(tester);
      expect(find.text('没有找到相关媒体'), findsOneWidget);
      api.results = () async => MediaPage([_movie], 1);
      app.files.update('other');
      await tester.pumpAndSettle();
      expect(api.searches, hasLength(1));
      app.files.update(_source.id);
      await tester.pumpAndSettle();
      expect(find.byType(MediaCard), findsOneWidget);
      await mount(tester, page(false));
      api.results = null;
      app.files.update(_source.id);
      app.files.update(_source.id);
      await tester.pumpAndSettle();
      expect(api.searches, hasLength(2));
      await mount(tester, page(true));
      expect(api.searches, hasLength(3));
      expect(find.byType(MediaCard), findsNothing);
      expect(find.text('没有找到相关媒体'), findsOneWidget);
    },
  );

  testWidgets(
    'a second correction cancels the previous refresh and ignores a late hit',
    (tester) async {
      await mount(tester, SearchHistoryPage(server: _source));
      await submit(tester);
      final stale = Completer<MediaPage>();
      api.results = () => stale.future;
      app.files.update(_source.id);
      final scope = api.searches.last;
      api.results = null;
      app.files.update(_source.id);
      expect(scope.cancelled, isTrue);
      stale.complete(MediaPage([_movie], 1));
      await tester.pumpAndSettle();
      expect(find.text('没有找到相关媒体'), findsOneWidget);
    },
  );

  testWidgets('Apple TV shell forwards the publisher to the file library', (
    tester,
  ) async {
    await mount(tester, const MobileShell(), tv: true);
    final browser = tester.widget<FileBrowserPage>(
      find.byType(FileBrowserPage),
    );
    expect(browser.topShelf, isNotNull);
    await tester.tap(find.text('媒体库'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<HomePage>(find.byType(HomePage)).topShelf,
      same(browser.topShelf),
    );
  });

  test(
    'Top Shelf ignores retired file sessions and respects preview opt-out',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final published = <String>[];
      messenger.setMockMethodCallHandler(TopShelfPublisher.channel, (
        call,
      ) async {
        if (call.method == 'selectAccount') return null;
        for (final item in call.arguments['items'] as List) {
          published.add(item['id'] as String);
        }
        return <int>[];
      });
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(TopShelfPublisher.channel, null),
      );
      final cache = _Cache();
      app.previews(true);
      final shelf = TopShelfPublisher(app, cache: cache);
      addTearDown(shelf.dispose);
      void publish(_Api source, String id) => shelf.publish(source, [
        MediaItem({
          'Id': id,
          'Name': id,
          'ImageTags': {'Primary': 'https://image.tmdb.org/t/p/w500/$id.jpg'},
        }),
      ], AppStrings.source);
      publish(api, 'old');
      await drain();
      final replacement = _server(_source.id, 'new');
      app.selectSource(replacement);
      cache.pending.complete(Uint8List.fromList([2]));
      await drain();
      publish(api, 'stale');
      await drain();
      publish(app.api(replacement), 'current');
      await drain();
      final other = _server('other');
      app.selectSource(other);
      publish(app.api(replacement), 'previous');
      await drain();
      publish(app.api(other), 'second');
      await drain();
      app.previews(false);
      publish(app.api(other), 'hidden');
      await drain();
      expect(published, ['current', 'second']);
    },
  );
}
