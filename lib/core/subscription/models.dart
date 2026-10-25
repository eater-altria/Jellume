enum BillingProblem {
  unavailable,
  network,
  pending,
  cancelled,
  noPurchase,
  trialExpired,
}

class BillingFailure implements Exception {
  final BillingProblem problem;
  const BillingFailure(this.problem);
}

class BillingPeriod {
  final int count;
  final String unit;
  const BillingPeriod(this.count, this.unit);

  static BillingPeriod? parse(String? iso) {
    final match = RegExp(r'^P([1-9][0-9]*)([DWMY])$').firstMatch(iso ?? '');
    return match == null
        ? null
        : BillingPeriod(int.parse(match[1]!), match[2]!);
  }
}

class SubscriptionPlan {
  final String id, title, price;
  final BillingPeriod? period;
  final BillingPeriod? trial;
  final bool lifetime, appTrial;

  /// Historical subscriptions grant access, but only lifetime is sold now.
  bool get availableForPurchase => lifetime || appTrial;
  const SubscriptionPlan({
    required this.id,
    required this.title,
    required this.price,
    required BillingPeriod this.period,
    this.trial,
  }) : lifetime = false,
       appTrial = false;

  const SubscriptionPlan.lifetime({
    required this.id,
    required this.title,
    required this.price,
  }) : period = null,
       trial = null,
       lifetime = true,
       appTrial = false;

  const SubscriptionPlan.appTrial({
    required this.id,
    required this.title,
    required this.price,
  }) : period = null,
       trial = const BillingPeriod(7, 'D'),
       lifetime = false,
       appTrial = true;
}

class SubscriptionSnapshot {
  static const appTrialDuration = Duration(days: 7);
  final bool active, trial, willRenew, verified, lifetime, appTrial;
  final DateTime checkedAt;
  final DateTime? expiresAt;

  /// Original store-confirmed claim time, never a local first-launch clock.
  final DateTime? appTrialStartedAt;
  const SubscriptionSnapshot({
    required this.active,
    required this.checkedAt,
    this.trial = false,
    this.willRenew = false,
    this.verified = true,
    this.lifetime = false,
    this.appTrial = false,
    this.appTrialStartedAt,
    this.expiresAt,
  });
}

abstract interface class BillingGateway {
  Future<void> initialize();
  void setListener(void Function(SubscriptionSnapshot) listener);
  Future<SubscriptionSnapshot> customerInfo({bool force = false});
  Future<List<SubscriptionPlan>> plans({bool force = false});
  Future<SubscriptionSnapshot> purchase(String planId);
  Future<SubscriptionSnapshot> restore();
  void dispose();
}
