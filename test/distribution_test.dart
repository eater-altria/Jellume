import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/distribution_gate.dart';
import 'package:jellume/ui/settings.dart';

void main() {
  test('both Android channels support free access', () {
    for (final release in [false, true]) {
      final direct = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direct',
        release: release,
      );
      expect(direct.channel, DistributionChannel.direct);
      expect(direct.isSupported, isTrue);
      final play = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'play',
        release: release,
      );
      expect(play.channel, DistributionChannel.googlePlay);
      expect(play.isSupported, isTrue);
    }
  });

  test('missing or misspelled release flavors are unsupported', () {
    for (final flavor in [null, '', 'Play', 'direc', 'development']) {
      final policy = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: flavor,
        release: true,
      );
      expect(policy.channel, DistributionChannel.unsupported);
      expect(policy.isSupported, isFalse);
    }
  });

  test('iOS release supports free access', () {
    for (final flavor in [null, 'direct', 'play']) {
      final policy = DistributionPolicy.resolve(
        platform: TargetPlatform.iOS,
        flavor: flavor,
        release: true,
      );
      expect(policy.channel, DistributionChannel.appStore);
      expect(policy.isSupported, isTrue);
    }
  });

  test('unflavored development works without weakening release defaults', () {
    for (final platform in TargetPlatform.values) {
      final policy = DistributionPolicy.resolve(
        platform: platform,
        flavor: null,
        release: false,
      );
      expect(policy.channel, DistributionChannel.development);
      expect(policy.isSupported, isTrue);
    }
    expect(
      DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direc',
        release: false,
      ).isSupported,
      isFalse,
    );
    for (final web in [false, true]) {
      expect(
        DistributionPolicy.resolve(
          platform: TargetPlatform.linux,
          flavor: 'direct',
          release: true,
          web: web,
        ).isSupported,
        isFalse,
      );
    }
    expect(
      DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direct',
        release: true,
        web: true,
      ).isSupported,
      isFalse,
    );
  });

  registerFreeAccessTests();

  testWidgets(
    'closed gate never builds content and fits small large-text views',
    (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final flavor in [null, 'unknown']) {
        var childBuilt = false;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                padding: const EdgeInsets.only(top: 40, bottom: 32),
              ),
              child: child!,
            ),
            home: DistributionGate(
              policy: DistributionPolicy.resolve(
                platform: TargetPlatform.android,
                flavor: flavor,
                release: true,
              ),
              child: (_) {
                childBuilt = true;
                return const Text('private content');
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(childBuilt, isFalse);
        expect(find.text('private content'), findsNothing);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

void registerFreeAccessTests() {
  for (final (platform, flavor) in [
    (TargetPlatform.android, 'direct'),
    (TargetPlatform.android, 'play'),
    (TargetPlatform.iOS, null),
  ]) {
    testWidgets('free access on ${platform.name}/$flavor', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance())
        ..settings['language'] = 'zh-Hans';
      addTearDown(app.dispose);
      await tester.pumpWidget(
        JellumeApp(
          app: app,
          distribution: DistributionPolicy.resolve(
            platform: platform,
            flavor: flavor,
            release: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsOneWidget);
      expect(find.text('连接你的媒体世界'), findsOneWidget);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('购买'), findsNothing);
      await tester.tap(find.text('通用'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsDetail), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
