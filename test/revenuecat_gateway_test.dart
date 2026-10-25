import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/subscription/config.dart';
import 'package:jellume/core/subscription/models.dart';
import 'package:jellume/core/subscription/revenuecat_gateway.dart';
import 'support/subscription_fixture.dart';

Map<String, dynamic> customerJson({
  bool active = true,
  String verification = 'VERIFIED',
  String? expiration = '2026-11-21T12:00:00Z',
  bool lifetime = false,
  String subscriptionProduct = 'synthetic.monthly',
}) {
  final entitlement = <String, dynamic>{
    'identifier': 'pro',
    'isActive': active,
    'willRenew': false,
    'latestPurchaseDate': '2026-10-21T12:00:00Z',
    'originalPurchaseDate': '2026-10-21T12:00:00Z',
    'productIdentifier': lifetime ? 'synthetic.lifetime' : subscriptionProduct,
    'isSandbox': true,
    'periodType': lifetime ? 'NORMAL' : 'TRIAL',
    'expirationDate': lifetime ? null : expiration,
    'verification': verification,
  };
  return {
    'entitlements': {
      'all': {'pro': entitlement},
      'active': active ? {'pro': entitlement} : {},
      'verification': verification,
    },
    'allPurchaseDates': {},
    'activeSubscriptions': [],
    'allPurchasedProductIdentifiers': [],
    'nonSubscriptionTransactions': [
      if (lifetime)
        {
          'transactionIdentifier': 'synthetic-lifetime-order',
          'productIdentifier': 'synthetic.lifetime',
          'purchaseDate': '2026-10-21T12:00:00Z',
        },
    ],
    'firstSeen': '2026-10-21T12:00:00Z',
    'originalAppUserId': r'$RCAnonymousID:synthetic',
    'allExpirationDates': {},
    'requestDate': '2026-10-21T12:00:00Z',
  };
}

Map<String, dynamic> phase({bool free = false, bool monthly = false}) => {
  'billingPeriod': {
    'unit': free
        ? 'WEEK'
        : monthly
        ? 'MONTH'
        : 'YEAR',
    'value': 1,
    'iso8601': free
        ? 'P1W'
        : monthly
        ? 'P1M'
        : 'P1Y',
  },
  'recurrenceMode': free ? 2 : 1,
  'billingCycleCount': free ? 1 : null,
  'price': {
    'formatted': free
        ? '¥0'
        : monthly
        ? '¥12.00'
        : '¥100.00',
    'amountMicros': free
        ? 0
        : monthly
        ? 12000000
        : 100000000,
    'currencyCode': 'CNY',
  },
  'offerPaymentMode': free ? 'FREE_TRIAL' : null,
};

Map<String, dynamic> offeringJson({
  bool android = true,
  bool prepaid = false,
  bool monthly = false,
}) {
  final plan = monthly ? 'monthly' : 'annual';
  final option = <String, dynamic>{
    'id': '$plan:trial',
    'storeProductId': 'synthetic:$plan',
    'productId': 'synthetic',
    'pricingPhases': [phase(free: true), phase(monthly: monthly)],
    'tags': [],
    'isBasePlan': false,
    'isPrepaid': prepaid,
    'fullPricePhase': phase(monthly: monthly),
    'freePhase': phase(free: true),
    'presentedOfferingContext': {'offeringIdentifier': 'default'},
  };
  final product = <String, dynamic>{
    'identifier': 'synthetic.$plan',
    'description': 'Synthetic subscription',
    'title': 'Synthetic $plan',
    'price': monthly ? 12 : 100,
    'priceString': monthly ? '¥12.00' : '¥100.00',
    'currencyCode': 'CNY',
    'productCategory': 'SUBSCRIPTION',
    'subscriptionPeriod': monthly ? 'P1M' : 'P1Y',
    if (android) 'defaultOption': option,
    if (android) 'subscriptionOptions': [option],
    if (!android)
      'introPrice': {
        'price': 0,
        'priceString': '¥0',
        'period': 'P1W',
        'cycles': 1,
        'periodUnit': 'WEEK',
        'periodNumberOfUnits': 1,
      },
  };
  final offering = <String, dynamic>{
    'identifier': 'default',
    'serverDescription': 'Synthetic',
    'metadata': {},
    'availablePackages': [
      {
        'identifier': plan,
        'packageType': monthly ? 'MONTHLY' : 'ANNUAL',
        'product': product,
        'presentedOfferingContext': {'offeringIdentifier': 'default'},
      },
    ],
  };
  return {
    'all': {'default': offering},
    'current': offering,
  };
}

Map<String, dynamic> lifetimeOfferingJson({
  bool android = true,
  String packageType = 'LIFETIME',
  String category = 'NON_SUBSCRIPTION',
  String? period,
}) {
  final data = offeringJson(android: android);
  (data['current']['availablePackages'] as List).add({
    'identifier': r'$rc_lifetime',
    'packageType': packageType,
    'product': {
      'identifier': 'synthetic.lifetime',
      'description': 'Synthetic non-consumable unlock',
      'title': 'Synthetic lifetime',
      'price': 298,
      'priceString': '¥298.00',
      'currencyCode': 'CNY',
      'productCategory': category,
      'subscriptionPeriod': period,
    },
    'presentedOfferingContext': {'offeringIdentifier': 'default'},
  });
  return data;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('purchases_flutter');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test(
      '$platform sells only lifetime without revoking existing subscriptions',
      () async {
        final android = platform == TargetPlatform.android;
        var data = lifetimeOfferingJson(android: android);
        final monthly =
            offeringJson(
                  android: android,
                  monthly: true,
                )['current']['availablePackages'][0]
                as Map;
        final customMonthly = Map<String, dynamic>.from(monthly)
          ..['identifier'] = 'custom-monthly'
          ..['packageType'] = 'CUSTOM';
        final packages = <dynamic>[
          ...data['current']['availablePackages'] as List,
        ];
        data['current']['availablePackages'] = packages;
        packages.addAll([monthly, customMonthly]);
        if (android) {
          packages.add(
            Map<String, dynamic>.from(customMonthly)
              ..['identifier'] = 'annual-label-monthly-option'
              ..['packageType'] = 'ANNUAL'
              ..['product'] = (Map<String, dynamic>.from(
                monthly['product'] as Map,
              )..['subscriptionPeriod'] = 'P1Y'),
          );
        }
        final purchases = <MethodCall>[];
        var legacyProduct = 'synthetic.monthly';
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getOfferings') return data;
          if (call.method == 'restorePurchases' ||
              call.method == 'getCustomerInfo') {
            return customerJson(subscriptionProduct: legacyProduct);
          }
          if (call.method.startsWith('purchase')) purchases.add(call);
          return null;
        });
        final gateway = RevenueCatGateway(
          DistributionPolicy.resolve(
            platform: platform,
            flavor: android ? 'play' : null,
            release: true,
          ),
          fixtureSubscriptionConfig,
        );
        expect((await gateway.plans()).map((p) => p.id), [r'$rc_lifetime']);
        for (final id in [
          'monthly',
          'annual',
          'custom-monthly',
          if (android) 'annual-label-monthly-option',
        ]) {
          await expectLater(gateway.purchase(id), throwsException);
        }
        expect(purchases, isEmpty);
        for (final product in ['synthetic.monthly', 'synthetic.annual']) {
          legacyProduct = product;
          expect((await gateway.customerInfo()).active, isTrue);
          expect((await gateway.restore()).active, isTrue);
        }
        data = offeringJson(android: android, monthly: true);
        expect(await gateway.plans(), isEmpty);
        await expectLater(gateway.purchase('annual'), throwsException);
        gateway.dispose();
      },
    );
  }

  test(
    'lifetime requires active verified entitlement and matching transaction',
    () {
      SubscriptionSnapshot read(Map<String, dynamic> json) =>
          RevenueCatGateway.snapshotFrom(CustomerInfo.fromJson(json), 'pro');
      final lifetime = read(customerJson(lifetime: true));
      expect(lifetime.active, isTrue);
      expect(lifetime.lifetime, isTrue);
      expect(lifetime.expiresAt, isNull);
      expect(lifetime.trial, isFalse);
      expect(lifetime.willRenew, isFalse);
      final refunded = read(customerJson(lifetime: true, active: false));
      expect(refunded.active, isFalse);
      expect(refunded.lifetime, isFalse);
      final failed = read(customerJson(lifetime: true, verification: 'FAILED'));
      expect(failed.active, isFalse);
      expect(failed.lifetime, isFalse);
      expect(read(customerJson(expiration: null)).lifetime, isFalse);
      final unrelated = customerJson(lifetime: true);
      unrelated['entitlements']['all']['pro']['productIdentifier'] = 'another';
      expect(read(unrelated).lifetime, isFalse);
      // A historical non-consumable purchase must not override a refunded pro
      // entitlement or a currently active subscription on the same account.
      unrelated['entitlements']['all']['pro']['expirationDate'] =
          '2026-11-21T12:00:00Z';
      expect(read(unrelated).lifetime, isFalse);
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test(
      '$platform lifetime is displayed, purchased and restored through SDK',
      () async {
        final calls = <MethodCall>[];
        var revoked = false;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'getOfferings') {
            return lifetimeOfferingJson(
              android: platform == TargetPlatform.android,
            );
          }
          if (call.method == 'checkTrialOrIntroductoryPriceEligibility') {
            fail('Lifetime-only sales must not check trial eligibility');
          }
          if (call.method == 'purchasePackage') {
            return {
              'customerInfo': customerJson(lifetime: true),
              'transaction': {
                'transactionIdentifier': 'synthetic-lifetime-order',
                'productIdentifier': 'synthetic.lifetime',
                'purchaseDate': '2026-10-21T12:00:00Z',
              },
            };
          }
          if (call.method == 'restorePurchases' ||
              call.method == 'getCustomerInfo') {
            return customerJson(lifetime: true, active: !revoked);
          }
          return null;
        });
        final gateway = RevenueCatGateway(
          DistributionPolicy.resolve(
            platform: platform,
            flavor: platform == TargetPlatform.android ? 'play' : null,
            release: true,
          ),
          fixtureSubscriptionConfig,
        );
        final plans = await gateway.plans();
        expect(plans, hasLength(1));
        final permanent = plans.singleWhere((p) => p.lifetime);
        expect(permanent.id, r'$rc_lifetime');
        expect(permanent.price, '¥298.00');
        expect(permanent.period, isNull);
        expect(permanent.trial, isNull);
        expect((await gateway.purchase(permanent.id)).lifetime, isTrue);
        final purchase = calls.singleWhere(
          (c) => c.method == 'purchasePackage',
        );
        expect(purchase.arguments['packageIdentifier'], r'$rc_lifetime');
        expect(purchase.arguments['googleOldProductIdentifier'], isNull);
        expect(
          calls.where((c) => c.method == 'purchaseSubscriptionOption'),
          isEmpty,
        );
        expect((await gateway.restore()).lifetime, isTrue);
        revoked = true;
        expect((await gateway.customerInfo(force: true)).active, isFalse);
        gateway.dispose();
      },
    );
  }

  test(
    'arbitrary one-time products and malformed lifetime packages are hidden',
    () async {
      var data = lifetimeOfferingJson();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getOfferings') return data;
        return null;
      });
      final gateway = RevenueCatGateway(
        DistributionPolicy.resolve(
          platform: TargetPlatform.android,
          flavor: 'play',
          release: true,
        ),
        fixtureSubscriptionConfig,
      );
      for (final malformed in [
        lifetimeOfferingJson(packageType: 'CUSTOM'),
        lifetimeOfferingJson(category: 'SUBSCRIPTION', period: 'P1M'),
        lifetimeOfferingJson(period: 'P1M'),
        lifetimeOfferingJson(category: 'UNKNOWN'),
      ]) {
        data = malformed;
        final plans = await gateway.plans();
        expect(plans, isEmpty);
        await expectLater(gateway.purchase(r'$rc_lifetime'), throwsException);
      }
      gateway.dispose();
    },
  );

  test(
    'SDK snapshot uses entitlement activity and rejects failed verification or malformed dates',
    () {
      final info = RevenueCatGateway.snapshotFrom(
        CustomerInfo.fromJson(customerJson()),
        'pro',
      );
      expect(info.active, isTrue);
      expect(info.trial, isTrue);
      expect(info.willRenew, isFalse);
      expect(
        RevenueCatGateway.snapshotFrom(
          CustomerInfo.fromJson(customerJson(active: false)),
          'pro',
        ).active,
        isFalse,
      );
      expect(
        RevenueCatGateway.snapshotFrom(
          CustomerInfo.fromJson(customerJson(verification: 'FAILED')),
          'pro',
        ).active,
        isFalse,
      );
      expect(
        RevenueCatGateway.snapshotFrom(
          CustomerInfo.fromJson(customerJson(expiration: 'bad')),
          'pro',
        ).active,
        isFalse,
      );
      expect(
        RevenueCatGateway.snapshotFrom(
          CustomerInfo.fromJson(customerJson()),
          'another-entitlement',
        ).active,
        isFalse,
      );
    },
  );

  test(
    'active store grace period extends the lease without granting revoked rights',
    () {
      final json = customerJson(expiration: '2026-10-20T12:00:00Z');
      json['subscriptionsByProductIdentifier'] = {
        'synthetic.monthly': {
          'productIdentifier': 'synthetic.monthly',
          'purchaseDate': '2026-10-01T12:00:00Z',
          'isSandbox': true,
          'isActive': true,
          'willRenew': true,
          'gracePeriodExpiresDate': '2026-10-23T12:00:00Z',
        },
      };
      final snapshot = RevenueCatGateway.snapshotFrom(
        CustomerInfo.fromJson(json),
        'pro',
      );
      expect(snapshot.active, isTrue);
      expect(snapshot.expiresAt, DateTime.utc(2026, 10, 23, 12));
      final failed = RevenueCatGateway.snapshotFrom(
        CustomerInfo.fromJson(customerJson(verification: 'FAILED')),
        'pro',
      );
      expect(failed.verified, isFalse);
    },
  );

  test(
    'Android annual base plans and trial offers cannot be purchased',
    () async {
      final calls = <MethodCall>[];
      var prepaid = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'getOfferings') {
          return offeringJson(prepaid: prepaid);
        }
        return null;
      });
      final gateway = RevenueCatGateway(
        DistributionPolicy.resolve(
          platform: TargetPlatform.android,
          flavor: 'play',
          release: true,
        ),
        fixtureSubscriptionConfig,
      );
      for (final value in [false, true]) {
        prepaid = value;
        expect(await gateway.plans(), isEmpty);
        await expectLater(gateway.purchase('annual'), throwsException);
      }
      expect(calls.where((c) => c.method.startsWith('purchase')), isEmpty);
      gateway.dispose();
    },
  );

  test(
    'Apple annual trials are hidden and no trial eligibility is requested',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'getOfferings') {
          return lifetimeOfferingJson(android: false);
        }
        return null;
      });
      final gateway = RevenueCatGateway(
        DistributionPolicy.resolve(
          platform: TargetPlatform.iOS,
          flavor: null,
          release: true,
        ),
        fixtureSubscriptionConfig,
      );
      final plans = await gateway.plans();
      expect(plans.single.lifetime, isTrue);
      expect(plans.single.trial, isNull);
      expect(
        calls.where(
          (c) => c.method == 'checkTrialOrIntroductoryPriceEligibility',
        ),
        isEmpty,
      );
      await expectLater(gateway.purchase('annual'), throwsException);
      expect(calls.where((c) => c.method.startsWith('purchase')), isEmpty);
      gateway.dispose();
    },
  );

  test(
    'SDK is configured once with anonymous identity and no media credentials',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      final policy = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'play',
        release: true,
      );
      final gateway = RevenueCatGateway(policy, fixtureSubscriptionConfig);
      await gateway.initialize();
      await gateway.initialize();
      final setup = calls.singleWhere((c) => c.method == 'setupPurchases');
      expect(setup.arguments['appUserId'], isNull);
      expect(setup.arguments['entitlementVerificationMode'], 'INFORMATIONAL');
      expect(
        setup.arguments['automaticDeviceIdentifierCollectionEnabled'],
        isFalse,
      );
      expect(setup.arguments['diagnosticsEnabled'], isFalse);
      final direct = RevenueCatGateway(
        DistributionPolicy.resolve(
          platform: TargetPlatform.android,
          flavor: 'direct',
          release: true,
        ),
        const SubscriptionConfig(),
      );
      await expectLater(direct.initialize(), throwsException);
      expect(calls.where((c) => c.method == 'setupPurchases'), hasLength(1));
      gateway.dispose();
      direct.dispose();
    },
  );
}
