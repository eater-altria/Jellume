import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import '../distribution.dart';
import 'config.dart';
import 'models.dart';

class RevenueCatGateway implements BillingGateway {
  final DistributionPolicy policy;
  final SubscriptionConfig config;
  RevenueCatGateway(this.policy, this.config);
  static Future<void>? _setup;
  static String? _sdkKey;
  bool _disposed = false;
  CustomerInfoUpdateListener? _listener;
  final _packages = <String, Package>{};

  @override
  Future<void> initialize() async {
    if (!config.validFor(policy) || _disposed) {
      throw const BillingFailure(BillingProblem.unavailable);
    }
    final key = config.keyFor(policy);
    if (_sdkKey != null && _sdkKey != key) {
      throw const BillingFailure(BillingProblem.unavailable);
    }
    _sdkKey = key;
    _setup ??= _configure(key);
    try {
      await _setup;
    } catch (_) {
      _setup = null;
      _sdkKey = null;
      throw const BillingFailure(BillingProblem.unavailable);
    }
  }

  Future<void> _configure(String key) async {
    await Purchases.setLogLevel(LogLevel.error);
    final configuration = PurchasesConfiguration(key)
      ..entitlementVerificationMode = EntitlementVerificationMode.informational
      ..automaticDeviceIdentifierCollectionEnabled = false
      ..diagnosticsEnabled = false;
    // Let RevenueCat complete and acknowledge transactions. Use its anonymous
    // identity, never a Jellyfin/Emby account, credential, or server URL.
    await Purchases.configure(configuration);
  }

  @override
  void setListener(void Function(SubscriptionSnapshot) listener) {
    if (_disposed) return;
    final old = _listener;
    if (old != null) Purchases.removeCustomerInfoUpdateListener(old);
    _listener = (info) {
      if (_disposed) return;
      try {
        listener(snapshotFrom(info, config.entitlement));
      } catch (_) {
        // An invalid response must not grant an entitlement.
      }
    };
    Purchases.addCustomerInfoUpdateListener(_listener!);
  }

  static SubscriptionSnapshot snapshotFrom(
    CustomerInfo info,
    String entitlement,
  ) {
    final access = info.entitlements.all[entitlement];
    final failed =
        info.entitlements.verification == VerificationResult.failed ||
        access?.verification == VerificationResult.failed;
    final checkedAt = DateTime.tryParse(info.requestDate);
    if (checkedAt == null) {
      throw const BillingFailure(BillingProblem.unavailable);
    }
    final expiration = access?.expirationDate;
    var expiresAt = expiration == null ? null : DateTime.tryParse(expiration);
    final subscription = info.subscriptionsByProductIdentifier.values
        .where(
          (s) =>
              s.productIdentifier == access?.productIdentifier &&
              s.isActive &&
              (access?.productPlanIdentifier == null ||
                  s.productPlanIdentifier == access?.productPlanIdentifier),
        )
        .firstOrNull;
    final grace = DateTime.tryParse(subscription?.gracePeriodExpiresDate ?? '');
    if (grace != null && expiresAt != null && grace.isAfter(expiresAt)) {
      expiresAt = grace;
    }
    return SubscriptionSnapshot(
      active:
          !failed &&
          access?.isActive == true &&
          (expiration == null || expiresAt != null),
      checkedAt: checkedAt,
      expiresAt: expiresAt,
      trial: access?.periodType == PeriodType.trial,
      willRenew: access?.willRenew == true,
      verified: !failed,
      // A missing expiration alone can also be a promotional entitlement or
      // incomplete subscription data. Require its matching one-time transaction.
      lifetime:
          !failed &&
          access?.isActive == true &&
          expiration == null &&
          info.nonSubscriptionTransactions.any(
            (t) => t.productIdentifier == access?.productIdentifier,
          ),
    );
  }

  Future<T> _call<T>(Future<T> Function() action) async {
    if (_disposed) throw const BillingFailure(BillingProblem.unavailable);
    try {
      return await action();
    } on PlatformException catch (error) {
      final code = PurchasesErrorHelper.getErrorCode(error);
      throw BillingFailure(switch (code) {
        PurchasesErrorCode.purchaseCancelledError => BillingProblem.cancelled,
        PurchasesErrorCode.paymentPendingError => BillingProblem.pending,
        PurchasesErrorCode.networkError => BillingProblem.network,
        _ => BillingProblem.unavailable,
      });
    }
  }

  @override
  Future<SubscriptionSnapshot> customerInfo({bool force = false}) =>
      _call(() async {
        if (force) await Purchases.invalidateCustomerInfoCache();
        return snapshotFrom(
          await Purchases.getCustomerInfo(),
          config.entitlement,
        );
      });

  @override
  Future<List<SubscriptionPlan>> plans() => _call(() async {
    final offerings = await Purchases.getOfferings();
    final offering = config.offering.isEmpty
        ? offerings.current
        : offerings.all[config.offering];
    final result = <SubscriptionPlan>[];
    final nextPackages = <String, Package>{};
    for (final package in offering?.availablePackages ?? const <Package>[]) {
      final product = package.storeProduct;
      // Sell only explicitly configured Lifetime non-consumables. Historical
      // subscriptions remain valid through customerInfo/restore, never this list.
      if (product.productCategory != ProductCategory.nonSubscription ||
          package.packageType != PackageType.lifetime ||
          product.subscriptionPeriod != null ||
          product.installmentsInfo != null ||
          product.priceString.isEmpty) {
        continue;
      }
      result.add(
        SubscriptionPlan.lifetime(
          id: package.identifier,
          title: product.title,
          price: product.priceString,
        ),
      );
      nextPackages[package.identifier] = package;
    }
    if (!_disposed) {
      _packages
        ..clear()
        ..addAll(nextPackages);
    }
    return result;
  });

  @override
  Future<SubscriptionSnapshot> purchase(String planId) => _call(() async {
    final package = _packages[planId];
    if (package == null) throw const BillingFailure(BillingProblem.unavailable);
    final result = await Purchases.purchase(PurchaseParams.package(package));
    return snapshotFrom(result.customerInfo, config.entitlement);
  });

  @override
  Future<SubscriptionSnapshot> restore() => _call(
    () async =>
        snapshotFrom(await Purchases.restorePurchases(), config.entitlement),
  );

  @override
  void dispose() {
    _disposed = true;
    final listener = _listener;
    if (listener != null) Purchases.removeCustomerInfoUpdateListener(listener);
    _listener = null;
    _packages.clear();
  }
}
