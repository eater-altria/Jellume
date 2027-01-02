part of 'scrape_pages.dart';

// Observers may be attached to only one Navigator. Preserve the latest route
// across MaterialApp rebuilds without keeping disposed navigators alive.
final _tops = Expando<ValueNotifier<Route<dynamic>?>>();
ValueNotifier<Route<dynamic>?> _top(NavigatorState navigator) =>
    _tops[navigator] ??= ValueNotifier<Route<dynamic>?>(null);

NavigatorObserver get scrapeRouteObserver => _ScrapeObserver();

class _ScrapeObserver extends NavigatorObserver {
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    final state = navigator;
    if (state != null) _top(state).value = topRoute;
  }
}

class ScrapeOverlay extends StatefulWidget {
  const ScrapeOverlay({
    super.key,
    required this.child,
    required this.navigator,
  });
  final Widget child;
  final NavigatorState? Function() navigator;
  @override
  State<ScrapeOverlay> createState() => _ScrapeOverlayState();
}

class _ScrapeOverlayState extends State<ScrapeOverlay>
    with WidgetsBindingObserver {
  FileMediaService? service;
  ValueNotifier<Route<dynamic>?>? top;
  bool scheduled = false;
  Timer? timer;
  ScrapeTask? notice;
  bool foreground = true;
  double? mobileBottom;

  bool keyboard = false;
  final _button = FocusNode(skipTraversal: true);
  FocusNode? _origin;
  LocalHistoryEntry? _history;
  bool _returnToButton = false;
  bool _revealing = false;

  void _revealEntry() {
    if (_revealing || _history != null) return;
    if (_button.context?.mounted == true) {
      _enter();
      return;
    }
    setState(() => _revealing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _revealing = false;
      _enter();
      if (_history == null) schedule();
    });
  }

  // The TV shell keeps the destination strip in its own skipped scope.
  // Leave Up from content to the shell's normal directional traversal.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || !available || top?.value?.isFirst != true) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (_button.hasPrimaryFocus) {
      if (key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack) {
        _history?.remove();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) return KeyEventResult.handled;
      return KeyEventResult.ignored;
    }
    final selected = FocusManager.instance.primaryFocus;
    if (key != LogicalKeyboardKey.arrowUp ||
        selected == null ||
        selected.nearestScope?.skipTraversal != true ||
        selected.context?.findAncestorWidgetOfExactType<CallbackShortcuts>() ==
            null) {
      return KeyEventResult.ignored;
    }
    if (_button.context?.mounted != true &&
        service!.tasks.isEmpty &&
        !AppScope.read(context).servers.any((s) => s.isFileSource)) {
      return KeyEventResult.ignored;
    }
    _origin = selected;
    _revealEntry();
    return KeyEventResult.handled;
  }

  void _enter() {
    final route = top?.value;
    if (!mounted ||
        !available ||
        route is! PageRoute ||
        !route.isFirst ||
        _button.context?.mounted != true ||
        !_button.canRequestFocus ||
        _history != null) {
      return;
    }
    final entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        _history = null;
        final origin = _origin;
        void restoreTab() {
          if (mounted &&
              route.isCurrent &&
              _history == null &&
              origin?.context?.mounted == true &&
              origin!.canRequestFocus) {
            tvRequestFocus(origin);
          }
          schedule();
        }

        // A system Back removes local history inside Route.didPop. The route
        // becomes current again only after didPop returns false.
        if (route.isCurrent) {
          restoreTab();
        } else {
          scheduleMicrotask(restoreTab);
        }
      },
    );
    _history = entry;
    route.addLocalHistoryEntry(entry);
    _button.requestFocus();
  }

  Future<void> _center() async {
    final overlay = widget.navigator()?.overlay;
    if (!available || overlay == null || top?.value?.isFirst != true) return;
    final restore = _button.hasPrimaryFocus;
    _history?.remove();
    notice = null;
    try {
      await showScrapeTasks(overlay.context);
    } finally {
      _returnToButton = restore;
      schedule();
    }
  }

  Widget _television(bool visible, ScrapeTask? task) {
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _onKey,
      child: Column(
        children: [
          if (visible)
            Material(
              color: Theme.of(context).colorScheme.surface,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: SizedBox(
                      width: 480,
                      child: TextButton(
                        key: const ValueKey('tv-task-center'),
                        focusNode: _button,
                        style:
                            TextButton.styleFrom(
                              minimumSize: const Size(80, 48),
                            ).copyWith(
                              side: WidgetStateProperty.resolveWith(
                                (states) => states.contains(WidgetState.focused)
                                    ? BorderSide(
                                        color: tvFocusColor(Theme.of(context)),
                                        width: 3,
                                      )
                                    : BorderSide.none,
                              ),
                            ),
                        onPressed: _center,
                        child: Text(
                          [
                            context.tr('任务中心'),
                            if (task != null) _summary(context, task),
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            key: const ValueKey('scrape-navigator'),
            child: widget.child,
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    foreground =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    schedule();
  }

  void detach() {
    service?.removeListener(schedule);
    service?.completed.removeListener(completed);
    service?.openTask.removeListener(schedule);
    timer?.cancel();
    notice = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final next = AppScope.select(context, (s) => s)!.files;
    if (!identical(next, service)) {
      detach();
      service = next;
      next.addListener(schedule);
      next.completed.addListener(completed);
      next.openTask.addListener(schedule);
    }
    schedule();
  }

  @override
  void didUpdateWidget(ScrapeOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    schedule();
  }

  void completed() {
    timer?.cancel();
    notice = service?.completed.value;
    timer = null;
    schedule();
  }

  void showNotice() {
    if (notice == null ||
        !available ||
        (TvMode.of(context)
            ? top?.value?.settings.arguments is _Tasks
            : top?.value?.settings.name == '/scrape') ||
        timer != null) {
      return;
    }
    timer = Timer(const Duration(seconds: 6), () {
      notice = null;
      timer = null;
      schedule();
    });
  }

  bool get available =>
      foreground &&
      !keyboard &&
      service?.playing == false &&
      top?.value is PageRoute &&
      top?.value?.isCurrent == true;

  void schedule() {
    if (scheduled || !mounted) return;
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (!mounted) return;
      final nav = widget.navigator();
      final next = nav == null ? null : _top(nav);
      if (!identical(next, top)) {
        top?.removeListener(schedule);
        top = next;
        top?.addListener(schedule);
      }
      if (_history != null && (!available || top?.value?.isFirst != true)) {
        _history?.remove();
      }
      if (_returnToButton && available && top?.value?.isFirst == true) {
        _returnToButton = false;
        _revealEntry();
      }
      showNotice();
      final request = service?.openTask.value;
      if (request != null && available && nav?.overlay != null) {
        service!.openTask.value = null;
        open(request);
      }
      setState(() {});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void open(String id) {
    final nav = widget.navigator();
    final overlay = nav?.overlay;
    if (!available || nav == null || overlay == null) return;
    notice = null;
    final current = top?.value?.settings.arguments;
    if (current is _Tasks) {
      if (current.id == id) return;
      if (current.id != null) {
        nav.pushReplacement<void, void>(
          _routeFor(_Tasks(id, fromList: current.fromList)),
        );
        return;
      }
    }
    unawaited(_push(overlay.context, _Tasks(id, fromList: current is _Tasks)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _button.dispose();
    top?.removeListener(schedule);
    detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tv = TvMode.of(context);
    final maxBottom = (MediaQuery.sizeOf(context).height - 96).clamp(
      8.0,
      double.infinity,
    );
    final show =
        available &&
        (tv
            ? top!.value!.settings.arguments is! _Tasks
            : top!.value!.settings.name != '/scrape');
    final tasks = show ? service!.tasks : const <ScrapeTask>[];
    final task = show
        ? notice ??
              tasks
                  .where((t) => t.active && t.status != ScrapeStatus.queued)
                  .firstOrNull ??
              tasks.where((t) => t.active).firstOrNull
        : null;
    if (tv) {
      final root = top?.value?.isFirst == true;
      return Stack(
        fit: StackFit.expand,
        children: [
          _television(
            show && root && (task != null || _history != null || _revealing),
            task,
          ),
          if (!root && task != null) _TvTaskHint(task),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (task != null)
          PositionedDirectional(
            end: 12,
            bottom: (mobileBottom ?? 88).clamp(8.0, maxBottom),
            child: SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .65,
                ),
                child: Material(
                  color: Theme.of(context).colorScheme.surface,
                  shape: const StadiumBorder(),
                  elevation: 4,
                  child: Builder(
                    builder: (context) {
                      final label = Text(
                        _summary(context, task),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      );
                      return GestureDetector(
                        onVerticalDragUpdate: (event) => setState(() {
                          mobileBottom = ((mobileBottom ?? 88) - event.delta.dy)
                              .clamp(8.0, maxBottom);
                        }),
                        child: TextButton(
                          onPressed: () => open(task.id),
                          child: label,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _TvTaskHint extends StatefulWidget {
  const _TvTaskHint(this.task);
  final ScrapeTask task;
  @override
  State<_TvTaskHint> createState() => _TvTaskHintState();
}

class _TvTaskHintState extends State<_TvTaskHint> {
  bool atTop = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(place);
    place();
  }

  void place() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = FocusManager.instance.primaryFocus?.context;
      if (target == null || !target.mounted) return;
      final box = target.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final y = box.localToGlobal(box.size.center(Offset.zero)).dy;
      final above = y > MediaQuery.sizeOf(context).height / 2;
      if (above != atTop) setState(() => atTop = above);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(place);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: SafeArea(
        minimum: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        child: Align(
          alignment: atTop
              ? AlignmentDirectional.topEnd
              : AlignmentDirectional.bottomEnd,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .45,
            ),
            child: Material(
              key: const ValueKey('tv-task-hint'),
              shape: const StadiumBorder(),
              color: colors.surface.withValues(alpha: .94),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 7,
                ),
                child: Text(
                  _summary(context, widget.task),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: colors.onSurface),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
