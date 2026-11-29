import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/subscription/config.dart';
import 'package:jellume/core/subscription/controller.dart';
import 'package:jellume/core/subscription/models.dart';
import 'package:jellume/core/subscription/revenuecat_gateway.dart';
import 'package:jellume/ui/distribution_gate.dart';
import 'package:jellume/ui/subscription_page.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/subscription_fixture.dart';
import 'revenuecat_gateway_test.dart' as fixtures;

const trialConfig = SubscriptionConfig(
  appleKey: 'appl_synthetic_public_key',
  trialEntitlement: 'evaluation',
  trialProduct: 'synthetic.trial7days',
  privacyUrl: 'https://example.invalid/privacy',
  termsUrl: 'https://example.invalid/terms',
);
final iosPolicy = DistributionPolicy.resolve(
  platform: TargetPlatform.iOS,
  flavor: null,
  release: true,
);
final claim = DateTime.utc(2026, 10, 25, 12);
const trialPlan = SubscriptionPlan.appTrial(
  id: 'trial_7days',
  title: '7-day Trial',
  price: r'$0.00',
);

Map<String, dynamic> trialCustomer({
  Duration age = Duration.zero,
  bool active = true,
  bool paid = false,
  String verification = 'VERIFIED',
}) {
  final data = fixtures.customerJson(active: paid, lifetime: paid);
  final entitlement = <String, dynamic>{
    ...Map<String, dynamic>.from(data['entitlements']['all']['pro'] as Map),
    'identifier': 'evaluation', 'productIdentifier': trialConfig.trialProduct,
    'isActive': active, 'verification': verification, 'expirationDate': null,
    'originalPurchaseDate': claim.toIso8601String(),
    // A later restore/latest date must never restart the trial.
    'latestPurchaseDate': claim.add(age).toIso8601String(),
  };
  data['entitlements']['all']['evaluation'] = entitlement;
  (data['nonSubscriptionTransactions'] as List).add({
    'transactionIdentifier': 'synthetic-trial-order',
    'productIdentifier': trialConfig.trialProduct,
    'purchaseDate': claim.toIso8601String(),
  });
  data['requestDate'] = claim.add(age).toIso8601String();
  return data;
}

SubscriptionSnapshot readTrial(Map<String, dynamic> data) =>
    RevenueCatGateway.snapshotFrom(
      CustomerInfo.fromJson(data),
      'pro',
      trialEntitlement: trialConfig.trialEntitlement,
      trialProduct: trialConfig.trialProduct,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'explicit catalog refresh waits for fresh SDK offerings instead of stale packages',
    () async {
      const channel = MethodChannel('purchases_flutter');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final stale = fixtures.lifetimeOfferingJson(android: false);
      final fresh = fixtures.lifetimeOfferingJson(android: false);
      fresh['current']['availablePackages'] = <dynamic>[
        ...fresh['current']['availablePackages'] as List,
        {
          'identifier': 'trial_7days',
          'packageType': 'CUSTOM',
          'product': {
            'identifier': trialConfig.trialProduct,
            'description': 'Synthetic trial',
            'title': '7-day Trial',
            'price': 0.0,
            'priceString': r'US$0.00',
            'currencyCode': 'USD',
            'productCategory': 'NON_SUBSCRIPTION',
          },
          'presentedOfferingContext': {'offeringIdentifier': 'default'},
        },
      ];
      final calls = <String>[];
      var failSync = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'getOfferings') return stale;
        if (call.method == 'syncAttributesAndOfferingsIfNeeded') {
          if (failSync) {
            throw PlatformException(
              code: '10',
              message: 'Synthetic network failure',
            );
          }
          return fresh;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final gateway = RevenueCatGateway(iosPolicy, trialConfig);
      addTearDown(gateway.dispose);
      expect((await gateway.plans()).any((p) => p.appTrial), isFalse);
      expect((await gateway.plans(force: true)).any((p) => p.appTrial), isTrue);
      expect(calls, ['getOfferings', 'syncAttributesAndOfferingsIfNeeded']);
      failSync = true;
      await expectLater(
        gateway.plans(force: true),
        throwsA(isA<BillingFailure>()),
      );
      expect(calls, isNot(contains('setAttributes')));
    },
  );
  testWidgets(
    'startup and manual refresh request fresh catalog; background reads may use cache',
    (tester) async {
      final gateway = FixtureBillingGateway(
        SubscriptionSnapshot(active: false, checkedAt: claim),
      );
      final c = SubscriptionController(
        policy: iosPolicy,
        config: trialConfig,
        gateway: gateway,
        now: () => claim,
      );
      await c.start();
      await c.refresh(force: false);
      await c.refresh();
      expect(gateway.planRefreshes, [true, false, true]);
      gateway.onPlans = () async =>
          throw const BillingFailure(BillingProblem.network);
      await c.refresh();
      expect(c.plans.where((p) => p.lifetime), isNotEmpty);
      expect(c.canStartAppTrial, isFalse);
      expect(gateway.purchaseCalls, 0);
      c.dispose();
    },
  );
  testWidgets(
    'trial approval clears pending, but pending lifetime upgrade remains visible',
    (tester) async {
      final gateway = FixtureBillingGateway(
        SubscriptionSnapshot(
          active: false,
          checkedAt: claim.subtract(const Duration(seconds: 1)),
        ),
      );
      gateway.availablePlans = [trialPlan, ...gateway.availablePlans];
      final c = SubscriptionController(
        policy: iosPolicy,
        config: trialConfig,
        gateway: gateway,
        now: () => claim,
      );
      await c.start();
      gateway.onPurchase = () async =>
          throw const BillingFailure(BillingProblem.pending);
      await c.startAppTrial();
      expect(c.problem, BillingProblem.pending);
      expect(c.hasAccess, isFalse);
      gateway.emit(readTrial(trialCustomer(age: const Duration(seconds: 1))));
      expect(c.isAppTrial, isTrue);
      expect(c.problem, isNull);
      await c.purchase(r'$rc_lifetime');
      expect(c.problem, BillingProblem.pending);
      gateway.emit(readTrial(trialCustomer(age: const Duration(seconds: 2))));
      expect(c.problem, BillingProblem.pending);
      gateway.emit(
        readTrial(trialCustomer(age: const Duration(seconds: 3), paid: true)),
      );
      expect(c.hasLifetime, isTrue);
      expect(c.problem, isNull);
      c.dispose();
    },
  );
  testWidgets(
    'SDK trial approval arriving before pending result still clears pending',
    (tester) async {
      final gateway = FixtureBillingGateway(
        SubscriptionSnapshot(
          active: false,
          checkedAt: claim.subtract(const Duration(seconds: 1)),
        ),
      );
      gateway.availablePlans = [trialPlan, ...gateway.availablePlans];
      final c = SubscriptionController(
        policy: iosPolicy,
        config: trialConfig,
        gateway: gateway,
        now: () => claim,
      );
      await c.start();
      gateway.onPurchase = () async {
        gateway.emit(readTrial(trialCustomer()));
        throw const BillingFailure(BillingProblem.pending);
      };
      await c.startAppTrial();
      expect(c.isAppTrial, isTrue);
      expect(c.problem, isNull);
      c.dispose();
    },
  );
  testWidgets(
    'trial expiry timer closes access and cannot be extended by restore',
    (tester) async {
      final age = const Duration(days: 7) - const Duration(seconds: 1);
      final gateway = FixtureBillingGateway(readTrial(trialCustomer(age: age)));
      final c = SubscriptionController(
        policy: iosPolicy,
        config: trialConfig,
        gateway: gateway,
        now: () => claim.add(age),
      );
      await c.start();
      expect(c.hasAccess, isTrue);
      gateway.onInfo = () async =>
          readTrial(trialCustomer(age: const Duration(days: 7)));
      await tester.pump(const Duration(seconds: 1));
      expect(c.hasAccess, isFalse);
      expect(c.canStartAppTrial, isFalse);
      gateway.onRestore = () async =>
          readTrial(trialCustomer(age: const Duration(days: 7, seconds: 1)));
      await c.restore();
      expect(c.problem, BillingProblem.trialExpired);
      c.dispose();
    },
  );
  testWidgets(
    'trial disclosures and claim button fit four languages and large text',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const labels = [
        '开始 7 天免费体验',
        '開始 7 天免費體驗',
        '7日間の無料体験を開始',
        'Start 7-day free trial',
      ];
      const languages = ['zh-Hans', 'zh-Hant', 'ja', 'en'];
      for (final size in [const Size(320, 480), const Size(834, 1112)]) {
        tester.view.physicalSize = size;
        for (var i = 0; i < languages.length; i++) {
          final app = AppState(prefs)
            ..settings = {...AppState.defaults, 'language': languages[i]};
          final gateway = FixtureBillingGateway(
            SubscriptionSnapshot(
              active: false,
              checkedAt: claim.subtract(const Duration(seconds: 1)),
            ),
          );
          gateway.availablePlans = [trialPlan, ...gateway.availablePlans];
          final c = SubscriptionController(
            policy: iosPolicy,
            config: trialConfig,
            gateway: gateway,
            now: () => claim,
          );
          await c.start();
          await tester.pumpWidget(
            JellumeApp(
              key: UniqueKey(),
              app: app,
              distribution: iosPolicy,
              subscription: c,
            ),
          );
          await tester.pumpAndSettle();
          final button = find.widgetWithText(FilledButton, labels[i]);
          await tester.scrollUntilVisible(
            button,
            150,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
          expect(gateway.purchaseCalls, 0);
          gateway.onPurchase = () async => readTrial(trialCustomer());
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(find.byType(SubscriptionPage), findsNothing);
          expect(c.isAppTrial, isTrue);
          gateway.onPurchase = () async =>
              throw const BillingFailure(BillingProblem.cancelled);
          await c.purchase(r'$rc_lifetime');
          expect(c.hasAccess, isTrue);
          expect(c.hasLifetime, isFalse);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          c.dispose();
          app.dispose();
        }
      }
    },
  );
  test('store-confirmed trial lasts exactly seven days, not a lifetime', () {
    final fresh = readTrial(trialCustomer());
    expect(fresh.active, isTrue);
    expect(fresh.appTrial, isTrue);
    expect(fresh.lifetime, isFalse);
    expect(fresh.willRenew, isFalse);
    expect(fresh.expiresAt, claim.add(const Duration(days: 7)));
    expect(
      readTrial(
        trialCustomer(age: const Duration(days: 7) - Duration(microseconds: 1)),
      ).active,
      isTrue,
    );
    final restored = readTrial(trialCustomer(age: const Duration(days: 7)));
    expect(restored.active, isFalse);
    expect(restored.appTrialStartedAt, claim);
  });
  test(
    'refund, verification failure and missing transaction cannot grant trial',
    () {
      expect(readTrial(trialCustomer(active: false)).active, isFalse);
      expect(readTrial(trialCustomer(verification: 'FAILED')).active, isFalse);
      final noTransaction = trialCustomer()
        ..['nonSubscriptionTransactions'] = [];
      expect(readTrial(noTransaction).active, isFalse);
      final badDate = trialCustomer();
      badDate['entitlements']['all']['evaluation']['originalPurchaseDate'] =
          'invalid';
      expect(readTrial(badDate).active, isFalse);
      final future = trialCustomer()
        ..['requestDate'] = claim
            .subtract(const Duration(seconds: 1))
            .toIso8601String();
      expect(readTrial(future).active, isTrue);
      future['requestDate'] =
          claim.subtract(const Duration(minutes: 1)).toIso8601String();
      expect(readTrial(future).active, isFalse);
    },
  );
  test(
    'trial SKU attached to paid entitlement cannot grant permanent access',
    () {
      final bad = trialCustomer();
      bad['entitlements']['all']['pro'] = {
        ...Map<String, dynamic>.from(
          bad['entitlements']['all']['evaluation'] as Map,
        ),
        'identifier': 'pro',
      };
      bad['entitlements']['all'].remove('evaluation');
      final result = readTrial(bad);
      expect(result.active, isFalse);
      expect(result.lifetime, isFalse);
    },
  );
  test('paid lifetime wins over expired free trial', () {
    final result = readTrial(
      trialCustomer(age: const Duration(days: 10), paid: true),
    );
    expect(result.active, isTrue);
    expect(result.lifetime, isTrue);
    expect(result.appTrial, isFalse);
    expect(result.expiresAt, isNull);
  });
  test(
    'SDK offering only accepts a separate zero-price custom trial package',
    () async {
      const channel = MethodChannel('purchases_flutter');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final offering = fixtures.lifetimeOfferingJson(android: false);
      final package = <String, dynamic>{
        'identifier': 'trial_7days',
        'packageType': 'CUSTOM',
        'product': {
          'identifier': trialConfig.trialProduct,
          'description': 'Synthetic trial',
          'title': '7-day Trial',
          'price': 0,
          'priceString': r'$0.00',
          'currencyCode': 'USD',
          'productCategory': 'NON_SUBSCRIPTION',
        },
        'presentedOfferingContext': {'offeringIdentifier': 'default'},
      };
      offering['current']['availablePackages'] = <dynamic>[
        ...offering['current']['availablePackages'] as List,
        package,
      ];
      var raw = fixtures.customerJson(active: false);
      String? purchased;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getOfferings') return offering;
        if (call.method == 'getCustomerInfo' ||
            call.method == 'restorePurchases') {
          return raw;
        }
        if (call.method == 'purchasePackage') {
          purchased = (call.arguments as Map)['packageIdentifier'] as String;
          raw = trialCustomer();
          return {
            'customerInfo': raw,
            'transaction': (raw['nonSubscriptionTransactions'] as List).last,
            'productIdentifier': trialConfig.trialProduct,
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final gateway = RevenueCatGateway(iosPolicy, trialConfig);
      addTearDown(gateway.dispose);
      expect((await gateway.plans()).where((p) => p.appTrial).length, 1);
      expect((await gateway.purchase('trial_7days')).appTrial, isTrue);
      expect(purchased, 'trial_7days');
      raw = trialCustomer(age: const Duration(days: 8));
      expect((await gateway.restore()).active, isFalse);
      package['product']['price'] = 0.99;
      expect((await gateway.plans()).where((p) => p.appTrial), isEmpty);
      package['product']['price'] = 0;
      package['packageType'] = 'LIFETIME';
      expect(
        (await gateway.plans()).where((p) => p.id == 'trial_7days'),
        isEmpty,
      );
    },
  );
  testWidgets(
    'claim requires explicit action and expires without restarting on restore',
    (tester) async {
      final gateway = FixtureBillingGateway(
        SubscriptionSnapshot(
          active: false,
          checkedAt: claim.subtract(const Duration(seconds: 1)),
        ),
      );
      gateway.availablePlans = [trialPlan, ...gateway.availablePlans];
      var now = claim;
      final c = SubscriptionController(
        policy: iosPolicy,
        config: trialConfig,
        gateway: gateway,
        now: () => now,
      );
      addTearDown(c.dispose);
      await c.start();
      expect(c.hasAccess, isFalse);
      expect(gateway.purchaseCalls, 0);
      expect(c.canStartAppTrial, isTrue);
      gateway.onPurchase = () async =>
          throw const BillingFailure(BillingProblem.cancelled);
      await c.startAppTrial();
      expect(c.hasAccess, isFalse);
      expect(c.canStartAppTrial, isTrue);
      final completing = Completer<SubscriptionSnapshot>();
      gateway.onPurchase = () => completing.future;
      final pending = c.startAppTrial();
      expect(c.hasAccess, isFalse);
      expect(c.canStartAppTrial, isFalse);
      completing.complete(readTrial(trialCustomer()));
      await pending;
      expect(c.isAppTrial, isTrue);
      expect(c.hasLifetime, isFalse);
      expect(c.canPurchasePlan(r'$rc_lifetime'), isTrue);
      expect(c.canStartAppTrial, isFalse);
      final before = gateway.purchaseCalls;
      await c.startAppTrial();
      expect(gateway.purchaseCalls, before);
      now = claim.add(const Duration(days: 7));
      gateway.emit(readTrial(trialCustomer(age: const Duration(days: 7))));
      expect(c.hasAccess, isFalse);
      gateway.onRestore = () async =>
          readTrial(trialCustomer(age: const Duration(days: 7, seconds: 1)));
      await c.restore();
      expect(c.hasAccess, isFalse);
      expect(c.problem, BillingProblem.trialExpired);
      expect(c.canStartAppTrial, isFalse);
      c.dispose();
    },
  );
  testWidgets(
    'no missing-price claim; gate unlocks only after free claim confirmation',
    (tester) async {
      final gateway = FixtureBillingGateway(
        SubscriptionSnapshot(
          active: false,
          checkedAt: claim.subtract(const Duration(seconds: 1)),
        ),
      );
      gateway.availablePlans = [trialPlan];
      final c = SubscriptionController(
        policy: iosPolicy,
        config: trialConfig,
        gateway: gateway,
        now: () => claim,
      );
      addTearDown(c.dispose);
      await c.start();
      expect(c.canStartAppTrial, isFalse);
      await c.startAppTrial();
      expect(gateway.purchaseCalls, 0);
      gateway.availablePlans = [
        trialPlan,
        const SubscriptionPlan.lifetime(
          id: r'$rc_lifetime',
          title: 'Lifetime',
          price: r'$1.99',
        ),
      ];
      await c.refresh();
      await tester.pumpWidget(
        MaterialApp(
          home: DistributionGate(
            policy: iosPolicy,
            controller: c,
            child: (_) => const Text('trial-content'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final start = find.text('开始 7 天免费体验');
      await tester.ensureVisible(start);
      expect(find.text('trial-content'), findsNothing);
      gateway.onPurchase = () async => readTrial(trialCustomer());
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(find.text('trial-content'), findsOneWidget);
      gateway.emit(
        readTrial(
          trialCustomer(active: false, age: const Duration(seconds: 1)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('trial-content'), findsNothing);
      expect(find.text('免费体验已领取'), findsOneWidget);
      c.dispose();
    },
  );
}
