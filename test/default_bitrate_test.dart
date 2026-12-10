import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/playback_quality.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('selects only the preset for the active mobile transport', () async {
    const channel = MethodChannel('app.altriayu.jellume/playback_network');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? transport = 'wifi';
    var queries = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'activeTransport');
      queries++;
      return transport;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const settings = {
      defaultWifiBitrateSetting: 40000000,
      defaultCellularBitrateSetting: 2000000,
    };
    expect(await defaultPlaybackBitrate(defaultAppSettings), isNull);
    expect(queries, 0);
    expect(await defaultPlaybackBitrate(settings), 40000000);
    transport = 'cellular';
    expect(await defaultPlaybackBitrate(settings), 2000000);
    expect(
      await defaultPlaybackBitrate({
        ...settings,
        defaultCellularBitrateSetting: 123,
      }),
      isNull,
    );
    transport = 'ethernet';
    expect(await defaultPlaybackBitrate(settings), isNull);
    transport = null;
    expect(await defaultPlaybackBitrate(settings), isNull);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'no_network');
    });
    expect(await defaultPlaybackBitrate(settings), isNull);
  });

  test(
    'reads the signed-in policy afresh on the same server and token',
    () async {
      const policyKey = 'EnableVideoPlaybackTranscoding';
      Json payload = {
        'Policy': {policyKey: true},
      };
      var status = HttpStatus.ok;
      final requests = <(String, String?, String)>[];
      final client = MockClient((request) async {
        requests.add((
          request.url.path,
          request.headers['x-emby-token'],
          request.method,
        ));
        return http.Response(jsonEncode(payload), status);
      });
      final api = _PolicyApi(
        const Server(
          id: 'fixture',
          name: 'Fixture',
          address: 'https://fixture.invalid/proxy/emby',
          protocol: 'emby',
          userId: 'ordinary-user',
          userName: 'Fixture',
          token: 'synthetic-token',
          deviceId: 'fixture-device',
        ),
        client,
      );
      addTearDown(api.close);
      expect(await api.allowsVideoTranscoding(RequestScope()), isTrue);
      for (final policy in [
        {policyKey: false},
        <String, Object?>{},
        {policyKey: null},
        {policyKey: 'true'},
        {policyKey: 1},
        null,
      ]) {
        payload = {'Policy': policy};
        expect(await api.allowsVideoTranscoding(RequestScope()), isFalse);
      }
      status = HttpStatus.forbidden;
      await expectLater(
        api.allowsVideoTranscoding(RequestScope()),
        throwsA(isA<ApiException>()),
      );
      final cancelled = RequestScope()..cancel();
      await expectLater(
        api.allowsVideoTranscoding(cancelled),
        throwsA(isA<Cancelled>()),
      );
      expect(
        requests,
        List.filled(8, (
          '/proxy/emby/Users/ordinary-user',
          'synthetic-token',
          'GET',
        )),
      );
    },
  );

  test('backup round-trips the six presets and rejects other values', () {
    for (final bitrate in [0, ...fixedPlaybackBitrates]) {
      final data = exportSettings({defaultCellularBitrateSetting: bitrate});
      expect(validateSettings(data)[defaultCellularBitrateSetting], bitrate);
      expect(data[defaultWifiBitrateSetting], 0);
    }
    expect(
      () => validateSettings({defaultWifiBitrateSetting: 3000000}),
      throwsFormatException,
    );
  });

  testWidgets('mobile settings save separate choices, with both TVs isolated', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final app = AppState(preferences);
    addTearDown(app.dispose);

    Future<void> show({bool television = false, bool appleTv = false}) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: television,
            appleTv: appleTv,
            child: const MaterialApp(home: SettingsDetail(group: 'playback')),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show();
    final wifi = find.byKey(const ValueKey('setting/defaultWifiBitrate'));
    final cellular = find.byKey(
      const ValueKey('setting/defaultCellularBitrate'),
    );
    expect(wifi, findsOneWidget);
    expect(cellular, findsOneWidget);
    expect(app.settings[defaultWifiBitrateSetting], 0);
    await tester.tap(wifi);
    await tester.pumpAndSettle();
    await tester.tap(find.text('40 Mbps'));
    await tester.pumpAndSettle();
    await tester.tap(cellular);
    await tester.pumpAndSettle();
    await tester.tap(find.text('2 Mbps'));
    await tester.pumpAndSettle();
    final saved = jsonDecode(preferences.getString('settings')!) as Json;
    expect(saved[defaultWifiBitrateSetting], 40000000);
    expect(saved[defaultCellularBitrateSetting], 2000000);

    for (final appleTv in [false, true]) {
      await show(television: true, appleTv: appleTv);
      expect(find.text('默认码率'), findsNothing);
      expect(wifi, findsNothing);
      expect(cellular, findsNothing);
    }
  });
}

class _PolicyApi extends MediaApi {
  _PolicyApi(super.server, this.client);

  @override
  final http.Client client;

  @override
  void close() => client.close();
}
