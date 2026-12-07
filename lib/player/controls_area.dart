import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/playback_glass.dart';
import '../ui/tv_mode.dart';

/// Keeps the transport panel in one pane while the video uses the entire view.
class PlaybackControlsArea extends StatelessWidget {
  const PlaybackControlsArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      SafeArea(minimum: _foldInsets(context), child: child);

  EdgeInsets _foldInsets(BuildContext context) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        TvMode.isTelevision(context)) {
      return EdgeInsets.zero;
    }

    // On iOS, the Duo adapter supplies fold geometry through MediaQuery.
    final folds = MediaQuery.displayFeaturesOf(context)
        .where(
          (feature) =>
              (feature.type == DisplayFeatureType.fold ||
                  feature.type == DisplayFeatureType.hinge) &&
              feature.state == DisplayFeatureState.postureHalfOpened,
        )
        .map((feature) => feature.bounds);
    if (folds.isEmpty) return EdgeInsets.zero;

    final window = Offset.zero & MediaQuery.sizeOf(context);
    final safeBounds = MediaQuery.paddingOf(context).deflateRect(window);
    Rect? pane;
    for (final screen in DisplayFeatureSubScreen.subScreensInBounds(
      window,
      folds,
    )) {
      final usable = screen.intersect(safeBounds);
      if (usable.isEmpty) continue;
      // Prefer the lower pane in tabletop posture and the wider safe pane
      // in book posture. Both the safe area and the fold use window coordinates.
      if (pane == null ||
          usable.bottom > pane.bottom ||
          (usable.bottom == pane.bottom && usable.width > pane.width)) {
        pane = usable;
      }
    }
    if (pane == null || pane == safeBounds) return EdgeInsets.zero;

    return EdgeInsets.fromLTRB(
      pane.left,
      pane.top,
      window.right - pane.right,
      window.bottom - pane.bottom,
    );
  }
}

class PlaybackControlsPanel extends StatelessWidget {
  const PlaybackControlsPanel({
    super.key,
    required this.title,
    required this.tvAccessories,
    required this.child,
  });

  final String title;
  final List<Widget> tvAccessories;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!TvMode.of(context)) {
      return PlaybackControlsArea(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: PlaybackGlass.controls(
              radius: 26,
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
              child: child,
            ),
          ),
        ),
      );
    }
    final size = MediaQuery.sizeOf(context);
    return Align(
      alignment: Alignment.bottomCenter,
      child: PlaybackGlass.controls(
        radius: 0,
        child: SafeArea(
          top: false,
          minimum: EdgeInsets.fromLTRB(
            size.width * .045,
            0,
            size.width * .045,
            size.height * .05,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Builder(
                        builder: (context) => Text(
                          title,
                          style: Theme.of(context).textTheme.headlineMedium,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    ...tvAccessories,
                  ],
                ),
                const SizedBox(height: 8),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
