import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/presentation.dart';
import 'artwork_image.dart';
import 'theme.dart';

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
    : super(notifier: state);
  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}

/// Explicit per-surface opt-in; playback keeps the full live glass by default.
enum GlassEffect { full, soft, surface }

class Glass extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool dark, prominent;
  final GlassEffect effect;

  const Glass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.radius = 28,
    this.dark = false,
    this.prominent = false,
    this.effect = GlassEffect.full,
  });
  static ui.FragmentProgram? program;
  @override
  State<Glass> createState() => _GlassState();
}

class _GlassState extends State<Glass> {
  static final _blur = ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16);
  static final _prominentBlur = ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10);
  static final _softBlur = ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6);
  ui.FragmentShader? shader;
  ui.FragmentProgram? _program;
  ui.ImageFilter? _refraction;
  double? _physicalRadius;
  @override
  void dispose() {
    shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.highContrastOf(context);
    final full = widget.effect == GlassEffect.full;
    ui.ImageFilter filter = full
        ? (widget.prominent ? _prominentBlur : _blur)
        : _softBlur;
    if (!reduced &&
        full &&
        widget.prominent &&
        ui.ImageFilter.isShaderFilterSupported &&
        Glass.program != null) {
      final radius = widget.radius * MediaQuery.devicePixelRatioOf(context);
      if (_program != Glass.program) {
        shader?.dispose();
        _program = Glass.program;
        shader = _program!.fragmentShader();
        _refraction = null;
      }
      // Recreating shader filters for unrelated rebuilds also constructs native
      // filters during equality checks. Retain the existing native filter.
      // The engine supplies size/input each frame, so only our radius/program
      // changes require a new filter; the live backdrop is never snapshotted.
      if (_refraction == null || _physicalRadius != radius) {
        _physicalRadius = radius;
        shader!.setFloat(2, radius);
        _refraction = ui.ImageFilter.compose(
          outer: ui.ImageFilter.shader(shader!),
          inner: _prominentBlur,
        );
      }
      filter = _refraction!;
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.radius),
        boxShadow: [
          BoxShadow(
            color: const Color(
              0xff4f668b,
            ).withValues(alpha: widget.dark ? .08 : .09),
            blurRadius: full ? 28 : 16,
            offset: Offset(0, full ? 10 : 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: BackdropFilter(
          filter: filter,
          enabled: !reduced && widget.effect != GlassEffect.surface,
          child: DecoratedBox(
            decoration: glassDecoration(
              context,
              radius: widget.radius,
              dark: widget.dark,
              prominent: widget.prominent,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(padding: widget.padding, child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

class Ambient extends StatelessWidget {
  final Widget child;
  final String? image;
  const Ambient({super.key, required this.child, this.image});
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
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
      if (image != null && AppScope.of(context).flag('showPreviewImage'))
        Positioned.fill(
          child: RepaintBoundary(
            child: Opacity(
              opacity: isDark(context) ? .16 : .24,
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 35, sigmaY: 35),
                child: Artwork(url: image, fit: BoxFit.cover),
              ),
            ),
          ),
        ),
      child,
    ],
  );
}

class Artwork extends StatelessWidget {
  final String? url;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final Widget? fallback;
  const Artwork({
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
    final server = context
        .dependOnInheritedWidgetOfExactType<AppScope>()
        ?.notifier
        ?.active;
    final account = server == null
        ? ''
        : '${server.id}/${server.userId}/${server.token}';
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final provider = CachedArtworkImage(url!, account: account);
        return Image(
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
          gaplessPlayback: false,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => empty,
          // Loading progress does not change this placeholder. Avoid rebuilding
          // every frame/chunk while multiple posters are downloading.
          frameBuilder: (_, child, frame, synchronous) =>
              synchronous || frame != null ? child : empty,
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
                  fontWeight: FontWeight.w600,
                  letterSpacing: -.8,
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
        ...actions,
      ],
    ),
  );
}

class FeedbackPane extends StatelessWidget {
  final String title;
  final String? message;
  final IconData icon;
  final VoidCallback? retry;
  const FeedbackPane({
    super.key,
    required this.title,
    this.message,
    this.icon = CupertinoIcons.film,
    this.retry,
  });
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 410),
        child: Glass(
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
                  style: TextStyle(color: secondaryText(context), height: 1.6),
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
  );
}

void toast(BuildContext context, String message) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
Future<T?> sheet<T>(BuildContext context, Widget child, {bool dark = false}) =>
    showModalBottomSheet<T>(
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
  final scale = MediaQuery.textScalerOf(context);
  return width / (landscape ? 16 / 9 : 2 / 3) +
      9 +
      scale.scale(13) * 1.3 +
      3 +
      scale.scale(11) * 1.4 +
      3 +
      scale.scale(10) * 1.4 * 2 +
      4;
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
    final app = AppScope.of(context);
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
                    Artwork(
                      url: previews.primary,
                      fallback: previews.fallback == null
                          ? null
                          : Artwork(url: previews.fallback),
                      fit: app.flag('thumbnailFill')
                          ? BoxFit.cover
                          : BoxFit.contain,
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
      color: Colors.black.withValues(alpha: .43),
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
