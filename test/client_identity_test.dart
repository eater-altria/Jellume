import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/server_sync.dart';

typedef WireCall = ({
  String method,
  String path,
  Map<String, String> headers,
  Json body,
});

void checkIdentity(
  WireCall call,
  String protocol,
  String deviceId, {
  bool authenticated = true,
  bool authorizationOnly = false,
}) {
  final auth =
      'MediaBrowser ${authenticated ? 'UserId="fixture-user", ' : ''}'
      'Client="SenPlayer", Device="SenPlayer", DeviceId="$deviceId", Version="6.2.2"'
      '${authenticated ? ', Token="fixture-token"' : ''}';
  expect(
    call.headers['authorization'],
    protocol == 'jellyfin' || authorizationOnly ? auth : isNull,
  );
  expect(
    call.headers['x-emby-authorization'],
    authorizationOnly ? isNull : auth,
  );
  expect(
    call.headers['x-emby-token'],
    authenticated && !authorizationOnly ? 'fixture-token' : isNull,
  );
  expect(call.headers['user-agent'], 'SenPlayer/6.2.2');
  expect(call.headers['accept'], '*/*');
  expect(call.headers['content-type'], 'application/json');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // These contract tests use a real loopback HTTP server, not widget HTTP stubs.
  HttpOverrides.global = null;
  late HttpServer fixture;
  late AppState app;
  late String origin;
  late List<WireCall> calls;
  late Object authResult;
  late int loginStatus, publicStatus;
  late bool redirectLogin;
  Completer<void>? publicEntered, publicRelease;
  const password = 'fixture password "中文"';

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({
        'deviceName': 'Legacy phone',
        'deviceNames': {'jellyfin': 'Custom Jellyfin', 'emby': 'Custom Emby'},
      }),
    });
    FlutterSecureStorage.setMockInitialValues({});
    app = AppState(await SharedPreferences.getInstance());
    await app.load();
    calls = [];
    authResult = {
      'User': {'Id': 'fixture-user', 'Name': 'tester'},
      'AccessToken': 'fixture-token',
      'ServerId': 'fixture-server',
    };
    loginStatus = publicStatus = 200;
    redirectLogin = false;
    publicEntered = publicRelease = null;
    fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = 'http://127.0.0.1:${fixture.port}';
    fixture.listen((req) async {
      final raw = await utf8.decoder.bind(req).join();
      final headers = <String, String>{};
      req.headers.forEach((key, values) => headers[key] = values.join(', '));
      calls.add((
        method: req.method,
        path: req.uri.path,
        headers: headers,
        body: raw.isEmpty ? {} : object(jsonDecode(raw)),
      ));
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path.endsWith('/Users/AuthenticateByName')) {
        req.response.statusCode = redirectLogin ? 307 : loginStatus;
        if (redirectLogin) {
          req.response.headers.set('location', '/redirect-target');
        }
        req.response.write(jsonEncode(authResult));
      } else if (req.uri.path.endsWith('/System/Info/Public')) {
        publicEntered?.complete();
        await publicRelease?.future;
        req.response.statusCode = publicStatus;
        req.response.write(
          jsonEncode({
            'Id': 'fixture-server',
            'Version': '4.9.0',
            'ServerName': 'Fixture',
          }),
        );
      } else {
        req.response.write('{"Items":[],"TotalRecordCount":0}');
      }
      await req.response.close();
    });
  });
  tearDown(() async {
    if (publicRelease != null && !publicRelease!.isCompleted) {
      publicRelease!.complete();
    }
    await fixture.close(force: true);
    app.dispose();
  });

  test('restores only local session ownership from secure storage', () async {
    final saved = await app.connect(
      name: 'Phone',
      address: origin,
      protocol: 'jellyfin',
      username: 'tester',
      password: password,
      scope: RequestScope(),
    );
    final cloud = Server.fromJson({
      ...saved.toJson(),
      'id': 'remote',
      'deviceId': 'source',
      'token': 'old',
    });
    Server merge(Server local, Server incoming) =>
        planImport([local], [incoming]).servers.single;
    final imported = planImport([], [cloud]).servers.single;
    expect(imported.importedSession, isTrue);
    expect(imported.toJson(), isNot(contains('importedSession')));
    await app.saveServers([imported]);
    await app.load();
    expect(app.servers.single.importedSession, isTrue);
    final updated = merge(app.servers.single, saved);
    expect(updated.token, saved.token);
    expect(updated.importedSession, isTrue);
    final local = merge(saved, cloud);
    expect(local.token, saved.token);
    expect(local.deviceId, saved.deviceId);
    expect(local.id, saved.id);
    expect(local.importedSession, isFalse);
    for (final differentIdentity in [
      {'address': '$origin/other'},
      {'userId': 'another-user'},
      {'protocol': 'emby'},
      {'remoteServerId': 'another-server'},
    ]) {
      final other = Server.fromJson({
        ...cloud.toJson(),
        'id': saved.id,
        ...differentIdentity,
      });
      final result = merge(saved, other);
      expect(result.importedSession, isTrue);
      expect(result.token, cloud.token);
      expect(result.deviceId, cloud.deviceId);
    }
    final staleRevision = app.revision;
    await app.saveServers([local]);
    await expectLater(
      app.saveServers([imported], expectedRevision: staleRevision),
      throwsFormatException,
    );
    expect(app.servers.single, same(local));
  });

  test(
    'a cancelled media library check never returns a restore result',
    () async {
      final requestReceived = Completer<void>();
      final release = Completer<void>();
      final slow = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => slow.close(force: true));
      slow.listen((request) async {
        requestReceived.complete();
        await release.future;
        await request.response.close();
      });
      final scope = RequestScope();
      final server = Server.fromJson({
        'address': 'http://127.0.0.1:${slow.port}',
        'userId': 'tester',
        'token': 'test',
        'deviceId': 'imported',
      });
      final cancelled = expectLater(
        checkRestoredSessions([server], scope),
        throwsA(isA<Cancelled>()),
      );
      await requestReceived.future;
      scope.cancel();
      release.complete();
      await cancelled;
    },
  );

  Future<Server> connect(
    String protocol, {
    String path = '/proxy',
    Server? existing,
    bool registerDevice = false,
    RequestScope? scope,
  }) => app.connect(
    name: '',
    address: '$origin$path',
    protocol: protocol,
    username: 'tester',
    password: password,
    scope: scope ?? RequestScope(),
    existing: existing,
    registerDevice: registerDevice,
  );

  for (final protocol in ['jellyfin', 'emby']) {
    test(
      '$protocol login and subsequent API calls use the fixed SenPlayer wire identity',
      () async {
        final saved = await connect(protocol);
        final prefix = protocol == 'emby' ? '/proxy/emby' : '/proxy';
        expect(calls.map((call) => (call.method, call.path)), [
          ('POST', '$prefix/Users/AuthenticateByName'),
          ('GET', '$prefix/System/Info/Public'),
        ]);
        expect(calls.first.body, {
          'Username': 'tester',
          'Pw': password,
          'Password': password,
        });
        checkIdentity(
          calls.first,
          protocol,
          saved.deviceId,
          authenticated: false,
        );
        checkIdentity(calls.last, protocol, saved.deviceId);
        final api = app.api(saved);
        await api.views(RequestScope());
        checkIdentity(calls.last, protocol, saved.deviceId);
        expect(calls.last.path, '$prefix/Users/fixture-user/Views');
        expect(saved.remoteServerId, 'fixture-server');
        expect(
          app.preferences.getString('settings'),
          isNot(contains(password)),
        );
        expect(
          await app.secure.read(key: 'servers'),
          isNot(contains(password)),
        );

        // Rebuilding an API or importing legacy metadata must not change identity.
        final legacy = Server.fromJson({
          ...saved.toJson(),
          'clientName': 'Custom client',
        });
        await MediaApi(legacy).get('/Users/fixture-user/Views');
        checkIdentity(calls.last, protocol, saved.deviceId);
        final renewed = await connect(protocol, path: prefix, existing: saved);
        expect(renewed.deviceId, saved.deviceId);
        expect(renewed.address, saved.address);
        expect(identical(app.api(renewed), api), false);
        final registered = await connect(
          protocol,
          path: prefix,
          existing: renewed,
          registerDevice: true,
        );
        expect(registered.deviceId, isNot(saved.deviceId));
        checkIdentity(calls.last, protocol, registered.deviceId);
      },
    );
  }

  test('legacy verified roots and Authorization-only mode survive reauthentication', () async {
    final legacy = Server(
      id: 'legacy',
      name: 'Legacy',
      address: '$origin/legacy',
      protocol: 'emby',
      userId: 'old-user',
      userName: 'old-name',
      token: 'old-token',
      deviceId: 'stable-device',
      authorizationOnly: true,
      clientName: 'Old client',
    );
    await app.saveServers([legacy]);
    final saved = await connect('emby', path: '/legacy', existing: legacy);
    expect(saved.address, '$origin/legacy');
    expect(saved.authorizationOnly, true);
    expect(saved.clientName, legacy.clientName);
    checkIdentity(
      calls.first,
      'emby',
      'stable-device',
      authenticated: false,
      authorizationOnly: true,
    );
    checkIdentity(calls.last, 'emby', 'stable-device', authorizationOnly: true);
    final moved = await connect('emby', path: '/new-proxy', existing: saved);
    expect(moved.authorizationOnly, false);
    expect(moved.address, '$origin/new-proxy/emby');
    checkIdentity(calls.last, 'emby', 'stable-device');
  });

  test('a blocked public endpoint retains successful authentication', () async {
    publicStatus = 403;
    final saved = await connect('emby');
    expect(saved.token, 'fixture-token');
    expect(saved.remoteServerId, 'fixture-server');
    expect(saved.version, isEmpty);
    expect(app.servers.single, same(saved));
    checkIdentity(calls.last, 'emby', saved.deviceId);
  });

  test(
    'an existing verified path containing web is not rewritten on login',
    () async {
      final legacy = Server(
        id: 'legacy-web',
        name: 'Legacy',
        address: '$origin/proxy/web/api',
        protocol: 'emby',
        userId: 'old-user',
        userName: 'old-name',
        token: 'old-token',
        deviceId: 'stable-device',
      );
      await app.saveServers([legacy]);
      final saved = await connect(
        'emby',
        path: '/proxy/web/api',
        existing: legacy,
      );
      expect(saved.address, legacy.address);
      expect(calls.first.path, '/proxy/web/api/Users/AuthenticateByName');
    },
  );

  test('failed and redirected logins are not replayed or saved', () async {
    loginStatus = 401;
    await expectLater(connect('emby'), throwsA(isA<ApiException>()));
    expect(calls.length, 1);
    loginStatus = 200;
    redirectLogin = true;
    await expectLater(connect('jellyfin'), throwsA(isA<ApiException>()));
    expect(calls.length, 2);
    expect(app.servers, isEmpty);
    expect(await app.secure.read(key: 'servers'), isNull);
  });

  test(
    'invalid user IDs and tokens never replace an existing connection',
    () async {
      final saved = await connect('emby');
      await app.select(saved);
      final stored = await app.secure.read(key: 'servers');
      for (final invalid in [null, 17, true, {}, '', ' \n ']) {
        for (final invalidUser in [true, false]) {
          authResult = {
            'User': {'Id': invalidUser ? invalid : 'fixture-user'},
            'AccessToken': invalidUser ? 'fixture-token' : invalid,
          };
          final before = calls.length;
          await expectLater(
            connect('emby', path: '/proxy/emby', existing: saved),
            throwsFormatException,
          );
          expect(calls.length, before + 1);
          expect(app.servers.single, same(saved));
          expect(app.activeId, saved.id);
          expect(await app.secure.read(key: 'servers'), stored);
        }
      }
    },
  );

  test(
    'cancellation during post-login metadata cannot save a late session',
    () async {
      publicEntered = Completer<void>();
      publicRelease = Completer<void>();
      final scope = RequestScope();
      final job = connect('jellyfin', scope: scope);
      final assertion = expectLater(job, throwsA(isA<Cancelled>()));
      await publicEntered!.future;
      scope.cancel();
      publicRelease!.complete();
      await assertion;
      expect(app.servers, isEmpty);
      expect(app.activeId, isNull);
      expect(await app.secure.read(key: 'servers'), isNull);
    },
  );

  test('copied web routes and API aliases preserve reverse proxy prefixes', () {
    for (final suffix in ['/emby', '/mediabrowser', '/EMBY']) {
      expect(
        normalizeAddress(
          '$origin/proxy$suffix/web/index.html',
          newProtocol: 'emby',
          stripWebPath: true,
        ).path,
        '/proxy$suffix',
      );
    }
    expect(
      normalizeAddress(
        '$origin/proxy/web/',
        newProtocol: 'jellyfin',
        stripWebPath: true,
      ).path,
      '/proxy',
    );
    expect(
      normalizeAddress('$origin/dav/web/backups/').path,
      '/dav/web/backups',
    );
    expect(
      syncAddress('$origin/dav/web/backups').path,
      '/dav/web/backups/myjellyfinclient-servers-v1.json',
    );
  });
}
