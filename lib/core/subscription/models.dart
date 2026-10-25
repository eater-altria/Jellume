enum BillingProblem { unavailable, network, pending, cancelled, noPurchase }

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
  final bool lifetime;

  /// Historical subscriptions grant access, but only lifetime is sold now.
  bool get availableForPurchase => lifetime;
  const SubscriptionPlan({
    required this.id,
    required this.title,
    required this.price,
    required BillingPeriod this.period,
    this.trial,
  }) : lifetime = false;

  const SubscriptionPlan.lifetime({
    required this.id,
    required this.title,
    required this.price,
  }) : period = null,
       trial = null,
       lifetime = true;
}

class SubscriptionSnapshot {
  final bool active, trial, willRenew, verified, lifetime;
  final DateTime checkedAt;
  final DateTime? expiresAt;
  const SubscriptionSnapshot({
    required this.active,
    required this.checkedAt,
    this.trial = false,
    this.willRenew = false,
    this.verified = true,
    this.lifetime = false,
    this.expiresAt,
  });
}

abstract interface class BillingGateway {
  Future<void> initialize();
  void setListener(void Function(SubscriptionSnapshot) listener);
  Future<SubscriptionSnapshot> customerInfo({bool force = false});
  Future<List<SubscriptionPlan>> plans();
  Future<SubscriptionSnapshot> purchase(String planId);
  Future<SubscriptionSnapshot> restore();
  void dispose();
}
