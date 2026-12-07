import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';

class TvMode extends InheritedWidget {
  const TvMode({
    super.key,
    required this.enabled,
    bool? televisionDevice,
    bool? lightweightRendering,
    this.appleTv = false,
    required super.child,
  }) : televisionDevice = televisionDevice ?? enabled,
       lightweightRendering =
           lightweightRendering ?? televisionDevice ?? enabled;

  static const _device = MethodChannel('app.altriayu.jellume/device');
  final bool enabled;
  final bool televisionDevice, lightweightRendering, appleTv;

  static Future<bool> detectAndroidTv() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      return await _device.invokeMethod<bool>('isTelevision') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static TvMode? _scope(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TvMode>();

  static bool of(BuildContext context) => _scope(context)?.enabled ?? false;

  static bool isTelevision(BuildContext context) =>
      _scope(context)?.televisionDevice ?? false;

  static bool usesLightweightRendering(BuildContext context) =>
      _scope(context)?.lightweightRendering ?? false;

  static bool isAppleTv(BuildContext context) =>
      _scope(context)?.appleTv ?? false;

  static AnimationStyle? animationStyleOf(BuildContext context) =>
      usesLightweightRendering(context) ? AnimationStyle.noAnimation : null;

  @override
  bool updateShouldNotify(TvMode oldWidget) =>
      enabled != oldWidget.enabled ||
      televisionDevice != oldWidget.televisionDevice ||
      lightweightRendering != oldWidget.lightweightRendering ||
      appleTv != oldWidget.appleTv;
}

/// Keep left and right for slider adjustment and let up and down move focus.
Widget tvSliderNavigation(BuildContext context, Slider slider) =>
    TvMode.of(context)
    ? MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(navigationMode: NavigationMode.directional),
        child: slider,
      )
    : slider;

Color tvFocusColor(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xffecf5ff)
    : const Color(0xff254b7b);

class TvScrollBehavior extends MaterialScrollBehavior {
  const TvScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final scrollView = super.buildScrollbar(context, child, details);
    final controller = details.controller;
    if (axisDirectionToAxis(details.direction) != Axis.vertical ||
        controller == null) {
      return scrollView;
    }
    return TvScrollNavigation._(
      // A primary controller can be shared by several views.
      () => controller.positions
          .where((position) => position.context.storageContext == context)
          .firstOrNull,
      child: scrollView,
    );
  }
}

/// Lets the remote cross gaps between controls and reach either scroll edge.
class TvScrollNavigation extends StatefulWidget {
  TvScrollNavigation({
    super.key,
    required ScrollController controller,
    required this.child,
  }) : _scrollPosition = (() => controller.positions.singleOrNull);

  const TvScrollNavigation._(this._scrollPosition, {required this.child});

  final ScrollPosition? Function() _scrollPosition;
  final Widget child;

  @override
  State<TvScrollNavigation> createState() => _TvScrollNavigationState();
}

class _TvScrollNavigationState extends State<TvScrollNavigation> {
  final _region = FocusNode(skipTraversal: true);

  @override
  void dispose() {
    _region.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
    if ((!down && event.logicalKey != LogicalKeyboardKey.arrowUp) ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }

    final position = widget._scrollPosition();
    final viewport = position?.context.notificationContext?.findRenderObject();
    final focused = FocusManager.instance.primaryFocus;
    if (position == null ||
        viewport is! RenderBox ||
        !viewport.hasSize ||
        !position.hasContentDimensions ||
        focused == null) {
      return KeyEventResult.ignored;
    }

    final bounds = MatrixUtils.transformRect(
      viewport.getTransformTo(null),
      viewport.paintBounds,
    );
    bool inScrollView(FocusNode candidate) {
      var context = candidate.context;
      while (context != null) {
        final scroll = Scrollable.maybeOf(context, axis: Axis.vertical);
        if (scroll == null) return false;
        if (scroll.position == position) return true;
        context = scroll.context;
      }
      return false;
    }

    final candidates = node.traversalDescendants.where(
      (candidate) =>
          candidate.context?.findRenderObject() is RenderBox &&
          inScrollView(candidate),
    );
    final sign = position.axisDirection == AxisDirection.down ? 1 : -1;
    final target =
        (position.pixels + sign * (down ? 1 : -1) * bounds.height * .6).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
    final displacement = sign * (position.pixels - target);
    final current = focused.rect;
    if (focused != node &&
        candidates.any((candidate) {
          final center = candidate.rect.center;
          // A tall poster can enter the viewport before its center does.
          return candidate != focused &&
              (down ? center.dy >= current.bottom : center.dy <= current.top) &&
              (bounds.overlaps(candidate.rect) ||
                  bounds.overlaps(candidate.rect.translate(0, displacement)));
        })) {
      return KeyEventResult.ignored;
    }

    if (focused == node &&
        _focusAtEdge(
          candidates.where(
            (candidate) => bounds.contains(candidate.rect.center),
          ),
          down: down,
        )) {
      return KeyEventResult.handled;
    }

    if (target == position.pixels) {
      if (focused == node &&
          _focusAtEdge(
            node.traversalDescendants.where(
              (candidate) =>
                  candidate.context?.findRenderObject() is RenderBox &&
                  !inScrollView(candidate) &&
                  bounds.contains(candidate.rect.center),
            ),
            down: down,
          )) {
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // Keep a visible focus target while text or artwork fills the screen.
    if (focused != node &&
        inScrollView(focused) &&
        !bounds.contains(current.center.translate(0, displacement))) {
      node.requestFocus();
    }
    position.jumpTo(target);
    return KeyEventResult.handled;
  }

  bool _focusAtEdge(Iterable<FocusNode> candidates, {required bool down}) {
    FocusNode? closest;
    for (final candidate in candidates) {
      final y = candidate.rect.center.dy;
      if (closest == null ||
          (down ? y < closest.rect.center.dy : y > closest.rect.center.dy)) {
        closest = candidate;
      }
    }
    if (closest == null) return false;
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      closest,
      alignmentPolicy: down
          ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
          : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    if (!TvMode.isTelevision(context)) return widget.child;
    return Focus(
      focusNode: _region,
      onKeyEvent: _handleKey,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) {
            final metrics = notification.metrics;
            _region.skipTraversal =
                metrics.maxScrollExtent <= metrics.minScrollExtent ||
                _region.traversalDescendants.isNotEmpty;
          }
          return false;
        },
        child: ListenableBuilder(
          listenable: _region,
          child: widget.child,
          builder: (context, child) => DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: _region.hasPrimaryFocus
                  ? Border.all(color: tvFocusColor(Theme.of(context)), width: 2)
                  : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

final _tvThemes = Expando<ThemeData>();
final _tvMotionThemes = Expando<ThemeData>();

ThemeData tvTheme(
  ThemeData theme, {
  bool focus = true,
  bool lightweightRendering = true,
}) {
  if (!lightweightRendering) {
    return focus ? _tvThemes[theme] ??= _buildTvTheme(theme) : theme;
  }
  final reducedMotion = _tvMotionThemes[theme] ??= theme.copyWith(
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        ...theme.pageTransitionsTheme.builders,
        theme.platform: const _TvPageTransitionsBuilder(),
      },
    ),
  );
  return focus
      ? _tvThemes[reducedMotion] ??= _buildTvTheme(reducedMotion, instant: true)
      : reducedMotion;
}

class _TvPageTransitionsBuilder extends PageTransitionsBuilder {
  const _TvPageTransitionsBuilder();

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

ThemeData _buildTvTheme(ThemeData theme, {bool instant = false}) {
  final focus = tvFocusColor(theme);

  ButtonStyle focusStyle(ButtonStyle? original, {bool filled = false}) =>
      (original ?? const ButtonStyle()).copyWith(
        animationDuration: instant
            ? Duration.zero
            : original?.animationDuration,
        side: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.focused)) {
            return BorderSide(
              color: filled ? theme.colorScheme.onPrimary : focus,
              width: 2,
            );
          }
          return original?.side?.resolve(states);
        }),
        overlayColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? (filled ? theme.colorScheme.onPrimary : focus).withValues(
                  alpha: .20,
                )
              : original?.overlayColor?.resolve(states),
        ),
      );

  return theme.copyWith(
    focusColor: focus.withValues(alpha: .31),
    iconButtonTheme: IconButtonThemeData(
      style: focusStyle(theme.iconButtonTheme.style),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: focusStyle(theme.filledButtonTheme.style, filled: true),
    ),
    textButtonTheme: TextButtonThemeData(
      style: focusStyle(theme.textButtonTheme.style),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: focusStyle(theme.outlinedButtonTheme.style),
    ),
  );
}

/// Focus treatment for posters and other controls drawn without Material ink.
class TvAction extends StatefulWidget {
  const TvAction({
    super.key,
    required this.child,
    required this.onPressed,
    this.radius = 16,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final double radius;

  @override
  State<TvAction> createState() => _TvActionState();
}

class _TvActionState extends State<TvAction> {
  bool focused = false;

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    enabled: widget.onPressed != null,
    onFocusChange: (value) => setState(() => focused = value),
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) => widget.onPressed?.call(),
      ),
    },
    child: Semantics(
      button: true,
      enabled: widget.onPressed != null,
      onTap: widget.onPressed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: widget.onPressed,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: focused
                ? Border.all(color: tvFocusColor(Theme.of(context)), width: 3)
                : null,
            borderRadius: BorderRadius.circular(widget.radius),
          ),
          child: widget.child,
        ),
      ),
    ),
  );
}

/// Opens the TV keyboard on Select so moving across a form never opens it.
class TvKeyboardTarget extends StatelessWidget {
  const TvKeyboardTarget({
    super.key,
    required this.label,
    required this.controller,
    required this.child,
    this.keyboardType,
    this.inputFormatters,
    this.obscureText = false,
    this.enabled = true,
    this.onSubmitted,
  });

  final String label;
  final TextEditingController controller;
  final Widget child;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final bool obscureText, enabled;
  final ValueChanged<String>? onSubmitted;

  Future<void> _edit(BuildContext context) async {
    final value = await showDialog<String>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (_) => _TvKeyboardDialog(
        label: label,
        initialValue: controller.text,
        keyboardType: keyboardType,
        inputFormatters: inputFormatters,
        obscureText: obscureText,
      ),
    );
    if (!context.mounted || value == null) return;
    controller.text = value;
    onSubmitted?.call(value);
  }

  @override
  Widget build(BuildContext context) => TvAction(
    radius: 20,
    onPressed: enabled ? () => _edit(context) : null,
    child: ExcludeFocus(child: IgnorePointer(child: child)),
  );
}

class _TvKeyboardDialog extends StatefulWidget {
  const _TvKeyboardDialog({
    required this.label,
    required this.initialValue,
    required this.keyboardType,
    required this.inputFormatters,
    required this.obscureText,
  });

  final String label, initialValue;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final bool obscureText;

  @override
  State<_TvKeyboardDialog> createState() => _TvKeyboardDialogState();
}

class _TvKeyboardDialogState extends State<_TvKeyboardDialog> {
  late final input = TextEditingController(text: widget.initialValue);
  final confirmFocus = FocusNode();

  @override
  void dispose() {
    input.dispose();
    confirmFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    scrollable: true,
    content: SizedBox(
      width: 420,
      // When the keyboard leaves an arrow for the app, let it reach the
      // dialog buttons instead of editing a single-line caret.
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowDown):
              confirmFocus.requestFocus,
        },
        child: TextField(
          autofocus: true,
          controller: input,
          keyboardType: widget.keyboardType,
          inputFormatters: widget.inputFormatters,
          obscureText: widget.obscureText,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('取消')),
      ),
      FilledButton(
        focusNode: confirmFocus,
        onPressed: () => Navigator.pop(context, input.text),
        child: Text(context.tr('确认')),
      ),
    ],
  );
}
