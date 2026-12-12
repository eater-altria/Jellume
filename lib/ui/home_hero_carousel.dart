part of 'home.dart';

class HeroCarousel extends StatefulWidget {
  final Server server;
  final List<MediaItem> items;
  final bool active;
  final ValueChanged<MediaItem> onChanged;
  const HeroCarousel({
    super.key,
    required this.server,
    required this.items,
    required this.active,
    required this.onChanged,
  });
  @override
  State<HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<HeroCarousel> {
  int index = 0;
  ({int index, Object token})? _remotePage;
  bool focusedOnTv = false;
  bool interactingWithDots = false;
  final pages = PageController();
  Timer? timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (mounted &&
          widget.active &&
          !focusedOnTv &&
          !interactingWithDots &&
          pages.hasClients &&
          widget.items.length > 1 &&
          !TvMode.usesLightweightRendering(context) &&
          !MediaQuery.disableAnimationsOf(context) &&
          (ModalRoute.of(context)?.isCurrent ?? true)) {
        pages.animateToPage(
          (index + 1) % widget.items.length,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeInOut,
        );
      }
    });
  }

  void _goToPage(int target, {required bool animated}) {
    if (!pages.hasClients || target < 0 || target >= widget.items.length) {
      return;
    }
    if (!animated ||
        TvMode.usesLightweightRendering(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      pages.jumpToPage(target);
    } else {
      pages.animateToPage(
        target,
        duration: const Duration(milliseconds: 300),
        curve: const Cubic(0.32, 0.72, 0, 1),
      );
    }
  }

  @override
  void didUpdateWidget(HeroCarousel old) {
    super.didUpdateWidget(old);
    final currentId = old.items.elementAtOrNull(index)?.id;
    final next = widget.items.indexWhere((i) => i.id == currentId);
    final target = next < 0 ? 0 : next;
    final pending = _remotePage?.index;
    final targetChanged =
        pending != null &&
        widget.items.elementAtOrNull(pending)?.id !=
            old.items.elementAtOrNull(pending)?.id;
    if (target != index || targetChanged) {
      _remotePage = null;
      index = target;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && pages.hasClients) pages.jumpToPage(target);
      });
    }
  }

  KeyEventResult handleDirection(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowRight => 1,
      _ => 0,
    };
    if (direction == 0 || !pages.hasClients) {
      return KeyEventResult.ignored;
    }
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final target =
        (_remotePage?.index ?? index) + (ltr ? direction : -direction);
    if (target < 0 || target >= widget.items.length) {
      return _remotePage == null
          ? KeyEventResult.ignored
          : KeyEventResult.handled;
    }
    if (TvMode.reduceMotionOf(context)) {
      _remotePage = null;
      pages.jumpToPage(target);
    } else {
      final request = _remotePage = (index: target, token: Object());
      unawaited(
        pages
            .animateToPage(
              target,
              duration: tvScrollDuration,
              curve: tvScrollCurve,
            )
            .whenComplete(() {
              if (_remotePage == request) _remotePage = null;
            }),
      );
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    timer?.cancel();
    pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final tv = TvMode.of(context);
    final compact = size.width > size.height && size.height < 600;
    final item = widget.items[index];
    final app = AppScope.select(context, (s) => s.flag('showPreviewImage'))!;
    final api = app.api(widget.server);
    final metadata = [
      item.localizedSubtitle(context.strings),
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
    ].where((s) => s.isNotEmpty).join('  ');
    final radius = tv ? 18.0 : 30.0;
    final dots = CarouselPageControl(
      count: widget.items.length,
      currentPage: index,
      controller: pages,
      backgroundStyle: tv
          ? PageControlBackgroundStyle.minimal
          : PageControlBackgroundStyle.automatic,
      interactive: !tv,
      activeColor: tv ? Colors.white : null,
      dotSize: tv ? 8.0 : 7.5,
      inactiveDotSize: 6.0,
      dotPitch: tv ? 15.0 : 16.0,
      onPageSelected: tv ? null : _goToPage,
      onInteractionChanged: tv
          ? null
          : (active) => interactingWithDots = active,
    );
    final previews = app.flag('showPreviewImage');
    final images = PageView.builder(
      controller: pages,
      itemCount: widget.items.length,
      onPageChanged: (i) {
        setState(() => index = i);
        widget.onChanged(widget.items[i]);
      },
      itemBuilder: (context, i) {
        final media = widget.items[i];
        if (tv && previews) return _TvHeroArtwork(api: api, item: media);
        return Artwork(url: previews ? homeHeroArtwork(api, media) : null);
      },
    );
    final artwork = tv
        ? _TvHeroPanel(
            title: item.localizedName(context.strings),
            metadata: metadata,
            images: images,
            dots: dots,
            radius: radius,
          )
        : ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Stack(
              children: [
                Positioned.fill(child: images),
                const Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: [.18, .65, 1],
                          colors: [
                            Colors.transparent,
                            Color(0x5a101a2c),
                            Color(0xf0122031),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IgnorePointer(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: compact
                          ? 170
                          : (size.height * .36).clamp(210.0, 420.0),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 16 : 20,
                        vertical: compact ? 8 : 14,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.tr('为你精选'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.only(top: compact ? 4 : 18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.localizedName(context.strings),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: compact ? 23 : 29,
                                    fontWeight: FontWeight.w600,
                                    height: 1.2,
                                  ),
                                ),
                                if (metadata.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      metadata,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
    final card = TvAction(
      radius: radius,
      showFocus: !tv,
      onPressed: () => openMedia(context, widget.server, item),
      child: GestureDetector(
        onLongPress: () => mediaActions(context, widget.server, item),
        child: tv
            ? TvFocusArtwork(radius: radius, scale: 1.02, child: artwork)
            : artwork,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tv)
          Focus(
            canRequestFocus: false,
            onKeyEvent: handleDirection,
            onFocusChange: (focused) => focusedOnTv = focused,
            child: card,
          )
        else
          card,
        if (!tv)
          Padding(
            padding: EdgeInsets.only(top: compact ? 2 : 4),
            child: Center(child: dots),
          ),
      ],
    );
  }
}

class _TvHeroPanel extends StatelessWidget {
  const _TvHeroPanel({
    required this.title,
    required this.metadata,
    required this.images,
    required this.dots,
    required this.radius,
  });

  final String title, metadata;
  final Widget images, dots;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screen = MediaQuery.sizeOf(context);
    final inset = (screen.shortestSide * .035).clamp(12.0, 36.0);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: screen.height * .60),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(
          alignment: Alignment.bottomCenter,
          children: [
            Positioned.fill(child: images),
            IgnorePointer(
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, .3, 1],
                    colors: [
                      Colors.transparent,
                      Color(0xb3101722),
                      Color(0xeb101722),
                    ],
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, inset * 2, inset, inset),
                  child: Row(
                    textDirection: TextDirection.ltr,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        flex: 3,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          textDirection: TextDirection.ltr,
                          children: [
                            Text(
                              title,
                              textAlign: TextAlign.left,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.displaySmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                shadows: const [
                                  Shadow(blurRadius: 4, color: Colors.black87),
                                ],
                              ),
                            ),
                            if (metadata.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                metadata,
                                textAlign: TextAlign.left,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      SizedBox(width: inset),
                      Expanded(
                        child: Align(
                          alignment: Alignment.bottomRight,
                          child: FittedBox(fit: BoxFit.scaleDown, child: dots),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TvHeroArtwork extends StatelessWidget {
  const _TvHeroArtwork({required this.api, required this.item});
  final MediaApi api;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final urls = [
      api.artwork(item, 'Backdrop', 1920),
      // With no Thumb tag the API aliases this lookup to Backdrop or Primary.
      if (string(object(item.data['ImageTags'])['Thumb']).isNotEmpty)
        api.artwork(item, 'Thumb', 1920),
      api.artwork(item, 'Primary', 1200),
    ];
    Widget? fallback;
    for (final url in urls.reversed.nonNulls) {
      fallback = Artwork(
        api: api,
        url: url,
        fit: BoxFit.cover,
        fallback: fallback,
      );
    }
    return fallback ?? const Artwork();
  }
}
