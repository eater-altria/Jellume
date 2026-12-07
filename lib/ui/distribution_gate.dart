import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../core/distribution.dart';
import '../l10n/strings.dart';
import 'components.dart';
import 'tv_mode.dart';

/// Shows an unavailable-build notice for unsupported distributions.
class DistributionGate extends StatelessWidget {
  final DistributionPolicy policy;
  final WidgetBuilder child;
  const DistributionGate({
    super.key,
    required this.policy,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (policy.isSupported) return child(context);
    final tv = TvMode.of(context);
    final scale = tv
        ? (MediaQuery.sizeOf(context).width / 1280).clamp(.75, 1.5)
        : 1.0;
    final theme = Theme.of(context);
    final alignment = tv ? TextAlign.start : TextAlign.center;
    final notice = Scaffold(
      body: Ambient(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: tv ? 936 * scale : 480),
                child: Glass(
                  effect: tv ? GlassEffect.surface : GlassEffect.full,
                  radius: tv ? 16 * scale : null,
                  padding: tv
                      ? EdgeInsets.symmetric(
                          horizontal: 72 * scale,
                          vertical: 96 * scale,
                        )
                      : const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: tv
                        ? CrossAxisAlignment.stretch
                        : CrossAxisAlignment.center,
                    children: [
                      if (!tv) ...[
                        const Icon(CupertinoIcons.info_circle, size: 40),
                        const SizedBox(height: 20),
                      ],
                      Text(
                        context.tr('此构建暂不可用'),
                        textAlign: alignment,
                        style: tv
                            ? theme.textTheme.displayMedium?.apply(
                                fontSizeFactor: scale,
                              )
                            : theme.textTheme.headlineSmall,
                      ),
                      SizedBox(height: tv ? 48 * scale : 12),
                      Text(
                        context.tr('此版本暂不可使用。请等待正式版本。'),
                        textAlign: alignment,
                        style: tv
                            ? theme.textTheme.headlineSmall?.apply(
                                fontSizeFactor: scale,
                                color: theme.colorScheme.onSurfaceVariant,
                              )
                            : null,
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
    // The closed gate replaces the Navigator and its initial focus scope.
    return tv ? FocusScope(autofocus: true, child: notice) : notice;
  }
}
