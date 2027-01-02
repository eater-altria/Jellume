import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/smb_provider.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/files/webdav_provider.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/files/file_browser.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/tab_bar_glass.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:shared_preferences/shared_preferences.dart';

// Use a dedicated portrait phone or a full-width 11-inch tablet simulator.
// Android needs reverse forwarding for both fixture ports.
const _host = String.fromEnvironment('FILE_TEST_HOST');
const _tablet = bool.fromEnvironment('FILE_TEST_TABLET');
const _folder = '影片 中文';
const _name = 'Film.2024.mp4';
const _path = '$_folder/$_name';
const _davName = 'Fixture DAV';
const _smbName = 'Fixture SMB';

// A spinner alone doesn't prove that the gesture reread the remote path.
mixin _DirectoryReads on FileSystemProvider {
  final completed = <String>[];

  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async {
    final files = await super.listDirectory(path, scope);
    completed.add(path);
    return files;
  }
}

class _Dav extends WebDavProvider with _DirectoryReads {
  _Dav(super.connection);
}

class _Smb extends SmbProvider with _DirectoryReads {
  _Smb(super.connection);
}

class _Metadata {
  bool searched = false;
  bool identified = false;
  bool unexpected = false;

  Future<http.Response> respond(http.Request request) async {
    // No assertions inside the HTTP callback while a tester pump is guarded.
    const movie = {
      'id': 101,
      'title': 'Film',
      'release_date': '2024-01-01',
      'overview': '合成影片简介',
      'runtime': 1,
    };
    final url = request.url;
    if (url.host != 'api.themoviedb.org' ||
        request.headers['Authorization'] != 'Bearer fixture-token' ||
        url.queryParameters.values.any((v) => v.contains('fixture-pass'))) {
      unexpected = true;
      return http.Response('{}', 403);
    }
    final Json body;
    switch (url.path) {
      case '/3/configuration':
        body = {
          'images': {
            'secure_base_url': 'https://image.tmdb.org/t/p/',
            'poster_sizes': ['w500'],
          },
        };
      case '/3/search/movie':
        searched = url.queryParameters['query'] == 'Film';
        body = {
          'page': 1,
          'total_pages': 1,
          'results': [movie],
        };
      case '/3/movie/101':
        identified = true;
        body = movie;
      default:
        unexpected = true;
        return http.Response('{}', 404);
    }
    return http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

class _Phone {
  _Phone(this.tester, this.app);
  final WidgetTester tester;
  final AppState app;

  Future<void> wait(
    String step,
    bool Function() ready, {
    int seconds = 25,
  }) async {
    final time = Stopwatch()..start();
    while (!ready()) {
      if (time.elapsed.inSeconds >= seconds) fail('Timed out at $step');
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  bool present(Finder finder) => finder.evaluate().isNotEmpty;

  Future<void> shown(Finder target, String step) => wait(step, () {
    if (!present(target)) return false;
    final route = ModalRoute.of(tester.element(target.first));
    return route == null ||
        (route.isCurrent && (route.animation?.isCompleted ?? true));
  });

  // Lazy slivers may not have mounted the target. Advance only the visible
  // page and stop as soon as the widget exists, even if the network is busy.
  Future<void> reveal(Finder target, String step, {Finder? scroll}) async {
    if (scroll != null) {
      for (var i = 0; i < 12 && !present(target); i++) {
        if (present(scroll)) {
          final area = tester.getRect(scroll.first);
          await tester.dragFrom(area.center, Offset(0, -area.height * .36));
        }
        await tester.pump(const Duration(milliseconds: 180));
      }
    }
    await shown(target, step);
    if (!present(target.hitTestable())) {
      await Scrollable.ensureVisible(
        tester.element(target.first),
        alignment: .45,
      );
      await tester.pump(const Duration(milliseconds: 160));
    }
    await wait('hit target $step', () => present(target.hitTestable()));
  }

  Future<void> tap(Finder target, String step, {Finder? scroll}) async {
    await reveal(target, step, scroll: scroll);
    await tester.tap(target.hitTestable().first);
    await tester.pump(const Duration(milliseconds: 120));
  }

  Future<void> text(String label, {Finder? scroll}) =>
      tap(find.text(label), label, scroll: scroll);

  Finder field(String label) => find.descendant(
    of: find.byType(FileServerForm),
    matching: find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
      description: 'source field $label',
    ),
  );

  Future<void> fill(String label, String value) async {
    final input = field(label);
    await shown(input, label);
    await Scrollable.ensureVisible(tester.element(input), alignment: .4);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.enterText(input, value);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 220));
  }

  Future<void> consent() async {
    await shown(find.byType(GlassConfirmation), 'HTTP consent');
    expect(find.text('HTTP 连接未加密'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(GlassConfirmation),
        matching: find.textContaining('http://127.0.0.1:5268'),
      ),
      findsOneWidget,
    );
    await text('继续使用 HTTP');
    await wait(
      'HTTP dialog dismissed',
      () => !present(find.byType(GlassConfirmation)),
    );
  }

  Future<Server> add({required bool smb}) async {
    final count = app.servers.length;
    await tap(find.byTooltip('添加服务器'), 'add server button');
    final chooser = find.byType(ServerTypeChooser);
    await shown(chooser, 'server type chooser');
    final type = smb ? 'SMB' : 'WebDAV';
    await tap(find.descendant(of: chooser, matching: find.text(type)), type);
    final editor = find.byType(FileServerForm);
    await shown(editor, 'source editor');
    expect(tester.widget<FileServerForm>(editor).smb, smb);
    final name = smb ? _smbName : _davName;
    await fill('名称', name);
    if (smb) {
      await fill('主机', _host);
      await fill('端口', '5445');
    } else {
      await fill('服务器地址', 'http://$_host:5268/dav/');
    }
    await fill('用户名', 'fixture');
    await fill('密码', 'fixture-pass');
    if (smb) {
      await text('列出共享');
      await shown(find.text('选择共享'), 'SMB share picker');
      await text('Media');
      await wait(
        'share selection',
        () =>
            !present(find.text('选择共享')) &&
            tester.widget<TextField>(field('共享名')).controller?.text == 'Media',
      );
    }
    await text('测试连接');
    if (!smb) await consent();
    await shown(find.text('连接成功'), 'connection probe');
    expect(app.servers, hasLength(count));
    await text('保存并连接');
    if (!smb) await consent();
    await wait(
      'save and open $type',
      () =>
          app.active?.name == name &&
          !present(editor) &&
          present(find.byType(FileBrowserPage)),
    );
    expect(app.servers, hasLength(count + 1));
    final saved = app.active!;
    expect(
      saved.fileSource?.protocol,
      smb ? FileProtocol.smb : FileProtocol.webdav,
    );
    if (smb) {
      expect(saved.fileSource?.share, 'Media');
      expect(saved.fileSource?.port, 5445);
      expect(saved.fileSource?.guest, isFalse);
    }
    expect(
      tester.widget<FileBrowserPage>(find.byType(FileBrowserPage)).server.id,
      saved.id,
    );
    return saved;
  }

  Future<void> pullToRefresh(String path) async {
    final source = app.files.provider(app.active!) as _DirectoryReads;
    final before = source.completed.length;
    final view = tester.getRect(find.byType(CustomScrollView));
    await tester.dragFrom(
      view.topCenter + Offset(0, view.height * .3),
      Offset(0, view.height * .5),
    );
    await wait('refresh listing', () => source.completed.length > before);
    await tester.pump(const Duration(milliseconds: 700));
    expect(source.completed.skip(before), [path]);
  }

  Future<void> enterFolder({required bool indexed}) async {
    final browser = find.byType(FileBrowserPage);
    final grid = find.descendant(
      of: browser,
      matching: find.byType(SliverGrid),
    );
    await shown(grid, 'directory grid');
    final layout =
        tester.widget<SliverGrid>(grid).gridDelegate
            as SliverGridDelegateWithFixedCrossAxisCount;
    final size = MediaQuery.sizeOf(tester.element(browser));
    if (_tablet) {
      expect(size.shortestSide, greaterThanOrEqualTo(800));
      expect(layout.crossAxisCount, greaterThanOrEqualTo(3));
    } else {
      expect(size.shortestSide, lessThan(600));
      expect(layout.crossAxisCount, 2);
    }
    await pullToRefresh('');
    await tap(find.byTooltip('切换到列表视图'), 'list view');
    expect(
      (tester.widget<SliverGrid>(grid).gridDelegate
              as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      1,
    );
    await tap(find.byTooltip('切换到网格视图'), 'grid view');
    final folder = find.byKey(const ValueKey(_folder));
    await reveal(
      folder,
      'Chinese folder',
      scroll: find.descendant(
        of: browser,
        matching: find.byType(CustomScrollView),
      ),
    );
    final count = find.descendant(of: folder, matching: find.text('1 个视频'));
    if (indexed) {
      await shown(count, 'indexed folder');
    } else {
      expect(count, findsNothing);
    }
    await tap(folder, 'open Chinese folder');
    await shown(find.byKey(const ValueKey(_path)), 'remote movie');
    await pullToRefresh(_folder);
    expect(find.text(_name), findsOneWidget);
  }

  Future<void> back() async {
    final button = find.byType(GlassBackButton);
    await shown(button, 'pinned back button');
    final route = ModalRoute.of(tester.element(button.first))!;
    await tap(button, 'back');
    await wait(
      'return transition',
      () => !route.isActive || route.animation?.isDismissed == true,
    );
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<String> scrape(Server server) async {
    await tap(find.byTooltip('文件夹操作'), 'current folder actions');
    await text('刮削此文件夹');
    await shown(find.text('刮削设置'), 'scrape setup');
    await tap(find.widgetWithText(GlassOptionButton, '电影'), 'movie type');
    await text('开始刮削', scroll: find.byType(CustomScrollView));
    await wait(
      'scan terminal state',
      () => app.files.tasks.any((t) => t.serverId == server.id && t.terminal),
      seconds: 60,
    );
    final job = app.files.tasks.single;
    expect(job.root, _folder);
    expect(job.options.kind, MediaKind.movie);
    expect(job.status, ScrapeStatus.completed);
    expect(job.success, 1);
    await shown(find.text('任务详情'), 'task details');
    await shown(find.textContaining('刮削完成'), 'completed scan summary');
    await text('成功 · 1', scroll: find.byType(CustomScrollView));
    await shown(find.text('成功'), 'success list');
    await text(_path);
    await shown(find.text('手动匹配'), 'matching editor');
    await text('查看详情');
    final detail = find.byType(DetailPage);
    await shown(detail, 'movie detail');
    await shown(
      find.descendant(of: detail, matching: find.text('合成影片简介')),
      'rendered movie overview',
    );
    final page = tester.widget<DetailPage>(detail);
    expect(page.server.id, server.id);
    expect(page.initial.name, 'Film');
    expect(page.initial.data['ProviderIds']['Tmdb'], '101');
    expect(page.initial.sources.single['Path'], _path);
    await back();
    await shown(find.text('手动匹配'), 'return to editor');
    await back();
    await shown(find.text(_path), 'return to results');
    await back();
    await shown(find.text('成功 · 1'), 'return to task');
    await back();
    await shown(find.byKey(const ValueKey(_path)), 'return to directory');
    await back();
    return page.initial.id;
  }

  Future<void> library(String id) async {
    await text('媒体库');
    await shown(find.byType(HomePage), 'library home');
    final tile = find.byWidgetPredicate(
      (w) => w is LibraryTile && w.library.id == 'movies',
    );
    await tap(
      tile,
      'movies library',
      scroll: find.descendant(
        of: find.byType(HomePage),
        matching: find.byType(CustomScrollView),
      ),
    );
    final browse = find.byType(BrowsePage);
    await shown(browse, 'movies wall');
    final movie = find.descendant(
      of: browse,
      matching: find.byWidgetPredicate(
        (w) => w is MediaCard && w.item.id == id,
      ),
    );
    await shown(movie, 'indexed movie card');
    expect(tester.widget<MediaCard>(movie).item.name, 'Film');
    await back();
    await shown(find.byType(HomePage), 'return to library');
  }

  Future<void> servers() async {
    // The glass lens can paint duplicate labels. Tap the actual tab slot.
    final bar = find.byType(TabBarGlass);
    if (present(bar)) {
      final tabs = tester.widget<TabBarGlass>(bar);
      final center = Alignment(
        (2 * AppModule.servers.index + 1) / tabs.count - 1,
        0,
      );
      await wait('servers tab', () => present(bar.hitTestable(at: center)));
      await tester.tapAt(center.withinRect(tester.getRect(bar)));
      await tester.pump(const Duration(milliseconds: 250));
    } else if (present(find.byType(NavigationRail))) {
      // The home account switcher uses the same icon as the Servers tab.
      final destination = find.descendant(
        of: find.byType(NavigationRail),
        matching: find.text('服务器'),
      );
      await shown(destination, 'servers rail');
      await tester.tap(destination.hitTestable());
      await tester.pump(const Duration(milliseconds: 250));
    } else {
      // The Duo's vertical strip exposes icons only.
      final servers = find.byIcon(CupertinoIcons.square_stack_3d_up);
      await wait('servers icon', () => present(servers.hitTestable()));
      await tester.tap(servers.hitTestable().last);
      await tester.pump(const Duration(milliseconds: 250));
    }
    await shown(find.byType(ServersPage), 'servers page');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'add DAV and SMB from the chooser and browse a scraped movie',
    (tester) async {
      MediaKit.ensureInitialized();
      await Glass.initialize();
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp(
        'jellume-file-source-ui-',
      );
      final db = FileDatabase(path: '${dir.path}/sources.sqlite');
      final metadata = _Metadata();
      final scope = RequestScope();
      final app = AppState(
        await SharedPreferences.getInstance(),
        filesFactory: (owner) => FileMediaService(
          secure: owner.secure,
          servers: () => owner.servers,
          strings: () => AppStrings.source,
          artworkAccount: (s) => owner.api(s).artworkAccount,
          database: db,
          providerFactory: (connection) => switch (connection.protocol) {
            FileProtocol.webdav => _Dav(connection),
            FileProtocol.smb => _Smb(connection),
          },
          metadataFactory: (token) =>
              TmdbClient(token: token, client: MockClient(metadata.respond)),
        ),
      );
      addTearDown(() async {
        scope.cancel();
        app.dispose();
        await db.close();
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await app.load();
      expect(app.servers, isEmpty);
      app.settings = {
        ...AppState.defaults,
        'language': 'zh-Hans',
        'showPreviewImage': false,
      };
      await app.files.saveToken('fixture-token', scope);
      await tester.pumpWidget(JellumeApp(app: app));
      final ui = _Phone(tester, app);
      final dav = await ui.add(smb: false);
      await ui.enterFolder(indexed: false);
      final movie = await ui.scrape(dav);
      expect(metadata.unexpected, isFalse);
      expect(metadata.searched, isTrue);
      expect(metadata.identified, isTrue);
      expect(await db.exists(), isTrue);
      await ui.library(movie);
      await ui.servers();
      final smb = await ui.add(smb: true);
      expect(smb.id, isNot(dav.id));
      await ui.enterFolder(indexed: false);
      expect(await app.files.catalog.itemForPath(smb.id, _path), isNull);
      expect(await app.files.catalog.itemForPath(dav.id, _path), movie);
      expect(
        (await app.api(smb).query({
          'ParentId': 'movies',
          'IncludeItemTypes': 'Movie',
        }, scope)).items,
        isEmpty,
      );
      await ui.back();
      await ui.servers();
      await ui.text(_davName);
      await ui.shown(find.byType(FileBrowserPage), 'reopened DAV');
      expect(app.active?.id, dav.id);
      await ui.enterFolder(indexed: true);
      expect(tester.takeException(), isNull);
    },
    skip: _host != '127.0.0.1',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
