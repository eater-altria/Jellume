import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum DistributionChannel {
  direct,
  googlePlay,
  appStore,
  development,
  unsupported,
}

/// Build identity, never a preference or a value imported by connection sync.
/// This describes the required access policy; it does not verify purchases.
class DistributionPolicy {
  final DistributionChannel channel;
  const DistributionPolicy._(this.channel);

  static final current = resolve(
    platform: defaultTargetPlatform,
    flavor: appFlavor,
    release: kReleaseMode,
    web: kIsWeb,
    storeDevelopment: const bool.fromEnvironment('RC_ENABLE_IN_DEBUG'),
  );

  static DistributionPolicy resolve({
    required TargetPlatform platform,
    required String? flavor,
    required bool release,
    bool web = false,
    bool storeDevelopment = false,
  }) {
    if (!web && platform == TargetPlatform.android) {
      if (flavor == 'direct') {
        return const DistributionPolicy._(DistributionChannel.direct);
      }
      if (flavor == 'play') {
        return const DistributionPolicy._(DistributionChannel.googlePlay);
      }
    }
    if (!web &&
        platform == TargetPlatform.iOS &&
        (release || storeDevelopment)) {
      return const DistributionPolicy._(DistributionChannel.appStore);
    }
    // Permit unflavored development/tests, but never treat an unknown release
    // or a misspelled Android flavor as the free self-distributed product.
    if (!release && flavor == null) {
      return const DistributionPolicy._(DistributionChannel.development);
    }
    return const DistributionPolicy._(DistributionChannel.unsupported);
  }

  bool get requiresSubscription =>
      channel == DistributionChannel.googlePlay ||
      channel == DistributionChannel.appStore;

  bool get allowsUnsubscribedAccess =>
      channel == DistributionChannel.direct ||
      channel == DistributionChannel.development;
}
