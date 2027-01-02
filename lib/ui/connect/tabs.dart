import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
// The package publishes resolved strip geometry, but its native edge signal
// distinguishes UIKit's strip from ordinary asymmetric screen insets.
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/widgets/surfaces/vertical_bar_regions.dart';
import 'package:material_ui/material_ui.dart';

import '../components.dart';
import '../tab_bar_glass.dart';
import '../theme.dart';

typedef JellumeStrip = liquid.GlassVerticalBarData;

/// Match the side reserved by UIKit. A notch alone must never switch the UI
/// from the bottom tabs to a vertical control strip.
Widget withJellumeStrip(
  BuildContext context,
  Widget Function(JellumeStrip?) build,
) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return build(null);
  return ValueListenableBuilder(
    valueListenable: VerticalBarRegions.instance.edge,
    builder: (context, nativeEdge, _) {
      final bar = nativeEdge == null
          ? null
          : liquid.GlassVerticalBar.maybeOf(context);
      final matches =
          bar != null &&
          bar.edge == nativeEdge &&
          bar.width >=
              liquid.GlassVerticalBarMetrics.controlExtent +
                  liquid.GlassVerticalBarMetrics.inset;
      return build(matches ? bar : null);
    },
  );
}

/// Shared by the application shell and the three destinations in Connect.
class JellumeTabs extends StatelessWidget {
  const JellumeTabs({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.liveLens,
    this.strip,
    this.keyboardInset = 0,
  }) : assert(tabs.length >= 2);

  final List<({IconData icon, String label})> tabs;
  final int selected;
  final ValueChanged<int> onSelect;
  final bool liveLens;
  final JellumeStrip? strip;

  /// The source window inset before Scaffold removes it from its body.
  final double keyboardInset;
  bool get vertical => strip != null;

  @override
  Widget build(BuildContext context) => vertical
      ? _vertical(context, strip!)
      : TabBarGlass(
          index: selected,
          count: tabs.length,
          liveLens: liveLens,
          child: _content(context),
        );

  Widget _vertical(BuildContext context, liquid.GlassVerticalBarData bar) {
    const extent = liquid.GlassVerticalBarMetrics.controlExtent;
    final trailing = bar.edge == liquid.GlassVerticalBarEdge.trailing;
    final edgeInset = bar.width - liquid.GlassVerticalBarMetrics.inset - extent;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.maxHeight - bar.bottom;
        final capsuleHeight =
            tabs.length * liquid.GlassVerticalBarMetrics.itemExtent +
            liquid.GlassVerticalBarMetrics.spacing;
        if (availableHeight >= capsuleHeight) {
          return _content(context);
        }

        final primary = glassControlForeground(Theme.of(context).colorScheme);
        Widget button(int index) => IconButton(
          constraints: const BoxConstraints.tightFor(
            width: extent,
            height: extent,
          ),
          isSelected: selected == index,
          selectedIcon: Icon(tabs[index].icon, color: primary),
          icon: Icon(tabs[index].icon),
          tooltip: tabs[index].label,
          onPressed: () => onSelect(index),
        );

        // A camera cutout behind the keyboard no longer shortens the strip.
        return Padding(
          padding: EdgeInsetsDirectional.only(
            start: trailing ? 0 : edgeInset,
            end: trailing ? edgeInset : 0,
            bottom: math.max(
              liquid.GlassVerticalBarMetrics.edgeMargin,
              bar.bottom - keyboardInset,
            ),
          ),
          child: Align(
            alignment: trailing
                ? AlignmentDirectional.bottomEnd
                : AlignmentDirectional.bottomStart,
            child: SizedBox(
              width: extent,
              child: Glass(
                effect: GlassEffect.scrollOverlay,
                prominent: true,
                radius: extent / 2,
                padding: EdgeInsets.zero,
                child: SingleChildScrollView(
                  primary: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [for (int i = 0; i < tabs.length; i++) button(i)],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _content(BuildContext context) {
    final dark = isDark(context);
    final scheme = Theme.of(context).colorScheme;
    final primary = glassControlForeground(scheme);
    final lensTint = Color.lerp(Colors.white, scheme.surfaceTint, .45)!;
    final secondary = dark ? const Color(0xffdedede) : const Color(0xff505050);
    final textScaler = MediaQuery.textScalerOf(context);
    if (liveLens || vertical) {
      final bar = liquid.GlassTabBar.bottom(
        tabs: [
          for (final tab in tabs)
            liquid.GlassTab(icon: Icon(tab.icon), label: tab.label),
        ],
        selectedIndex: selected,
        onTabSelected: onSelect,
        horizontalPadding: 0,
        verticalPadding: 0,
        barHeight: TabBarGlass.height(textScaler),
        barBorderRadius: 100,
        iconSize: 25,
        labelFontSize: 12,
        iconLabelSpacing: 3,
        selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
        selectedIconColor: primary,
        selectedLabelColor: primary,
        unselectedIconColor: secondary,
        unselectedLabelColor: secondary,
        settings: Glass.navigationSettings(dark: dark).copyWith(
          glassColor: dark ? const Color(0x66262626) : const Color(0x55ffffff),
          saturation: 1,
          frostOpacity: .27,
          thickness: 34,
          rimLight: 1.55,
          refractiveIndex: 1.34,
        ),
        interactionGlowColor: lensTint.withValues(alpha: .25),
        indicatorColor: lensTint.withValues(alpha: dark ? .14 : .31),
        indicatorSettings: liquid.LiquidGlassSettings.ios27Indicator.copyWith(
          refractiveIndex: 1.32,
          thickness: 34,
          rimLight: 1.65,
          lightIntensity: .48,
          fresnelStrength: .55,
          glassColor: lensTint.withValues(alpha: dark ? .10 : .20),
          saturation: 1,
        ),
        quality: liveLens
            ? Glass.navigationQuality
            : liquid.GlassQuality.minimal,
      );
      return vertical ? bar : liquid.GlassVerticalBar.disabled(child: bar);
    }

    Widget button(int index) {
      final tab = tabs[index];
      final active = index == selected;
      final label = tab.label;
      final color = active ? primary : secondary;
      return Expanded(
        child: Semantics(
          selected: active,
          button: true,
          label: label,
          child: DecoratedBox(
            decoration: active
                ? selectionLens(context, lensTint)
                : const BoxDecoration(),
            child: InkWell(
              borderRadius: BorderRadius.circular(26),
              onTap: () => onSelect(index),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(tab.icon, size: 24, color: color),
                    const SizedBox(height: 4),
                    ExcludeSemantics(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: color,
                          fontWeight: active
                              ? FontWeight.w700
                              : FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: TabBarGlass.height(textScaler),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (var i = 0; i < tabs.length; i++) button(i)],
          ),
        ),
      ),
    );
  }
}
