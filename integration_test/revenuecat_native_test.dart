import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/subscription/controller.dart';
import 'package:jellume/core/subscription/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/subscription_page.dart';
import '../test/support/subscription_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native SDK bridge, paywall, restore and revoked playback cleanup', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    Glass.program = await ui.FragmentProgram.fromAsset(
      'shaders/liquid_glass.frag',
    );
    // Check real plugin registration without contacting RevenueCat or a store.
    expect(await Purchases.isConfigured, isFalse);
    final prefs = await SharedPreferences.getInstance();
    final policy = DistributionPolicy.resolve(
      platform: TargetPlatform.android,
      flavor: 'play',
      release: true,
    );
    var sequence = 0;
    SubscriptionSnapshot info(bool active, {bool lifetime = false}) {
      final date = DateTime.now().toUtc().add(
        Duration(milliseconds: ++sequence),
      );
      return SubscriptionSnapshot(
        active: active,
        checkedAt: date,
        expiresAt: lifetime ? null : date.add(const Duration(hours: 1)),
        trial: active && !lifetime,
        willRenew: !lifetime,
        lifetime: lifetime,
      );
    }

    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final language in ['zh-Hans', 'zh-Hant', 'ja', 'en']) {
      final app = AppState(prefs)
        ..settings = {...AppState.defaults, 'language': language};
      final gateway = FixtureBillingGateway(info(false));
      final c = SubscriptionController(
        policy: policy,
        config: fixtureSubscriptionConfig,
        gateway: gateway,
      );
      await c.start();
      await tester.pumpWidget(
        JellumeApp(
          key: UniqueKey(),
          app: app,
          distribution: policy,
          subscription: c,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SubscriptionPage), findsOneWidget);
      expect(find.textContaining('¥12.00'), findsNothing);
      expect(find.textContaining('¥100.00'), findsNothing);
      expect(find.textContaining('¥298.00'), findsOneWidget);
      expect(find.byType(RadioListTile<String>), findsOneWidget);
      expect(find.byType(MobileShell), findsNothing);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 350)),
      );
      await binding.takeScreenshot('revenuecat-paywall-$language');
      final permanent = find.byWidgetPredicate(
        (w) => w is RadioListTile<String> && w.value == r'$rc_lifetime',
      );
      await tester.scrollUntilVisible(
        permanent,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(permanent);
      await tester.pumpAndSettle();
      final buy = find.byType(FilledButton);
      await tester.scrollUntilVisible(
        buy,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('¥298.00'), findsOneWidget);
      expect(find.textContaining('¥298.00 /'), findsNothing);
      expect(tester.widget<FilledButton>(buy).onPressed, isNotNull);
      await binding.takeScreenshot('revenuecat-lifetime-$language');
      gateway.onRestore = () async => info(true);
      await c.restore();
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsOneWidget);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => SubscriptionPage(controller: c),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('¥12.00'), findsNothing);
      expect(find.text('¥298.00'), findsOneWidget);
      gateway.onPurchase = () async => info(true);
      await tester.scrollUntilVisible(
        buy,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await binding.takeScreenshot('revenuecat-lifetime-upgrade-$language');
      await tester.tap(buy);
      await tester.pumpAndSettle();
      expect(c.problem, BillingProblem.pending);
      expect(c.hasLifetime, isFalse);
      expect(c.hasAccess, isTrue);
      const pendingMessages = {
        'zh-Hans': '永久购买正在等待确认，现有订阅仍可使用。',
        'zh-Hant': '永久購買正在等待確認，現有訂閱仍可使用。',
        'ja': '永久アクセスの購入は確認待ちです。既存の購読は引き続き利用できます。',
        'en':
            'Your lifetime purchase is pending. Your existing subscription remains available.',
      };
      final pending = find.text(pendingMessages[language]!);
      await tester.scrollUntilVisible(
        pending,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(pending, findsOneWidget);
      gateway.emit(info(true, lifetime: true));
      await tester.pumpAndSettle();
      expect(c.hasLifetime, isTrue);
      expect(c.problem, isNull);
      expect(find.byType(FilledButton), findsNothing);
      await binding.takeScreenshot('revenuecat-lifetime-owned-$language');
      gateway.emit(info(false));
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsNothing);
      gateway.onRestore = () async => info(true, lifetime: true);
      await c.restore();
      await tester.pumpAndSettle();
      expect(c.hasLifetime, isTrue);
      expect(find.byType(MobileShell), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      app.dispose();
    }

    final app = AppState(prefs);
    const server = Server(
      id: 'subscription-fixture',
      name: '合成订阅测试',
      address: 'http://127.0.0.1:5277/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'subscription-fixture',
    );
    app.servers = [server];
    app.activeId = server.id;
    app.settings = {
      ...AppState.defaults,
      'language': 'zh-Hans',
      'autoHideControlsSeconds': 0,
    };
    final gateway = FixtureBillingGateway(info(false));
    final c = SubscriptionController(
      policy: policy,
      config: fixtureSubscriptionConfig,
      gateway: gateway,
    );
    final base = Uri.parse('http://127.0.0.1:5277');
    await http.get(base.resolve('/fixture/reset'));
    final item = await app.api(server).item('episode-0', RequestScope());
    await c.start();
    await tester.pumpWidget(
      JellumeApp(app: app, distribution: policy, subscription: c),
    );
    await tester.pumpAndSettle();
    gateway.onPurchase = () async => info(true, lifetime: true);
    await c.purchase(r'$rc_lifetime');
    await tester.pumpAndSettle();
    expect(find.byType(MobileShell), findsOneWidget);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(server: server, item: item),
        ),
      ),
    );
    Future<void> wait(bool Function() predicate) async {
      for (var i = 0; i < 150 && !predicate(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(predicate(), isTrue);
    }

    await wait(() => find.byType(PlayerPage).evaluate().isNotEmpty);
    final dynamic page = tester.state(find.byType(PlayerPage));
    final session = page.session as PlaybackSession;
    await wait(() => session.ready && session.hasValidPosition);
    await session.seek(const Duration(seconds: 10));
    gateway.emit(info(false));
    expect(
      session.closed,
      isTrue,
    ); // Synchronous listener also covers background/PiP.
    await tester.pumpAndSettle();
    expect(find.byType(PlayerPage), findsNothing);
    expect(find.byType(MobileShell), findsNothing);
    var stopped = false;
    for (var i = 0; i < 60 && !stopped; i++) {
      final events =
          jsonDecode((await http.get(base.resolve('/fixture/events'))).body)
              as List;
      stopped = events.any(
        (e) =>
            e['path'] == '/Sessions/Playing/Stopped' &&
            e['itemId'] == item.id &&
            (e['position'] as num? ?? 0) > 0,
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(stopped, isTrue);
    expect(await Purchases.isConfigured, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
    app.dispose();
  });
}
