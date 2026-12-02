import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/media_artwork_frame.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

void main() {
  testWidgets(
    'accented controls stay legible over extreme artwork and video frames',
    (tester) async {
      const key = ValueKey('playback action');
      final videoFrame = GlobalKey();
      void expectContrast(Color foreground, Color background, String reason) {
        final surface = background.computeLuminance() + .05;
        final ink = foreground.computeLuminance() + .05;
        expect(
          ink > surface ? ink / surface : surface / ink,
          greaterThanOrEqualTo(4.5),
          reason: reason,
        );
      }

      for (final preset in accentPresets) {
        await tester.pumpWidget(
          MaterialApp(
            theme: createAppTheme(Color(preset), Brightness.light),
            home: Column(
              children: [
                const ArtworkControlGlass(
                  child: SizedBox.square(dimension: 48),
                ),
                RepaintBoundary(
                  key: videoFrame,
                  child: ColoredBox(
                    color: Colors.white,
                    child: SizedBox(
                      width: 96,
                      height: 64,
                      child: PlaybackGlass.controls(
                        radius: 24,
                        child: IconButton(
                          onPressed: () {},
                          // Read the control's ink from its theme and sample the
                          // painted surface where that ink would appear.
                          icon: const Opacity(
                            opacity: 0,
                            child: Icon(Icons.play_arrow, key: key),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        final poster = find.byType(ArtworkControlGlass);
        final decoration = tester
            .widgetList<DecoratedBox>(
              find.descendant(of: poster, matching: find.byType(DecoratedBox)),
            )
            .map((box) => box.decoration)
            .whereType<BoxDecoration>()
            .singleWhere((box) => box.gradient != null);
        final accent = preset.toRadixString(16);
        for (final stop in decoration.gradient!.colors) {
          expectContrast(
            ArtworkControlGlass.foreground(tester.element(poster)),
            Color.alphaBlend(stop, Colors.black),
            'accent $accent over black artwork',
          );
        }
        final playbackInk = IconTheme.of(
          tester.element(find.byKey(key)),
        ).color!;
        final frame =
            videoFrame.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final surfaces = (await tester.runAsync(() async {
          final image = await frame.toImage();
          try {
            final pixels = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            return [(40, 24), (56, 24), (48, 32), (40, 40), (56, 40)].map((point) {
              final (x, y) = point;
              final offset = (y * image.width + x) * 4;
              return Color.fromRGBO(
                pixels.getUint8(offset),
                pixels.getUint8(offset + 1),
                pixels.getUint8(offset + 2),
                1,
              );
            }).toList();
          } finally {
            image.dispose();
          }
        }))!;
        for (final surface in surfaces) {
          expectContrast(playbackInk, surface, 'accent $accent over white video');
        }
      }
    },
  );

  testWidgets(
    'media card refracts the artwork rim and leaves its centre clear',
    (tester) async {
      final capture = GlobalKey();
      bool usesCardRefraction() => Glass.shadersReady &&
          ui.ImageFilter.isShaderFilterSupported &&
          Theme.of(tester.element(find.byType(MediaArtworkFrame))).platform != TargetPlatform.android;
      Future<Uint8List> scene({required bool contrast}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(highContrast: contrast, devicePixelRatio: 1),
              child: Center(
                child: RepaintBoundary(
                  key: capture,
                  child: const SizedBox(
                    width: 150,
                    height: 100,
                    child: MediaArtworkFrame(
                      radius: 18,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColoredBox(color: Colors.cyan),
                          Positioned(
                            left: 6,
                            width: 3,
                            top: 0,
                            bottom: 0,
                            child: ColoredBox(color: Colors.orange),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BackdropFilter), findsNothing);
        final refraction = !contrast && usesCardRefraction();
        expect(
          find.byType(ImageFiltered),
          refraction ? findsOneWidget : findsNothing,
        );
        return (await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          image.dispose();
          return data.buffer.asUint8List();
        }))!;
      }

      final glass = await scene(contrast: false);
      final solid = await scene(contrast: true);
      // Read halfway down the artwork, beyond the painted rim.
      Uint8List pixel(Uint8List image, int x) {
        final offset = 4 * (35 * 150 + x);
        return image.sublist(offset, offset + 4);
      }

      expect(pixel(glass, 75), orderedEquals(pixel(solid, 75)));
      if (usesCardRefraction()) {
        expect(pixel(glass, 4), isNot(orderedEquals(pixel(solid, 4))));
      } else {
        expect(pixel(glass, 4), orderedEquals(pixel(solid, 4)));
      }
    },
  );

  testWidgets('Android scrolling glass avoids repeated backdrop reads', (
    tester,
  ) async {
    Future<void> scene(GlassEffect effect) => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Center(
          child: Glass(
            effect: effect,
            prominent: true,
            child: Glass(effect: effect, child: const Text('Media')),
          ),
        ),
      ),
    );
    await scene(GlassEffect.scrolling);
    expect(find.byType(liquid.GlassContainer), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
    await scene(GlassEffect.scrollOverlay);
    final panel = tester.widget<liquid.GlassContainer>(
      find.byType(liquid.GlassContainer),
    );
    expect(panel.quality, liquid.GlassQuality.minimal);
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets(
    'glass samples its live backdrop and respects contrast and tier changes',
    (tester) async {
      final capture = GlobalKey();
      Future<void> scene({
        Color backdrop = Colors.blue,
        Color accent = Colors.white,
        bool contrast = false,
        bool dark = false,
        bool prominent = false,
        double radius = 22,
        GlassEffect effect = GlassEffect.full,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: createAppTheme(accent, Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(highContrast: contrast),
              child: Center(
                child: RepaintBoundary(
                  key: capture,
                  child: SizedBox(
                    width: 240,
                    height: 140,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(color: backdrop),
                        const Align(
                          alignment: Alignment.center,
                          child: SizedBox(
                            width: 10,
                            height: 130,
                            child: ColoredBox(color: Colors.amber),
                          ),
                        ),
                        Center(
                          child: Glass(
                            radius: radius,
                            padding: EdgeInsets.zero,
                            effect: effect,
                            dark: dark,
                            prominent: prominent,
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
        await tester.pumpAndSettle();
      }

      // Inspect only the panel's interior. Pixels outside it would change even
      // if the compositor froze the panel or made it completely opaque.
      Future<Uint8List> pixels() async => (await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        image.dispose();
        final bytes = data.buffer.asUint8List();
        return Uint8List.fromList([
          for (var y = 50; y < 90; y++)
            ...bytes.sublist((y * 240 + 65) * 4, (y * 240 + 175) * 4),
        ]);
      }))!;

      await scene(prominent: true);
      final panel = tester.widget<liquid.GlassContainer>(
        find.byType(liquid.GlassContainer),
      );
      expect(
        panel.quality,
        Glass.shadersReady && ui.ImageFilter.isShaderFilterSupported
            ? liquid.GlassQuality.premium
            : Glass.shadersReady
            ? liquid.GlassQuality.standard
            : liquid.GlassQuality.minimal,
      );
      final original = await pixels();
      await scene(prominent: true, backdrop: Colors.red);
      expect(listEquals(original, await pixels()), isFalse);

      await scene(prominent: true, contrast: true, dark: true);
      expect(find.byType(liquid.GlassContainer), findsNothing);
      final solid = await pixels();
      await scene(contrast: true, dark: true, backdrop: Colors.red);
      expect(listEquals(solid, await pixels()), isTrue);

      await scene(effect: GlassEffect.soft, radius: 30);
      final soft = tester.widget<liquid.GlassContainer>(
        find.byType(liquid.GlassContainer),
      );
      expect(
        soft.quality,
        Glass.shadersReady &&
                Theme.of(tester.element(find.byType(Glass))).platform !=
                    TargetPlatform.android
            ? liquid.GlassQuality.standard
            : liquid.GlassQuality.minimal,
      );
      expect(
        soft.shape,
        const liquid.LiquidRoundedSuperellipse(borderRadius: 30),
      );
      final softBlue = await pixels();
      await scene(effect: GlassEffect.soft, radius: 30, backdrop: Colors.red);
      expect(listEquals(softBlue, await pixels()), isFalse);

      await scene(effect: GlassEffect.navigation, dark: true);
      final navigation = tester.widget<liquid.GlassContainer>(
        find.byType(liquid.GlassContainer),
      );
      expect(navigation.quality, Glass.navigationQuality);
      expect(navigation.settings!.blur, lessThan(soft.settings!.blur));
      final navigationBlue = await pixels();
      await scene(
        effect: GlassEffect.navigation,
        dark: true,
        backdrop: Colors.red,
      );
      expect(listEquals(navigationBlue, await pixels()), isFalse);
      await scene(effect: GlassEffect.navigation, dark: true, contrast: true);
      expect(find.byType(liquid.GlassContainer), findsNothing);
      expect(listEquals(solid, await pixels()), isTrue);

      for (final highContrast in [false, true]) {
        await scene(effect: GlassEffect.navigation, contrast: highContrast);
        final neutral = await pixels();
        await scene(
          effect: GlassEffect.navigation,
          contrast: highContrast,
          accent: const Color(0xffbf5af2),
        );
        expect(listEquals(neutral, await pixels()), isFalse);
      }

      for (final modal in [false, true]) {
        await scene(effect: GlassEffect.panel, prominent: modal);
        final blue = await pixels();
        await scene(effect: GlassEffect.panel, prominent: modal, backdrop: Colors.red);
        expect(listEquals(blue, await pixels()), isFalse);
      }
      await scene(effect: GlassEffect.panel, dark: true, contrast: true);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(listEquals(solid, await pixels()), isTrue);

      await scene(effect: GlassEffect.surface);
      expect(find.byType(BackdropFilter), findsNothing);
      final surface = await pixels();
      await scene(effect: GlassEffect.surface, backdrop: Colors.red);
      expect(listEquals(surface, await pixels()), isFalse);
      await scene(prominent: true);
      expect(listEquals(original, await pixels()), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
