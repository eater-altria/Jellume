import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:jellume/ui/artwork_image.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/theme.dart';

void main() {
  testWidgets('the first return frame keeps the poster even after eviction', (
    tester,
  ) async {
    const poster = 'https://fixture.invalid/poster';
    const replacement = 'https://fixture.invalid/other';
    final url = ValueNotifier(poster);
    final cache = PaintingBinding.instance.imageCache;
    final size = (80 * tester.view.devicePixelRatio).ceil();
    Future<ArtworkImageKey> keyFor(String address) => ArtworkImage(
      CachedArtworkImage(address),
      width: size,
      height: size,
      fit: BoxFit.cover,
    ).obtainKey(ImageConfiguration.empty);
    final posterKey = await keyFor(poster);
    final otherKey = await keyFor(replacement);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
    final picture = recorder.endRecording();
    final pixels = picture.toImageSync(80, 80);
    picture.dispose();
    addTearDown(() {
      cache.evict(otherKey);
      cache.evict(posterKey);
      pixels.dispose();
      url.dispose();
    });
    cache.putIfAbsent(
      posterKey,
      () => OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: pixels.clone())),
      ),
    );
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: createAppTheme(Colors.blue, Brightness.light),
        home: Center(
          child: SizedBox.square(
            dimension: 80,
            child: ValueListenableBuilder(
              valueListenable: url,
              builder: (_, address, _) =>
                  Artwork(url: address, fallback: const Text('loading poster')),
            ),
          ),
        ),
      ),
    );
    final raw = find.descendant(
      of: find.byType(Artwork),
      matching: find.byType(RawImage),
    );
    expect(tester.widget<RawImage>(raw).image!.isCloneOf(pixels), isTrue);

    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('details')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Detail artwork displaced the poster. Hold the replacement decode until
    // after pop so a fast cache cannot hide a placeholder in the return frame.
    cache.evict(posterKey);
    final delayed = Completer<ImageInfo>();
    cache.putIfAbsent(
      posterKey,
      () => OneFrameImageStreamCompleter(delayed.future),
    );
    navigator.currentState!.pop();
    for (var frame = 0; frame < 25; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('loading poster'), findsNothing);
      expect(tester.widget<RawImage>(raw).image!.isCloneOf(pixels), isTrue);
    }

    // A new item occupying the same card must start with its own placeholder.
    final other = Completer<ImageInfo>();
    cache.putIfAbsent(
      otherKey,
      () => OneFrameImageStreamCompleter(other.future),
    );
    url.value = replacement;
    await tester.pump();
    expect(find.text('loading poster'), findsOneWidget);
    expect(raw, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
