part of 'connect_navigation_test.dart';

final _server = Server(
  id: 'file-fixture',
  name: 'Fixture',
  address: 'https://example.invalid/dav/',
  protocol: 'webdav',
  userId: '',
  userName: '',
  token: '',
  deviceId: 'test',
  fileSource: FileConnection.webDav(address: 'https://example.invalid/dav/'),
);

class _Provider extends Fake implements FileSystemProvider {
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async => [
    if (path.isEmpty)
      RemoteFile(path: 'Dir', isDirectory: true)
    else
      RemoteFile(path: 'Dir/Film.mp4', isDirectory: false),
  ];
}

class _Files extends ChangeNotifier with Fake implements FileMediaService {
  final saved = <String>[];
  @override
  FileSystemProvider provider(Server server) => _Provider();
  @override
  int libraryVersion(String serverId) => 0;
  @override
  List<ScrapeTask> get tasks => [];
  @override
  Future<void> ready() async {}
  @override
  Future<Map<String, int>> folderCounts(
    Server server,
    String parent, {
    bool includeParent = false,
  }) async => {};
  @override
  Future<List<String>> roots(Server server) async => saved;
  @override
  Future<void> addRoot(Server server, String root) async {
    saved.add(root);
  }
}

class _FileApp extends FixtureApp {
  _FileApp(super.preferences, super.fixture) {
    servers = [_server];
    activeId = _server.id;
  }
  @override
  final _Files files = _Files();
}

Future<_Bus> _mount(
  WidgetTester tester,
  Widget page, {
  bool files = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 720);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final api = FixtureApi();
  final app = files ? _FileApp(prefs, api) : FixtureApp(prefs, api);
  final bus = _Bus(app);
  final nav = ConnectNavigation(bus);
  addTearDown(() {
    nav.dispose();
    bus.host.dispose();
    app.dispose();
    api.close();
  });
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: ConnectScope(
        bus: bus,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            theme: tvTheme(ThemeData()),
            navigatorObservers: [nav],
            home: page,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return bus;
}

Future<void> _focus(WidgetTester tester, Finder child) async {
  Focus.of(tester.element(child)).requestFocus();
  await tester.pumpAndSettle();
  expect(Focus.of(tester.element(child)).hasPrimaryFocus, isTrue);
}

Future<void> _press(WidgetTester tester, _Bus bus, String key) async {
  final response = bus.key(key);
  await tester.pumpAndSettle();
  await response;
}

void _guardTests() {
  testWidgets(
    'Browser navigation activates the focused TV card only, without external launch rights',
    (tester) async {
      var taps = 0;
      bool? remote;
      final bus = await _mount(
        tester,
        Scaffold(
          body: ConnectNavigationArea(
            child: SizedBox(
              width: 220,
              height: 430,
              child: MediaCard(
                server: fixtureServer,
                item: media('Sample'),
                onTap: () async {
                  taps++;
                  await Future<void>.value();
                  remote = ConnectNavigation.remoteActivation;
                },
                tvLongPress: true,
                onLongPress: () => taps++,
              ),
            ),
          ),
        ),
      );
      await _focus(tester, find.text('Sample'));
      expect(bus.state['navigation']['requiresLaunch'], isTrue);
      expect(bus.state['navigation']['requiresPlayback'], isFalse);
      expect(bus.state['navigation']['inPlayback'], isFalse);
      const web = {
        ConnectPermission.navigation,
        ConnectPermission.playbackControl,
      };
      final section = connectSection('navigation', bus.state['navigation']);
      List actions(bool browser) =>
          projectConnectState(
                {'navigation': section},
                'test',
                web,
                technical: false,
                blocked: false,
                browser: browser,
              )['navigation']['actions']
              as List;
      for (final key in ['select', 'menu', 'longSelect']) {
        expect(actions(false), isNot(contains(key)));
        expect(actions(true), contains(key));
        await expectLater(bus.key(key, permissions: web), fails('forbidden'));
        await expectLater(
          bus.key(
            key,
            permissions: {ConnectPermission.navigation},
            browser: true,
          ),
          fails('forbidden'),
        );
      }
      expect(taps, 0);
      final response = bus.key('select', permissions: web, browser: true);
      await tester.pumpAndSettle();
      await response;
      expect(taps, 1);
      expect(remote, isTrue);
      expect(ConnectNavigation.remoteActivation, isFalse);
      for (final action in [
        'media.play',
        'media.detail',
        'media.enqueue',
        'media.current',
      ]) {
        expect(connectAllows(web, action), isFalse, reason: action);
      }
    },
  );

  testWidgets(
    'Local file menu blocks root mutations and remote video requires launch and playback',
    (tester) async {
      final bus = await _mount(tester, const MobileShell(), files: true);
      await _focus(tester, find.text('Dir'));
      await _press(tester, bus, 'longSelect');
      await _focus(tester, find.text('设为媒体库根目录'));
      await expectLater(bus.key('select'), fails('forbidden'));
      expect((bus.app as _FileApp).files.saved, isEmpty);
      await _focus(tester, find.text('打开文件夹'));
      await _press(tester, bus, 'select');
      await _focus(tester, find.text('Film.mp4'));
      await expectLater(
        bus.key(
          'select',
          permissions: {
            ConnectPermission.navigation,
            ConnectPermission.playbackControl,
          },
        ),
        fails('forbidden'),
      );
      await _press(tester, bus, 'menu');
      await _focus(tester, find.text('播放'));
      await expectLater(
        bus.key(
          'select',
          permissions: {
            ConnectPermission.navigation,
            ConnectPermission.mediaLaunch,
          },
        ),
        fails('forbidden'),
      );
      await _press(tester, bus, 'back');
      expect(find.text('Film.mp4'), findsOneWidget);
    },
  );

  testWidgets(
    'A physical settings visit cannot authorize a remote configuration change',
    (tester) async {
      final bus = await _mount(tester, const MobileShell());
      await _focus(tester, find.text('设置'));
      await _press(tester, bus, 'select');
      await _focus(tester, find.text('网络设置'));
      await expectLater(bus.key('select'), fails('forbidden'));
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      final before = Map.of(bus.app.settings);
      await expectLater(bus.key('select'), fails('forbidden'));
      await _press(tester, bus, 'right');
      await _press(tester, bus, 'down');
      await expectLater(bus.key('select'), fails('forbidden'));
      expect(bus.app.settings, before);
      expect(bus.state['input'], isNull);
      await _press(tester, bus, 'back');
      await _focus(tester, find.text('Jellume Connect'));
      await expectLater(bus.key('select'), fails('forbidden'));
    },
  );

  testWidgets(
    'Sort confirmed remotely updates the query without persisting a preference',
    (tester) async {
      final bus = await _mount(
        tester,
        BrowsePage(server: fixtureServer, title: '电影', container: library),
      );
      await _focus(tester, find.text('名称'));
      await _press(tester, bus, 'select');
      await _focus(tester, find.text('添加日期'));
      await _press(tester, bus, 'select');
      await _focus(tester, find.text('完成'));
      await _press(tester, bus, 'select');
      final app = bus.app as FixtureApp;
      expect(app.fixture.calls.last.params['SortBy'], contains('DateCreated'));
      expect(app.libraryPreference(fixtureServer, library.id)['sort'], isNull);
      await _focus(tester, find.text('添加日期'));
      await _press(tester, bus, 'select');
      await _focus(tester, find.text('完成'));
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(
        app.libraryPreference(fixtureServer, library.id)['sort'],
        'DateCreated',
      );
    },
  );

  testWidgets(
    'Native media actions cannot be confirmed remotely without playback rights',
    (tester) async {
      var restart = 0;
      final bus = await _mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => mediaActions(
                context,
                fixtureServer,
                media('Sample'),
                onRestart: () => restart++,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await _focus(tester, find.text('收藏'));
      await expectLater(bus.key('select'), fails('forbidden'));
      await _focus(tester, find.text('从头播放'));
      expect(bus.state['navigation']['requiresLaunch'], isTrue);
      expect(bus.state['navigation']['requiresPlayback'], isTrue);
      expect(bus.state['navigation']['inPlayback'], isFalse);
      await expectLater(
        bus.key('select', permissions: {ConnectPermission.navigation}),
        fails('forbidden'),
      );
      expect(restart, 0);
      await _press(tester, bus, 'select');
      expect(restart, 1);
    },
  );

  testWidgets(
    'Playback sheet physical actions stay blocked inside a permitted region',
    (tester) async {
      var presses = 0;
      final bus = await _mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => showPlaybackMenuSheet(
                context,
                title: 'Test',
                options: ConnectNavigationArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        title: const Text('Track'),
                        onTap: () => presses++,
                      ),
                      ConnectPhysicalOnly(
                        child: ListTile(
                          title: const Text('Import'),
                          onTap: () => presses++,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await _focus(tester, find.text('Track'));
      expect(bus.state['navigation']['requiresLaunch'], isFalse);
      expect(bus.state['navigation']['requiresPlayback'], isTrue);
      expect(bus.state['navigation']['inPlayback'], isTrue);
      final projected = projectConnectState(
        {'navigation': connectSection('navigation', bus.state['navigation'])},
        'test',
        {ConnectPermission.navigation},
        technical: false,
        blocked: false,
      );
      expect(projected['navigation']['actions'], isEmpty);
      for (final key in ['back', 'down']) {
        await expectLater(
          bus.key(key, permissions: {ConnectPermission.navigation}),
          fails('forbidden'),
        );
      }
      await expectLater(
        bus.key('select', permissions: {ConnectPermission.navigation}),
        fails('forbidden'),
      );
      await _press(tester, bus, 'select');
      await _press(tester, bus, 'down');
      await expectLater(bus.key('select'), fails('forbidden'));
      expect(presses, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(presses, 2);
    },
  );
}
