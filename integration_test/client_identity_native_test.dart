import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native SenPlayer identity, authenticated metadata and read-only settings',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      // Run only on the dedicated test simulator. Restore exact stored values.
      final originalServers = await app.secure.read(key: 'servers');
      final originalSettings = prefs.getString('settings');
      final originalActive = prefs.getString('activeServer');
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        if (originalServers == null) {
          await app.secure.delete(key: 'servers');
        } else {
          await app.secure.write(key: 'servers', value: originalServers);
        }
        for (final entry in {
          'settings': originalSettings,
          'activeServer': originalActive,
        }.entries) {
          if (entry.value == null) {
            await prefs.remove(entry.key);
          } else {
            await prefs.setString(entry.key, entry.value!);
          }
        }
        app.dispose();
      });
      app.settings.addAll({
        'deviceName': 'Legacy phone',
        'deviceNames': {'jellyfin': 'Old Jellyfin', 'emby': 'Old Emby'},
      });
      final base = Uri.parse('http://127.0.0.1:5277');
      Future<List<dynamic>> events() async =>
          jsonDecode((await http.get(base.resolve('/fixture/events'))).body)
              as List;
      for (final protocol in ['jellyfin', 'emby']) {
        final before = (await events()).length;
        final server = await app.connect(
          name: '合成连接',
          address: '$base/proxy',
          protocol: protocol,
          username: 'fixture',
          password: 'fixture',
          scope: RequestScope(),
        );
        await app.api(server).views(RequestScope());
        final requests = (await events())
            .skip(before)
            .where((e) => e['kind'] == 'api')
            .toList();
        expect(requests.map((e) => e['path']), [
          '/Users/AuthenticateByName',
          '/System/Info/Public',
          '/Users/fixture-user/Views',
        ]);
        for (final request in requests) {
          expect(request['ua'], 'SenPlayer/6.2.2');
          expect(request['auth'], true);
          expect(request['standardAuth'], protocol == 'jellyfin');
        }
        final auth = app.api(server).headers['X-Emby-Authorization']!;
        expect(
          auth,
          startsWith(
            'MediaBrowser UserId="fixture-user", Client="SenPlayer", Device="SenPlayer", ',
          ),
        );
        expect(auth, contains('Token="synthetic-token"'));
      }
      for (final scale in [1.0, 1.5]) {
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: const SettingsDetail(group: 'general'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final identity = find.text('SenPlayer / 6.2.2 · 设备名称：SenPlayer（固定）');
        await tester.scrollUntilVisible(identity, 150);
        await tester.pumpAndSettle();
        expect(identity, findsOneWidget);
        expect(find.byType(TextFormField), findsNothing);
        expect(find.textContaining('Legacy phone'), findsNothing);
        expect(tester.takeException(), isNull);
        await binding.takeScreenshot(
          'senplayer-identity-${scale == 1 ? 'normal' : 'large'}',
        );
      }
    },
  );
}
