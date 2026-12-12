import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/sync/backup_coordinator.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Preferences implements SharedPreferences {
  _Preferences(this.base);
  final SharedPreferences base;
  Future<bool> Function(String)? write;

  @override
  Future<bool> setString(String key, String value) =>
      write?.call(value) ?? base.setString(key, value);

  @override
  Object? get(String key) => base.get(key);

  @override
  Future<void> reload() => base.reload();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnavailableStorage implements FlutterSecureStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw Exception(fixtureServer.token);
}

class _Store extends BackupStore {
  _Store(this.body);
  final String body;
  @override
  Future<String?> read() async => body;
  @override
  Future<void> write(String encrypted) async => fail('Unexpected upload');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Preferences prefs;
  AppState create() {
    final app = AppState(prefs);
    addTearDown(app.dispose);
    return app;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    prefs = _Preferences(await SharedPreferences.getInstance());
  });

  test(
    'unreadable recovery state blocks writes without exposing storage errors',
    () async {
      final app = AppState(prefs, secure: _UnavailableStorage());
      addTearDown(app.dispose);
      await app.load();
      expect(app.settingsWriteError, isA<PersistenceError>());
      expect(
        app.settingsWriteError.toString(),
        isNot(contains(fixtureServer.token)),
      );
      await expectLater(app.setSetting('language', 'en'), throwsStateError);
      expect(prefs.get('settings'), isNull);
    },
  );

  test(
    'matching by identity uses only the remaining unclaimed local sessions',
    () {
      Server alias(String id) =>
          Server.fromJson({...fixtureServer.toJson(), 'id': id});
      final local = [fixtureServer, alias('second')];
      final ambiguous = planImport(local, [alias('third')]);
      expect(ambiguous.added, 1);
      expect(ambiguous.retained, 2);
      final matched = planImport(local, [fixtureServer, alias('third')]);
      expect(matched.updated, 2);
      expect(matched.servers.last.id, 'second');
    },
  );

  for (final reset in [false, true]) {
    test(
      'edits queued during restore use the committed settings (reset=$reset)',
      () async {
        final app = create();
        final started = Completer<void>();
        final release = Completer<void>();
        prefs.write = (value) async {
          started.complete();
          await release.future;
          return prefs.base.setString('settings', value);
        };
        final restore = app.restoreBackup(
          [fixtureServer],
          nextSettings: {'language': 'en', 'themeMode': 'dark'},
        );
        await started.future;
        final edit = reset
            ? app.resetSettings()
            : app.setSetting('themeMode', 'system');
        final last = app.setSetting('rewindSeconds', 18);
        prefs.write = null;
        release.complete();
        await Future.wait([restore, edit, last]);
        expect(app.text('themeMode'), 'system');
        expect(
          app.text('language'),
          reset ? defaultAppSettings['language'] : 'en',
        );
        expect(app.value('rewindSeconds'), 18);
        final restarted = create();
        await restarted.load();
        expect(restarted.settings, app.settings);
        expect(restarted.servers.single.id, fixtureServer.id);
      },
    );
  }

  test(
    'rollback retry uses the old pair across repeated startup failure',
    () async {
      final app = create();
      await app.saveServers([fixtureServer]);
      await app.setSetting('themeMode', 'light');
      var attempts = 0;
      prefs.write = (value) async {
        if (++attempts == 1) await prefs.base.setString('settings', value);
        throw Exception(fixtureServer.token);
      };
      await expectLater(
        app.restoreBackup([], nextSettings: {'themeMode': 'dark'}),
        throwsA(
          isA<PersistenceError>().having(
            (e) => e.message,
            'message',
            contains('回滚'),
          ),
        ),
      );
      expect(
        app.settingsWriteError.toString(),
        isNot(contains(fixtureServer.token)),
      );
      expect(prefs.get('settings'), isNot(contains(fixtureServer.token)));
      final blocked = create();
      await blocked.load();
      expect(blocked.text('themeMode'), 'light');
      expect(blocked.servers.single.id, fixtureServer.id);
      expect(blocked.settingsWriteError, isNotNull);
      await expectLater(blocked.saveServers([]), throwsStateError);
      prefs.write = null;
      final recovered = create();
      await recovered.load();
      expect(recovered.settingsWriteError, isNull);
      expect(recovered.text('themeMode'), 'light');
      expect(jsonDecode(prefs.get('settings') as String)['themeMode'], 'light');
      expect(await recovered.secure.read(key: 'backupRollback'), isNull);
    },
  );

  testWidgets('failed settings writes are visible and later edits still work', (
    tester,
  ) async {
    final app = create();
    await app.setSetting('language', 'zh-Hans');
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    prefs.write = (_) async => false;
    final revision = app.settingsRevision;
    await expectLater(app.setSetting('themeMode', 'dark'), throwsStateError);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('设置保存失败'), findsOneWidget);
    expect(app.settingsRevision, revision);
    expect(app.text('themeMode'), 'system');
    prefs.write = (_) async => throw Exception(fixtureServer.token);
    await expectLater(app.resetSettings(), throwsStateError);
    prefs.write = null;
    await app.setSetting('rewindSeconds', 13);
    expect(app.settingsWriteError, isNull);
    expect(app.text('language'), 'zh-Hans');
    expect(app.text('themeMode'), 'system');
    expect(app.value('rewindSeconds'), 13);
    await tester.pumpAndSettle();
  });

  test(
    'upload skips conflicting restore identities and checks stale previews',
    () async {
      const secret = 'test-only-passphrase';
      final app = create();
      await app.saveServers([fixtureServer]);
      final alias = Server.fromJson({...fixtureServer.toJson(), 'id': 'alias'});
      final remote = [alias, fixtureServer];
      expect(() => planImport(app.servers, remote), throwsFormatException);
      final store = _Store(await encryptSnapshot(remote, secret));
      final coordinator = BackupCoordinator(app, store);
      final preview = await coordinator.preview(true, secret) as UploadPreview;
      expect(preview.remoteCount, 2);
      expect(preview.servers.single.id, fixtureServer.id);
      await app.setSetting('language', 'en');
      await expectLater(
        coordinator.upload(preview, secret, () => fail('stale')),
        throwsFormatException,
      );
      store.close();
      await expectLater(
        coordinator.preview(false, secret),
        throwsA(isA<Cancelled>()),
      );
    },
  );
}
