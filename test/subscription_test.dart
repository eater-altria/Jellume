import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/subscription/config.dart';
import 'package:jellume/core/subscription/controller.dart';
import 'package:jellume/core/subscription/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/subscription_page.dart';
import 'support/subscription_fixture.dart';

final playPolicy = DistributionPolicy.resolve(
  platform: TargetPlatform.android,
  flavor: 'play',
  release: true,
);
final epoch = DateTime.utc(2026, 10, 21, 12);
SubscriptionSnapshot snapshot({
  bool active = false,
  int time = 0,
  int expires = 3600,
  bool trial = false,
  bool willRenew = true,
  bool lifetime = false,
}) => SubscriptionSnapshot(
  active: active,
  checkedAt: epoch.add(Duration(seconds: time)),
  expiresAt: lifetime ? null : epoch.add(Duration(seconds: expires)),
  trial: trial,
  willRenew: willRenew,
  lifetime: lifetime,
);
SubscriptionController controller(
  FixtureBillingGateway gateway, {
  DistributionPolicy? policy,
  SubscriptionConfig config = fixtureSubscriptionConfig,
}) => SubscriptionController(
  policy: policy ?? playPolicy,
  config: config,
  gateway: gateway,
  now: () => epoch,
);

void main() {
  test('purchase beats an equal-time cached event and sleep expires access', () async {
    var now = epoch;
    final gateway = FixtureBillingGateway(snapshot());
    final c = SubscriptionController(policy:playPolicy, config:fixtureSubscriptionConfig,
      gateway:gateway,now:() => now);
    addTearDown(c.dispose);
    await c.start();
    final pending = Completer<SubscriptionSnapshot>();
    gateway.onPurchase = () => pending.future;
    final buying = c.purchase(r'$rc_lifetime');
    gateway.emit(snapshot());
    pending.complete(snapshot(active:true,lifetime:true));
    await buying;
    expect(c.hasAccess,isTrue);
    now = now.add(const Duration(days:2));
    expect(c.hasAccess,isFalse);
    c.setForeground(true);
    expect(c.access.value,isFalse);
  });

  testWidgets(
    'subscription plans from any gateway cannot be displayed or purchased',
    (tester) async {
      final gateway = FixtureBillingGateway(snapshot());
      gateway.availablePlans = [
        const SubscriptionPlan.unavailable(
          id: 'custom-monthly',
          title: 'Old monthly',
          price: '¥12.00',
        ),
        const SubscriptionPlan.unavailable(
          id: 'annual',
          title: 'Old annual',
          price: '¥100.00',
        ),
        const SubscriptionPlan.unavailable(
          id: 'annual-12-months',
          title: 'Old annual alias',
          price: '¥100.00',
        ),
        ...gateway.availablePlans,
      ];
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      expect(c.plans.map((p) => p.id), [r'$rc_lifetime']);
      for (final id in ['custom-monthly', 'annual', 'annual-12-months']) {
        await c.purchase(id);
      }
      expect(gateway.purchaseCalls, 0);
      gateway.onRestore = () async => snapshot(active: true, time: 1);
      await c.restore();
      expect(c.hasAccess, isTrue);
      c.dispose();
    },
  );
  testWidgets(
    'lifetime purchase unlocks without expiry and blocks duplicate purchases',
    (tester) async {
      final gateway = FixtureBillingGateway(snapshot());
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      expect(c.canPurchasePlan(r'$rc_lifetime'), isTrue);
      gateway.onPurchase = () async =>
          snapshot(active: true, lifetime: true, time: 1, willRenew: false);
      await c.purchase(r'$rc_lifetime');
      expect(c.hasAccess, isTrue);
      expect(c.hasLifetime, isTrue);
      expect(c.snapshot!.expiresAt, isNull);
      expect(c.canPurchase, isFalse);
      for (final plan in c.plans) {
        await c.purchase(plan.id);
      }
      expect(gateway.purchaseCalls, 1);
      gateway.emit(snapshot(time: 2));
      expect(c.hasAccess, isFalse);
      expect(c.hasLifetime, isFalse);
      gateway.emit(snapshot(active: true, lifetime: true, time: 1));
      expect(c.hasAccess, isFalse);
      c.dispose();
    },
  );

  testWidgets(
    'subscribers can buy lifetime; pending and cancelled upgrades retain subscription',
    (tester) async {
      final gateway = FixtureBillingGateway(snapshot(active: true));
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      expect(c.canPurchasePlan('monthly'), isFalse);
      expect(c.canPurchasePlan('annual'), isFalse);
      expect(c.canPurchasePlan(r'$rc_lifetime'), isTrue);
      await c.purchase('annual');
      expect(gateway.purchaseCalls, 0);
      gateway.onPurchase = () async =>
          throw const BillingFailure(BillingProblem.cancelled);
      await c.purchase(r'$rc_lifetime');
      expect(c.problem, isNull);
      expect(c.hasAccess, isTrue);
      // A successful SDK return containing only the old subscription is not proof
      // that the one-time purchase was completed.
      gateway.onPurchase = () async => snapshot(active: true, time: 1);
      await c.purchase(r'$rc_lifetime');
      expect(c.problem, BillingProblem.pending);
      expect(c.hasLifetime, isFalse);
      expect(c.hasAccess, isTrue);
      gateway.emit(
        snapshot(active: true, lifetime: true, time: 2, willRenew: false),
      );
      expect(c.hasLifetime, isTrue);
      expect(c.problem, isNull);
      // Refunding the lifetime purchase can leave the original paid subscription
      // valid. The remaining pro entitlement must continue to grant access.
      gateway.emit(snapshot(active: true, time: 3));
      expect(c.hasAccess, isTrue);
      expect(c.hasLifetime, isFalse);
      c.dispose();
    },
  );

  testWidgets(
    'restored lifetime still requires fresh verification after 24 hours',
    (tester) async {
      final gateway = FixtureBillingGateway(snapshot());
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      c.setForeground(false);
      gateway.onRestore = () async =>
          snapshot(active: true, lifetime: true, willRenew: false, time: 1);
      await c.restore();
      expect(c.hasAccess, isTrue);
      gateway.onInfo = () async =>
          throw const BillingFailure(BillingProblem.network);
      await tester.pump(const Duration(hours: 23));
      expect(c.hasAccess, isTrue);
      await tester.pump(const Duration(hours: 1, seconds: 1));
      expect(c.hasAccess, isFalse);
      expect(c.hasLifetime, isTrue);
      expect(c.canPurchasePlan(r'$rc_lifetime'), isFalse);
      gateway.emit(snapshot(active: true, lifetime: true, time: 1));
      expect(c.hasAccess, isFalse);
      gateway.emit(snapshot(active: true, lifetime: true, time: 2));
      expect(c.hasAccess, isTrue);
      c.dispose();
    },
  );

  testWidgets('lifetime pending purchase ignores results after disposal', (
    tester,
  ) async {
    final gateway = FixtureBillingGateway(snapshot());
    final c = controller(gateway);
    await c.start();
    final result = Completer<SubscriptionSnapshot>();
    gateway.onPurchase = () => result.future;
    final buying = c.purchase(r'$rc_lifetime');
    await tester.pump();
    c.dispose();
    result.complete(snapshot(active: true, lifetime: true, time: 1));
    await buying;
    expect(c.hasLifetime, isFalse);
    expect(gateway.disposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  test(
    'configuration rejects private/wrong-platform/test release keys and unsafe links',
    () {
      expect(
        const SubscriptionConfig(googleKey: 'sk_private').validFor(playPolicy),
        isFalse,
      );
      expect(
        const SubscriptionConfig(googleKey: 'appl_wrong').validFor(playPolicy),
        isFalse,
      );
      expect(
        const SubscriptionConfig(
          googleKey: 'test_synthetic',
          release: true,
        ).validFor(playPolicy),
        isFalse,
      );
      expect(
        const SubscriptionConfig(
          googleKey: 'test_synthetic',
          release: false,
        ).validFor(playPolicy),
        isTrue,
      );
      for (final url in [
        'http://example.invalid',
        'javascript:alert(1)',
        'https://name:password@example.invalid/privacy',
        '/privacy',
      ]) {
        expect(SubscriptionConfig.legalUri(url), isNull);
      }
      expect(fixtureSubscriptionConfig.hasLegalLinks, isTrue);

    },
  );

  testWidgets('direct and missing configuration never initialize billing', (
    tester,
  ) async {
    final gateway = FixtureBillingGateway(snapshot());
    final direct = controller(
      gateway,
      policy: DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'direct',
        release: true,
      ),
    );
    await direct.start();
    expect(direct.hasAccess, isTrue);
    expect(gateway.initializeCalls, 0);
    direct.dispose();
    final missingGateway = FixtureBillingGateway(snapshot(active: true));
    final missing = controller(
      missingGateway,
      config: const SubscriptionConfig(),
    );
    await missing.start();
    expect(missing.hasAccess, isFalse);
    expect(missingGateway.initializeCalls, 0);
    missing.dispose();
  });

  testWidgets(
    'trial and cancelled renewal retain access; revocation rejects stale responses',
    (tester) async {
      final gateway = FixtureBillingGateway(
        snapshot(active: true, trial: true, willRenew: false),
      );
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      expect(c.hasAccess, isTrue);
      final pending = Completer<SubscriptionSnapshot>();
      gateway.onInfo = () => pending.future;
      final refresh = c.refresh();
      gateway.emit(snapshot(time: 2));
      expect(c.hasAccess, isFalse);
      pending.complete(snapshot(active: true, time: 1));
      await refresh;
      expect(c.hasAccess, isFalse);
      gateway.emit(snapshot(active: true, time: 1));
      expect(c.hasAccess, isFalse);
      c.dispose();
    },
  );

  testWidgets(
    'expiry removes access and an unchanged cache cannot restart the lease',
    (tester) async {
      final gateway = FixtureBillingGateway(snapshot(active: true, expires: 2));
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      expect(c.hasAccess, isTrue);
      await tester.pump(const Duration(seconds: 3));
      expect(c.hasAccess, isFalse);
      await c.refresh();
      expect(c.hasAccess, isFalse);
      gateway.emit(snapshot(active: true, time: 3, expires: 60));
      expect(c.hasAccess, isTrue);
      c.dispose();
    },
  );

  testWidgets(
    'temporary network failure preserves valid access; stale and future caches fail closed',
    (tester) async {
      final gateway = FixtureBillingGateway(snapshot(active: true));
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      gateway.onInfo = () async =>
          throw const BillingFailure(BillingProblem.network);
      await c.refresh();
      expect(c.hasAccess, isTrue);
      expect(c.problem, BillingProblem.network);
      for (final time in [-90000, 90000]) {
        final stale = controller(
          FixtureBillingGateway(
            snapshot(active: true, time: time, expires: 200000),
          ),
        );
        await stale.start();
        expect(stale.hasAccess, isFalse);
        stale.dispose();
      }
      c.dispose();
    },
  );

  testWidgets(
    'purchases serialize past network timeout and support pending, cancel and restore',
    (tester) async {
      final gateway = FixtureBillingGateway(snapshot());
      final c = controller(gateway);
      addTearDown(c.dispose);
      await c.start();
      final result = Completer<SubscriptionSnapshot>();
      gateway.onPurchase = () => result.future;
      final buying = c.purchase(r'$rc_lifetime');
      await tester.pump(const Duration(seconds: 45));
      await c.purchase(r'$rc_lifetime');
      expect(c.busy, isTrue);
      expect(gateway.purchaseCalls, 1);
      result.completeError(const BillingFailure(BillingProblem.pending));
      await buying;
      expect(c.hasAccess, isFalse);
      expect(c.problem, BillingProblem.pending);
      gateway.onPurchase = () async =>
          throw const BillingFailure(BillingProblem.cancelled);
      await c.purchase(r'$rc_lifetime');
      expect(c.problem, isNull);
      await c.restore();
      expect(c.problem, BillingProblem.noPurchase);
      gateway.onRestore = () async =>
          snapshot(active: true, lifetime: true, willRenew: false, time: 1);
      await c.restore();
      expect(c.hasAccess, isTrue);
      await c.purchase(r'$rc_lifetime');
      expect(gateway.purchaseCalls, 2);
      c.dispose();
    },
  );

  testWidgets('disposing a pending refresh ignores late responses', (
    tester,
  ) async {
    final gateway = FixtureBillingGateway(snapshot());
    final result = Completer<SubscriptionSnapshot>();
    gateway.onInfo = () => result.future;
    final c = controller(gateway);
    final starting = c.start();
    await tester.pump();
    c.dispose();
    result.complete(snapshot(active: true));
    await starting;
    expect(gateway.disposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing legal links disable purchase but permit restoration', (
    tester,
  ) async {
    final gateway = FixtureBillingGateway(snapshot());
    final c = controller(
      gateway,
      config: const SubscriptionConfig(googleKey: 'goog_synthetic'),
    );
    addTearDown(c.dispose);
    await c.start();
    expect(c.canPurchase, isFalse);
    await c.purchase('annual');
    await c.purchase(r'$rc_lifetime');
    expect(gateway.purchaseCalls, 0);
    await c.restore();
    expect(gateway.restoreCalls, 1);
    c.dispose();
  });

  testWidgets(
    'revocation disposes pushed routes, blocks back and preserves the free app',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance())
        ..settings = {...AppState.defaults, 'language': 'zh-Hans'};
      final gateway = FixtureBillingGateway(snapshot(active: true));
      final c = controller(gateway);
      await c.start();
      addTearDown(c.dispose);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        JellumeApp(app: app, distribution: playPolicy, subscription: c),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsOneWidget);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('protected route')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('protected route'), findsOneWidget);
      gateway.emit(snapshot(time: 1));
      await tester.pumpAndSettle();
      expect(find.text('protected route'), findsNothing);
      expect(find.byType(MobileShell), findsNothing);
      expect(find.byType(SubscriptionPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsNothing);
      gateway.emit(snapshot(active: true, time: 2));
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsOneWidget);
      expect(find.text('protected route'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    },
  );

  testWidgets(
    'localized paywalls keep full prices and controls at large text sizes',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final size in [const Size(320, 480), const Size(834, 1112)]) {
        tester.view.physicalSize = size;
        for (final language in ['zh-Hans', 'zh-Hant', 'ja', 'en']) {
          final app = AppState(prefs)
            ..settings = {...AppState.defaults, 'language': language};
          final gateway = FixtureBillingGateway(snapshot());
          final c = controller(gateway);
          await c.start();
          await tester.pumpWidget(
            JellumeApp(app: app, distribution: playPolicy, subscription: c),
          );
          await tester.pumpAndSettle();
          expect(find.byType(MobileShell), findsNothing);
          expect(find.textContaining('¥12.00'), findsNothing);
          expect(find.textContaining('¥100.00'), findsNothing);
          final permanent = find.byWidgetPredicate(
            (w) => w is RadioListTile<String> && w.value == r'$rc_lifetime',
          );
          await tester.scrollUntilVisible(
            permanent,
            160,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(find.byType(RadioListTile<String>), findsOneWidget);
          await tester.tap(permanent);
          await tester.pumpAndSettle();
          expect(find.text('¥298.00'), findsOneWidget);
          expect(find.textContaining('¥298.00 /'), findsNothing);
          final buy = find.byType(FilledButton);
          await tester.scrollUntilVisible(
            buy,
            160,
            scrollable: find.byType(Scrollable).first,
          );
          expect(tester.widget<FilledButton>(buy).onPressed, isNotNull);
          const lifetimeButtons = {
            'zh-Hans': '永久解锁',
            'zh-Hant': '永久解鎖',
            'ja': '永久アンロック',
            'en': 'Unlock forever',
          };
          expect(
            find.widgetWithText(FilledButton, lifetimeButtons[language]!),
            findsOneWidget,
          );
          expect(
            find.text('订阅将自动续费，除非在商店取消。免费试用资格与最终价格以商店确认页为准。'),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          c.dispose();
          app.dispose();
        }
      }
    },
  );
}
