import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/ui/components.dart';

import '../test/glass_rendering_test.dart' as regression;

Future<void> main() async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  await Glass.initialize();
  if (!Glass.shadersReady) {
    throw StateError('Native glass shaders failed to initialize');
  }
  // Run the same pixel and lifecycle checks on the native rendering backend,
  // including refraction (unavailable in the host widget-test backend).
  regression.main();

  testWidgets('changing capture, tint and shape restores the live material', (
    tester,
  ) async {
    final boundaryKey = GlobalKey();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.cyan, BlendMode.src);
    final picture = recorder.endRecording();
    final capture = picture.toImageSync(160, 80);
    picture.dispose();
    addTearDown(capture.dispose);

    Future<List<int>> draw({
      required bool captured,
      required bool dark,
      required double radius,
      Key? layerKey,
    }) async {
      final settings = Glass.navigationSettings(dark: dark);
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: Colors.amber,
                child: liquid.LiquidGlassLayer(
                  key: layerKey,
                  settings: settings,
                  captureImage: captured ? capture : null,
                  child: liquid.AdaptiveGlass(
                    quality: liquid.GlassQuality.premium,
                    useOwnLayer: false,
                    settings: settings,
                    shape: liquid.LiquidRoundedSuperellipse(
                      borderRadius: radius,
                    ),
                    child: const SizedBox(width: 160, height: 80),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(
          pixelRatio: tester.view.devicePixelRatio,
        );
        try {
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return bytes.buffer.asUint8List(
            bytes.offsetInBytes,
            bytes.lengthInBytes,
          );
        } finally {
          image.dispose();
        }
      }))!;
    }

    final live = await draw(captured: false, dark: false, radius: 26);
    final frozen = await draw(captured: true, dark: false, radius: 26);
    expect(frozen, isNot(orderedEquals(live)));
    final changed = await draw(captured: true, dark: true, radius: 10);
    expect(changed, isNot(orderedEquals(frozen)));
    expect(
      await draw(captured: false, dark: false, radius: 26),
      orderedEquals(live),
    );
    expect(
      await draw(captured: true, dark: true, radius: 10, layerKey: UniqueKey()),
      orderedEquals(changed),
    );
  }, skip: !ui.ImageFilter.isShaderFilterSupported);

  testWidgets(
    'small frost switches passes as its shared and live inputs change',
    (tester) async {
      final primary = LayerLink();
      final boundary = GlobalKey();
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.lime, BlendMode.src);
      final picture = recorder.endRecording();
      final captured = picture.toImageSync(200, 64);
      picture.dispose();
      addTearDown(captured.dispose);

      int backdropPasses(Layer layer) {
        var count = layer is BackdropFilterLayer ? 1 : 0;
        if (layer is ContainerLayer) {
          for (
            Layer? child = layer.firstChild;
            child != null;
            child = child.nextSibling
          ) {
            count += backdropPasses(child);
          }
        }
        return count;
      }

      Future<List<int>> draw({
        bool sibling = false,
        bool capture = false,
        bool passthrough = false,
        Color background = Colors.red,
      }) async {
        // Keep the physical ghost radius in range across device pixel ratios.
        final settings = Glass.navigationSettings(dark: false).copyWith(
          blur: 3.6 / tester.view.devicePixelRatio,
          platformViewMode: passthrough
              ? liquid.PlatformViewGlassMode.passthrough
              : liquid.PlatformViewGlassMode.fallbackColor,
        );
        Widget lens({ui.Image? image}) => liquid.LiquidGlassLayer(
          settings: settings,
          captureImage: image,
          child: liquid.AdaptiveGlass(
            quality: liquid.GlassQuality.premium,
            useOwnLayer: false,
            settings: settings,
            shape: const liquid.LiquidRoundedSuperellipse(borderRadius: 20),
            child: const SizedBox(width: 92, height: 60),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundary,
                child: ColoredBox(
                  color: background,
                  child: liquid.GlassBackdropGroup(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CompositedTransformTarget(
                          link: primary,
                          child: lens(image: capture ? captured : null),
                        ),
                        if (sibling) ...[const SizedBox(width: 12), lens()],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        // Group membership changes request a repaint of the existing lens from
        // a post-frame callback; settle that frame before counting its passes.
        await tester.pump();
        await tester.pumpAndSettle();
        final root =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        return (await tester.runAsync(() async {
          final image = await root.toImage();
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final offset = data.offsetInBytes + (30 * image.width + 46) * 4;
            return data.buffer.asUint8List(offset, 4).toList();
          } finally {
            image.dispose();
          }
        }))!;
      }

      final live = await draw();
      expect(backdropPasses(primary.leader!), 1);
      expect(await draw(background: Colors.blue), isNot(orderedEquals(live)));
      await draw(sibling: true);
      expect(backdropPasses(primary.leader!), greaterThan(1));
      expect(await draw(), orderedEquals(live));
      expect(backdropPasses(primary.leader!), 1);

      await draw(passthrough: true);
      expect(backdropPasses(primary.leader!), greaterThan(1));
      final frozen = await draw(capture: true);
      expect(frozen, isNot(orderedEquals(live)));
      expect(
        await draw(capture: true, background: Colors.blue),
        orderedEquals(frozen),
      );
      expect(await draw(), orderedEquals(live));
      expect(backdropPasses(primary.leader!), 1);
    },
    skip: !ui.ImageFilter.isShaderFilterSupported,
  );
}
