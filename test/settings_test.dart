import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:my_jellyfin_mobile/core/state.dart';
import 'package:my_jellyfin_mobile/ui/components.dart';
import 'package:my_jellyfin_mobile/ui/settings.dart';
import 'support/fixture_api.dart';

void main() {
  testWidgets(
    'protocol device names commit on blur and retain an unfinished edit when leaving',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'settings': '{"deviceName":"Legacy phone"}',
      });
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings['deviceName'] = 'Legacy phone';
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'general')),
        ),
      );
      final jelly = find.byKey(const ValueKey('device/jellyfin'));
      final emby = find.byKey(const ValueKey('device/emby'));
      await tester.scrollUntilVisible(
        jelly,
        250,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.enterText(
        find.descendant(of: jelly, matching: find.byType(TextFormField)),
        ' Jellyfin phone ',
      );
      await tester.ensureVisible(emby);
      await tester.tap(
        find.descendant(of: emby, matching: find.byType(TextFormField)),
      );
      await tester.pumpAndSettle();
      expect(app.deviceNameFor('jellyfin'), 'Jellyfin phone');
      expect(app.deviceNameFor('emby'), 'Legacy phone');
      await tester.enterText(
        find.descendant(of: emby, matching: find.byType(TextFormField)),
        'Emby tablet',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(app.deviceNameFor('emby'), 'Emby tablet');
      final saved = jsonDecode(app.preferences.getString('settings')!) as Map;
      expect(saved['deviceNames'], {
        'jellyfin': 'Jellyfin phone',
        'emby': 'Emby tablet',
      });
      expect(normalizeDeviceName('\n\r '), 'MyJellyfinClient Mobile');
      app.dispose();
    },
  );
  testWidgets(
    'cache input clamps on blur and saves a final edit when navigating away',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'playback')),
        ),
      );
      final field = find.byType(TextFormField);
      await tester.scrollUntilVisible(
        field,
        250,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.enterText(field, '9000');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(app.value('playerCacheSizeMB'), 8192);
      expect(tester.widget<TextFormField>(field).controller!.text, '8192');
      await tester.enterText(field, '256');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(
        jsonDecode(app.preferences.getString('settings')!)['playerCacheSizeMB'],
        256,
      );
      expect(tester.takeException(), isNull);
      app.dispose();
    },
  );
}
