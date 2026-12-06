import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// Makes the iOS reserved regions available to the Navigator and its overlays.
class DuoRouteGeometry extends StatefulWidget {
  const DuoRouteGeometry({super.key, required this.child});

  final Widget child;

  static Offset? sheetAnchor(BuildContext context, BuildContext trigger) {
    if (context.getInheritedWidgetOfExactType<_DuoRouteScope>()?.active !=
            true ||
        !trigger.mounted) {
      return null;
    }
    final box = trigger.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    return center.isFinite ? center : null;
  }

  @override
  State<DuoRouteGeometry> createState() => _DuoRouteGeometryState();
}

class _DuoRouteGeometryState extends State<DuoRouteGeometry> {
  // The glass shell adds or removes its MediaQuery when native regions change.
  final _routesKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return widget.child;
    }
    final original = MediaQuery.of(context);
    return GlassNavigationShell(
      child: Builder(
        key: _routesKey,
        builder: (context) {
          final bar = GlassVerticalBar.maybeOf(context);
          final hasDuoBar =
              bar != null &&
              (!bar.systemInset ||
                  bar.width == GlassVerticalBarMetrics.stripWidth);
          final reported = MediaQuery.displayFeaturesOf(context);
          final native = reported.where((feature) {
            final rect = feature.bounds;
            return !original.displayFeatures.contains(feature) &&
                rect.left >= 0 &&
                rect.top >= 0 &&
                rect.right <= original.size.width &&
                rect.bottom <= original.size.height;
          });
          final hasDuoDivision = reported.any(
            (feature) => _splitsDisplay(feature, original.size),
          );
          final isDuo = hasDuoBar || hasDuoDivision;

          // Leave padding to the platform and each page. Only merge geometry
          // into the Navigator's MediaQuery, including for routes already open.
          final features = isDuo
              ? [...original.displayFeatures, ...native]
              : original.displayFeatures;
          return GlassVerticalBar(
            data: isDuo ? bar : null,
            child: MediaQuery(
              data: original.copyWith(displayFeatures: features),
              child: _DuoRouteScope(active: isDuo, child: widget.child),
            ),
          );
        },
      ),
    );
  }

  static bool _splitsDisplay(DisplayFeature feature, Size size) {
    final rect = feature.bounds;
    return feature.type == DisplayFeatureType.hinge &&
        feature.state == DisplayFeatureState.postureHalfOpened &&
        ((rect.top <= 0 &&
                rect.bottom >= size.height &&
                rect.left > 0 &&
                rect.right < size.width) ||
            (rect.left <= 0 &&
                rect.right >= size.width &&
                rect.top > 0 &&
                rect.bottom < size.height));
  }
}

class _DuoRouteScope extends InheritedWidget {
  const _DuoRouteScope({required this.active, required super.child});

  final bool active;

  @override
  bool updateShouldNotify(_DuoRouteScope oldWidget) =>
      active != oldWidget.active;
}
