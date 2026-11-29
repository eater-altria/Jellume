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

class SubscriptionPlan {
  final String id, title, price;
  final bool lifetime, appTrial;

  /// Historical subscriptions grant access, but only lifetime is sold now.
  bool get availableForPurchase => lifetime || appTrial;
  const SubscriptionPlan.unavailable({
    required this.id,
    required this.title,
    required this.price,
  }) : lifetime = false,
       appTrial = false;

  const SubscriptionPlan.lifetime({
    required this.id,
    required this.title,
    required this.price,
  }) : lifetime = true,
       appTrial = false;

  const SubscriptionPlan.appTrial({
    required this.id,
    required this.title,
    required this.price,
  }) : lifetime = false,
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
