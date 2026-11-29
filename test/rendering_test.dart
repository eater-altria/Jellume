import 'dart:async';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/artwork_image.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'support/fixture_api.dart';

void main() {
  testWidgets(
    'artwork decodes to cover/contain without stretching or upscaling',
    (tester) async {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawPaint(Paint()..color = Colors.blue);
        final picture = recorder.endRecording();
        final original = await picture.toImage(1200, 800);
        final bytes = (await original.toByteData(
          format: ui.ImageByteFormat.png,
        ))!;
        final source = MemoryImage(bytes.buffer.asUint8List());
        original.dispose();
        picture.dispose();

        Future<Size> decode(int width, int height, BoxFit fit) async {
          final stream = ArtworkImage(
            source,
            width: width,
            height: height,
            fit: fit,
          ).resolve(ImageConfiguration.empty);
          final result = Completer<Size>();
          final listener = ImageStreamListener((info, _) {
            result.complete(
              Size(info.image.width.toDouble(), info.image.height.toDouble()),
            );
            info.dispose();
          }, onError: result.completeError);
          stream.addListener(listener);
          try {
            return await result.future;
          } finally {
            stream.removeListener(listener);
          }
        }

        expect(await decode(300, 450, BoxFit.cover), const Size(675, 450));
        // Same URL/size but different fit must not reuse the cropped decode.
        expect(await decode(300, 450, BoxFit.contain), const Size(300, 200));
        expect(await decode(2400, 1600, BoxFit.cover), const Size(1200, 800));
        expect(await decode(150, 100, BoxFit.cover), const Size(150, 100));
      });
    },
  );

  for (final (width, accessible) in [
    (390.0, false),
    (900.0, false),
    (390.0, true),
  ]) {
    testWidgets(
      'home lazily builds rows and restores scroll at $width, accessible=$accessible',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({});
        final api = FixtureApi();
        api.onViews = (_) async => MediaPage(
          List.generate(
            40,
            (i) => MediaItem({
              'Id': 'library-$i',
              'Name': 'Library $i',
              'Type': 'CollectionFolder',
              'CollectionType': 'movies',
            }),
          ),
          40,
        );
        api.onQuery = (_, _) async =>
            MediaPage(List.generate(24, (i) => media('Movie $i')), 24);
        final app = FixtureApp(await SharedPreferences.getInstance(), api);
        addTearDown(app.dispose);
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  highContrast: accessible,
                  textScaler: TextScaler.linear(accessible ? 2 : 1),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: HomePage(server: fixtureServer, search: () {}),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MediaSection).evaluate().length, lessThan(6));
        final vertical = find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        );
        await tester.scrollUntilVisible(
          find.text('最新Library 0'),
          250,
          scrollable: vertical,
        );
        await tester.pumpAndSettle();
        Finder firstRow() => find.byWidgetPredicate(
          (w) => w is MediaSection && w.title == '最新Library 0',
        );
        Finder rowScroll() =>
            find.descendant(of: firstRow(), matching: find.byType(Scrollable));
        await tester.drag(rowScroll(), const Offset(-700, 0));
        await tester.pumpAndSettle();
        final offset = tester
            .state<ScrollableState>(rowScroll())
            .position
            .pixels;
        expect(offset, greaterThan(0));
        await tester.scrollUntilVisible(
          find.text('最新Library 39'),
          600,
          scrollable: vertical,
          maxScrolls: 100,
        );
        await tester.pumpAndSettle();
        expect(firstRow(), findsNothing);
        expect(find.byType(MediaSection).evaluate().length, lessThan(6));
        await tester.scrollUntilVisible(
          find.text('最新Library 0'),
          -600,
          scrollable: vertical,
          maxScrolls: 100,
        );
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(rowScroll()).position.pixels,
          closeTo(offset, .1),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
