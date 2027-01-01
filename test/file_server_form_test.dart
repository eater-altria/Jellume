import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Server _source(FileConnection source, {String name = 'Fixture'}) => Server(
  id: 'files',
  name: name,
  address: source.address,
  protocol: source.protocol.name,
  userId: 'id',
  userName: source.username,
  token: '',
  deviceId: 'session',
  fileSource: source,
);

class _TestFiles implements FileMediaService {
  FileConnection? tested;
  @override
  FileSystemProvider createProvider(FileConnection connection) =>
      _Probe(connection, this);
  @override
  Future<void> reconcile(Iterable<Server> previous) async {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Probe extends FileSystemProvider {
  _Probe(super.connection, this.service);
  final _TestFiles service;
  @override
  Future<void> connect(RequestScope scope) async {
    scope.check();
  }

  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async {
    scope.check();
    service.tested = connection;
    return [];
  }

  @override
  Future<List<String>> listShares(RequestScope scope) async => [
    'Media',
    'Other',
  ];
  @override
  Future<void> disconnect() async {}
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

class _Accounts extends AppState {
  _Accounts(super.preferences) : super(filesFactory: (_) => _TestFiles());
  Server? opened;
  FileConnection? get tested => (files as _TestFiles).tested;
}

Future<_Accounts> _mount(
  WidgetTester tester, {
  Server? existing,
  bool tv = false,
  bool apple = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final app = _Accounts(await SharedPreferences.getInstance());
  addTearDown(app.dispose);
  if (existing != null) app.servers = [existing];
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: apple,
        lightweightRendering: tv && !apple,
        child: MaterialApp(
          theme: tv
              ? tvTheme(ThemeData(), lightweightRendering: !apple)
              : ThemeData(),
          home: Scaffold(
            body: ServersPage(open: (server) => app.opened = server),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _input(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

void main() {
  for (final smb in [true, false]) {
    testWidgets('advanced file options reach the provider (SMB $smb)', (
      tester,
    ) async {
      final app = await _mount(tester);
      await _tap(tester, '添加服务器');
      await _tap(tester, smb ? 'SMB' : 'WebDAV');
      await tester.enterText(
        _input(smb ? '主机' : '服务器地址'),
        smb ? 'nas.invalid' : 'https://nas.invalid/dav/',
      );
      if (smb) {
        await tester.enterText(_input('用户名'), 'fixture');
        await tester.enterText(_input('共享名'), 'Media');
      }
      expect(_input('超时（秒）'), findsNothing);
      await _tap(tester, '高级设置');
      if (smb) {
        await _tap(tester, '要求 SMB 加密');
        await _tap(tester, '要求 SMB 签名');
      } else {
        expect(find.text('要求 SMB 加密'), findsNothing);
      }
      await tester.enterText(_input('超时（秒）'), '0');
      await _tap(tester, '高级设置');
      await _tap(tester, '测试连接');
      expect(app.tested, isNull);
      expect(find.text('超时应为 1 到 300 秒'), findsOneWidget);
      await tester.enterText(_input('超时（秒）'), '31');
      await _tap(tester, '高级设置');
      await _tap(tester, '测试连接');
      expect(app.tested?.timeoutSeconds, 31);
      expect(app.tested?.signing, smb);
      expect(app.tested?.encryption, smb);
    });
  }

  testWidgets('390px server chooser closes before opening a dedicated form', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 640);
    addTearDown(tester.view.reset);
    await _mount(tester);
    for (final name in ['Jellyfin', 'Emby', 'WebDAV', 'SMB']) {
      await _tap(tester, '添加服务器');
      final chooser = find.byType(ServerTypeChooser);
      final route = ModalRoute.of(tester.element(chooser));
      expect(find.byType(ServerForm), findsNothing);
      expect(find.byType(FileServerForm), findsNothing);
      final icons = tester.widgetList<ServerIcon>(
        find.descendant(of: chooser, matching: find.byType(ServerIcon)),
      );
      expect(icons.map((icon) => icon.protocol).toSet(), {
        'jellyfin',
        'emby',
        'webdav',
        'smb',
      });
      for (final label in [
        '登录 Jellyfin，浏览个人媒体库',
        '登录 Emby，访问服务器上的影视内容',
        '通过 HTTP 或 HTTPS 浏览远程文件',
        '访问电脑或 NAS 上的共享文件夹',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      await _tap(tester, name);
      expect(chooser, findsNothing);
      expect(route!.isActive, isFalse);
      if (name == 'SMB' || name == 'WebDAV') {
        expect(find.byType(ServerForm), findsNothing);
        expect(
          tester.widget<FileServerForm>(find.byType(FileServerForm)).smb,
          name == 'SMB',
        );
      } else {
        expect(find.byType(FileServerForm), findsNothing);
        expect(
          tester.widget<ServerForm>(find.byType(ServerForm)).protocol,
          name.toLowerCase(),
        );
      }
      expect(find.byType(ServerIcon), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(chooser, findsNothing);
      expect(find.text('连接你的媒体世界'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('DAV test requires consent and save opens selected account', (
    tester,
  ) async {
    final app = await _mount(tester);
    await _tap(tester, '添加服务器');
    await _tap(tester, 'WebDAV');
    expect(find.text('SMB'), findsNothing);
    await tester.enterText(_input('服务器地址'), 'http://127.0.0.1:5268/dav/');
    await tester.enterText(_input('用户名'), 'fixture');
    await tester.enterText(_input('密码'), 'fixture-pass');
    await _tap(tester, '测试连接');
    await _tap(tester, '取消');
    expect(app.tested, isNull);
    await _tap(tester, '测试连接');
    await _tap(tester, '继续使用 HTTP');
    expect(find.text('连接成功'), findsOneWidget);
    expect(app.servers, isEmpty);
    await _tap(tester, '保存并连接');
    await _tap(tester, '继续使用 HTTP');
    expect(app.opened, same(app.active));
    expect(app.opened?.fileSource?.username, 'fixture');
  });

  testWidgets(
    'changed location never receives saved credentials and replacement can be cancelled',
    (tester) async {
      final original = _source(
        FileConnection.webDav(
          address: 'https://old.invalid/dav/',
          username: 'user',
          password: 'fixture-pass',
        ),
      );
      final app = await _mount(tester, existing: original);
      await tester.tap(find.byTooltip('服务器操作'));
      await tester.pumpAndSettle();
      await _tap(tester, '编辑服务器');
      expect(find.byType(ServerTypeChooser), findsNothing);
      expect(find.byType(ServerForm), findsNothing);
      expect(find.byType(FileServerForm), findsOneWidget);
      expect(_input('密码'), findsNothing);
      await _tap(tester, '测试连接');
      expect(app.tested?.password, 'fixture-pass');
      await tester.enterText(_input('服务器地址'), 'https://new.invalid/dav/');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_input('密码')).controller!.text, isEmpty);
      expect(find.text('连接成功'), findsNothing);
      await _tap(tester, '测试连接');
      expect(app.tested?.host, 'new.invalid');
      expect(app.tested?.password, isEmpty);
      await _tap(tester, '保存并连接');
      expect(find.text('替换媒体源？'), findsOneWidget);
      expect(find.textContaining('共享图片缓存中属于原连接的图片'), findsOneWidget);
      await _tap(tester, '取消');
      expect(app.servers.single, same(original));
      expect(app.opened, isNull);
      await tester.enterText(_input('密码'), 'new-fixture-password');
      await tester.enterText(_input('服务器地址'), 'https://other.invalid/dav/');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_input('密码')).controller!.text, isEmpty);
    },
  );

  testWidgets(
    'menu probes, renames offline, opens and removes the saved source',
    (tester) async {
      final original = _source(
        FileConnection.webDav(
          address: 'https://nas.invalid/dav/',
          username: 'user',
          password: 'fixture-pass',
        ),
      );
      final app = await _mount(tester, existing: original);
      Future<void> menu() async {
        await tester.tap(find.byTooltip('服务器操作'));
        await tester.pumpAndSettle();
      }

      await menu();
      await _tap(tester, '测试连接');
      expect(find.text('连接成功'), findsOneWidget);
      expect(app.tested, same(original.fileSource));
      await _tap(tester, '重命名');
      await tester.enterText(_input('名称'), 'Renamed');
      await _tap(tester, '保存');
      expect(app.servers.single.name, 'Renamed');
      expect(app.servers.single.fileSource, same(original.fileSource));
      await _tap(tester, 'Renamed');
      expect(app.opened, same(app.servers.single));
      await menu();
      await _tap(tester, '删除连接');
      expect(find.textContaining('共享图片缓存中属于此连接的图片'), findsOneWidget);
      await _tap(tester, '删除');
      expect(app.servers, isEmpty);
    },
  );

  testWidgets('SMB guest can choose shares and connect without credentials', (
    tester,
  ) async {
    final app = await _mount(tester);
    await _tap(tester, '添加服务器');
    await _tap(tester, 'SMB');
    await tester.enterText(_input('主机'), '127.0.0.1');
    await tester.enterText(_input('端口'), '5445');
    await _tap(tester, '访客');
    expect(_input('密码'), findsNothing);
    await _tap(tester, '列出共享');
    await _tap(tester, 'Media');
    await _tap(tester, '保存并连接');
    final source = app.opened!.fileSource!;
    expect(source.share, 'Media');
    expect(source.port, 5445);
    expect(source.guest, isTrue);
    expect(source.password, isEmpty);
  });
  for (final apple in [false, true]) {
    testWidgets(
      'TV remote chooses SMB, edits host, returns to add (Apple $apple)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(960, 540);
        addTearDown(tester.view.reset);
        await _mount(tester, tv: true, apple: apple);
        final select = apple
            ? LogicalKeyboardKey.enter
            : LogicalKeyboardKey.select;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: apple ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        await press(LogicalKeyboardKey.arrowDown);
        final trigger = FocusManager.instance.primaryFocus;
        for (var index = 0; index < 3; index++) {
          await press(select);
          for (var i = 0; i < index; i++) {
            await press(LogicalKeyboardKey.arrowDown);
          }
          await press(select);
          final kind = ['Jellyfin', 'Emby', 'WebDAV'][index];
          expect(find.textContaining(kind), findsWidgets);
          expect(find.byType(TvKeyboardTarget), findsWidgets);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(FocusManager.instance.primaryFocus, same(trigger));
        }
        await press(select);
        for (var i = 0; i < 3; i++) {
          await press(LogicalKeyboardKey.arrowDown);
        }
        await press(select);
        expect(find.byType(FileServerForm), findsOneWidget);
        expect(_input('主机'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(trigger));
        tester.view.physicalSize = const Size(640, 360);
        await tester.pumpAndSettle();
        await press(select);
        expect(find.byType(ServerTypeChooser), findsOneWidget);
        for (var i = 0; i < 3; i++) {
          await press(LogicalKeyboardKey.arrowDown);
        }
        expect(find.text('SMB').hitTestable(), findsOneWidget);
        await press(select);
        expect(find.byType(ServerTypeChooser), findsNothing);
        expect(find.byType(ServerForm), findsNothing);
        expect(find.byType(FileServerForm), findsOneWidget);
        expect(_input('主机'), findsOneWidget);
        await press(LogicalKeyboardKey.arrowDown);
        final hostFocus = FocusManager.instance.primaryFocus;
        await press(select);
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'nas.invalid',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(_input('主机')).controller!.text,
          'nas.invalid',
        );
        expect(FocusManager.instance.primaryFocus, same(hostFocus));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(trigger));
      },
    );
  }
}
