import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum DistributionChannel {
  direct,
  googlePlay,
  appStore,
  development,
  unsupported,
}

/// Distribution identity derived from the build and runtime platform.
class DistributionPolicy {
  final DistributionChannel channel;
  const DistributionPolicy._(this.channel);

  static final current = resolve(
    platform: defaultTargetPlatform,
    flavor: appFlavor,
    release: !kDebugMode,
    web: kIsWeb,
  );

  static DistributionPolicy resolve({
    required TargetPlatform platform,
    required String? flavor,
    required bool release,
    bool web = false,
  }) {
    if (!web && platform == TargetPlatform.android) {
      if (flavor == 'direct') {
        return const DistributionPolicy._(DistributionChannel.direct);
      }
      if (flavor == 'play') {
        return const DistributionPolicy._(DistributionChannel.googlePlay);
      }
    }
    if (!web && platform == TargetPlatform.iOS && release) {
      return const DistributionPolicy._(DistributionChannel.appStore);
    }
    if (!release && flavor == null) {
      return const DistributionPolicy._(DistributionChannel.development);
    }
    return const DistributionPolicy._(DistributionChannel.unsupported);
  }

  bool get isSupported => channel != DistributionChannel.unsupported;
}
