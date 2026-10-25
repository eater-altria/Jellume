import 'package:flutter/foundation.dart';
import '../distribution.dart';

class SubscriptionConfig {
  final String appleKey, googleKey, entitlement, offering;
  final String privacyUrl, termsUrl;
  final String trialEntitlement, trialProduct;
  final bool release;
  const SubscriptionConfig({
    this.appleKey = const String.fromEnvironment('RC_APPLE_SDK_KEY'),
    this.googleKey = const String.fromEnvironment('RC_GOOGLE_SDK_KEY'),
    this.entitlement = const String.fromEnvironment(
      'RC_ENTITLEMENT_ID',
      defaultValue: 'pro',
    ),
    this.offering = const String.fromEnvironment('RC_OFFERING_ID'),
    this.privacyUrl = const String.fromEnvironment('SUBSCRIPTION_PRIVACY_URL'),
    this.termsUrl = const String.fromEnvironment('SUBSCRIPTION_TERMS_URL'),
    this.trialEntitlement = const String.fromEnvironment(
      'RC_TRIAL_ENTITLEMENT_ID',
    ),
    this.trialProduct = const String.fromEnvironment(
      'RC_APPLE_TRIAL_PRODUCT_ID',
    ),
    this.release = kReleaseMode,
  });

  bool get hasAppTrial =>
      trialProduct.trim().isNotEmpty &&
      trialEntitlement.trim().isNotEmpty &&
      trialEntitlement != entitlement;

  String keyFor(DistributionPolicy policy) =>
      policy.channel == DistributionChannel.googlePlay ? googleKey : appleKey;

  bool validFor(DistributionPolicy policy) {
    if (!policy.requiresSubscription || entitlement.trim().isEmpty) {
      return false;
    }
    final key = keyFor(policy);
    final prefix = policy.channel == DistributionChannel.googlePlay
        ? 'goog_'
        : 'appl_';
    return (key.startsWith(prefix) && key.length > prefix.length) ||
        (!release && key.startsWith('test_') && key.length > 5);
  }

  static Uri? legalUri(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
            uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty
        ? uri
        : null;
  }

  bool get hasLegalLinks =>
      legalUri(privacyUrl) != null && legalUri(termsUrl) != null;

  Uri managementUri(DistributionPolicy policy) => Uri.parse(
    policy.channel == DistributionChannel.googlePlay
        ? 'https://play.google.com/store/account/subscriptions?package=app.altriayu.jellume.play'
        : 'https://apps.apple.com/account/subscriptions',
  );
}
