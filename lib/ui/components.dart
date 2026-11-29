import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show SliverConstraints, SliverGridLayout;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/presentation.dart';
import 'artwork_image.dart';
import 'media_artwork_frame.dart';
import 'theme.dart';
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
  playback,
}

class Glass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool dark, prominent;
  final GlassEffect effect;

  const Glass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    double? radius,
    this.dark = false,
    this.prominent = false,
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
      glassColor: dark ? const Color(0x54121b26) : const Color(0x8cf5f8ff),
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
    final night = dark || isDark(context);
    final android = Theme.of(context).platform == TargetPlatform.android;
    final resolvedEffect = switch (effect) {
      GlassEffect.scrolling => android ? GlassEffect.surface : GlassEffect.full,
      GlassEffect.scrollOverlay =>
        android ? GlassEffect.soft : GlassEffect.full,
      _ => effect,
    };
    final shape = liquid.LiquidRoundedSuperellipse(borderRadius: radius);
    final content = glassForeground(
      context,
      dark,
      Material(
        type: MaterialType.transparency,
        child: Padding(padding: padding, child: child),
      ),
    );
    // The outer glass already sampled this backdrop. In particular, the
    // package's minimal renderer otherwise starts another backdrop filter.
    final outerGlass = context
        .dependOnInheritedWidgetOfExactType<liquid.InheritedLiquidGlass>();
    if (contrast ||
        resolvedEffect == GlassEffect.surface ||
        outerGlass?.avoidsRefraction == true) {
      return ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: DecoratedBox(
          decoration: glassDecoration(context, dark: dark, radius: radius),
          child: content,
        ),
      );
    }
    final navigation = resolvedEffect == GlassEffect.navigation;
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
      useOwnLayer: true,
      clipBehavior: Clip.antiAlias,
      quality: navigation ? navigationQuality : quality,
      settings: navigation
          ? navigationSettings(dark: night)
          : material.copyWith(
              glassColor: night
                  ? const Color(0x92202b40)
                  : const Color(0x99f3f9ff),
              blur: resolvedEffect == GlassEffect.soft ? 2 : 5,
            ),
      child: navigation
          ? content
          : ColoredBox(
              // Anchor text contrast over video and very bright poster imagery.
              color: night ? const Color(0x99121c2e) : const Color(0x44ffffff),
              child: content,
            ),
    );
  }
}

class Ambient extends StatelessWidget {
  final Widget child;
  final String? image;
  final bool contentBackground;
  final bool _detail;
  const Ambient({
    super.key,
    required this.child,
    this.image,
    this.contentBackground = false,
  }) : _detail = false;

  const Ambient.detail({super.key, required this.child, required this.image})
    : contentBackground = true,
      _detail = true;
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (contentBackground)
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
      if (!contentBackground)
        CustomPaint(painter: _ProjectionLight(isDark(context))),
      if (image != null &&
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
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 35, sigmaY: 35),
                child: Artwork(
                  url: image,
                  fit: BoxFit.cover,
                  retainFrame: true,
                ),
              ),
            ),
          ),
        ),
      child,
    ],
  );
}

/// Broad arcs of projector light give the floating controls a visible backdrop
/// even before the user has connected a media library.
class _ProjectionLight extends CustomPainter {
  final bool night;
  const _ProjectionLight(this.night);

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final light = night ? const Color(0xff416078) : const Color(0xffa2c9da);
    final beam = Path()
      ..moveTo(0, size.height * .08)
      ..quadraticBezierTo(
        size.width * .34,
        size.height * .38,
        size.width,
        size.height * .43,
      )
      ..lineTo(size.width, size.height * .73)
      ..quadraticBezierTo(
        size.width * .45,
        size.height * .6,
        0,
        size.height * .18,
      )
      ..close();
    canvas.drawPath(
      beam,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [light.withValues(alpha: .42), light.withValues(alpha: .04)],
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(_ProjectionLight old) => old.night != night;
}

class Artwork extends StatelessWidget {
  final bool retainFrame;
  final String? url;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final Widget? fallback;
  const Artwork({
    this.retainFrame = false,
    super.key,
    this.url,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallback,
  });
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
    if (url == null) return empty;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final app = AppScope.select(context, (s) => s.active);
    final server = app?.active;
    final api = server == null ? null : app!.api(server);
    final account = api?.artworkAccount ?? '';
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final provider = CachedArtworkImage(
          url!,
          account: account,
          headers: api?.resourceHeaders(Uri.parse(url!)) ?? const {},
        );
        return Image(
          key: retainFrame ? ValueKey(account) : ValueKey(provider.identity),
          image: size.isFinite && !size.isEmpty
              ? ArtworkImage(
                  provider,
                  width: (size.width * pixelRatio).ceil(),
                  height: (size.height * pixelRatio).ceil(),
                  fit: fit,
                )
              : provider,
          fit: fit,
          alignment: alignment,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => empty,
          // After cache eviction Image may still hold this poster while the
          // new stream is pending. Let that frame paint during the pop.
          frameBuilder: (_, child, frame, _) =>
              frame != null || (child is RawImage && child.image != null)
              ? child
              : empty,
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
            padding: EdgeInsets.zero,
            child: Row(mainAxisSize: MainAxisSize.min, children: actions),
          ),
      ],
    ),
  );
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

class GlassBackButton extends StatelessWidget {
  const GlassBackButton({super.key});

  @override
  Widget build(BuildContext context) =>
      const GlassNavigationButton(child: BackButton());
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
  final String title;
  final List<Widget> actions;
  const GlassHeader(this.title, {super.key, this.actions = const []});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
      child: liquid.GlassBackdropGroup(
        enabled:
            Theme.of(context).platform == TargetPlatform.android &&
            actions.isNotEmpty &&
            ModalRoute.of(context)?.impliesAppBarDismissal == true,
        child: Row(
          children: [
            if (ModalRoute.of(context)?.impliesAppBarDismissal == true) ...[
              const GlassBackButton(),
              const SizedBox(width: 12),
            ],
            Expanded(child: GlassHeaderTitle(title)),
            if (actions.isNotEmpty)
              Glass(
                radius: 24,
                effect: GlassEffect.soft,
                padding: EdgeInsets.zero,
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
          ],
        ),
      ),
    );
  }
}

class GlassRoutePage extends StatelessWidget {
  final String title;
  final Widget child;
  const GlassRoutePage({super.key, required this.title, required this.child});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Ambient(
      child: SafeArea(
        child: Column(
          children: [
            GlassHeader(title),
            Expanded(child: child),
          ],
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

class FeedbackPane extends StatelessWidget {
  final String title;
  final GlassEffect effect;
  final String? message;
  final IconData icon;
  final VoidCallback? retry;
  const FeedbackPane({
    super.key,
    required this.title,
    this.message,
    this.icon = CupertinoIcons.film,
    this.retry,
    this.effect = GlassEffect.full,
  });
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 410),
          child: Glass(
            effect: effect,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 46,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 20),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    message!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: effect == GlassEffect.playback
                          ? (isDark(context)
                                ? const Color(0xffb7c4d8)
                                : const Color(0xff65738a))
                          : secondaryText(context),
                      height: 1.6,
                    ),
                  ),
                ],
                if (retry != null) ...[
                  const SizedBox(height: 20),
                  FilledButton(onPressed: retry, child: Text(context.tr('重试'))),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

void toast(BuildContext context, String message) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
Future<T?> sheet<T>(
  BuildContext context,
  Widget child, {
  bool dark = false,
  GlassEffect effect = GlassEffect.full,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  builder: (context) => Padding(
    padding: EdgeInsets.only(
      left: 10,
      right: 10,
      bottom: MediaQuery.viewInsetsOf(context).bottom + 10,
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
  return 9 +
      scale.scale(13) * 1.3 +
      3 +
      scale.scale(11) * 1.4 +
      3 +
      scale.scale(10) * 1.4 * 2 +
      4;
}

/// Derive geometry during layout. Scrolling changes the sliver constraints,
/// but only new posters entering the cache extent need a widget build.
class MediaGridDelegate extends SliverGridDelegate {
  final double captionExtent;
  MediaGridDelegate(BuildContext context)
    : captionExtent = _captionExtent(MediaQuery.textScalerOf(context));

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    const gap = 14.0;
    final columns = (constraints.crossAxisExtent / 150).floor().clamp(2, 6);
    final width = (constraints.crossAxisExtent - (columns - 1) * gap) / columns;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: gap,
      mainAxisSpacing: 18,
      mainAxisExtent: width / (2 / 3) + captionExtent,
    ).getLayout(constraints);
  }

  @override
  bool shouldRelayout(MediaGridDelegate oldDelegate) =>
      captionExtent != oldDelegate.captionExtent;
}

class MediaCard extends StatelessWidget {
  final Server server;
  final MediaItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool landscape;
  const MediaCard({
    super.key,
    required this.server,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.landscape = false,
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
    final hdr = app.flag('showHdrBadge') ? hdrLabel(videoStream(media)) : '';
    return Semantics(
      button: true,
      label: media.localizedDisplayTitle(context.strings),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
              aspectRatio: landscape ? 16 / 9 : 2 / 3,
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
                        fit: app.flag('thumbnailFill')
                            ? BoxFit.cover
                            : BoxFit.contain,
                      ),
                    ),
                    if (media.favorite)
                      const Positioned(
                        left: 7,
                        top: 7,
                        child: _Badge(icon: CupertinoIcons.star_fill),
                      ),
                    if (media.played)
                      const Positioned(
                        right: 7,
                        bottom: 7,
                        child: _Badge(icon: CupertinoIcons.checkmark),
                      ),
                    if (app.flag('showNewBadge') && isNewMedia(media))
                      Positioned(
                        left: media.favorite ? 36 : 7,
                        top: 7,
                        child: _Badge(text: context.tr('新')),
                      ),
                    if (hdr.isNotEmpty)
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
            ),
            const SizedBox(height: 9),
            Text(
              landscape && media.seriesName.isNotEmpty
                  ? media.seriesName
                  : media.localizedName(context.strings),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.3,
              ),
            ),
            if (media.year > 0 || media.isEpisode)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  media.isEpisode
                      ? media.localizedEpisodeSummary(context.strings)
                      : '${media.year}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: secondaryText(context)),
                ),
              ),
            if (metadata.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  metadata.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: secondaryText(context),
                    height: 1.4,
                  ),
                ),
              ),
          ],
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
  MediaItem item,
) async {
  final app = AppScope.of(context);
  await sheet(context, _MediaActions(app: app, server: server, item: item));
}

class _MediaActions extends StatefulWidget {
  final AppState app;
  final Server server;
  final MediaItem item;
  const _MediaActions({
    required this.app,
    required this.server,
    required this.item,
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
    final item = widget.app.current(widget.server, widget.item);
    try {
      if (favorite) {
        await widget.app
            .api(widget.server)
            .favorite(item.id, !item.favorite, scope);
      } else {
        await widget.app
            .api(widget.server)
            .played(item.id, !item.played, scope);
      }
      scope.check();
      widget.app.updateUserData(
        widget.server,
        item,
        favorite ? {'IsFavorite': !item.favorite} : {'Played': !item.played},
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
