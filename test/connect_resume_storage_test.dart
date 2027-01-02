import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/connect_fixture.dart';

const _last = 'connect.last';
const _vaultKey = 'connect.controller.v1';

enum _Failure { reject, exception }

class _Write {
  _Write({this.failure, bool pause = false}) {
    if (!pause) release();
  }
  final _Failure? failure;
  final started = Completer<void>();
  final _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }
}

/// Model the legacy preferences API's optimistic cache separately from disk.
/// A fresh instance sees only writes that survived a process restart.
class _Prefs extends Fake implements SharedPreferences {
  _Prefs([this.disk]) : cached = disk;
  String? disk, cached;
  _Write? next;
  final writes = <String?>[];

  @override
  bool? getBool(String key) => key == 'connect.autoDiscover' ? false : null;

  @override
  String? getString(String key) => key == _last ? cached : null;

  @override
  bool containsKey(String key) => key == _last && cached != null;

  @override
  Future<bool> remove(String key) => _commit(key, null);

  @override
  Future<bool> setString(String key, String value) => _commit(key, value);

  Future<bool> _commit(String key, String? value) async {
    expect(key, _last);
    writes.add(value);
    cached = value;
    final attempt = next;
    next = null;
    if (attempt != null) {
      attempt.started.complete();
      await attempt._gate.future;
      switch (attempt.failure) {
        case _Failure.reject:
          return false;
        case _Failure.exception:
          throw StateError('private platform diagnostics');
        case null:
          break;
      }
    }
    disk = value;
    return true;
  }

  _Prefs restart() => _Prefs(disk);
}

Future<ConnectService> _television() =>
    connectFixture(host: true, approve: (_) async => ConnectDecision.always);

Future<void> _pair(ConnectService tv, ConnectController client) async {
  await tv.host.showPairing();
  await client.pair(tv.host.link.toString());
}

void main() {
  connectTestBinding();

  for (final failure in _Failure.values) {
    for (final fromTv in [false, true]) {
      test(
        'failed last-TV removal ($failure, from TV $fromTv) prevents restart but preserves manual pairing',
        () async {
          final tv = await _television();
          final vault = ConnectVault();
          final prefs = _Prefs();
          final phone = await connectFixture(vault: vault, preferences: prefs);
          await _pair(tv, phone.client);
          final id = tv.host.store.id;
          expect(prefs.disk, id);
          expect(
            jsonDecode(vault.values[_vaultKey]!),
            isNot(contains('resumeBlocked')),
          );
          prefs.next = _Write(failure: failure);
          if (fromTv) {
            tv.host.disconnect(tv.host.devices.single.id);
            await until(() => phone.client.errorCode == 'storage');
            expect(phone.client.status, ConnectStatus.error);
          } else {
            await expectLater(phone.client.disconnect(), failsWith('storage'));
            expect(phone.client.status, ConnectStatus.disconnected);
          }
          await until(() => tv.host.onlineCount == 0);
          expect(phone.client.state, isEmpty);
          expect(prefs.cached, isNull);
          expect(prefs.disk, id);
          expect(vault.values.keys, [_vaultKey]);
          final data = jsonDecode(vault.values[_vaultKey]!);
          expect(data['resumeBlocked'], isTrue);
          expect(data['records'], hasLength(1));

          final restoredPrefs = prefs.restart();
          final restored = await connectFixture(
            vault: vault,
            preferences: restoredPrefs,
          );
          expect(restored.client.status, ConnectStatus.disconnected);
          expect(restored.client.device, isNull);
          expect(restored.client.devices.single.id, id);
          restored.client.networkChanged();
          expect(restored.client.status, ConnectStatus.disconnected);
          await restored.client.reconnect(id);
          expect(restored.client.connected, isTrue);
          expect(restored.client.device!.id, id);
          expect(
            jsonDecode(vault.values[_vaultKey]!),
            isNot(contains('resumeBlocked')),
          );

          restored.setForeground(false);
          await until(() => tv.host.onlineCount == 0);
          final next = await connectFixture(
            vault: vault,
            preferences: restoredPrefs.restart(),
          );
          await until(() => next.client.connected);
          expect(next.client.device!.id, id);
          await tv.host.disable();
        },
      );
    }

    test(
      'failed remembered target save ($failure) is reported and never restores from the optimistic cache',
      () async {
        final tv = await _television();
        final vault = ConnectVault();
        final prefs = _Prefs()..next = _Write(failure: failure);
        final phone = await connectFixture(vault: vault, preferences: prefs);
        await expectLater(_pair(tv, phone.client), failsWith('storage'));
        await until(() => tv.host.onlineCount == 0);
        expect(phone.client.errorCode, 'storage');
        expect(phone.client.connected, isFalse);
        expect(prefs.cached, tv.host.store.id);
        expect(prefs.disk, isNull);
        final restored = await connectFixture(vault: vault, preferences: prefs);
        expect(restored.client.status, ConnectStatus.disconnected);
        expect(restored.client.devices.single.id, tv.host.store.id);
        await restored.client.reconnect(tv.host.store.id);
        expect(restored.client.connected, isTrue);
        expect(prefs.disk, tv.host.store.id);
        await tv.host.disable();
      },
    );

    test(
      'forget still erases the credential when removing the last TV fails ($failure)',
      () async {
        final tv = await _television();
        final vault = ConnectVault();
        final prefs = _Prefs();
        final phone = await connectFixture(vault: vault, preferences: prefs);
        await _pair(tv, phone.client);
        final id = tv.host.store.id;
        prefs.next = _Write(failure: failure);
        await phone.client.forget(id);
        await until(() => tv.host.onlineCount == 0);
        expect(prefs.disk, id);
        expect(phone.client.devices, isEmpty);
        expect(jsonDecode(vault.values[_vaultKey]!)['records'], isEmpty);
        final restored = await connectFixture(
          vault: vault,
          preferences: prefs.restart(),
        );
        expect(restored.client.devices, isEmpty);
        expect(restored.client.status, ConnectStatus.disconnected);
        await expectLater(
          restored.client.reconnect(id),
          failsWith('unauthorized'),
        );
        await tv.host.disable();
      },
    );
  }

  test(
    'a late close failure from the old room cannot replace the new target',
    () async {
      final first = await _television(), second = await _television();
      final vault = ConnectVault();
      final prefs = _Prefs();
      final phone = await connectFixture(vault: vault, preferences: prefs);
      await _pair(first, phone.client);
      await second.host.showPairing();
      final slow = prefs.next = _Write(
        failure: _Failure.exception,
        pause: true,
      );
      addTearDown(slow.release);
      first.host.disconnect(first.host.devices.single.id);
      await slow.started.future.timeout(const Duration(seconds: 4));
      final statuses = <ConnectStatus>[];
      phone.client.addListener(() => statuses.add(phone.client.status));
      final pairing = phone.client.pair(second.host.link.toString());
      expect(phone.client.status, ConnectStatus.pairing);
      slow.release();
      await pairing;
      expect(statuses, isNot(contains(ConnectStatus.error)));
      expect(phone.client.device!.id, second.host.store.id);
      expect(phone.client.devices, hasLength(2));
      expect(prefs.writes, [first.host.store.id, null, second.host.store.id]);
      expect(prefs.disk, second.host.store.id);
      phone.setForeground(false);
      await until(() => second.host.onlineCount == 0);
      final restored = await connectFixture(
        vault: vault,
        preferences: prefs.restart(),
      );
      await until(() => restored.client.connected);
      expect(restored.client.device!.id, second.host.store.id);
      expect(first.host.onlineCount, 0);
      await first.host.disable();
      await second.host.disable();
    },
  );

  test('a stale preference that still cannot be removed does not block choosing another TV', () async {
    final first = await _television(), second = await _television();
    final vault = ConnectVault();
    final prefs = _Prefs();
    final phone = await connectFixture(vault: vault, preferences: prefs);
    await _pair(first, phone.client);
    prefs.next = _Write(failure: _Failure.reject);
    await expectLater(phone.client.disconnect(), failsWith('storage'));
    await until(() => first.host.onlineCount == 0);
    final restartedPrefs = prefs.restart()
      ..next = _Write(failure: _Failure.exception);
    final restarted = await connectFixture(
      vault: vault,
      preferences: restartedPrefs,
    );
    expect(restarted.client.status, ConnectStatus.disconnected);
    await _pair(second, restarted.client);
    expect(first.host.onlineCount, 0);
    expect(restarted.client.device!.id, second.host.store.id);
    expect(restarted.client.devices, hasLength(2));
    expect(restartedPrefs.writes, [null, second.host.store.id]);
    expect(restartedPrefs.disk, second.host.store.id);
    expect(
      jsonDecode(vault.values[_vaultKey]!),
      isNot(contains('resumeBlocked')),
    );
    await first.host.disable();
    await second.host.disable();
  });

  test(
    'a delayed target write cannot outlast an explicit disconnect',
    () async {
      final tv = await _television();
      final vault = ConnectVault();
      final prefs = _Prefs();
      final phone = await connectFixture(vault: vault, preferences: prefs);
      final slow = prefs.next = _Write(pause: true);
      addTearDown(slow.release);
      final stopped = expectLater(
        _pair(tv, phone.client),
        failsWith('disconnected'),
      );
      await slow.started.future.timeout(const Duration(seconds: 4));
      final disconnect = phone.client.disconnect();
      expect(phone.client.status, ConnectStatus.disconnected);
      expect(prefs.writes, [tv.host.store.id]);
      slow.release();
      await disconnect;
      await stopped;
      expect(prefs.writes, [tv.host.store.id, null]);
      expect(prefs.disk, isNull);
      final restored = await connectFixture(
        vault: vault,
        preferences: prefs.restart(),
      );
      expect(restored.client.status, ConnectStatus.disconnected);
      expect(restored.client.devices.single.id, tv.host.store.id);
      await tv.host.disable();
    },
  );
}
