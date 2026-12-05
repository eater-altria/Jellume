import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/sync/cloud_backup.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('mobile defaults and legacy restore options are platform-specific', () {
    expect(backupProviders(TargetPlatform.iOS, web: false), [
      BackupProvider.iCloud,
      BackupProvider.googleDrive,
      BackupProvider.webDav,
    ]);
    expect(backupProviders(TargetPlatform.android, web: false), [
      BackupProvider.googleDrive,
      BackupProvider.webDav,
    ]);
    expect(backupProviders(TargetPlatform.iOS, web: true), [
      BackupProvider.webDav,
    ]);
  });

  test(
    'CloudKit carries account and revision even for first-write conflicts',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      String? revision;
      messenger.setMockMethodCallHandler(ICloudBackup.channel, (call) async {
        calls.add(call);
        if (call.method == 'read') {
          return {
            'account': 'user-a',
            'tag': ?revision,
            if (revision != null) 'body': 'encrypted',
          };
        }
        if (call.arguments['tag'] != revision) {
          throw PlatformException(code: 'conflict');
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ICloudBackup.channel, null),
      );
      final store = ICloudBackup();
      expect(await store.read(), isNull);
      revision = 'other-device';
      await expectLater(store.write('first'), throwsFormatException);
      expect(await store.read(), 'encrypted');
      await store.write('second');
      expect(calls.last.arguments, {
        'account': 'user-a',
        'tag': 'other-device',
        'body': 'second',
      });
      store.close();
      await expectLater(store.read(), throwsA(isA<Cancelled>()));
    },
  );

  test(
    'Drive keeps simultaneous backups and can restore an older snapshot',
    () async {
      final stored = <String, String>{};
      var next = 0;
      final pause = Completer<void>();
      var writers = 0;
      http.Response jsonResponse(Object value) =>
          http.Response(jsonEncode(value), 200);
      Future<http.Response> drive(http.Request req) async {
        expect(req.url.host, 'www.googleapis.com');
        expect(req.headers['Authorization'], 'Bearer fixture');
        expect(req.followRedirects, false);
        if (req.url.path.endsWith('/about')) {
          return jsonResponse({
            'user': {'emailAddress': 'tester@example.invalid'},
          });
        }
        if (req.method == 'POST') {
          expect(req.body, contains('"parents":["appDataFolder"]'));
          expect(req.url.queryParameters['uploadType'], 'multipart');
          if (++writers == 2) pause.complete();
          await pause.future;
          final id = 'id-${++next}';
          stored[id] = req.body
              .split('Content-Type: application/json\r\n\r\n')
              .last
              .split('\r\n')
              .first;
          return jsonResponse({'id': id});
        }
        if (req.url.path == '/drive/v3/files') {
          expect(req.url.queryParameters['spaces'], 'appDataFolder');
          final entries = stored.keys.toList().reversed;
          return jsonResponse({
            'files': [
              for (final id in entries.take(
                req.url.queryParameters['pageSize'] == '1' ? 1 : 100,
              ))
                {'id': id, 'createdTime': '2026-01-01T00:00:00Z'},
            ],
          });
        }
        return http.Response(stored[req.url.pathSegments.last]!, 200);
      }

      GoogleDriveBackup open({ChooseBackup? choose}) => GoogleDriveBackup(
        authorize: () async => 'fixture',
        client: MockClient(drive),
        chooseVersion: choose,
      );
      final first = open(), second = open();
      expect(await first.read(), isNull);
      expect(await second.read(), isNull);
      await Future.wait([
        first.write('encrypted-a'),
        second.write('encrypted-b'),
      ]);
      expect(stored.values, unorderedEquals(['encrypted-a', 'encrypted-b']));
      final oldID = stored.keys.first;
      final restored = open(
        choose: (versions) async {
          expect(versions.length, 2);
          return oldID;
        },
      );
      expect(await restored.read(), stored[oldID]);
      expect(restored.account, 'tester@example.invalid');
      final stale = open();
      await stale.read();
      stored['new'] = 'changed';
      await expectLater(stale.write('discarded'), throwsFormatException);
      expect(writers, 2);
      for (final store in [first, second, restored, stale]) {
        store.close();
      }
    },
  );

  test(
    'Drive cancellation during authorization prevents network access',
    () async {
      final auth = Completer<String>();
      final store = GoogleDriveBackup(
        authorize: () => auth.future,
        client: MockClient((_) => fail('request after cancellation')),
      );
      final job = store.read();
      store.close();
      auth.complete('token');
      await expectLater(job, throwsA(isA<Cancelled>()));
    },
  );
}
