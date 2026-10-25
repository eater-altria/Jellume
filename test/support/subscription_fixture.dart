import 'package:jellume/core/subscription/config.dart';
import 'package:jellume/core/subscription/models.dart';

const fixtureSubscriptionConfig = SubscriptionConfig(
  appleKey: 'appl_synthetic_public_key',
  googleKey: 'goog_synthetic_public_key',
  privacyUrl: 'https://example.invalid/privacy',
  termsUrl: 'https://example.invalid/terms',
);

class FixtureBillingGateway implements BillingGateway {
  SubscriptionSnapshot info;
  int initializeCalls = 0, purchaseCalls = 0, restoreCalls = 0, infoCalls = 0;
  bool disposed = false;
  final planRefreshes = <bool>[];
  void Function(SubscriptionSnapshot)? listener;
  Future<SubscriptionSnapshot> Function()? onInfo, onPurchase, onRestore;
  Future<List<SubscriptionPlan>> Function()? onPlans;
  List<SubscriptionPlan> availablePlans = const [
    SubscriptionPlan.lifetime(
      id: r'$rc_lifetime',
      title: 'Synthetic lifetime unlock',
      price: '¥298.00',
    ),
  ];
  FixtureBillingGateway(this.info);
  @override
  Future<void> initialize() async {
    initializeCalls++;
  }

  @override
  void setListener(void Function(SubscriptionSnapshot) callback) {
    listener = callback;
  }

  @override
  Future<SubscriptionSnapshot> customerInfo({bool force = false}) async {
    infoCalls++;
    return onInfo == null ? info : await onInfo!();
  }

  @override
  Future<List<SubscriptionPlan>> plans({bool force = false}) async {
    planRefreshes.add(force);
    return onPlans == null ? availablePlans : await onPlans!();
  }

  @override
  Future<SubscriptionSnapshot> purchase(String planId) async {
    purchaseCalls++;
    return onPurchase == null ? info : await onPurchase!();
  }

  @override
  Future<SubscriptionSnapshot> restore() async {
    restoreCalls++;
    return onRestore == null ? info : await onRestore!();
  }

  void emit(SubscriptionSnapshot value) {
    info = value;
    listener?.call(value);
  }

  @override
  void dispose() {
    disposed = true;
    listener = null;
  }
}
