import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/artwork_image.dart';
import 'package:jellume/ui/components.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart' show fixtureServer;

class _Frames extends ImageStreamCompleter {
  void emit(ui.Image image) => setImage(ImageInfo(image: image.clone()));
}

void main() {
  testWidgets(
    'ambient artwork snapshots the loaded frame and follows changes',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      final cache = PaintingBinding.instance.imageCache;
      final keys = <ArtworkImageKey>[];
      const first = 'https://fixture.invalid/ambient-a';
      const other = 'https://fixture.invalid/ambient-b';
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
      final picture = recorder.endRecording();
      final a = picture.toImageSync(16, 16);
      final b = picture.toImageSync(32, 32);
      picture.dispose();
      addTearDown(() {
        for (final key in keys) {
          cache.evict(key);
        }
        a.dispose();
        b.dispose();
        app.dispose();
      });

      _Frames prepare(String url, double extent, double dpr) {
        final key = ArtworkImageKey(
          CachedArtworkImage(
            url,
            account: app.active == null
                ? ''
                : app.api(app.active!).artworkAccount,
          ).identity,
          (extent * dpr).ceil(),
          (extent * dpr).ceil(),
          BoxFit.cover,
        );
        final frames = _Frames();
        cache.putIfAbsent(key, () => frames);
        keys.add(key);
        return frames;
      }

      Future<void> show(
        String url, {
        double extent = 80,
        double dpr = 1,
        bool invert = false,
      }) => tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(devicePixelRatio: dpr, invertColors: invert),
                child: Center(
                  child: SizedBox.square(
                    dimension: extent,
                    child: Ambient.detail(
                      image: url,
                      child: const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final ambient = find.byType(Artwork);
      final snapshot = find.descendant(
        of: ambient,
        matching: find.byType(SnapshotWidget),
      );
      final raw = find.descendant(of: ambient, matching: find.byType(RawImage));
      bool displays(ui.Image image) =>
          tester.widget<RawImage>(raw).image!.isCloneOf(image);

      final animated = prepare(first, 80, 1);
      await show(first);
      expect(snapshot, findsNothing);
      expect(raw, findsNothing);
      animated.emit(a);
      await tester.pump();
      expect(snapshot, findsOneWidget);
      expect(displays(a), isTrue);
      animated.emit(b);
      await tester.pump();
      expect(snapshot, findsNothing);
      expect(displays(b), isTrue);
      animated.emit(a);
      await tester.pump();
      expect(displays(a), isTrue);

      final replacement = prepare(other, 80, 1);
      await show(other);
      expect(snapshot, findsNothing);
      expect(displays(a), isTrue); // gapless playback while the new URL loads
      replacement.emit(b);
      await tester.pump();
      expect(snapshot, findsOneWidget);
      expect(displays(b), isTrue);
      final resized = prepare(other, 72, 2);
      await show(other, extent: 72, dpr: 2);
      expect(snapshot, findsNothing);
      resized.emit(a);
      await tester.pump();
      expect(tester.getSize(snapshot), const Size(72, 72));
      expect(displays(a), isTrue);
      final previous = tester.widget<SnapshotWidget>(snapshot).controller;
      await show(other, extent: 72, dpr: 2, invert: true);
      expect(tester.widget<RawImage>(raw).invertColors, isTrue);
      expect(
        tester.widget<SnapshotWidget>(snapshot).controller,
        isNot(same(previous)),
      );

      app.servers = [fixtureServer];
      final secondAccount = prepare(other, 72, 2);
      await show(other, extent: 72, dpr: 2);
      expect(raw, findsNothing);
      expect(snapshot, findsNothing);
      secondAccount.emit(b);
      await tester.pump();
      expect(displays(b), isTrue);
      tester.binding.handleMemoryPressure();
      await tester.pump();
      expect(
        tester.widget<SnapshotWidget>(snapshot).controller.allowSnapshotting,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
