import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/ui/components.dart';

void main() {
  testWidgets('glass reuses filters without freezing its backdrop', (
    tester,
  ) async {
    final capture = GlobalKey();
    Future<void> scene({
      Color background = Colors.blue,
      bool dark = false,
      bool highContrast = false,
      bool prominent = false,
      GlassEffect effect = GlassEffect.full,
      double radius = 28,
      double pixelRatio = 1,
      Key? glassKey,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              highContrast: highContrast,
              devicePixelRatio: pixelRatio,
            ),
            child: Center(
              child: RepaintBoundary(
                key: capture,
                child: SizedBox(
                  width: 240,
                  height: 180,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: background),
                      Center(
                        child: Glass(
                          key: glassKey,
                          dark: dark,
                          prominent: prominent,
                          effect: effect,
                          radius: radius,
                          child: const SizedBox(width: 140, height: 80),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<List<int>> pixels() => tester
        .runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          image.dispose();
          return bytes!.buffer.asUint8List().toList();
        })
        .then((value) => value!);

    BackdropFilter backdrop() => tester.widget(find.byType(BackdropFilter));
    await scene();
    final normal = backdrop().filter;
    final blue = await pixels();
    await scene(background: Colors.red);
    expect(backdrop().filter, same(normal));
    // Reusing a filter must still sample the new background on every frame.
    expect(listEquals(await pixels(), blue), isFalse);
    await scene(dark: true);
    expect(backdrop().filter, same(normal));
    await scene(highContrast: true);
    expect(backdrop().enabled, isFalse);
    await scene(prominent: true);
    expect(backdrop().enabled, isTrue);
    expect(backdrop().filter, isNot(same(normal)));
    final prominent = backdrop().filter;
    await scene(prominent: true, dark: true);
    expect(backdrop().filter, same(prominent));
    await scene(prominent: true, radius: 34);
    if (Glass.program != null && ui.ImageFilter.isShaderFilterSupported) {
      expect(backdrop().filter, isNot(same(prominent)));
      final resized = backdrop().filter;
      await scene(prominent: true, radius: 34, pixelRatio: 2);
      expect(backdrop().filter, isNot(same(resized)));
      final refraction = await pixels();
      await scene(
        prominent: true,
        radius: 34,
        pixelRatio: 2,
        background: Colors.red,
      );
      expect(listEquals(await pixels(), refraction), isFalse);
      await scene(prominent: true, radius: 34, pixelRatio: 2);
      final updated = await pixels();
      await scene(
        prominent: true,
        radius: 34,
        pixelRatio: 2,
        highContrast: true,
      );
      expect(backdrop().enabled, isFalse);
      await scene(prominent: true, radius: 34, pixelRatio: 2);
      expect(listEquals(await pixels(), updated), isTrue);
      // Updating cached uniforms must render exactly like a fresh shader with
      // the same parameters, including after accessibility mode changes.
      await scene(
        prominent: true,
        radius: 34,
        pixelRatio: 2,
        glassKey: const ValueKey('fresh-shader'),
      );
      expect(listEquals(await pixels(), updated), isTrue);
    }
    // Switching the shell tabs must restore the original live filter. Soft
    // glass bypasses refraction even when a native shader is available.
    await scene(prominent: true);
    final fullFilter = backdrop().filter;
    final fullPixels = await pixels();
    await scene(prominent: true, effect: GlassEffect.soft);
    final softFilter = backdrop().filter;
    expect(softFilter, isNot(same(fullFilter)));
    final softPixels = await pixels();
    await scene(effect: GlassEffect.soft);
    expect(backdrop().filter, same(softFilter));
    await scene(
      prominent: true,
      effect: GlassEffect.soft,
      background: Colors.red,
    );
    expect(listEquals(await pixels(), softPixels), isFalse);
    await scene(effect: GlassEffect.surface);
    expect(backdrop().enabled, isFalse);
    final surfacePixels = await pixels();
    await scene(effect: GlassEffect.surface, background: Colors.red);
    expect(listEquals(await pixels(), surfacePixels), isFalse);
    await scene(effect: GlassEffect.soft, highContrast: true);
    expect(backdrop().enabled, isFalse);
    await scene(prominent: true);
    expect(backdrop().filter, same(fullFilter));
    expect(backdrop().enabled, isTrue);
    expect(listEquals(await pixels(), fullPixels), isTrue);
    expect(tester.takeException(), isNull);
  });
}
