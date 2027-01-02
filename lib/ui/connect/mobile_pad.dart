part of 'mobile.dart';

const _directions = {
  'up': ('向上', Icons.keyboard_arrow_up, Alignment(0, -.9)),
  'left': ('向左', Icons.keyboard_arrow_left, Alignment(-.9, 0)),
  'right': ('向右', Icons.keyboard_arrow_right, Alignment(.9, 0)),
  'down': ('向下', Icons.keyboard_arrow_down, Alignment(0, .9)),
};

bool _inTouchpad(Rect rect, Offset point) =>
    RRect.fromRectAndRadius(rect, const Radius.circular(44)).contains(point);

extension _PadLayout on _Remote {
  Widget _padArea(bool classic, Widget child) => LayoutBuilder(
    builder: (context, bounds) {
      final rect = Offset.zero & bounds.biggest;
      final center = rect.center;
      String? zone(Offset point) {
        if (!classic) {
          return _inTouchpad(rect, point) ? 'touch' : null;
        }
        final delta = point - center;
        if (delta.distance > center.dx) return null;
        if (delta.distance <= center.dx * .38) return 'select';
        if (delta.dx.abs() > delta.dy.abs()) {
          return delta.dx < 0 ? 'left' : 'right';
        }
        return delta.dy < 0 ? 'up' : 'down';
      }

      return Listener(
        key: const ValueKey('connect-gesture-area'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          final start = zone(event.localPosition);
          padPointers[event.pointer] = start ?? '';
          if (start == null || padPointers.length > 1) cancelPad();
        },
        onPointerMove: (event) {
          final start = padPointers[event.pointer];
          if (start != null && zone(event.localPosition) != start) cancelPad();
        },
        onPointerUp: (event) => padPointers.remove(event.pointer),
        onPointerCancel: (event) => padPointers.remove(event.pointer),
        child: child,
      );
    },
  );

  Widget split(Widget a, Widget b, bool wide) => wide
      ? LayoutBuilder(
          builder: (context, bounds) {
            final gap = bounds.maxWidth < 510 ? 14.0 : 28.0;
            // Five transport controls need a little more width than the poster
            // or touchpad on phones with wide horizontal cutouts.
            final right = math.max(248.0, (bounds.maxWidth - gap) / 2);
            return Row(
              children: [
                Expanded(child: a),
                SizedBox(width: gap),
                SizedBox(width: right, child: b),
              ],
            );
          },
        )
      : Column(
          children: [
            a,
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: b,
            ),
          ],
        );
  Widget remote(bool wide, double height) {
    final classic = directional || MediaQuery.accessibleNavigationOf(context);
    final hasKeys = [
      'select',
      'longSelect',
      ..._directions.keys,
    ].any(keyEnabled);
    final compact = wide ? height < 320 : height < 490;
    final inline = !wide && height < 426 && p.isNotEmpty;
    final room = ((height - 420) / 110).clamp(0.0, 1.0);
    final diameter = 58 + room * 18;
    final above = wide && compact ? 0.0 : 10 + room * 9;
    final below = wide && compact ? 0.0 : 10 + room * 13;
    // Allow for the shortcuts and actual summary before sizing the pad.
    // A small change in insets must not consume the entire playback row.
    final thumb =
        (math.min(550, MediaQuery.sizeOf(context).width - 50) * 4 / 9 / 1.8)
            .clamp(78.0, 136.0);
    final summary = p.isEmpty
        ? 48.0
        : (height - 378).clamp(0.0, 48.0) +
              64 +
              (thumb - 64) * ((height - 426) / 64).clamp(0.0, 1.0);
    final size = wide
        ? (height - 8).clamp(120.0, 420.0)
        : (height - above - diameter - below - summary - 8).clamp(176.0, 608.0);
    // Preserve the hero's horizontal margins when a phone's bottom inset
    // leaves slightly less room for the pad. The directional pad stays round.
    final width = classic
        ? math.min(size, MediaQuery.sizeOf(context).width * .79)
        : math.min(608.0, size * (wide && compact ? 1.55 : 1.38));
    return split(
      Center(
        child: LayoutBuilder(
          builder: (context, bounds) => SizedBox(
            width: math.min(width, bounds.maxWidth),
            height: math.min(size, math.min(width, bounds.maxWidth)),
            child: _padArea(
              classic,
              Material(
                color: classic || dark || MediaQuery.highContrastOf(context)
                    ? surface
                    : Color.lerp(
                        surface,
                        dark ? Colors.black : Colors.white,
                        .45,
                      ),
                borderRadius: BorderRadius.circular(classic ? size / 2 : 44),
                child: AnimatedSwitcher(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 150),
                  layoutBuilder: (child, old) => child!,
                  child: !hasKeys
                      ? Center(child: Text(tr('电视暂不可操作')))
                      : classic
                      ? Stack(
                          alignment: Alignment.center,
                          children: [
                            for (final e in _directions.entries)
                              Positioned.fill(
                                child: ClipPath(
                                  clipper: _Wedge(e.key),
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: _Repeat(
                                      key: ValueKey((
                                        device,
                                        e.key,
                                        nav['revision'],
                                        editing,
                                      )),
                                      direction: e.key,
                                      onRepeat: keyEnabled(e.key)
                                          ? () => keyPress(e.key)
                                          : null,
                                      child: InkWell(
                                        excludeFromSemantics: true,
                                        onTap: keyEnabled(e.key)
                                            ? () => keyPress(e.key)
                                            : null,
                                        child: Align(
                                          alignment:
                                              e.value.$3 * (compact ? 1 : .84),
                                          child: Semantics(
                                            container: true,
                                            button: true,
                                            enabled: keyEnabled(e.key),
                                            label: tr(e.value.$1),
                                            onTap: keyEnabled(e.key)
                                                ? () => keyPress(e.key)
                                                : null,
                                            child: Icon(
                                              e.value.$2,
                                              size: compact ? 40 : 48,
                                              color: keyEnabled(e.key)
                                                  ? ink
                                                  : Theme.of(context)
                                                        .disabledColor,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            FractionallySizedBox(
                              widthFactor: .38,
                              heightFactor: .38,
                              child: Material(
                                color: dark
                                    ? Theme.of(context)
                                          .colorScheme
                                          .surfaceContainerHighest
                                    : Colors.white,
                                shape: CircleBorder(
                                  side:
                                      dark || MediaQuery.highContrastOf(context)
                                      ? BorderSide(
                                          color: ink.withValues(
                                            alpha:
                                                MediaQuery.highContrastOf(
                                                  context,
                                                )
                                                ? .68
                                                : .47,
                                          ),
                                          width: 1.3,
                                        )
                                      : BorderSide.none,
                                ),
                                elevation: 5,
                                shadowColor: Colors.black38,
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: keyEnabled('select')
                                      ? () => keyPress('select')
                                      : null,
                                  onLongPress: keyEnabled('longSelect')
                                      ? () => keyPress('longSelect')
                                      : null,
                                  child: Center(
                                    child: Padding(
                                      padding: const EdgeInsets.all(6),
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          tr('确认'),
                                          style: TextStyle(
                                            color: keyEnabled('select')
                                                ? ink
                                                : muted,
                                            fontSize: 20,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        )
                      : _Touch(
                          key: ValueKey((device, nav['revision'], editing)),
                          send: keyPress,
                          sensitivity: sensitivity,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
      Column(
        children: [
          SizedBox(height: above),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              for (final e in [
                ('back', '返回', Icons.undo),
                ('home', '首页', Icons.home_outlined),
                ('play', '播放 / 暂停', Icons.play_arrow_outlined),
              ])
                Material(
                  shape: const CircleBorder(),
                  color: dark ? surface : Colors.white,
                  elevation: 6,
                  shadowColor: Colors.black26,
                  child: SizedBox.square(
                    dimension: diameter,
                    child: button(
                      e.$2,
                      e.$1 == 'play' && p['playing'] == true
                          ? Icons.pause
                          : e.$3,
                      e.$1 == 'play'
                          ? can('setPlaying')
                                ? toggle
                                : null
                          : keyEnabled(e.$1)
                          ? () => keyPress(e.$1)
                          : null,
                      size: 28 + room * 4,
                    ),
                  ),
                ),
            ],
          ),
          SizedBox(height: below),
          if (inline)
            Row(
              children: [
                Expanded(child: preview(compact: true)),
                button(_more, Icons.more_horiz, () => open(_more)),
              ],
            )
          else if (p.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    style: TextButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: () => select(1),
                    child: Text(
                      tr('正在播放'),
                      style: Theme.of(context).textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                button(_more, Icons.more_horiz, () => open(_more)),
                button('正在播放', Icons.chevron_right, () => select(1)),
              ],
            ),
            if (!compact || height >= 165) preview(compact: compact),
          ] else
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (keyEnabled('search'))
                  button('搜索', Icons.search, () => keyPress('search')),
                button(_more, Icons.more_horiz, () => open(_more)),
              ],
            ),
        ],
      ),
      wide,
    );
  }

  Widget preview({bool compact = false}) => InkWell(
    onTap: () => select(1),
    child: Row(
      children: [
        Flexible(
          flex: compact ? 2 : 4,
          child: AspectRatio(
            aspectRatio: 1.8,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: cover(),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 5,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p['title'] ?? '',
                maxLines: compact ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: compact ? 14 : 16,
                ),
              ),
              Text(
                '${_clockText(position)} / ${_clockText(duration)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: duration > 0 ? (position / duration).clamp(0, 1) : 0,
                color: ink,
                backgroundColor: surface,
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Wedge extends CustomClipper<Path> {
  const _Wedge(this.direction);
  final String direction;
  @override
  Path getClip(Size size) {
    final center = size.center(Offset.zero);
    final start = switch (direction) {
      'right' => -.25,
      'down' => .25,
      'left' => .75,
      _ => 1.25,
    };
    return Path()
      ..moveTo(center.dx, center.dy)
      ..arcTo(Offset.zero & size, start * math.pi, math.pi / 2, false)
      ..close();
  }

  @override
  bool shouldReclip(_Wedge old) => old.direction != direction;
}

class _Repeat extends StatefulWidget {
  final String direction;
  const _Repeat({
    super.key,
    required this.direction,
    required this.child,
    required this.onRepeat,
  });
  final Widget child;
  final VoidCallback? onRepeat;
  @override
  State<_Repeat> createState() => _RepeatState();
}

class _RepeatState extends State<_Repeat> {
  Timer? timer;
  void stop() => timer?.cancel();
  @override
  void dispose() {
    stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerMove: (e) {
      if (!_Wedge(widget.direction)
          .getClip(context.size!)
          .contains(e.localPosition)) {
        stop();
      }
    },
    onPointerCancel: (_) => stop(),
    onPointerUp: (_) => stop(),
    child: GestureDetector(
      excludeFromSemantics: true,
      onLongPress: widget.onRepeat == null
          ? null
          : () {
              widget.onRepeat?.call();
              timer = Timer.periodic(
                const Duration(milliseconds: 140),
                (_) => widget.onRepeat?.call(),
              );
            },
      onLongPressEnd: (_) => stop(),
      onLongPressCancel: stop,
      child: widget.child,
    ),
  );
}

class _Touch extends StatefulWidget {
  const _Touch({super.key, required this.send, required this.sensitivity});
  final ValueChanged<String> send;
  final double sensitivity;
  @override
  State<_Touch> createState() => _TouchState();
}

class _TouchState extends State<_Touch> {
  Timer? timer;
  Offset delta = Offset.zero;
  String? direction;
  int remaining = 0;
  bool held = false;
  Offset origin = Offset.zero;
  Offset? touch;
  void stop() {
    timer?.cancel();
    direction = null;
    remaining = 0;
    delta = Offset.zero;
    held = false;
    origin = Offset.zero;
  }

  void tick() {
    if (direction == null || remaining == 0 && !held) {
      timer?.cancel();
      return;
    }
    widget.send(direction!);
    if (remaining > 0) remaining--;
  }

  void move(Offset step) {
    delta += step;
    final threshold = 32 / widget.sensitivity;
    final horizontal = delta.dx.abs() > delta.dy.abs();
    final amount = horizontal ? delta.dx : delta.dy;
    if (amount.abs() < threshold) return;
    final key = horizontal
        ? (amount < 0 ? 'left' : 'right')
        : (amount < 0 ? 'up' : 'down');
    if (key != direction) remaining = 0;
    direction = key;
    remaining = math.min(4, remaining + (amount.abs() / threshold).floor());
    delta = horizontal
        ? Offset(amount.remainder(threshold), 0)
        : Offset(0, amount.remainder(threshold));
    if (timer?.isActive != true) {
      tick();
      timer = Timer.periodic(const Duration(milliseconds: 112), (_) => tick());
    }
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapDown: (_) => stop(),
    onTap: () => widget.send('select'),
    onLongPressStart: (_) {
      held = true;
    },
    onLongPressMoveUpdate: (d) {
      // A raw boundary crossing and this recognizer can see the same move
      // before Flutter dispatches cancelPointer. The hold is already over.
      if (!held || !_inTouchpad(Offset.zero & context.size!, d.localPosition)) {
        stop();
        return;
      }
      move(d.offsetFromOrigin - origin);
      origin = d.offsetFromOrigin;
    },
    onLongPressEnd: (_) {
      if (held && direction == null) widget.send('longSelect');
      stop();
    },
    onLongPressCancel: () {
      if (held) stop();
    },
    dragStartBehavior: DragStartBehavior.down,
    onVerticalDragStart: (_) => stop(),
    onVerticalDragUpdate: (d) => move(d.delta),
    onHorizontalDragStart: (_) => stop(),
    onHorizontalDragUpdate: (d) => move(d.delta),
    child: Listener(
      onPointerDown: (e) => setState(() => touch = e.localPosition),
      onPointerMove: (e) {
        if (!_inTouchpad(Offset.zero & context.size!, e.localPosition)) {
          stop();
          setState(() => touch = null);
          return;
        }
        setState(() => touch = e.localPosition);
      },
      onPointerUp: (_) => setState(() => touch = null),
      onPointerCancel: (_) {
        stop();
        setState(() => touch = null);
      },
      child: Semantics(
        label: context.tr('滑动移动，轻点确认，长按后滑动可连续移动'),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(44),
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: CustomPaint(
                  painter: _Dots(Theme.of(context).colorScheme.onSurface),
                ),
              ),
              for (final e in _directions.values)
                Align(
                  alignment: e.$3 * .92,
                  child: Icon(
                    e.$2,
                    size: 30,
                    color: Theme.of(context).colorScheme.onSurface
                        .withValues(alpha: .62),
                  ),
                ),
              if (touch case final point?)
                Positioned(
                  left: point.dx - 26,
                  top: point.dy - 26,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Theme.of(context).colorScheme.onSurface
                          .withValues(alpha: .08),
                    ),
                    child: const SizedBox.square(dimension: 52),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Dots extends CustomPainter {
  const _Dots(this.ink);
  final Color ink;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = ink.withValues(alpha: .14);
    final center = size.center(Offset.zero);
    for (double x = 0; x < center.dx; x += 14) {
      for (double y = 0; y < center.dy; y += 14) {
        for (final sx in x == 0 ? [1] : [-1, 1]) {
          for (final sy in y == 0 ? [1] : [-1, 1]) {
            canvas.drawCircle(center + Offset(x * sx, y * sy), 1, paint);
          }
        }
      }
    }
    canvas.drawCircle(center, 5, paint..color = ink.withValues(alpha: .72));
  }

  @override
  bool shouldRepaint(_Dots old) => old.ink != ink;
}
