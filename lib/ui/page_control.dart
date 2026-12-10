import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'tv_mode.dart';

/// Background presentation styles matching Apple's `UIPageControl.BackgroundStyle`.
enum PageControlBackgroundStyle {
  /// Shows the translucent capsule only while the person interacts with or
  /// focuses the control. Recommended when the page control is not the primary
  /// navigation element on screen.
  automatic,

  /// Always shows the translucent capsule behind the dots.
  prominent,

  /// Never shows a capsule background; intended for display-only indicators
  /// without scrubbing feedback.
  minimal,
}

/// An Apple HIG–aligned page control for horizontal carousels.
///
/// Supports continuous scroll-coupled dot interpolation, discrete tapping
/// (leading/trailing step on touch, direct dot targeting with a pointer),
/// continuous non-animated scrubbing with selection haptics, automatic
/// translucent capsule feedback, overflow edge-dot shrinking, keyboard focus
/// navigation, and VoiceOver/TalkBack adjustable semantics.
class CarouselPageControl extends StatefulWidget {
  const CarouselPageControl({
    super.key,
    required this.count,
    required this.currentPage,
    this.controller,
    this.onPageSelected,
    this.onInteractionChanged,
    this.backgroundStyle = PageControlBackgroundStyle.automatic,
    this.interactive = true,
    this.activeColor,
    this.inactiveColor,
    this.dotSize = 7.5,
    this.inactiveDotSize = 6.0,
    this.dotPitch = 16.0,
  });

  final int count;
  final int currentPage;
  final PageController? controller;

  /// Called when the user selects a page via tap, scrub, keyboard, or
  /// assistive technology.
  ///
  /// [animated] is `true` for discrete interactions (tapping, keyboard,
  /// VoiceOver) and `false` for continuous scrubbing, per Apple HIG.
  final void Function(int page, {required bool animated})? onPageSelected;
  final ValueChanged<bool>? onInteractionChanged;
  final PageControlBackgroundStyle backgroundStyle;
  final bool interactive;
  final Color? activeColor;
  final Color? inactiveColor;
  final double dotSize;
  final double inactiveDotSize;
  final double dotPitch;

  @override
  State<CarouselPageControl> createState() => _CarouselPageControlState();
}

class _CarouselPageControlState extends State<CarouselPageControl> {
  static const _capsuleHeight = 26.0;
  static const _capsuleHorizontalPadding = 12.0;
  static const _minTouchExtent = 44.0;

  bool _pressed = false;
  bool _scrubbing = false;
  bool _hovered = false;
  bool _focused = false;
  int? _scrubbedPage;

  bool get _canInteract =>
      widget.interactive && widget.onPageSelected != null && widget.count > 1;

  bool get _canScrub =>
      _canInteract &&
      widget.backgroundStyle != PageControlBackgroundStyle.minimal;

  bool get _isInteracting => _pressed || _scrubbing;

  bool get _showCapsule => switch (widget.backgroundStyle) {
    PageControlBackgroundStyle.prominent => true,
    PageControlBackgroundStyle.minimal => false,
    PageControlBackgroundStyle.automatic =>
      _pressed || _scrubbing || _hovered || _focused,
  };

  void _setInteracting({bool? pressed, bool? scrubbing}) {
    final wasInteracting = _isInteracting;
    final nextPressed = pressed ?? _pressed;
    final nextScrubbing = scrubbing ?? _scrubbing;
    if (nextPressed == _pressed && nextScrubbing == _scrubbing) return;
    setState(() {
      _pressed = nextPressed;
      _scrubbing = nextScrubbing;
      if (!_scrubbing) _scrubbedPage = null;
    });
    final nowInteracting = _isInteracting;
    if (wasInteracting != nowInteracting) {
      widget.onInteractionChanged?.call(nowInteracting);
    }
  }

  void _triggerSelectionHaptic() {
    if (TvMode.of(context)) return;
    HapticFeedback.selectionClick();
  }

  void _selectPage(int target, {required bool animated}) {
    if (widget.count <= 0) return;
    final clamped = target.clamp(0, widget.count - 1);
    final current = _scrubbedPage ?? widget.currentPage;
    if (clamped == current) return;
    if (!animated) _scrubbedPage = clamped;
    _triggerSelectionHaptic();
    widget.onPageSelected?.call(clamped, animated: animated);
  }

  @override
  void didUpdateWidget(CarouselPageControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.count != widget.count && _scrubbedPage != null) {
      if (widget.count <= 0) {
        _scrubbedPage = null;
      } else {
        _scrubbedPage = _scrubbedPage!.clamp(0, widget.count - 1);
      }
    }
    if (!widget.interactive && _isInteracting) {
      _pressed = false;
      _scrubbing = false;
      _scrubbedPage = null;
      widget.onInteractionChanged?.call(false);
    }
  }

  double _currentFractionalPage() {
    if (widget.count <= 1) return 0;
    if (TvMode.usesLightweightRendering(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      return widget.currentPage.toDouble().clamp(0, widget.count - 1);
    }
    final controller = widget.controller;
    if (controller != null &&
        controller.hasClients &&
        controller.positions.length == 1 &&
        controller.position.hasContentDimensions) {
      final page = controller.page;
      if (page != null && page.isFinite) {
        return page.clamp(0.0, (widget.count - 1).toDouble());
      }
    }
    return widget.currentPage.toDouble().clamp(0, widget.count - 1);
  }

  _DotWindow _computeWindow(double maxWidth, double fractionalPage) {
    final count = widget.count;
    final horizontalChrome = widget.backgroundStyle ==
            PageControlBackgroundStyle.minimal
        ? 0.0
        : _capsuleHorizontalPadding * 2;
    final availableForDots = math.max(
      widget.dotPitch,
      (maxWidth.isFinite ? maxWidth : count * widget.dotPitch + horizontalChrome) -
          horizontalChrome,
    );
    final maxVisible = math.max(
      1,
      math.min(count, (availableForDots / widget.dotPitch).floor()),
    );
    final visibleCount = math.min(count, maxVisible);
    final trackWidth = visibleCount * widget.dotPitch;

    double scrollOffset = 0;
    if (count > visibleCount) {
      final center = (visibleCount - 1) / 2;
      scrollOffset = (fractionalPage - center).clamp(
        0.0,
        (count - visibleCount).toDouble(),
      );
    }
    return _DotWindow(
      count: count,
      visibleCount: visibleCount,
      scrollOffset: scrollOffset,
      trackWidth: trackWidth,
      capsuleWidth: trackWidth + horizontalChrome,
      pitch: widget.dotPitch,
    );
  }

  void _handleTapUp(TapUpDetails details, _DotWindow window, double boxWidth) {
    _setInteracting(pressed: false);
    if (!_canInteract) return;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final trackLeft = (boxWidth - window.trackWidth) / 2;
    final dx = details.localPosition.dx;

    final isPrecisionPointer =
        details.kind == PointerDeviceKind.mouse ||
        details.kind == PointerDeviceKind.trackpad ||
        details.kind == PointerDeviceKind.stylus;

    if (isPrecisionPointer) {
      final rel = dx - trackLeft;
      final visualSlot = (rel / window.pitch).floor().clamp(
        0,
        window.visibleCount - 1,
      );
      final orderedSlot = ltr ? visualSlot : (window.visibleCount - 1 - visualSlot);
      final target = (window.scrollOffset + orderedSlot).round().clamp(
        0,
        widget.count - 1,
      );
      _selectPage(target, animated: true);
      return;
    }

    // Touch tap: step toward the leading or trailing side of the current dot.
    final activeSlot = widget.currentPage - window.scrollOffset;
    final visualActiveSlot = ltr
        ? activeSlot
        : (window.visibleCount - 1 - activeSlot);
    final activeCenterX = trackLeft + (visualActiveSlot + 0.5) * window.pitch;

    final deltaFromActive = dx - activeCenterX;
    final stepForward = deltaFromActive.abs() > 0.5
        ? (ltr ? deltaFromActive > 0 : deltaFromActive < 0)
        : (ltr ? dx >= boxWidth / 2 : dx <= boxWidth / 2);

    _selectPage(
      widget.currentPage + (stepForward ? 1 : -1),
      animated: true,
    );
  }

  void _scrubAt(double localDx, _DotWindow window, double boxWidth) {
    if (!_canScrub) return;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final trackLeft = (boxWidth - window.trackWidth) / 2;
    final usableWidth = math.max(window.pitch, window.trackWidth);
    final rawFraction = ((localDx - trackLeft) / usableWidth).clamp(0.0, 1.0);
    final fraction = ltr ? rawFraction : 1.0 - rawFraction;
    final target = (fraction * (widget.count - 1)).round().clamp(
      0,
      widget.count - 1,
    );
    _selectPage(target, animated: false);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!_canInteract) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final target = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => widget.currentPage + (ltr ? -1 : 1),
      LogicalKeyboardKey.arrowRight => widget.currentPage + (ltr ? 1 : -1),
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => widget.count - 1,
      _ => null,
    };
    if (target == null) return KeyEventResult.ignored;
    final clamped = target.clamp(0, widget.count - 1);
    if (clamped == widget.currentPage) return KeyEventResult.ignored;
    _selectPage(clamped, animated: true);
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    if (_isInteracting) {
      widget.onInteractionChanged?.call(false);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.count <= 0) return const SizedBox.shrink();

    final dark = Theme.of(context).brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final reduceMotion =
        TvMode.usesLightweightRendering(context) ||
        MediaQuery.disableAnimationsOf(context);
    final ltr = Directionality.of(context) == TextDirection.ltr;

    final resolvedActive =
        widget.activeColor ??
        _resolveDynamic(
          CupertinoColors.label,
          dark: dark,
          highContrast: highContrast,
        );
    final resolvedInactive =
        widget.inactiveColor ??
        resolvedActive.withValues(alpha: highContrast ? .65 : .42);

    final activeDiameter = highContrast
        ? widget.dotSize + 0.5
        : widget.dotSize;
    final inactiveDiameter = widget.inactiveDotSize;

    final localizations = MaterialLocalizations.of(context);
    final safeIndex = widget.currentPage.clamp(0, widget.count - 1);
    final label = localizations.tabLabel(
      tabIndex: safeIndex + 1,
      tabCount: widget.count,
    );

    final listenable = widget.controller;

    Widget buildTrack(double maxWidth) {
      Widget paintDots(BuildContext context, Widget? _) {
        final fractionalPage = _currentFractionalPage();
        final window = _computeWindow(maxWidth, fractionalPage);
        final minimal =
            widget.backgroundStyle == PageControlBackgroundStyle.minimal;
        final visualHeight = minimal
            ? math.max(activeDiameter, 12.0)
            : _capsuleHeight;

        final dotsPainter = RepaintBoundary(
          child: CustomPaint(
            size: Size(window.trackWidth, visualHeight),
            painter: _PageControlDotsPainter(
              window: window,
              fractionalPage: fractionalPage,
              activeColor: resolvedActive,
              inactiveColor: resolvedInactive,
              activeDiameter: activeDiameter,
              inactiveDiameter: inactiveDiameter,
              ltr: ltr,
            ),
          ),
        );

        Widget visual = dotsPainter;
        if (!minimal) {
          visual = _CapsuleBackdrop(
            visible: _showCapsule,
            active: _isInteracting,
            focused: _focused,
            dark: dark,
            highContrast: highContrast,
            reduceMotion: reduceMotion,
            width: window.capsuleWidth,
            height: _capsuleHeight,
            focusColor: Theme.of(context).colorScheme.primary,
            child: Center(child: dotsPainter),
          );
        }

        if (!_canInteract) {
          return SizedBox(
            width: minimal ? window.trackWidth : window.capsuleWidth,
            height: visualHeight,
            child: Center(child: visual),
          );
        }

        final hitWidth = math.max(window.capsuleWidth, _minTouchExtent);
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapDown: (_) => _setInteracting(pressed: true),
            onTapCancel: () => _setInteracting(pressed: false),
            onTapUp: (details) => _handleTapUp(details, window, hitWidth),
            onHorizontalDragStart: _canScrub
                ? (details) {
                    _setInteracting(pressed: true, scrubbing: true);
                    _scrubAt(details.localPosition.dx, window, hitWidth);
                  }
                : null,
            onHorizontalDragUpdate: _canScrub
                ? (details) =>
                      _scrubAt(details.localPosition.dx, window, hitWidth)
                : null,
            onHorizontalDragEnd: _canScrub
                ? (_) => _setInteracting(pressed: false, scrubbing: false)
                : null,
            onHorizontalDragCancel: _canScrub
                ? () => _setInteracting(pressed: false, scrubbing: false)
                : null,
            onLongPressStart: _canScrub
                ? (details) {
                    final before = _scrubbedPage ?? widget.currentPage;
                    _setInteracting(pressed: true, scrubbing: true);
                    _scrubAt(details.localPosition.dx, window, hitWidth);
                    if ((_scrubbedPage ?? widget.currentPage) == before) {
                      _triggerSelectionHaptic();
                    }
                  }
                : null,
            onLongPressMoveUpdate: _canScrub
                ? (details) =>
                      _scrubAt(details.localPosition.dx, window, hitWidth)
                : null,
            onLongPressEnd: _canScrub
                ? (_) => _setInteracting(pressed: false, scrubbing: false)
                : null,
            onLongPressCancel: _canScrub
                ? () => _setInteracting(pressed: false, scrubbing: false)
                : null,
            child: SizedBox(
              width: hitWidth,
              height: _minTouchExtent,
              child: Center(child: visual),
            ),
          ),
        );
      }

      if (listenable == null) {
        return paintDots(context, null);
      }
      return AnimatedBuilder(animation: listenable, builder: paintDots);
    }

    Widget control = LayoutBuilder(
      builder: (context, constraints) => Center(
        widthFactor: 1,
        child: buildTrack(constraints.maxWidth),
      ),
    );

    if (_canInteract) {
      control = Focus(
        onFocusChange: (focused) => setState(() => _focused = focused),
        onKeyEvent: _handleKeyEvent,
        child: control,
      );
    }

    final canStepBack = _canInteract && safeIndex > 0;
    final canStepForward = _canInteract && safeIndex < widget.count - 1;

    return Semantics(
      container: true,
      label: label,
      onIncrease: canStepForward
          ? () => _selectPage(safeIndex + 1, animated: true)
          : null,
      onDecrease: canStepBack
          ? () => _selectPage(safeIndex - 1, animated: true)
          : null,
      child: control,
    );
  }
}

class _DotWindow {
  const _DotWindow({
    required this.count,
    required this.visibleCount,
    required this.scrollOffset,
    required this.trackWidth,
    required this.capsuleWidth,
    required this.pitch,
  });

  final int count;
  final int visibleCount;
  final double scrollOffset;
  final double trackWidth;
  final double capsuleWidth;
  final double pitch;
}

Color _resolveDynamic(
  CupertinoDynamicColor color, {
  required bool dark,
  required bool highContrast,
}) => switch ((dark, highContrast)) {
  (true, true) => color.darkHighContrastColor,
  (true, false) => color.darkColor,
  (false, true) => color.highContrastColor,
  (false, false) => color.color,
};

class _CapsuleBackdrop extends StatelessWidget {
  const _CapsuleBackdrop({
    required this.visible,
    required this.active,
    required this.focused,
    required this.dark,
    required this.highContrast,
    required this.reduceMotion,
    required this.width,
    required this.height,
    required this.focusColor,
    required this.child,
  });

  final bool visible;
  final bool active;
  final bool focused;
  final bool dark;
  final bool highContrast;
  final bool reduceMotion;
  final double width;
  final double height;
  final Color focusColor;
  final Widget child;

  static final _blurFilter = ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10);

  @override
  Widget build(BuildContext context) {
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final fillColor = highContrast
        ? (dark ? const Color(0xff1c1c1e) : const Color(0xfff2f2f7))
        : _resolveDynamic(
            active
                ? CupertinoColors.secondarySystemFill
                : CupertinoColors.tertiarySystemFill,
            dark: dark,
            highContrast: highContrast,
          );
    final borderColor = focused
        ? focusColor
        : highContrast
        ? (dark ? Colors.white70 : Colors.black54)
        : Colors.white.withValues(alpha: dark ? .18 : .72);
    final borderWidth = focused ? 2.0 : (highContrast ? 1.2 : 0.8);
    final radius = BorderRadius.circular(height / 2);

    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: radius,
        border: Border.all(color: borderColor, width: borderWidth),
        boxShadow: active && !highContrast
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? .28 : .08),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
    );

    if (visible && !highContrast && !TvMode.usesLightweightRendering(context)) {
      surface = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(filter: _blurFilter, child: surface),
      );
    }

    final capsule = SizedBox(
      width: width,
      height: height,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: visible ? 1.0 : 0.0,
                duration: duration,
                curve: Curves.easeOutCubic,
                child: surface,
              ),
            ),
          ),
          child,
        ],
      ),
    );

    if (reduceMotion) return capsule;
    return AnimatedScale(
      scale: active ? 1.04 : 1.0,
      duration: duration,
      curve: Curves.easeOutCubic,
      child: capsule,
    );
  }
}

class _PageControlDotsPainter extends CustomPainter {
  const _PageControlDotsPainter({
    required this.window,
    required this.fractionalPage,
    required this.activeColor,
    required this.inactiveColor,
    required this.activeDiameter,
    required this.inactiveDiameter,
    required this.ltr,
  });

  final _DotWindow window;
  final double fractionalPage;
  final Color activeColor;
  final Color inactiveColor;
  final double activeDiameter;
  final double inactiveDiameter;
  final bool ltr;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final hasOverflow = window.count > window.visibleCount;
    final hasLeadingMore = hasOverflow && window.scrollOffset > 0.01;
    final hasTrailingMore =
        hasOverflow &&
        window.scrollOffset < (window.count - window.visibleCount) - 0.01;

    final paint = Paint()..style = PaintingStyle.fill;

    for (var i = 0; i < window.count; i++) {
      final slot = i - window.scrollOffset;
      if (slot < -0.5 || slot > window.visibleCount - 0.5) continue;

      final visualSlot = ltr ? slot : (window.visibleCount - 1 - slot);
      final cx = (visualSlot + 0.5) * window.pitch;

      final activeWeight = (1.0 - (i - fractionalPage).abs()).clamp(0.0, 1.0);
      final baseDiameter = ui.lerpDouble(
        inactiveDiameter,
        activeDiameter,
        activeWeight,
      )!;

      // Shrink edge dots smoothly when more pages exist beyond either edge.
      var edgeScale = 1.0;
      if (hasLeadingMore && slot < 1.5) {
        final t = (slot / 1.5).clamp(0.0, 1.0);
        edgeScale = math.min(edgeScale, ui.lerpDouble(0.42, 1.0, t)!);
      }
      final distFromTrailing = (window.visibleCount - 1) - slot;
      if (hasTrailingMore && distFromTrailing < 1.5) {
        final t = (distFromTrailing / 1.5).clamp(0.0, 1.0);
        edgeScale = math.min(edgeScale, ui.lerpDouble(0.42, 1.0, t)!);
      }

      final diameter = baseDiameter * edgeScale;
      if (diameter <= 0.25) continue;

      final color = Color.lerp(inactiveColor, activeColor, activeWeight)!;
      paint.color = edgeScale < 1.0
          ? color.withValues(
              alpha: (color.a * ui.lerpDouble(0.65, 1.0, edgeScale)!).clamp(
                0.0,
                1.0,
              ),
            )
          : color;

      canvas.drawCircle(Offset(cx, cy), diameter / 2, paint);
    }
  }

  @override
  bool shouldRepaint(_PageControlDotsPainter old) =>
      old.window.count != window.count ||
      old.window.visibleCount != window.visibleCount ||
      old.window.scrollOffset != window.scrollOffset ||
      old.window.trackWidth != window.trackWidth ||
      old.fractionalPage != fractionalPage ||
      old.activeColor != activeColor ||
      old.inactiveColor != inactiveColor ||
      old.activeDiameter != activeDiameter ||
      old.inactiveDiameter != inactiveDiameter ||
      old.ltr != ltr;
}
