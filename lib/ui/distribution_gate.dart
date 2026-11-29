import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../core/distribution.dart';
import '../core/subscription/controller.dart';
import '../l10n/strings.dart';
import 'components.dart';
import 'subscription_page.dart';

/// Wraps the entire Navigator, removing old routes when access is revoked.
class DistributionGate extends StatelessWidget {
  final DistributionPolicy policy;
  final SubscriptionController? controller;
  final WidgetBuilder child;
  const DistributionGate({
    super.key,
    required this.policy,
    this.controller,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (policy.allowsUnsubscribedAccess) return child(context);
    final subscription = controller;
    if (policy.requiresSubscription && subscription != null) {
      return ValueListenableBuilder<bool>(
        valueListenable: subscription.access,
        child: Builder(builder: child),
        builder: (context, allowed, navigator) => allowed
            ? navigator!
            : SubscriptionPage(controller: subscription),
      );
    }
    return Scaffold(
      body: Ambient(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Glass(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(CupertinoIcons.info_circle, size: 40),
                      const SizedBox(height: 20),
                      Text(
                        context.tr(
                          policy.requiresSubscription ? '购买服务尚未开放' : '此构建暂不可用',
                        ),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        context.tr('此版本暂不可使用。请等待正式版本。'),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
