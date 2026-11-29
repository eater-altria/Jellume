import 'dart:async';

import 'package:flutter/foundation.dart';

import '../distribution.dart';
import 'config.dart';
import 'models.dart';

/// Anonymous billing identity is managed by the SDK, independently of media
/// accounts. No entitlement, trial clock or purchase token is saved in settings.
class SubscriptionController extends ChangeNotifier {
  final DistributionPolicy policy;
  final SubscriptionConfig config;
  final BillingGateway? gateway;
  final DateTime Function() now;
  static const offlineLimit = Duration(hours: 24);
  static const operationTimeout = Duration(seconds: 30);
  bool busy = false, initialized = false, loaded = false, _disposed = false;
  bool _refreshPending = false, _leaseExpired = true;

  BillingProblem? problem;
  List<SubscriptionPlan> plans = const [];
  SubscriptionSnapshot? snapshot;
  Timer? _leaseTimer;
  Timer? _pollTimer;
  bool _foreground = true;
  final Stopwatch _leaseAge = Stopwatch();
  Duration _leaseBudget = Duration.zero;

  SubscriptionController({
    required this.policy,
    required this.config,
    this.gateway,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;

  bool get configured => config.validFor(policy) && gateway != null;
  bool get supportsAppTrial =>
      policy.channel == DistributionChannel.appStore && config.hasAppTrial;
  bool get hasClaimedAppTrial => snapshot?.appTrialStartedAt != null;
  bool get isAppTrial => hasAccess && snapshot?.appTrial == true;
  bool get appTrialExpired =>
      snapshot?.appTrialStartedAt != null &&
      !snapshot!.checkedAt.isBefore(
        snapshot!.appTrialStartedAt!.add(SubscriptionSnapshot.appTrialDuration),
      );
  bool get canStartAppTrial =>
      supportsAppTrial &&
      canPurchase &&
      snapshot?.active == false &&
      !hasClaimedAppTrial &&
      plans.any((p) => p.appTrial) &&
      plans.any((p) => p.lifetime);
  bool get hasLifetime =>
      snapshot?.active == true &&
      snapshot?.verified == true &&
      snapshot?.lifetime == true;
  bool get hasAccess =>
      policy.allowsUnsubscribedAccess ||
      (policy.requiresSubscription &&
          snapshot?.active == true &&
          snapshot!.verified &&
          now().isBefore(snapshot!.checkedAt.add(offlineLimit)) &&
          (snapshot!.expiresAt == null ||
              now().isBefore(snapshot!.expiresAt!)) &&
          !_leaseExpired &&
          _leaseAge.elapsed < _leaseBudget);
  late final _access = ValueNotifier<bool>(hasAccess);
  ValueListenable<bool> get access => _access;

  @override
  void notifyListeners() {
    _access.value = hasAccess;
    super.notifyListeners();
  }

  bool get canPurchase =>
      configured &&
      initialized &&
      loaded &&
      !busy &&
      !hasLifetime &&
      (snapshot?.active == false || hasAccess) &&
      snapshot?.verified == true &&
      config.hasLegalLinks;

  bool canPurchasePlan(String planId) {
    final plan = plans.where((p) => p.id == planId).firstOrNull;
    if (plan?.appTrial == true) return canStartAppTrial;
    return canPurchase &&
        plan != null &&
        plan.availableForPurchase &&
        (snapshot?.active == false || plan.lifetime);
  }

  Future<void> start() => refresh(force: true);

  Future<void> refresh({bool force = true}) async {
    if (_disposed || !policy.requiresSubscription || !configured) return;
    if (busy) {
      _refreshPending = true;
      return;
    }
    busy = true;
    problem = null;
    notifyListeners();
    try {
      await _initialize();
      if (_disposed) return;
      final info = await gateway!
          .customerInfo(force: force)
          .timeout(operationTimeout);
      if (_disposed) return;
      _accept(info, authoritative: force);
      await _loadPlans(force);
    } catch (e) {
      if (!_disposed) problem = _problem(e);
    } finally {
      if (!_disposed) {
        busy = false;
        notifyListeners();
        _drainRefresh();
      }
    }
  }

  Future<void> _loadPlans(bool force) async {
    try {
      final result = await gateway!
          .plans(force: force)
          .timeout(operationTimeout);
      if (_disposed) return;
      plans = List.unmodifiable(
        result.where(
          (p) => p.availableForPurchase && (!p.appTrial || supportsAppTrial),
        ),
      );
    } catch (_) {
      if (!_disposed) problem = BillingProblem.unavailable;
    }
  }

  Future<void> purchase(String planId) async {
    if (!canPurchasePlan(planId)) return;
    final plan = plans.firstWhere((p) => p.id == planId);
    await _transaction(
      () => gateway!.purchase(planId),
      lifetimePurchase: plan.lifetime,
      appTrialPurchase: plan.appTrial,
    );
  }

  Future<void> startAppTrial() async {
    final plan = plans.where((p) => p.appTrial).firstOrNull;
    if (plan != null && canStartAppTrial) await purchase(plan.id);
  }

  Future<void> restore() async {
    if (_disposed || busy || !configured) return;
    await _transaction(() async {
      final first = !initialized;
      await _initialize();
      if (_disposed) throw const BillingFailure(BillingProblem.unavailable);
      final restored = await gateway!.restore();
      if (first && !_disposed) await _loadPlans(true);
      return restored;
    }, restoring: true);
  }

  Future<void> _initialize() async {
    if (initialized) return;
    await gateway!.initialize().timeout(operationTimeout);
    if (_disposed) return;
    initialized = true;
    _schedulePolling();
    gateway!.setListener((info) => _accept(info));
  }

  Future<void> _transaction(
    Future<SubscriptionSnapshot> Function() action, {
    bool restoring = false,
    bool lifetimePurchase = false,
    bool appTrialPurchase = false,
  }) async {
    busy = true;
    problem = null;
    notifyListeners();

    try {
      // A store sheet may legitimately remain open for longer than a network
      // timeout. Keep the transaction serialized until the SDK resolves it.
      final info = await action();
      if (_disposed) return;
      _accept(info, authoritative: true);
      if ((appTrialPurchase || restoring) &&
          appTrialExpired &&
          snapshot?.verified == true &&
          !hasAccess) {
        problem = BillingProblem.trialExpired;
      } else if (!hasAccess ||
          (lifetimePurchase && !hasLifetime) ||
          (appTrialPurchase && !hasLifetime && snapshot?.appTrial != true)) {
        problem = snapshot?.verified == false
            ? BillingProblem.unavailable
            : restoring
            ? BillingProblem.noPurchase
            : BillingProblem.pending;
      }
    } catch (e) {
      if (!_disposed) {
        final reason = _problem(e);
        problem =
            reason == BillingProblem.cancelled ||
                (reason == BillingProblem.pending &&
                    appTrialPurchase &&
                    isAppTrial)
            ? null
            : reason;
      }
    } finally {
      if (!_disposed) {
        busy = false;
        notifyListeners();
        _drainRefresh();
      }
    }
  }

  static BillingProblem _problem(Object error) => error is BillingFailure
      ? error.problem
      : error is TimeoutException
      ? BillingProblem.network
      : BillingProblem.unavailable;

  void setForeground(bool value) {
    _foreground = value;
    if (value && !_disposed && _access.value != hasAccess) notifyListeners();
    _schedulePolling();
  }

  void _schedulePolling() {
    _pollTimer?.cancel();
    if (_disposed || !initialized || !_foreground) return;
    _pollTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (!busy) unawaited(refresh());
    });
  }

  void _drainRefresh() {
    if (!_refreshPending || _disposed) return;
    _refreshPending = false;
    unawaited(refresh());
  }

  void _accept(SubscriptionSnapshot info, {bool authoritative = false}) {
    if (_disposed) return;
    final previous = snapshot;
    if (previous != null && info.checkedAt.isBefore(previous.checkedAt)) return;
    if (previous != null &&
        previous.checkedAt == info.checkedAt &&
        !authoritative &&
        !previous.active &&
        info.active) {
      return;
    }

    loaded = true;
    _leaseTimer?.cancel();
    var age = now().toUtc().difference(info.checkedAt.toUtc());
    // Small device clock skew is tolerated; future or stale cached responses
    // cannot create an unbounded offline entitlement.
    if (age.isNegative && age >= const Duration(minutes: -5)) {
      age = Duration.zero;
    }
    var budget = offlineLimit - age;
    if (age.isNegative) budget = Duration.zero;
    if (info.expiresAt != null) {
      final remaining = info.expiresAt!.difference(info.checkedAt) - age;
      if (remaining < budget) budget = remaining;
    }
    if (previous != null &&
        previous.checkedAt == info.checkedAt &&
        previous.active) {
      final remaining = _leaseBudget - _leaseAge.elapsed;
      if (remaining < budget) budget = remaining;
      if (_leaseExpired) budget = Duration.zero;
    }
    snapshot = info;
    if (info.verified &&
        info.active &&
        (info.lifetime || (info.appTrial && previous?.appTrial != true)) &&
        problem == BillingProblem.pending) {
      problem = null;
    }
    if (!info.verified) problem = BillingProblem.unavailable;
    _leaseBudget = budget;
    _leaseAge
      ..reset()
      ..start();
    _leaseExpired = !info.active || budget <= Duration.zero;
    if (!_leaseExpired) {
      _leaseTimer = Timer(budget, () {
        if (_disposed) return;
        _leaseExpired = true;
        notifyListeners();
        unawaited(refresh());
      });
    }
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _leaseTimer?.cancel();
    _pollTimer?.cancel();
    _leaseAge.stop();
    gateway?.dispose();
    _access.dispose();
    super.dispose();
  }
}
