import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/files/file_browser.dart';
import 'package:jellume/ui/page_visibility.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

final _server = Server(
  id: 'file-fixture',
  name: 'NAS',
  address: 'https://example.invalid/dav/',
  protocol: 'webdav',
  userId: '',
  userName: '',
  token: '',
  deviceId: 'test',
  fileSource: FileConnection.webDav(address: 'https://example.invalid/dav/'),
);

class _Provider extends Fake implements FileSystemProvider {
  final requests = <({String path, RequestScope scope})>[];
  Future<List<RemoteFile>> Function(String path)? load;
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async {
    requests.add((path: path, scope: scope));
    if (load != null) return load!(path);
    if (path.isNotEmpty) {
      return [
        RemoteFile(
          path: '$path/Film.2024.mp4',
          isDirectory: false,
          size: 2000000,
        ),
      ];
    }
    return [
      for (var n = 0; n < 200; n++)
        RemoteFile(
          path: '影片 ${n.toString().padLeft(3, "0")}',
          isDirectory: true,
        ),
    ];
  }
}

class _Files extends ChangeNotifier with Fake implements FileMediaService {
  final source = _Provider();
  final saved = <String>[];
  final registration = Completer<MediaItem>();
  RequestScope? playback;
  @override
  Future<MediaItem> registerVideo(
    Server server,
    RemoteFile file,
    RequestScope scope,
  ) {
    playback = scope;
    return registration.future;
  }

  @override
  FileSystemProvider provider(Server server) => source;
  final versions = <String, int>{};
  @override
  int libraryVersion(String serverId) => versions[serverId] ?? 0;
  void updateIndex({String? id}) {
    final serverId = id ?? _server.id;
    versions[serverId] = libraryVersion(serverId) + 1;
    notifyListeners();
  }

  @override
  List<ScrapeTask> get tasks => [
    ScrapeTask(
      id: 'one',
      serverId: _server.id,
      root: '影片 000',
      options: const ScrapeOptions(),
      status: ScrapeStatus.completed,
      created: DateTime(2026),
    ),
  ];
  @override
  Future<void> ready() async {}
  @override
  Future<Map<String, int>> folderCounts(
    Server server,
    String parent, {
    bool includeParent = false,
  }) async => {if (includeParent) parent: 3, '影片 000': 3};
  @override
  Future<List<String>> roots(Server server) async => saved;
  @override
  Future<void> addRoot(Server server, String root) async {
    saved.add(root);
  }

  @override
  Future<void> removeRoot(Server server, String root) async {
    saved.remove(root);
  }
}

class _App extends FixtureApp {
  _App(super.preferences, super.fixture) {
    servers = [_server];
    activeId = _server.id;
    settings['sortFoldersSeparately'] = true;
  }
  @override
  final _Files files = _Files();
}

Future<_Files> _mount(
  WidgetTester tester, {
  bool tv = false,
  double scale = 1,
  int hiddenEntryLimit = 8192,
  Future<List<RemoteFile>> Function(String)? load,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = tv ? const Size(1280, 720) : const Size(360, 780);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  SharedPreferences.setMockInitialValues({});
  final fixture = FixtureApi()..onQuery = (_, _) async => MediaPage([], 0);
  final app = _App(await SharedPreferences.getInstance(), fixture);
  addTearDown(fixture.close);
  final observer = BrowseRouteObserver();
  app.files.source.load = load;
  addTearDown(observer.dispose);
  addTearDown(app.files.dispose);
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        child: MaterialApp(
          navigatorObservers: [observer],
          builder: (context, child) => NavigationActivity(
            observer: observer,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
          ),
          home: Scaffold(
            body: FileBrowserPage(
              hiddenEntryLimit: hiddenEntryLimit,
              server: _server,
              active: true,
              bottomInset: 80,
              search: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return app.files;
}

void main() {
  testWidgets(
    'two columns, lazy cards, directory drill-down and breadcrumb return',
    (tester) async {
      final files = await _mount(tester, scale: 1.5);
      await tester.pumpAndSettle();
      final first = find.text('影片 000');
      final second = find.text('影片 001');
      expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
      expect(
        tester.getTopLeft(first).dx,
        lessThan(tester.getTopLeft(second).dx),
      );
      expect(
        tester.getTopLeft(find.text('影片 002')).dy,
        greaterThan(tester.getTopLeft(first).dy),
      );
      expect(find.text('影片 199'), findsNothing);
      expect(find.text('已索引 3 个视频'), findsOneWidget);
      expect(find.text('刮削完成'), findsOneWidget);
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(find.text('Film.2024.mp4'), findsOneWidget);
      expect(find.byType(GlassBackButton), findsOneWidget);
      await tester.tap(find.text('NAS'));
      await tester.pumpAndSettle();
      expect(first, findsOneWidget);
      expect(files.source.requests.map((r) => r.path), ['', '影片 000']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('long press manages a library root without navigating', (
    tester,
  ) async {
    final files = await _mount(tester);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('影片 000'));
    await tester.pumpAndSettle();
    expect(find.text('重新刮削此文件夹'), findsOneWidget);
    await tester.tap(find.text('设为媒体库根目录'));
    await tester.pumpAndSettle();
    expect(files.saved, ['影片 000']);
    expect(files.source.requests, hasLength(1));
    await tester.tap(find.byTooltip('更多').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出媒体库根目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(files.saved, ['影片 000']);
  });

  testWidgets('folder details use the local index without a recursive scan', (
    tester,
  ) async {
    final files = await _mount(tester);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('影片 000'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    expect(find.text('文件夹详情'), findsOneWidget);
    expect(find.textContaining('/影片 000\n已索引 3 个视频'), findsOneWidget);
    expect(files.source.requests, hasLength(1));
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('文件夹详情'), findsNothing);
  });

  testWidgets('mixed directories keep sidecars accessible below the media', (
    tester,
  ) async {
    final files = await _mount(
      tester,
      load: (_) async => const [
        RemoteFile(path: 'a.nfo', isDirectory: false),
        RemoteFile(path: 'Film.zh.srt', isDirectory: false),
        RemoteFile(path: 'cover.jpg', isDirectory: false),
        RemoteFile(path: 'Film.mp4', isDirectory: false),
        RemoteFile(path: 'Series', isDirectory: true),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.text('Series'), findsOneWidget);
    expect(find.text('Film.mp4'), findsOneWidget);
    expect(find.text('Film.zh.srt'), findsNothing);
    await tester.tap(find.text('显示其他文件（3）'));
    await tester.pumpAndSettle();
    expect(find.text('Film.zh.srt'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('a.nfo')).dy,
      greaterThan(tester.getTopLeft(find.text('Film.mp4')).dy),
    );
    await tester.tap(find.text('隐藏其他文件'));
    await tester.pumpAndSettle();
    expect(find.text('cover.jpg'), findsNothing);
    expect(files.source.requests, hasLength(1));
  });

  testWidgets('retry and refresh ignore a superseded provider response', (
    tester,
  ) async {
    final stale = Completer<List<RemoteFile>>();
    var calls = 0;
    final files = await _mount(
      tester,
      load: (_) async {
        calls++;
        if (calls == 1) throw const FileFailure(FileError.timeout);
        if (calls == 2) return stale.future;
        return const [RemoteFile(path: 'fresh', isDirectory: true)];
      },
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(files.source.requests[1].scope.cancelled, isTrue);
    stale.complete(const [RemoteFile(path: 'old', isDirectory: true)]);
    await tester.pumpAndSettle();
    expect(find.text('fresh'), findsOneWidget);
    expect(find.text('old'), findsNothing);
  });

  testWidgets('TV select opens folder and back restores the card focus', (
    tester,
  ) async {
    await _mount(tester, tv: true);
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('影片 000'));
    final title = find.descendant(of: card, matching: find.text('影片 000'));
    final focus = Focus.of(tester.element(title));
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Film.2024.mp4'), findsOneWidget);
    expect(find.byType(GlassBackButton), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
  });

  testWidgets('TV Menu and holding Select restore the same folder', (
    tester,
  ) async {
    final files = await _mount(tester, tv: true);
    await tester.pumpAndSettle();
    final focus = Focus.of(tester.element(find.text('影片 000')));
    focus.requestFocus();
    await tester.pumpAndSettle();
    for (final key in [
      LogicalKeyboardKey.contextMenu,
      LogicalKeyboardKey.select,
    ]) {
      await tester.sendKeyDownEvent(key, platform: 'android');
      await tester.pump(const Duration(milliseconds: 650));
      await tester.sendKeyUpEvent(key, platform: 'android');
      await tester.pumpAndSettle();
      expect(find.text('打开文件夹'), findsOneWidget);
      expect(find.text('设为媒体库根目录'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      expect(files.source.requests, hasLength(1));
    }
  });
  testWidgets('sort updates the real grid without a network request', (
    tester,
  ) async {
    final files = await _mount(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('排序方式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('名称 · 降序'));
    await tester.pumpAndSettle();
    expect(find.text('影片 199'), findsOneWidget);
    expect(find.text('影片 000'), findsNothing);
    expect(files.source.requests, hasLength(1));
  });

  testWidgets('pushed route cancels the pending directory and resumes once', (
    tester,
  ) async {
    final stale = Completer<List<RemoteFile>>();
    var calls = 0;
    final files = await _mount(
      tester,
      load: (_) async {
        if (++calls == 1) return stale.future;
        return const [RemoteFile(path: 'resumed', isDirectory: true)];
      },
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    expect(files.source.requests.single.scope.cancelled, isTrue);
    stale.complete(const [RemoteFile(path: 'stale', isDirectory: true)]);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('resumed'), findsOneWidget);
    expect(find.text('stale'), findsNothing);
    expect(calls, 2);
  });
  testWidgets(
    'library switch preserves files and refreshes HomePage on catalog changes',
    (tester) async {
      final files = await _mount(tester);
      await tester.pumpAndSettle();
      expect(find.byType(HomePage), findsNothing);
      await tester.tap(find.text('媒体库'));
      await tester.pumpAndSettle();
      final oldHome = tester.state(find.byType(HomePage));
      final app = AppScope.read(tester.element(find.byType(HomePage))) as _App;
      final calls = app.fixture.calls.length;
      files.updateIndex(id: 'different-source');
      await tester.pumpAndSettle();
      expect(app.fixture.calls.length, calls);
      expect(tester.state(find.byType(HomePage)), same(oldHome));
      files.updateIndex();
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(HomePage)), same(oldHome));
      expect(app.fixture.calls.length, greaterThan(calls));
      await tester.tap(find.text('文件'));
      await tester.pumpAndSettle();
      expect(find.text('影片 000'), findsOneWidget);
      expect(files.source.requests, hasLength(1));
    },
  );
  testWidgets('leaving a folder cancels a pending direct play request', (
    tester,
  ) async {
    final files = await _mount(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('影片 000'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Film.2024.mp4'));
    await tester.pump();
    expect(files.playback?.cancelled, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(files.playback?.cancelled, isTrue);
    files.registration.complete(media('late'));
    await tester.pumpAndSettle();
    expect(find.text('影片 000'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'hidden directories share a budget and evict the oldest listing',
    (tester) async {
      final files = await _mount(
        tester,
        hiddenEntryLimit: 40,
        load: (path) async => [
          for (var i = 0; i < 25; i++)
            RemoteFile(
              path: RemotePath.join(path, 'folder$i'),
              isDirectory: true,
            ),
        ],
      );
      await tester.pumpAndSettle();
      Future<void> enter(String path) async {
        await tester.tap(find.byKey(ValueKey(path)));
        await tester.pumpAndSettle();
      }

      await enter('folder0');
      // One hidden directory still fits.
      expect(
        find.byKey(const ValueKey('folder1'), skipOffstage: false),
        findsOneWidget,
      );
      await enter('folder0/folder0');
      expect(
        find.byKey(const ValueKey('folder1'), skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('folder0/folder1'), skipOffstage: false),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(files.source.requests.map((r) => r.path), [
        '',
        'folder0',
        'folder0/folder0',
      ]);
      expect(find.byKey(const ValueKey('folder0/folder1')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(files.source.requests.map((r) => r.path), [
        '',
        'folder0',
        'folder0/folder0',
        '',
      ]);
      expect(find.byKey(const ValueKey('folder1')), findsOneWidget);
      // Closed directories cannot steal the budget from a subsequent visit.
      await enter('folder1');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(files.source.requests.where((r) => r.path.isEmpty), hasLength(2));
    },
  );

  testWidgets(
    'TV reload restores descending order, scroll offset and the activated path',
    (tester) async {
      final files = await _mount(tester, tv: true, hiddenEntryLimit: 32);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('排序方式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('名称 · 降序'));
      await tester.pumpAndSettle();
      final grid = find.byType(SliverGrid);
      ScrollPosition position() => Scrollable.of(tester.element(grid)).position;
      position().jumpTo(1100);
      await tester.pumpAndSettle();
      final cards = find
          .byWidgetPredicate(
            (w) => w is Text && w.data?.startsWith('影片 ') == true,
          )
          .hitTestable();
      final name = tester.widget<Text>(cards.at(4)).data!;
      final title = find.text(name);
      Focus.of(tester.element(title)).requestFocus();
      await tester.pumpAndSettle();
      final offset = position().pixels;
      expect(offset, greaterThan(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('Film.2024.mp4'), findsOneWidget);
      expect(find.byKey(ValueKey(name), skipOffstage: false), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(files.source.requests.map((r) => r.path), ['', name, '']);
      expect(position().pixels, closeTo(offset, 1));
      expect(Focus.of(tester.element(title)).hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(files.source.requests.last.path, name);
    },
  );

  testWidgets('a hidden or disposed reload cannot replace the next directory', (
    tester,
  ) async {
    final stale = Completer<List<RemoteFile>>();
    final closing = Completer<List<RemoteFile>>();
    var calls = 0;
    final files = await _mount(
      tester,
      hiddenEntryLimit: 0,
      load: (_) async {
        calls++;
        if (calls == 2) return stale.future;
        if (calls == 4) return closing.future;
        return [RemoteFile(path: 'load$calls', isDirectory: true)];
      },
    );
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    Future<void> cover() async {
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
    }

    await cover();
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 2);
    await cover();
    expect(files.source.requests[1].scope.cancelled, isTrue);
    navigator.pop();
    await tester.pumpAndSettle();
    stale.complete(const [RemoteFile(path: 'late', isDirectory: true)]);
    await tester.pumpAndSettle();
    expect(find.text('load3'), findsOneWidget);
    expect(find.text('late'), findsNothing);
    await cover();
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 4);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(files.source.requests.last.scope.cancelled, isTrue);
    closing.complete(const []);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'TV eviction follows a moved folder and falls back when it disappears',
    (tester) async {
      var visits = 0;
      await _mount(
        tester,
        tv: true,
        hiddenEntryLimit: 1,
        load: (path) async {
          if (path.isNotEmpty) {
            return const [
              RemoteFile(path: 'target/movie.mp4', isDirectory: false),
            ];
          }
          visits++;
          return [
            if (visits < 3) const RemoteFile(path: 'target', isDirectory: true),
            if (visits > 1)
              for (var i = 0; i < 80; i++)
                RemoteFile(path: 'before$i', isDirectory: true),
            const RemoteFile(path: 'z-neighbor', isDirectory: true),
          ];
        },
      );
      await tester.pumpAndSettle();
      final title = find.text('target');
      Focus.of(tester.element(title)).requestFocus();
      await tester.pumpAndSettle();
      for (final expected in ['target', 'z-neighbor']) {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.text('movie.mp4'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        final visible = find.text(expected).hitTestable();
        expect(visible, findsOneWidget);
        expect(Focus.of(tester.element(visible)).hasPrimaryFocus, isTrue);
      }
      expect(visits, 3);
    },
  );
}
