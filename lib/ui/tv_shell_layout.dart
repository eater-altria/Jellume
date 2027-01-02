part of 'mobile_shell.dart';

class _TvShellLayout extends StatefulWidget {
  const _TvShellLayout({
    required this.tab,
    required this.onSelect,
    required this.child,
  });

  final _ShellTab tab;
  final ValueChanged<_ShellTab> onSelect;
  final Widget child;

  @override
  State<_TvShellLayout> createState() => _TvShellLayoutState();
}

class _TvShellLayoutState extends State<_TvShellLayout> {
  final destinations = [
    for (final tab in _ShellTab.values) FocusNode(debugLabel: tab.name),
    FocusNode(debugLabel: 'Connect'),
  ];
  final content = FocusScopeNode();
  late final traversal = _TvContentTraversal(_focusDestination);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final selected = destinations[widget.tab.index].context;
      if (selected != null) Scrollable.ensureVisible(selected, alignment: .5);
    });
  }

  ConnectNavigation? _navigationBridge;
  VoidCallback? _detach;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bus = ConnectScope.maybeOf(context);
    final bridge = bus == null ? null : ConnectNavigation.of(bus);
    if (_navigationBridge == bridge) return;
    _detach?.call();
    _navigationBridge = bridge;
    _detach = bridge?.attachShell(widget.tab.name, (name) {
      if (!mounted) return;
      final tab = _ShellTab.values.byName(name);
      widget.onSelect(tab);
      tvRequestFocus(destinations[tab.index]);
      if (tab == _ShellTab.search) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              widget.tab == tab &&
              ModalRoute.isCurrentOf(context) == true) {
            final search = content.traversalDescendants
                .where(
                  (n) =>
                      n.context
                          ?.findAncestorWidgetOfExactType<TvKeyboardTarget>() !=
                      null,
                )
                .firstOrNull;
            if (search != null) tvRequestFocus(search);
          }
        });
      }
    });
  }

  void _focusDestination() {
    tvRequestFocus(destinations[widget.tab.index]);
  }

  void _enterContent() {
    final previous = content.focusedChild;
    final first = previous != null && previous.canRequestFocus
        ? previous
        : traversal.findFirstFocusInDirection(content, TraversalDirection.down);
    if (first != null && first != content && first.canRequestFocus) {
      tvRequestFocus(first);
    }
  }

  @override
  void didUpdateWidget(_TvShellLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tab != oldWidget.tab) {
      _navigationBridge?.changedTab(widget.tab.name);
      _focusDestination();
    }
  }

  @override
  void dispose() {
    _detach?.call();
    for (final node in destinations) {
      node.dispose();
    }
    content.dispose();
    super.dispose();
  }

  void _moveTab(int offset) {
    final focused = destinations.indexWhere((node) => node.hasPrimaryFocus);
    final next = focused + offset;
    if (focused < 0 || next < 0 || next >= destinations.length) return;
    if (destinations[next].context != null) tvRequestFocus(destinations[next]);
  }

  Widget _navigation(BuildContext context) {
    final theme = Theme.of(context);
    final apple = TvMode.isAppleTv(context);
    final width = MediaQuery.sizeOf(context).width;
    final colors = theme.colorScheme;
    final bus = ConnectScope.maybeOf(context);
    final host = bus?.television == true ? bus!.host : null;
    final iconSize = apple ? 56.0 : 48.0;
    final textSize = MediaQuery.textScalerOf(context).scale(16);

    Widget button(
      _ShellTab tab, {
      required bool compact,
      required bool scroll,
    }) {
      final selected = widget.tab == tab;
      final full = tab.label(context);
      final label = compact && tab == _ShellTab.history && full.length > 5
          ? context.tr('记录')
          : full;
      final text = Text(
        label,
        maxLines: 1,
        softWrap: false,
        semanticsLabel: full,
      );
      final child = Semantics(
        selected: selected,
        child: TextButton(
          focusNode: destinations[tab.index],
          autofocus: selected,
          style: TextButton.styleFrom(
            foregroundColor: selected
                ? glassControlForeground(colors)
                : colors.onSurfaceVariant,
            backgroundColor: selected
                ? colors.onSurface.withValues(alpha: .10)
                : null,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            textStyle: theme.textTheme.titleMedium,
            minimumSize: Size(scroll ? 84 : 0, iconSize),
            padding: EdgeInsets.symmetric(
              horizontal: scroll
                  ? 16
                  : compact
                  ? 5
                  : 8,
              vertical: 4,
            ),
          ),
          onPressed: () => widget.onSelect(tab),
          child: scroll ? text : FittedBox(fit: BoxFit.scaleDown, child: text),
        ),
      );
      return tab == _ShellTab.servers
          ? ConnectPhysicalOnly(allowDirectionalHandlers: true, child: child)
          : ConnectNavigationArea(child: child);
    }

    Widget controls(BuildContext context, BoxConstraints box) {
      // Work inside the actual glass inset, after the brand and safe area.
      // Reserve a full focus target for Connect before dividing the rest.
      final available = box.maxWidth - (host != null ? iconSize : 0);
      final scroll = available < 360 || available < textSize * 12;
      final compact = !scroll && available < 556;
      final row = Row(
        mainAxisSize: scroll ? MainAxisSize.min : MainAxisSize.max,
        children: [
          for (final tab in _ShellTab.values)
            if (scroll)
              button(tab, compact: false, scroll: true)
            else
              Expanded(
                flex: compact && textSize > 20
                    ? (tab.label(context).runes.length + 1).clamp(3, 9)
                    : tab == _ShellTab.history
                    ? 13
                    : 10,
                child: button(tab, compact: compact, scroll: false),
              ),
          if (host != null)
            SizedBox.square(
              dimension: iconSize,
              child: ConnectPhysicalOnly(
                allowDirectionalHandlers: true,
                child: IconButton(
                  tooltip: 'Jellume Connect',
                  focusNode: destinations.last,
                  onPressed: () async {
                    await openConnect(context);
                    if (context.mounted &&
                        ModalRoute.isCurrentOf(context) == true) {
                      tvRequestFocus(destinations.last);
                    }
                  },
                  icon: ListenableBuilder(
                    listenable: host,
                    builder: (context, _) => host.onlineCount > 0
                        ? Icon(
                            CupertinoIcons.tv_fill,
                            semanticLabel: context.tr('已连接'),
                          )
                        : const Icon(CupertinoIcons.tv),
                  ),
                ),
              ),
            ),
        ],
      );
      if (!scroll) return row;
      // An unusually narrow or highly magnified window keeps full-size labels
      // and follows the remote's focus without scrolling the wordmark.
      return SingleChildScrollView(
        primary: false,
        scrollDirection: Axis.horizontal,
        child: row,
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: (width * .022).clamp(4.0, 32.0),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          SizedBox(
            width: (width * .135).clamp(72.0, 220.0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Jellume',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: glassControlForeground(theme.colorScheme),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: FocusScope(
              skipTraversal: true,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                      _moveTab(-1),
                  const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                      _moveTab(1),
                  const SingleActivator(LogicalKeyboardKey.arrowDown):
                      _enterContent,
                },
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: (width * .68).clamp(660.0, 1220.0),
                  ),
                  child: Glass(
                    effect: GlassEffect.scrollOverlay,
                    prominent: true,
                    radius: 16,
                    padding: const EdgeInsets.all(4),
                    child: LayoutBuilder(builder: controls),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: content,
      builder: (context, child) => PopScope(
        canPop: !content.hasFocus,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && content.hasFocus) _focusDestination();
        },
        child: child!,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _navigation(context),
          const Divider(height: 14),
          Expanded(
            child: FocusTraversalGroup(
              policy: traversal,
              child: FocusScope(node: content, child: widget.child),
            ),
          ),
        ],
      ),
    );
  }
}

// Let page controls and scrolling handle Up before returning to the tabs.
class _TvContentTraversal extends ReadingOrderTraversalPolicy {
  _TvContentTraversal(this.focusDestination)
    : super(requestFocusCallback: tvRequestFocus);
  final VoidCallback focusDestination;

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (super.inDirection(currentNode, direction)) return true;
    if (direction != TraversalDirection.up) return false;
    focusDestination();
    return true;
  }
}
