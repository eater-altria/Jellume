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
        listener(_snapshot(info));
      } catch (_) {
        // An invalid response must not grant an entitlement.
      }
    };
    Purchases.addCustomerInfoUpdateListener(_listener!);
  }

  static SubscriptionSnapshot snapshotFrom(
    CustomerInfo info,
    String entitlement, {
    String trialEntitlement = '',
    String trialProduct = '',
  }) {
    final access = info.entitlements.all[entitlement];
    final failed =
        info.entitlements.verification == VerificationResult.failed ||
        access?.verification == VerificationResult.failed ||
        (trialEntitlement.isNotEmpty &&
            info.entitlements.all[trialEntitlement]?.verification ==
                VerificationResult.failed);
    final checkedAt = DateTime.tryParse(info.requestDate);
    if (checkedAt == null) {
      throw const BillingFailure(BillingProblem.unavailable);
    }
    final latestReceipt = checkedAt.add(const Duration(seconds: 5));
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
    final paidActive =
        !failed &&
        access?.isActive == true &&
        (expiration == null || expiresAt != null) &&
        (trialProduct.isEmpty || access?.productIdentifier != trialProduct);
    DateTime? trialStart;
    var trialActive = false;
    if (trialProduct.isNotEmpty &&
        trialEntitlement.isNotEmpty &&
        trialEntitlement != entitlement) {
      final dates =
          info.nonSubscriptionTransactions
              .where((t) => t.productIdentifier == trialProduct)
              .map((t) => DateTime.tryParse(t.purchaseDate))
              .whereType<DateTime>()
              .where((d) => !d.isAfter(latestReceipt))
              .toList()
            ..sort();
      if (dates.isNotEmpty) trialStart = dates.first;
      final evaluation = info.entitlements.all[trialEntitlement];
      final original = DateTime.tryParse(
        evaluation?.originalPurchaseDate ?? '',
      );
      if (trialStart != null &&
          original != null &&
          !original.isAfter(latestReceipt)) {
        if (original.isBefore(trialStart)) trialStart = original;
        trialActive =
            !failed &&
            evaluation?.isActive == true &&
            evaluation?.verification != VerificationResult.failed &&
            evaluation?.productIdentifier == trialProduct &&
            checkedAt.isBefore(
              trialStart.add(SubscriptionSnapshot.appTrialDuration),
            );
      }
    }
    final evaluating = !paidActive && trialActive;
    return SubscriptionSnapshot(
      active: paidActive || evaluating,
      checkedAt: checkedAt,
      expiresAt: evaluating
          ? trialStart!.add(SubscriptionSnapshot.appTrialDuration)
          : expiresAt,
      appTrial: evaluating,
      appTrialStartedAt: trialStart,
      trial: !evaluating && access?.periodType == PeriodType.trial,
      willRenew: paidActive && access?.willRenew == true,
      verified: !failed,
      // A missing expiration alone can also be a promotional entitlement or
      // incomplete subscription data. Require its matching one-time transaction.
      lifetime:
          paidActive &&
          expiration == null &&
          info.nonSubscriptionTransactions.any(
            (t) => t.productIdentifier == access?.productIdentifier,
          ),
    );
  }

  SubscriptionSnapshot _snapshot(CustomerInfo info) => snapshotFrom(
    info,
    config.entitlement,
    trialEntitlement: policy.channel == DistributionChannel.appStore
        ? config.trialEntitlement
        : '',
    trialProduct: policy.channel == DistributionChannel.appStore
        ? config.trialProduct
        : '',
  );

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
        return _snapshot(await Purchases.getCustomerInfo());
      });

  @override
  Future<List<SubscriptionPlan>> plans({bool force = false}) => _call(() async {
    // getOfferings can return a stale catalog immediately while updating it in
    // the background. A manual refresh must wait for the SDK's explicit sync
    // path, without setting any customer attributes or changing billing identity.
    final offerings = force
        ? await Purchases.syncAttributesAndOfferingsIfNeeded()
        : await Purchases.getOfferings();
    final offering = config.offering.isEmpty
        ? offerings.current
        : offerings.all[config.offering];
    final result = <SubscriptionPlan>[];
    final nextPackages = <String, Package>{};
    for (final package in offering?.availablePackages ?? const <Package>[]) {
      final product = package.storeProduct;
      if (policy.channel == DistributionChannel.appStore &&
          config.hasAppTrial &&
          product.identifier == config.trialProduct &&
          package.packageType == PackageType.custom &&
          product.productCategory == ProductCategory.nonSubscription &&
          product.subscriptionPeriod == null &&
          product.installmentsInfo == null &&
          product.price == 0 &&
          product.priceString.isNotEmpty) {
        result.add(
          SubscriptionPlan.appTrial(
            id: package.identifier,
            title: product.title,
            price: product.priceString,
          ),
        );
        nextPackages[package.identifier] = package;
        continue;
      }
      // Sell only explicitly configured Lifetime non-consumables. Historical
      // subscriptions remain valid through customerInfo/restore, never this list.
      if (product.productCategory != ProductCategory.nonSubscription ||
          package.packageType != PackageType.lifetime ||
          product.subscriptionPeriod != null ||
          product.installmentsInfo != null ||
          product.identifier == config.trialProduct ||
          product.price <= 0 ||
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
    return _snapshot(result.customerInfo);
  });

  @override
  Future<SubscriptionSnapshot> restore() =>
      _call(() async => _snapshot(await Purchases.restorePurchases()));

  @override
  void dispose() {
    _disposed = true;
    final listener = _listener;
    if (listener != null) Purchases.removeCustomerInfoUpdateListener(listener);
    _listener = null;
    _packages.clear();
  }
}
