import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/distribution_gate.dart';

void main() {
  test('only explicit Android direct builds are the free release product', () {
    for (final release in [false, true]) {
      final direct = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direct',
        release: release,
      );
      expect(direct.channel, DistributionChannel.direct);
      expect(direct.allowsUnsubscribedAccess, isTrue);
      expect(direct.requiresSubscription, isFalse);
      final play = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'play',
        release: release,
      );
      expect(play.channel, DistributionChannel.googlePlay);
      expect(play.requiresSubscription, isTrue);
      expect(play.allowsUnsubscribedAccess, isFalse);
    }
  });

  test('missing or misspelled release flavors cannot bypass the gate', () {
    for (final flavor in [null, '', 'Play', 'direc', 'development']) {
      final policy = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: flavor,
        release: true,
      );
      expect(policy.channel, DistributionChannel.unsupported);
      expect(policy.allowsUnsubscribedAccess, isFalse);
    }
  });

  test('iOS release requires subscriptions even with a direct flavor', () {
    for (final flavor in [null, 'direct', 'play']) {
      final policy = DistributionPolicy.resolve(
        platform: TargetPlatform.iOS,
        flavor: flavor,
        release: true,
      );
      expect(policy.channel, DistributionChannel.appStore);
      expect(policy.requiresSubscription, isTrue);
      expect(policy.allowsUnsubscribedAccess, isFalse);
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
      expect(policy.allowsUnsubscribedAccess, isTrue);
    }
    expect(
      DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direc',
        release: false,
      ).allowsUnsubscribedAccess,
      isFalse,
    );
    for (final web in [false, true]) {
      expect(
        DistributionPolicy.resolve(
          platform: TargetPlatform.linux,
          flavor: 'direct',
          release: true,
          web: web,
        ).allowsUnsubscribedAccess,
        isFalse,
      );
    }
    expect(
      DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direct',
        release: true,
        web: true,
      ).allowsUnsubscribedAccess,
      isFalse,
    );
  });

  testWidgets(
    'saved settings cannot unlock Play and direct still opens shell',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'isPaid': true,
        'distribution': 'direct',
      });
      final app = AppState(await SharedPreferences.getInstance())
        ..settings = {
          ...AppState.defaults,
          'language': 'zh-Hans',
          'isPaid': true,
          'distribution': 'direct',
        };
      addTearDown(app.dispose);
      final play = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'play',
        release: true,
      );
      await tester.pumpWidget(JellumeApp(app: app, distribution: play));
      await tester.pumpAndSettle();
      expect(find.text('购买服务尚未开放'), findsOneWidget);
      expect(find.byType(MobileShell), findsNothing);
      await app.resetSettings();
      await app.setSetting('language', 'zh-Hans');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsNothing);

      final direct = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direct',
        release: true,
      );
      await tester.pumpWidget(JellumeApp(app: app, distribution: direct));
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsOneWidget);
      expect(find.text('连接你的媒体世界'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'closed gate never builds content and fits small large-text views',
    (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final flavor in ['play', 'unknown']) {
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

  testWidgets('store gate fits all languages on phones and tablets', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const cases = [
      ('zh-Hans', '购买服务尚未开放'),
      ('zh-Hant', '購買服務尚未開放'),
      ('ja', '購入サービスはまだ利用できません'),
      ('en', 'Purchases are not available yet'),
    ];
    for (final size in [const Size(320, 480), const Size(834, 1112)]) {
      tester.view.physicalSize = size;
      for (final (language, title) in cases) {
        final app = AppState(prefs)
          ..settings = {...AppState.defaults, 'language': language};
        await tester.pumpWidget(
          JellumeApp(
            app: app,
            distribution: DistributionPolicy.resolve(
              platform: TargetPlatform.android,
              flavor: 'play',
              release: true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        expect(find.byType(MobileShell), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
      }
    }
  });
}
