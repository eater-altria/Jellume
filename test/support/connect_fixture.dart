import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/host.dart';
import 'package:jellume/core/connect/platform.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ConnectVault implements FlutterSecureStorage {
  final values = <String, String>{};
  bool fail = false;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final key = invocation.namedArguments[#key];
    if (invocation.memberName == #write) {
      if (fail) {
        return Future<void>.error(StateError('sensitive-platform-error'));
      }
      values[key as String] = invocation.namedArguments[#value] as String;
      return Future<void>.value();
    }
    if (invocation.memberName == #read) {
      return Future<String?>.value(values[key]);
    }
    return super.noSuchMethod(invocation);
  }
}

class FixturePlatform extends ConnectPlatform {
  final calls = <String>[];
  Future<void> Function(String, Json)? handler;
  bool denied = false;
  @override
  bool get supportsMediaSession => false;
  @override
  Future<String> name(String fallback) async => fallback;
  @override
  Future<bool> invoke(String method, [Json? data]) async {
    calls.add(method);
    return !denied;
  }

  @override
  void listen(Future<void> Function(String method, Json data) receive) {
    handler = receive;
  }

  @override
  void dispose() {
    handler = null;
  }
}

Future<ConnectService> connectFixture({
  bool host = false,
  ConnectApprover? approve,
  FixturePlatform? platform,
  ConnectVault? vault,
  SharedPreferences? preferences,
  Duration pairing = const Duration(minutes: 3),
  Duration resume = const Duration(minutes: 2),
  Future<List<InternetAddress>> Function()? interfaces,
}) async {
  if (preferences == null) SharedPreferences.setMockInitialValues({});
  final app = AppState(
    preferences ?? await SharedPreferences.getInstance(),
    secure: vault ?? ConnectVault(),
  );
  addTearDown(app.dispose);
  final bus = ConnectService(
    app,
    television: host,
    platform: platform ?? FixturePlatform(),
    approve: approve ?? (_) async => ConnectDecision.once,
    interfaces: interfaces ?? () async => [InternetAddress.loopbackIPv4],
    loopback: true,
    pairingLifetime: pairing,
    resumeWindow: resume,
  );
  addTearDown(bus.dispose);
  await bus.start();
  return bus;
}

void connectTestBinding() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
  });
}

Future<void> until(bool Function() ready, {int seconds = 5}) async {
  final clock = Stopwatch()..start();
  while (!ready()) {
    if (clock.elapsed > Duration(seconds: seconds)) {
      fail('Timed out waiting for a state transition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Matcher failsWith(String code) =>
    throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', code));
