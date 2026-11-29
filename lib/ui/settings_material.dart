import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// All settings groups share one stationary backdrop so that the pale bands
/// remain continuous through the rows and the floating tab bar during scroll.
class SettingsBackdrop extends StatelessWidget {
  const SettingsBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) {
      return ColoredBox(color: Theme.of(context).colorScheme.surface);
    }
    return RepaintBoundary(
      child: CustomPaint(painter: _SettingsLight(isDark(context))),
    );
  }
}

class _SettingsLight extends CustomPainter {
  final bool dark;
  const _SettingsLight(this.dark);

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final wash = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: dark
          ? const [Color(0xff111c30), Color(0xff192a41), Color(0xff0e2038)]
          : const [Color(0xfff0f3fc), Color(0xfff9fbff), Color(0xffe9f1fc)],
    );
    canvas.drawRect(bounds, Paint()..shader = wash.createShader(bounds));
    final light = dark ? const Color(0xff466287) : const Color(0xffcddff5);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(.9, -.35),
          radius: .94,
          colors: [light.withValues(alpha: .26), light.withValues(alpha: 0)],
        ).createShader(bounds),
    );

    final w = size.width, h = size.height;
    // Keep the crests near the bottom edge, including on tablets in landscape.
    final depth = (h * .17).clamp(58.0, 150.0);
    final rear = Path()
      ..moveTo(0, h - depth * .76)
      ..cubicTo(
        w * .4,
        h + depth * .06,
        w * .66,
        h - depth * 1.25,
        w,
        h - depth * .95,
      )
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    final front = Path()
      ..moveTo(0, h + 1)
      ..cubicTo(
        w * .47,
        h - depth * .08,
        w * .76,
        h - depth * .75,
        w,
        h - depth * .92,
      )
      ..lineTo(w, h)
      ..close();
    final band = Rect.fromLTWH(0, h - depth, w, depth);
    for (final (path, tint) in [
      (rear, dark ? const Color(0xff29425d) : const Color(0xffdfedfb)),
      (front, dark ? const Color(0xff355577) : const Color(0xffc4dff9)),
    ]) {
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [
              tint,
              Color.lerp(
                tint,
                dark ? const Color(0xff182c46) : const Color(0xfff9fcff),
                .78,
              )!,
            ],
          ).createShader(band),
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: dark ? .09 : .68),
      );
    }
  }

  @override
  bool shouldRepaint(_SettingsLight old) => dark != old.dark;
}

/// A single softly lit sheet for related rows; hairlines stay inside the sheet.
class SettingsGroup extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsetsGeometry padding;
  final bool divided;
  const SettingsGroup({
    super.key,
    required this.children,
    this.divided = false,
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final contrast = MediaQuery.highContrastOf(context);
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(22),
    );
    final edge = Colors.white.withValues(alpha: dark ? .19 : .91);
    final shade = dark ? const Color(0xff101c2b) : const Color(0xff6887b1);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: contrast
            ? null
            : [
                BoxShadow(
                  color: shade.withValues(alpha: dark ? .23 : .10),
                  blurRadius: 18,
                  offset: const Offset(0, 7),
                ),
              ],
      ),
      child: Material(
        type: MaterialType.transparency,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: ShapeDecoration(
            shape: shape.copyWith(
              side: BorderSide(
                color: contrast ? Theme.of(context).colorScheme.outline : edge,
                width: 1,
              ),
            ),
            color: contrast ? Theme.of(context).colorScheme.surface : null,
            gradient: contrast
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: dark
                        ? const [
                            Color(0xe62b3d55),
                            Color(0xb3223247),
                            Color(0xc52d4158),
                          ]
                        : const [
                            Color(0xe8ffffff),
                            Color(0xb4f3f7ff),
                            Color(0xcde9f0fa),
                            Color(0xe0fbfdff),
                          ],
                  ),
          ),
          child: Padding(
            padding: padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (divided && i > 0)
                    Divider(
                      height: 1,
                      thickness: .65,
                      indent: 18,
                      endIndent: 18,
                      color: Theme.of(context).colorScheme.onSurface
                          .withValues(alpha: contrast ? .44 : .15),
                    ),
                  children[i],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
