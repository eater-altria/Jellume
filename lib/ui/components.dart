import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart'
    show
        SliverConstraints,
        SliverGridGeometry,
        SliverGridLayout,
        SliverGridRegularTileLayout;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/presentation.dart';
import 'artwork_image.dart';
import 'duo_route_geometry.dart';
import 'media_artwork_frame.dart';
import 'theme.dart';
import 'tv_mode.dart';
import 'settings_material.dart';
import 'playback_glass.dart';

class AppScope extends StatelessWidget {
  final AppState state;
  final Widget child;
  const AppScope({super.key, required this.state, required this.child});

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AppSnapshot>()!.state;

  static AppState read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_AppSnapshot>()!.state;

  static AppState? select(
    BuildContext context,
    Object? Function(AppState) select,
  ) => context
      .dependOnInheritedWidgetOfExactType<_AppSnapshot>(aspect: select)
      ?.state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    child: child,
    builder: (_, child) => _AppSnapshot(state: state, child: child!),
  );
}

class _AppSnapshot extends InheritedWidget {
  final AppState state;
  const _AppSnapshot({required this.state, required super.child});
  @override
  bool updateShouldNotify(_AppSnapshot oldWidget) => true;
  @override
  InheritedElement createElement() => _AppElement(this);
}

class _AppElement extends InheritedElement {
  _AppElement(_AppSnapshot super.widget);
  AppState get state => (widget as _AppSnapshot).state;
  @override
  void updateDependencies(Element dependent, Object? aspect) {
    if (getDependencies(dependent) == true) return;
    if (aspect is Object? Function(AppState)) {
      setDependencies(dependent, (aspect, aspect(state)));
    } else {
      setDependencies(dependent, true);
    }
  }

  @override
  void notifyDependent(_AppSnapshot oldWidget, Element dependent) {
    final selected = getDependencies(dependent);
    if (identical(oldWidget.state, state) &&
        selected is (Object? Function(AppState), Object?) &&
        selected.$1(state) == selected.$2) {
      return;
    }
    super.notifyDependent(oldWidget, dependent);
  }
}

/// On Android, scrolling cards reuse the ambient backdrop; overlays above
/// scrolling content retain a single live frosted surface.
enum GlassEffect {
  full,
  soft,
  surface,
  scrolling,
  scrollOverlay,
  navigation,
  panel,
  playback,
}

class Glass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool dark, prominent, accentSurface;
  final GlassEffect effect;

  const Glass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    double? radius,
    this.dark = false,
    this.prominent = false,
    this.accentSurface = false,
    this.effect = GlassEffect.full,
  }) : radius = radius ?? (effect == GlassEffect.playback ? 28 : 26);

  static bool shadersReady = false;

  static liquid.GlassQuality get navigationQuality => !shadersReady
      ? liquid.GlassQuality.minimal
      : ui.ImageFilter.isShaderFilterSupported
      ? liquid.GlassQuality.premium
      : liquid.GlassQuality.standard;

  static liquid.LiquidGlassSettings navigationSettings({required bool dark}) {
    final material = dark
        ? liquid.LiquidGlassSettings.ios27Dark
        : liquid.LiquidGlassSettings.ios27Light;
    return material.copyWith(
      glassColor: dark ? const Color(0xb5121b26) : const Color(0xbff5f8ff),
      blur: 1.5,
      frost: 8,
      frostOpacity: .42,
      thickness: 30,
      refractiveIndex: 1.27,
      lightIntensity: .35,
      fresnelStrength: .45,
      rimLight: 1.2,
    );
  }

  static Future<void> initialize() async {
    try {
      await Future.wait([
        PlaybackGlass.initialize(),
        MediaArtworkFrame.initialize(),
        liquid.LiquidGlassWidgets.initialize(enablePerformanceMonitor: false),
      ]);
      shadersReady = true;
    } catch (error) {
      shadersReady = false;
      debugPrint(
        'Liquid glass shader warm-up unavailable: ${error.runtimeType}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (effect == GlassEffect.playback) {
      return PlaybackGlass(
        radius: radius,
        dark: dark,
        prominent: prominent,
        padding: padding,
        child: child,
      );
    }
    final contrast = MediaQuery.highContrastOf(context);
    final lightweight = TvMode.usesLightweightRendering(context);
    final night = dark || isDark(context);
    final android = Theme.of(context).platform == TargetPlatform.android;
    final resolvedEffect = switch (effect) {
      GlassEffect.scrolling => android ? GlassEffect.surface : GlassEffect.full,
      GlassEffect.scrollOverlay =>
        android ? GlassEffect.soft : GlassEffect.full,
      _ => effect,
    };
    final shape = liquid.LiquidRoundedSuperellipse(borderRadius: radius);
    final accent = Theme.of(context).colorScheme.surfaceTint;
    final tintControl = accentSurface || effect == GlassEffect.navigation;
    final body = Material(
      type: MaterialType.transparency,
      child: Padding(padding: padding, child: child),
    );
    final surface = tintControl && accent != Colors.white
        ? ColoredBox(color: accent.withValues(alpha: .16), child: body)
        : body;
    final content = glassForeground(
      context,
      dark,
      resolvedEffect == GlassEffect.panel
          ? Theme(data: panelControlsTheme(context), child: surface)
          : surface,
    );
    // The outer glass already sampled this backdrop. In particular, the
    // package's minimal renderer otherwise starts another backdrop filter.
    final outerGlass = context
        .dependOnInheritedWidgetOfExactType<liquid.InheritedLiquidGlass>();
    if (lightweight ||
        contrast ||
        resolvedEffect == GlassEffect.surface ||
        outerGlass?.avoidsRefraction == true) {
      return ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: DecoratedBox(
          decoration: lightweight && !contrast
              ? tvSurfaceDecoration(context, dark: dark, radius: radius)
              : glassDecoration(context, dark: dark, radius: radius),
          child: content,
        ),
      );
    }
    final navigation = resolvedEffect == GlassEffect.navigation;
    final panel = resolvedEffect == GlassEffect.panel;
    final material = night
        ? liquid.LiquidGlassSettings.ios27Dark
        : liquid.LiquidGlassSettings.ios27Light;
    final quality =
        !shadersReady || (android && resolvedEffect == GlassEffect.soft)
        ? liquid.GlassQuality.minimal
        : prominent &&
              resolvedEffect == GlassEffect.full &&
              ui.ImageFilter.isShaderFilterSupported
        ? liquid.GlassQuality.premium
        : liquid.GlassQuality.standard;
    return liquid.GlassContainer(
      shape: shape,
      useOwnLayer: !navigation || !GlassNavigationGroup.matches(context, night),
      clipBehavior: Clip.antiAlias,
      quality: navigation || (panel && prominent) ? navigationQuality : quality,
      settings: panel
          ? navigationSettings(dark: night).copyWith(
              glassColor: night
                  ? const Color(0x76233248)
                  : const Color(0x91f3f8ff),
              blur: prominent ? 8 : 2,
              thickness: prominent ? 28 : 18,
            )
          : navigation
          ? navigationSettings(dark: night)
          : material.copyWith(
              glassColor: night
                  ? const Color(0x92202b40)
                  : const Color(0x99f3f9ff),
              blur: resolvedEffect == GlassEffect.soft ? 2 : 5,
            ),
      child: panel
          ? DecoratedBox(
              decoration: panelSheen(context, radius),
              child: CustomPaint(
                foregroundPainter: _PanelRim(radius, night),
                child: content,
              ),
            )
          : navigation
          ? content
          : ColoredBox(
              // Anchor text contrast over video and very bright poster imagery.
              color: night ? const Color(0x99121c2e) : const Color(0x44ffffff),
              child: content,
            ),
    );
  }
}

/// A clear lens over the carousel artwork, with dark ink in both themes.
class ArtworkControlGlass extends StatelessWidget {
  static Color foreground(BuildContext context) {
    final accent = Theme.of(context).colorScheme.surfaceTint;
    const ink = Color(0xff080c12);
    return accent == Colors.white ? ink : Color.lerp(ink, accent, .10)!;
  }

  static const radius = 24.0;
  static final _fallbackBlur = ui.ImageFilter.blur(sigmaX: 2, sigmaY: 2);
  static final _lens = liquid.LiquidGlassSettings.ios27Light.copyWith(
    glassColor: const Color(0x08ffffff),
    blur: .6,
    frost: 2,
    frostOpacity: .08,
    saturation: 1.1,
    thickness: 24,
    refractiveIndex: 1.38,
    lightIntensity: .45,
    fresnelStrength: .55,
    rimLight: 1.35,
  );
  final Widget child;
  const ArtworkControlGlass({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final tint = Color.lerp(
      Colors.white,
      Theme.of(context).colorScheme.surfaceTint,
      .08,
    )!;
    if (TvMode.usesLightweightRendering(context) ||
        MediaQuery.highContrastOf(context)) {
      return Material(
        color: Colors.white,
        shape: StadiumBorder(side: BorderSide(color: foreground(context))),
        clipBehavior: Clip.antiAlias,
        child: child,
      );
    }
    final face = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          stops: const [0, .48, 1],
          colors: [
            tint.withValues(alpha: .62),
            tint.withValues(alpha: .54),
            tint.withValues(alpha: .57),
          ],
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
    if (Glass.shadersReady && ui.ImageFilter.isShaderFilterSupported) {
      const shape = liquid.LiquidRoundedSuperellipse(borderRadius: radius);
      // Clip the refraction pass as well as its child to the button outline.
      return ClipRSuperellipse(
        borderRadius: shape.toBorderRadius(),
        child: liquid.GlassContainer(
          shape: shape,
          quality: liquid.GlassQuality.premium,
          useOwnLayer: true,
          settings: _lens,
          child: face,
        ),
      );
    }
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: _fallbackBlur,
        child: CustomPaint(
          foregroundPainter: const _PanelRim(radius, false),
          child: face,
        ),
      ),
    );
  }
}

/// A narrow bevel catches light on opposite edges of the continuous corner.
/// Painting the stroke keeps the highlight outside the text and form controls.
class _PanelRim extends CustomPainter {
  final double radius;
  final bool dark;
  const _PanelRim(this.radius, this.dark);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final rim = RSuperellipse.fromRectAndRadius(
      bounds.deflate(.7),
      Radius.circular(radius),
    );
    final light = dark ? const Color(0x99e3f6ff) : const Color(0xfaffffff);
    canvas.drawRSuperellipse(
      rim,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35
        ..shader = LinearGradient(
          begin: const Alignment(-.85, -1),
          end: const Alignment(.85, 1),
          colors: [light, Colors.transparent, const Color(0x336687ad), light],
          stops: const [0, .33, .65, 1],
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(_PanelRim old) => radius != old.radius || dark != old.dark;
}

class Ambient extends StatelessWidget {
  final Widget child;
  final String? image;
  final bool contentBackground;
  final bool projectedLight, settingsBackground;
  final bool _detail;
  const Ambient({
    super.key,
    required this.child,
    this.image,
    this.contentBackground = false,
    this.projectedLight = false,
    this.settingsBackground = false,
  }) : _detail = false;

  const Ambient.detail({super.key, required this.child, required this.image})
    : contentBackground = true,
      projectedLight = false,
      settingsBackground = false,
      _detail = true;
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (settingsBackground)
        const SettingsBackdrop()
      else if (contentBackground &&
          !(_detail && TvMode.usesLightweightRendering(context)))
        ColoredBox(
          color: CupertinoDynamicColor.resolve(
            _detail && !MediaQuery.highContrastOf(context)
                ? CupertinoColors.systemGroupedBackground
                : CupertinoColors.systemBackground,
            context,
          ),
        )
      else
        DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: ambientColors(context),
            ),
          ),
        ),
      if (projectedLight &&
          !TvMode.usesLightweightRendering(context) &&
          !MediaQuery.highContrastOf(context))
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(1.12, -.63),
                radius: 1.42,
                colors: isDark(context)
                    ? const [
                        Color(0x99445e87),
                        Color(0x88576791),
                        Color(0x183b556e),
                        Color(0x003b556e),
                      ]
                    : const [
                        Color(0xb7b7d5fc),
                        Color(0x9dbbb9e8),
                        Color(0x4485c4d2),
                        Color(0x0085c4d2),
                      ],
                stops: const [0, .49, .55, 1],
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-1.35, 1.15),
                  radius: 1.36,
                  colors: isDark(context)
                      ? const [
                          Color(0x14253d51),
                          Color(0x38456379),
                          Color(0x62558596),
                          Color(0x00558596),
                        ]
                      : const [
                          Color(0x237eabc2),
                          Color(0x33accddd),
                          Color(0x9ae1f7f6),
                          Color(0x00e1f7f6),
                        ],
                  stops: const [0, .66, .715, .76],
                ),
              ),
            ),
          ),
        ),
      if (!TvMode.usesLightweightRendering(context) &&
          image != null &&
          AppScope.select(
            context,
            (s) => s.flag('showPreviewImage'),
          )!.flag('showPreviewImage') &&
          !(contentBackground && MediaQuery.highContrastOf(context)))
        Positioned.fill(
          child: RepaintBoundary(
            child: Opacity(
              opacity: _detail
                  ? .22
                  : contentBackground
                  ? .07
                  : (isDark(context) ? .16 : .24),
              child:
                  contentBackground &&
                      !kIsWeb &&
                      Theme.of(context).platform == TargetPlatform.android
                  ? Artwork._ambient(url: image)
                  : _ambientBlur(Artwork(url: image, retainFrame: true)),
            ),
          ),
        ),
      child,
    ],
  );
}

final _ambientImageFilter = ui.ImageFilter.blur(sigmaX: 35, sigmaY: 35);

Widget _ambientBlur(Widget child) =>
    ImageFiltered(imageFilter: _ambientImageFilter, child: child);

class _AmbientStill extends StatefulWidget {
  const _AmbientStill({required super.key, required this.child});
  final Widget child;

  @override
  State<_AmbientStill> createState() => _AmbientStillState();
}

class _AmbientStillState extends State<_AmbientStill>
    with WidgetsBindingObserver {
  final controller = SnapshotController()..allowSnapshotting = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didHaveMemoryPressure() {
    controller.allowSnapshotting = false;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SnapshotWidget(
    controller: controller,
    autoresize: true,
    child: widget.child,
  );
}

class Artwork extends StatelessWidget {
  final MediaApi? api;
  final bool _ambient;
  final bool retainFrame;
  final String? url;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final Widget? fallback;
  const Artwork({
    this.api,
    this.retainFrame = false,
    super.key,
    this.url,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallback,
  }) : _ambient = false;

  const Artwork._ambient({required this.url})
    : api = null,
      _ambient = true,
      retainFrame = true,
      fit = BoxFit.cover,
      alignment = Alignment.center,
      fallback = null;

  @override
  Widget build(BuildContext context) {
    final empty =
        fallback ??
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isDark(context)
                  ? const [Color(0xff27364d), Color(0xff1b293e)]
                  : const [Color(0xffdce5f4), Color(0xffc9d8ed)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Center(
            child: Icon(
              CupertinoIcons.film,
              color: Color(0xff8c9db8),
              size: 32,
            ),
          ),
        );
    final placeholder = _ambient ? _ambientBlur(empty) : empty;
    if (url == null) return placeholder;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final app = api == null ? AppScope.select(context, (s) => s.active) : null;
    final server = app?.active;
    final source = api ?? (server == null ? null : app!.api(server));
    final account = source?.artworkAccount ?? '';
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final provider = CachedArtworkImage(
          url!,
          account: account,
          headers: source?.resourceHeaders(Uri.parse(url!)) ?? const {},
        );
        final decoded = size.isFinite && !size.isEmpty
            ? ArtworkImage(
                provider,
                width: (size.width * pixelRatio).ceil(),
                height: (size.height * pixelRatio).ceil(),
                fit: fit,
              )
            : null;
        final canSnapshot =
            _ambient &&
            decoded != null &&
            decoded.width * decoded.height <= 3 * 1024 * 1024 &&
            TickerMode.valuesOf(context).enabled &&
            ModalRoute.isCurrentOf(context) != false;
        return Image(
          key: retainFrame ? ValueKey(account) : ValueKey(provider.identity),
          image: decoded ?? provider,
          fit: fit,
          alignment: alignment,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => placeholder,
          frameBuilder: (context, child, frame, _) {
            // Keep a retained poster visible while its replacement is loading.
            if (frame == null && !(child is RawImage && child.image != null)) {
              return placeholder;
            }
            if (!_ambient) return child;
            final filtered = _ambientBlur(child);
            if (!canSnapshot ||
                frame != 0 ||
                child is! RawImage ||
                child.image == null) {
              return filtered;
            }
            // The Image widget keeps listening above the snapshot. A second
            // decoded frame switches to the live blur on that same build.
            return _AmbientStill(
              key: ValueKey((child.image, child.invertColors)),
              child: filtered,
            );
          },
        );
      },
    );
  }
}

class PageTitle extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  const PageTitle(
    this.title, {
    super.key,
    this.subtitle,
    this.actions = const [],
  });
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 14, 16, 20),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -1.1,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  style: TextStyle(color: secondaryText(context), fontSize: 13),
                ),
              ],
            ],
          ),
        ),
        if (actions.isNotEmpty)
          Glass(
            radius: 26,
            effect: GlassEffect.soft,
            accentSurface: true,
            padding: EdgeInsets.zero,
            child: Row(mainAxisSize: MainAxisSize.min, children: actions),
          ),
      ],
    ),
  );
}

/// Renders side-by-side navigation controls with the same material together.
class GlassNavigationGroup extends InheritedWidget {
  final bool dark;

  static bool matches(BuildContext context, bool dark) =>
      context
          .dependOnInheritedWidgetOfExactType<GlassNavigationGroup>()
          ?.dark ==
      dark;

  factory GlassNavigationGroup({required bool dark, required Widget child}) {
    final settings = Glass.navigationSettings(dark: dark);
    return GlassNavigationGroup._(
      dark: dark,
      child: liquid.LiquidGlassLayer(
        settings: settings,
        shadows: dark ? const [] : settings.effectiveShadow,
        child: liquid.LiquidGlassBlendGroup(blend: 0, child: child),
      ),
    );
  }

  const GlassNavigationGroup._({required this.dark, required super.child});

  @override
  bool updateShouldNotify(GlassNavigationGroup oldWidget) =>
      dark != oldWidget.dark;
}

class GlassNavigationButton extends StatelessWidget {
  static const diameter = 48.0;
  final Widget child;
  const GlassNavigationButton({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Glass(
    radius: diameter / 2,
    effect: GlassEffect.navigation,
    padding: EdgeInsets.zero,
    child: SizedBox.square(dimension: diameter, child: child),
  );
}

class GlassActionButton extends StatelessWidget {
  final Widget label;
  final Widget? icon;
  final VoidCallback? onPressed;
  final FocusNode? focusNode;
  final bool autofocus;

  const GlassActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.focusNode,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Glass(
      radius: GlassNavigationButton.diameter / 2,
      effect: GlassEffect.navigation,
      padding: EdgeInsets.zero,
      child: FilledButton.icon(
        focusNode: focusNode,
        autofocus: autofocus,
        style:
            FilledButton.styleFrom(
              backgroundColor: Colors.transparent,
              foregroundColor: glassControlForeground(theme.colorScheme),
              minimumSize: const Size(0, GlassNavigationButton.diameter),
            ).copyWith(
              side: TvMode.of(context)
                  ? WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.focused)
                          ? BorderSide(color: tvFocusColor(theme), width: 2)
                          : null,
                    )
                  : null,
            ),
        onPressed: onPressed,
        icon: icon,
        label: label,
      ),
    );
  }
}

class GlassBackButton extends StatelessWidget {
  final bool autofocus;
  const GlassBackButton({super.key, this.autofocus = false});

  @override
  Widget build(BuildContext context) => GlassNavigationButton(
    child: autofocus
        ? IconButton(
            autofocus: true,
            icon: const BackButtonIcon(),
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: () => Navigator.maybePop(context),
          )
        : const BackButton(),
  );
}

class GlassHeaderTitle extends StatelessWidget {
  final String title;
  const GlassHeaderTitle(this.title, {super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.titleLarge
          ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -.5),
    ),
  );
}

/// Shared route chrome. The title can grow with system text size.
class GlassHeader extends StatelessWidget {
  static const _padding = EdgeInsets.fromLTRB(14, 6, 14, 6);
  final String title;
  final List<Widget> actions;
  final bool reserveBackButtonSpace;
  const GlassHeader(
    this.title, {
    super.key,
    this.actions = const [],
    this.reserveBackButtonSpace = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: _padding,
      child: liquid.GlassBackdropGroup(
        enabled:
            !TvMode.usesLightweightRendering(context) &&
            Theme.of(context).platform == TargetPlatform.android &&
            actions.isNotEmpty &&
            ModalRoute.of(context)?.impliesAppBarDismissal == true,
        child: Row(
          children: [
            if (ModalRoute.of(context)?.impliesAppBarDismissal == true) ...[
              if (reserveBackButtonSpace)
                const SizedBox.square(dimension: GlassNavigationButton.diameter)
              else
                const GlassBackButton(),
              const SizedBox(width: 12),
            ],
            Expanded(child: GlassHeaderTitle(title)),
            if (actions.isNotEmpty)
              Glass(
                radius: 24,
                effect: GlassEffect.soft,
                accentSurface: true,
                padding: EdgeInsets.zero,
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
          ],
        ),
      ),
    );
  }
}

/// Reserve the header's natural height once. The content moves with the scroll
/// offset while the title stays in place and dissolves into the page backdrop.
class FadingHeaderSliver extends StatelessWidget {
  const FadingHeaderSliver({
    super.key,
    required this.child,
    required this.fadeDistance,
  });

  final Widget child;
  final double fadeDistance;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final offset = constraints.scrollOffset.clamp(0.0, fadeDistance);
      final opacity = 1 - Curves.easeInOut.transform(offset / fadeDistance);
      return SliverToBoxAdapter(
        child: ClipRect(
          child: Transform.translate(
            offset: Offset(0, offset),
            child: IgnorePointer(
              ignoring: opacity == 0,
              child: ExcludeSemantics(
                excluding: opacity == 0,
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) {
                    // As on the detail poster, feather the trailing edge.
                    // End the feather where the first card row approaches.
                    final bottom = rect.bottom - offset;
                    return LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withValues(alpha: opacity),
                        Colors.white.withValues(alpha: .6 * opacity),
                        Colors.transparent,
                      ],
                      stops: const [0, .55, 1],
                    ).createShader(
                      Rect.fromLTRB(
                        rect.left,
                        bottom - offset.clamp(.01, fadeDistance),
                        rect.right,
                        bottom,
                      ),
                    );
                  },
                  child: child,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class GlassRoutePage extends StatelessWidget {
  final String? _title;
  final Widget child;
  final bool settingsBackground;
  final bool _autofocusBack;
  const GlassRoutePage({
    super.key,
    required String this._title,
    required this.child,
    this.settingsBackground = false,
  }) : _autofocusBack = false;

  const GlassRoutePage.withPinnedBackButton({
    super.key,
    required this.child,
    this._autofocusBack = false,
  }) : _title = null,
       settingsBackground = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Ambient(
      settingsBackground: settingsBackground,
      projectedLight: !settingsBackground,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _title != null
                ? Column(
                    children: [
                      GlassHeader(_title),
                      Expanded(child: child),
                    ],
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      child,
                      if (ModalRoute.of(context)?.impliesAppBarDismissal ==
                          true)
                        PositionedDirectional(
                          start: GlassHeader._padding.left,
                          top: GlassHeader._padding.top,
                          child: liquid.GlassBackdropGroup(
                            enabled:
                                !TvMode.usesLightweightRendering(context) &&
                                Theme.of(context).platform ==
                                    TargetPlatform.android,
                            child: GlassBackButton(autofocus: _autofocusBack),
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

class GlassConfirmation extends StatelessWidget {
  final Widget title, content;
  final List<Widget> actions;
  const GlassConfirmation({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent,
    elevation: 0,
    child: Glass(
      prominent: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            namesRoute: true,
            child: DefaultTextStyle(
              style: Theme.of(context).textTheme.titleLarge!,
              child: title,
            ),
          ),
          const SizedBox(height: 16),
          Flexible(child: SingleChildScrollView(child: content)),
          const SizedBox(height: 18),
          Wrap(alignment: WrapAlignment.end, spacing: 8, children: actions),
        ],
      ),
    ),
  );
}

enum StatusKind { info, loading, success, error }

class InlineStatus extends StatelessWidget {
  final StatusKind kind;
  final String message;
  final VoidCallback? retry;
  final double? progress;
  const InlineStatus(
    this.kind,
    this.message, {
    super.key,
    this.retry,
    this.progress,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (kind) {
      StatusKind.error => scheme.error,
      StatusKind.success =>
        isDark(context) ? const Color(0xff80dfad) : const Color(0xff166544),
      _ => scheme.primary,
    };
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (kind == StatusKind.loading)
                  SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      value: progress,
                    ),
                  )
                else
                  Icon(
                    switch (kind) {
                      StatusKind.error =>
                        CupertinoIcons.exclamationmark_triangle,
                      StatusKind.success => CupertinoIcons.checkmark_circle,
                      _ => CupertinoIcons.info_circle,
                    },
                    color: color,
                    size: 20,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(message, style: TextStyle(color: color)),
                ),
              ],
            ),
            if (retry != null)
              TextButton(onPressed: retry, child: Text(context.tr('重试'))),
          ],
        ),
      ),
    );
  }
}

class FeedbackPane extends StatelessWidget {
  final String title;
  final GlassEffect effect;
  final String? message, footnote;
  final double bottomInset;
  final IconData icon;
  final VoidCallback? retry;
  final ValueChanged<BuildContext>? onAction;
  final String? actionLabel;
  const FeedbackPane({
    super.key,
    required this.title,
    this.message,
    this.footnote,
    this.bottomInset = 0,
    this.icon = CupertinoIcons.film,
    this.retry,
    this.onAction,
    this.actionLabel,
    this.effect = GlassEffect.full,
  }) : assert((onAction == null) == (actionLabel == null)),
       assert(onAction == null || retry == null);
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.fromLTRB(28, 28, 28, bottomInset + 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 410),
          child: Glass(
            effect: effect,
            child: FeedbackCardContent(
              icon: icon,
              title: Text(title),
              message: message == null ? null : Text(message!),
              footnote: footnote == null ? null : Text(footnote!),
              onAction: onAction ?? (retry == null ? null : (_) => retry!()),
              actionLabel: actionLabel,
              effect: effect,
            ),
          ),
        ),
      ),
    ),
  );
}

class FeedbackCardContent extends StatelessWidget {
  final Widget title;
  final Widget? message, footnote;
  final IconData icon;
  final GlassEffect effect;
  final ValueChanged<BuildContext>? onAction;
  final String? actionLabel;

  const FeedbackCardContent({
    super.key,
    required this.title,
    required this.icon,
    this.message,
    this.footnote,
    this.onAction,
    this.actionLabel,
    this.effect = GlassEffect.full,
  });

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 46, color: Theme.of(context).colorScheme.primary),
      const SizedBox(height: 20),
      DefaultTextStyle.merge(
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
        child: title,
      ),
      if (message != null) ...[
        const SizedBox(height: 10),
        DefaultTextStyle.merge(
          textAlign: TextAlign.center,
          style: TextStyle(
            color: effect == GlassEffect.playback
                ? (isDark(context)
                      ? const Color(0xffb7c4d8)
                      : const Color(0xff65738a))
                : secondaryText(context),
            height: 1.6,
          ),
          child: message!,
        ),
      ],
      if (onAction != null) ...[
        const SizedBox(height: 20),
        Builder(
          builder: (trigger) => FilledButton(
            onPressed: () => onAction!(trigger),
            child: Text(actionLabel ?? context.tr('重试')),
          ),
        ),
      ],
      if (footnote != null) ...[
        const SizedBox(height: 12),
        DefaultTextStyle.merge(
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: secondaryText(context)),
          child: footnote!,
        ),
      ],
    ],
  );
}

void toast(BuildContext context, String message) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
Future<T?> sheet<T>(
  BuildContext context,
  Widget child, {
  // Use the control's context when the route context has a larger render box.
  BuildContext? trigger,
  bool dark = false,
  GlassEffect effect = GlassEffect.full,
}) => showModalBottomSheet<T>(
  context: context,
  anchorPoint: DuoRouteGeometry.sheetAnchor(context, trigger ?? context),
  isScrollControlled: true,
  enableDrag: !TvMode.of(context),
  sheetAnimationStyle: TvMode.animationStyleOf(context),
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  barrierColor: effect == GlassEffect.panel
      ? Colors.black.withValues(alpha: isDark(context) ? .38 : .22)
      : null,
  builder: (context) => Padding(
    padding: EdgeInsets.only(
      left: 10,
      right: 10,
      bottom:
          MediaQuery.viewInsetsOf(context).bottom +
          (effect == GlassEffect.panel
              ? MediaQuery.paddingOf(context).bottom
              : 0) +
          10,
    ),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .9,
        maxWidth: 680,
      ),
      child: Glass(
        effect: effect,
        dark: dark,
        prominent: true,
        padding: EdgeInsets.zero,
        child: child,
      ),
    ),
  ),
);

/// Controls on a glass panel share its backdrop. Only their edges and the
/// selected tint are painted locally, so a row of options costs one filter.
class GlassOptionButton extends StatelessWidget {
  final String label;
  final bool selected, autofocus;
  final VoidCallback? onPressed;
  const GlassOptionButton(
    this.label, {
    super.key,
    required this.selected,
    this.autofocus = false,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final contrast = MediaQuery.highContrastOf(context);
    return Semantics(
      selected: selected,
      child: TextButton(
        autofocus: autofocus,
        onPressed: onPressed,
        style:
            TextButton.styleFrom(
              foregroundColor: selected
                  ? scheme.primary
                  : glassControlForeground(scheme),
              backgroundColor: contrast ? scheme.surface : Colors.transparent,
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ).copyWith(
              backgroundBuilder: (context, states, child) => DecoratedBox(
                decoration: panelSheen(
                  context,
                  24,
                  selected: selected && !states.contains(WidgetState.disabled),
                  control: !states.contains(WidgetState.disabled),
                ),
                child: child,
              ),
            ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (selected) ...[
              const Icon(CupertinoIcons.checkmark, size: 16),
              const SizedBox(width: 6),
            ],
            Flexible(child: Text(label, textAlign: TextAlign.center)),
          ],
        ),
      ),
    );
  }
}

class GlassPicker<T extends Object> extends StatelessWidget {
  final String title;
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T> onChanged;
  final bool showTitle;
  const GlassPicker({
    super.key,
    required this.title,
    required this.options,
    required this.value,
    required this.onChanged,
    this.showTitle = true,
  });

  Future<void> open(BuildContext context) async {
    final entries = options.entries.toList(growable: false);
    final result = await sheet<T>(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(title),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
              itemCount: entries.length,
              itemBuilder: (dialog, index) {
                final entry = entries[index];
                final selected = entry.key == value;
                return DecoratedBox(
                  decoration: selected
                      ? panelSheen(dialog, 18, selected: true)
                      : const BoxDecoration(),
                  child: ListTile(
                    selected: selected,
                    selectedColor: Theme.of(dialog).colorScheme.primary,
                    title: Text(entry.value),
                    trailing: selected
                        ? const Icon(CupertinoIcons.checkmark, size: 20)
                        : null,
                    onTap: () => Navigator.pop(dialog, entry.key),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      effect: GlassEffect.panel,
    );
    if (context.mounted && result != null && result != value) onChanged(result);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = options.isEmpty
        ? Theme.of(context).disabledColor
        : scheme.primary;
    final button = InkWell(
      onTap: options.isEmpty ? null : () => open(context),
      borderRadius: BorderRadius.circular(22),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(
            mainAxisSize: showTitle ? MainAxisSize.max : MainAxisSize.min,
            children: [
              if (showTitle) ...[
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 14)),
                ),
                const SizedBox(width: 10),
              ],
              Flexible(
                fit: showTitle ? FlexFit.tight : FlexFit.loose,
                child: Text(
                  options[value] ?? title,
                  textAlign: showTitle ? TextAlign.end : TextAlign.start,
                  style: TextStyle(
                    color: foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(CupertinoIcons.chevron_down, size: 14, color: foreground),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: options.isNotEmpty,
      child: showTitle
          ? button
          : Glass(
              effect: GlassEffect.panel,
              accentSurface: true,
              radius: 24,
              padding: EdgeInsets.zero,
              child: button,
            ),
    );
  }
}

class SheetHeader extends StatelessWidget {
  final String title;
  const SheetHeader(this.title, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 12, 8, 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        IconButton(
          tooltip: context.tr('关闭'),
          onPressed: () => Navigator.pop(context),
          icon: const Icon(CupertinoIcons.xmark_circle_fill),
        ),
      ],
    ),
  );
}

/// Reserve the same text rows for every card; nonlinear system text scaling
/// must not squeeze text beneath a fixed-height poster grid.
double mediaCardExtent(
  BuildContext context,
  double width, {
  bool landscape = false,
}) {
  return width / (landscape ? 16 / 9 : 2 / 3) +
      _captionExtent(MediaQuery.textScalerOf(context));
}

double _captionExtent(TextScaler scale) {
  return 9 + scale.scale(15) * 1.35 * 2 + 4 + scale.scale(13) * 1.4 * 2 + 4;
}

/// Derive geometry during layout. Scrolling changes the sliver constraints,
/// but only new posters entering the cache extent need a widget build.
class MediaGridDelegate extends SliverGridDelegate {
  static const _columnGap = 14.0;
  static const _rowGap = 18.0;

  final double captionExtent;
  final double targetWidth;
  final int maxColumns;
  final ({double left, double right})? localHinge;

  MediaGridDelegate(BuildContext context, {this.localHinge})
    : captionExtent = _captionExtent(MediaQuery.textScalerOf(context)),
      maxColumns = TvMode.isAppleTv(context) ? 5 : 6,
      targetWidth = TvMode.isAppleTv(context)
          ? 245
          : TvMode.of(context)
          ? 175
          : 150;

  int columnsFor(double width) =>
      (width / targetWidth).floor().clamp(2, maxColumns);

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final extent = constraints.crossAxisExtent;
    final columns = columnsFor(extent);
    final hinge = localHinge;
    if (hinge != null && hinge.right > 0 && hinge.left < extent) {
      return _hingeLayout(constraints, columns, hinge);
    }
    final width = (extent - (columns - 1) * _columnGap) / columns;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: _columnGap,
      mainAxisSpacing: _rowGap,
      mainAxisExtent: width / (2 / 3) + captionExtent,
    ).getLayout(constraints);
  }

  SliverGridLayout _hingeLayout(
    SliverConstraints constraints,
    int columns,
    ({double left, double right}) hinge,
  ) {
    final extent = constraints.crossAxisExtent;
    final leftWidth = math.max(0.0, hinge.left - _columnGap / 2);
    final rightStart = math.min(extent, hinge.right + _columnGap / 2);
    final rightWidth = extent - rightStart;
    final useBoth = math.min(leftWidth, rightWidth) >= targetWidth / 2;
    final leftColumns = useBoth
        ? (columns *
                  (leftWidth + _columnGap) /
                  (leftWidth + rightWidth + 2 * _columnGap))
              .round()
              .clamp(1, columns - 1)
        : leftWidth >= rightWidth
        ? columnsFor(leftWidth)
        : 0;
    final rightColumns = useBoth
        ? columns - leftColumns
        : leftColumns == 0
        ? columnsFor(rightWidth)
        : 0;
    final panes = [
      if (leftColumns > 0) (start: 0.0, width: leftWidth, count: leftColumns),
      if (rightColumns > 0)
        (start: rightStart, width: rightWidth, count: rightColumns),
    ];
    // Use the same poster size and row pitch across both panes to keep one
    // lazy grid, so cache ranges, item order and pagination still share a row.
    final width = math.max(
      0.0,
      panes
          .map(
            (pane) => (pane.width - (pane.count - 1) * _columnGap) / pane.count,
          )
          .reduce(math.min),
    );
    final stride = width + _columnGap;
    final offsets = <double>[
      for (final pane in panes)
        for (var column = 0; column < pane.count; column++)
          pane.start +
              (pane.width - (pane.count * stride - _columnGap)) / 2 +
              column * stride,
    ];
    final height = width / (2 / 3) + captionExtent;
    return _HingeGridLayout(
      offsets: offsets,
      mainAxisStride: height + _rowGap,
      crossAxisStride: stride,
      childMainAxisExtent: height,
      childCrossAxisExtent: width,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(MediaGridDelegate oldDelegate) =>
      captionExtent != oldDelegate.captionExtent ||
      targetWidth != oldDelegate.targetWidth ||
      maxColumns != oldDelegate.maxColumns ||
      localHinge != oldDelegate.localHinge;
}

class _HingeGridLayout extends SliverGridRegularTileLayout {
  const _HingeGridLayout({
    required this.offsets,
    required super.mainAxisStride,
    required super.crossAxisStride,
    required super.childMainAxisExtent,
    required super.childCrossAxisExtent,
    required super.reverseCrossAxis,
  }) : super(crossAxisCount: offsets.length);

  final List<double> offsets;

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    final column = index % crossAxisCount;
    return SliverGridGeometry(
      scrollOffset: (index ~/ crossAxisCount) * mainAxisStride,
      crossAxisOffset:
          offsets[reverseCrossAxis ? crossAxisCount - 1 - column : column],
      mainAxisExtent: childMainAxisExtent,
      crossAxisExtent: childCrossAxisExtent,
    );
  }
}

class PressableCard extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const PressableCard({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    if (TvMode.of(context)) {
      return TvAction(onPressed: onTap, child: child);
    }
    return CupertinoButton(
      padding: EdgeInsets.zero,
      minimumSize: Size.zero,
      alignment: AlignmentDirectional.topStart,
      pressedOpacity: .72,
      onPressed: onTap,
      onLongPress: onLongPress,
      child: DefaultTextStyle(
        style: DefaultTextStyle.of(context).style,
        child: child,
      ),
    );
  }
}

class MediaCard extends StatelessWidget {
  final Server server;
  final MediaItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool landscape, horizontal, badgesBelowArtwork;
  final bool showEpisodeSeason;
  const MediaCard({
    super.key,
    required this.server,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.landscape = false,
    this.horizontal = false,
    this.badgesBelowArtwork = false,
    this.showEpisodeSeason = false,
  });
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(
      context,
      (s) => (s.cardSettingsRevision, s.itemPatch(server, item)),
    )!;
    final media = app.current(server, item);
    final previews = previewUrls(app.api(server), media, app, landscape);
    final metadata = listMetadata(media, app, context.strings);
    final historyProgress = media.localizedWatchHistoryProgress(
      context.strings,
    );
    final captionStyle = TextStyle(
      fontSize: 13,
      color: secondaryText(context),
      height: 1.4,
    );
    final caption = [
      if (media.isEpisode)
        media.localizedEpisodeSummary(
          context.strings,
          includeSeason: showEpisodeSeason,
        )
      else if (media.year > 0)
        '${media.year}',
      ...metadata,
    ].where((part) => part.isNotEmpty).join(' · ');
    final hdr = app.flag('showHdrBadge') ? hdrLabel(videoStream(media)) : '';
    final isNew = app.flag('showNewBadge') && isNewMedia(media);
    final showBadgesBelow = horizontal || badgesBelowArtwork;
    final image = AspectRatio(
      aspectRatio: landscape
          ? 16 / 9
          : horizontal && media.type == 'MusicAlbum'
          ? 1
          : 2 / 3,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
              color: Color(0x14516a8b),
              blurRadius: 12,
              offset: Offset(0, 5),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MediaArtworkFrame(
              radius: 18,
              child: Artwork(
                url: previews.primary,
                fallback: previews.fallback == null
                    ? null
                    : Artwork(url: previews.fallback),
                fit: app.flag('thumbnailFill') ? BoxFit.cover : BoxFit.contain,
              ),
            ),
            if (!showBadgesBelow && media.favorite)
              const Positioned(
                left: 7,
                top: 7,
                child: _Badge(icon: CupertinoIcons.star_fill),
              ),
            if (!showBadgesBelow && media.played)
              const Positioned(
                right: 7,
                bottom: 7,
                child: _Badge(icon: CupertinoIcons.checkmark),
              ),
            if (!showBadgesBelow && isNew)
              Positioned(
                left: media.favorite ? 36 : 7,
                top: 7,
                child: _Badge(text: context.tr('新')),
              ),
            if (!showBadgesBelow && hdr.isNotEmpty)
              Positioned(left: 7, bottom: 7, child: _Badge(text: hdr)),
            if (app.flag('showPlayProgress') && media.progress > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: media.progress,
                  minHeight: 3,
                  backgroundColor: Colors.white30,
                ),
              ),
          ],
        ),
      ),
    );
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          landscape && !horizontal && media.seriesName.isNotEmpty
              ? media.seriesName
              : media.localizedName(context.strings),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            height: 1.35,
          ),
        ),
        if (caption.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              caption,
              maxLines: media.isEpisode && showEpisodeSeason ? null : 2,
              overflow: TextOverflow.ellipsis,
              style: captionStyle,
            ),
          ),
        if (historyProgress.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: DefaultTextStyle(
              style: DefaultTextStyle.of(context).style.merge(captionStyle),
              child: Text(historyProgress),
            ),
          ),
        if (showBadgesBelow &&
            (hdr.isNotEmpty || media.favorite || media.played || isNew))
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: IconTheme(
              data: IconThemeData(size: 15, color: secondaryText(context)),
              child: DefaultTextStyle(
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: secondaryText(context),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (hdr.isNotEmpty) Text(hdr),
                    if (media.favorite)
                      Icon(
                        CupertinoIcons.star_fill,
                        semanticLabel: context.tr('收藏'),
                      ),
                    if (media.played)
                      Icon(
                        CupertinoIcons.checkmark_circle,
                        semanticLabel: context.tr('已观看'),
                      ),
                    if (isNew) Text(context.tr('新')),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
    return Semantics(
      button: true,
      label: media.localizedDisplayTitle(context.strings),
      child: PressableCard(
        onTap: onTap,
        onLongPress: onLongPress,
        child: horizontal
            ? LayoutBuilder(
                builder: (context, constraints) {
                  final artworkWidth = (constraints.maxWidth * .30).clamp(
                    0.0,
                    112.0,
                  );
                  return Row(
                    children: [
                      SizedBox(
                        width: artworkWidth,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: artworkWidth * 1.25,
                            ),
                            child: image,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: label),
                    ],
                  );
                },
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [image, const SizedBox(height: 9), label],
              ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final IconData? icon;
  final String? text;
  const _Badge({this.icon, this.text});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(5),
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xc8394c62), Color(0xe5182434)],
      ),
      border: Border.all(color: Colors.white38, width: .7),
      borderRadius: BorderRadius.circular(12),
    ),
    child: icon != null
        ? Icon(icon, color: Colors.white, size: 12)
        : Text(
            text!,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9,
              fontWeight: FontWeight.w600,
            ),
          ),
  );
}

Future<void> mediaActions(
  BuildContext context,
  Server server,
  MediaItem item, {
  VoidCallback? onRestart,
}) async {
  final app = AppScope.of(context);
  await sheet(
    context,
    SingleChildScrollView(
      child: _MediaActions(
        app: app,
        server: server,
        item: item,
        onRestart: onRestart,
      ),
    ),
  );
}

class _MediaActions extends StatefulWidget {
  final AppState app;
  final Server server;
  final MediaItem item;
  final VoidCallback? onRestart;
  const _MediaActions({
    required this.app,
    required this.server,
    required this.item,
    this.onRestart,
  });
  @override
  State<_MediaActions> createState() => _MediaActionsState();
}

class _MediaActionsState extends State<_MediaActions> {
  bool busy = false;
  Object? error;
  final scope = RequestScope();
  @override
  void dispose() {
    scope.cancel();
    super.dispose();
  }

  Future<void> save(bool favorite) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.app.toggleMediaStatus(
        widget.server,
        widget.item,
        scope,
        favorite: favorite,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted && !scope.cancelled) {
        setState(() {
          error = e;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.app.current(widget.server, widget.item);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeader(item.localizedName(context.strings)),
        if (widget.onRestart case final restart?)
          ListTile(
            enabled: !busy,
            leading: const Icon(CupertinoIcons.restart),
            title: Text(context.tr('从头播放')),
            onTap: () {
              Navigator.pop(context);
              restart();
            },
          ),
        if (widget.onRestart == null)
          ListTile(
            enabled: !busy,
            leading: Icon(
              item.favorite ? CupertinoIcons.star_slash : CupertinoIcons.star,
            ),
            title: Text(item.favorite ? context.tr('取消收藏') : context.tr('收藏')),
            onTap: () => save(true),
          ),
        ListTile(
          enabled: !busy,
          leading: const Icon(CupertinoIcons.checkmark_circle),
          title: Text(
            item.played ? context.tr('标记为未观看') : context.tr('标记为已观看'),
          ),
          onTap: () => save(false),
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              readableError(error!, context.strings),
              style: const TextStyle(color: Colors.red),
            ),
          ),
        const SizedBox(height: 16),
      ],
    );
  }
}
