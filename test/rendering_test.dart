import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/artwork_image.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';

import 'support/fixture_api.dart';

class _SynopsisApi extends FixtureApi {
  final movie = MediaItem({
    'Id': 'short-film',
    'Type': 'Movie',
    'Name': '合成影片',
    'Overview': '这段影片简介在宽屏可以完整显示，在窄屏大字号下需要展开。' * 3,
  });
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => movie;
  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  testWidgets(
    'source summary keeps raw stream fields behind advanced details',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                const SourceInformation(
                  expanded: true,
                  source: {'Name': 'Edition', 'Bitrate': 5000000},
                  fallback: {
                    'Size': 1073741824,
                    'MediaStreams': [
                      {
                        'Type': 'Video',
                        'Codec': 'hevc',
                        'Width': 1920,
                        'Height': 1080,
                        'RealFrameRate': 24,
                      },
                      {'Type': 'Audio', 'DisplayTitle': 'English stereo'},
                      {'Type': 'Subtitle', 'Language': 'ja'},
                    ],
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final text in [
        '1920 × 1080',
        'HEVC',
        '5.00 Mbps',
        '1.0 GB',
        'English stereo',
        'ja',
      ]) {
        expect(find.textContaining(text, findRichText: true), findsOneWidget);
      }
      expect(find.textContaining('24.0 fps', findRichText: true), findsNothing);
      await tester.tap(find.text('高级技术信息'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('24.0 fps', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.text('Video'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('RealFrameRate', findRichText: true),
        findsOneWidget,
      );
    },
  );

  testWidgets('synopsis disclosure follows available width and text size', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final api = _SynopsisApi();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    for (final wide in [true, false]) {
      tester.view.physicalSize = Size(wide ? 900 : 360, 844);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            theme: wide ? ThemeData.light() : ThemeData.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(wide ? 1 : 2)),
              child: child!,
            ),
            home: DetailPage(server: fixtureServer, initial: api.movie),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('展开简介'), wide ? findsNothing : findsOneWidget);
      expect(
        tester.getRect(find.byType(GlassBackButton)).bottom,
        lessThan(tester.getRect(find.byType(SelectableText).first).top),
      );
    }
    await tester.ensureVisible(find.text('展开简介'));
    await tester.tap(find.text('展开简介'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(api.movie.overview)).maxLines, isNull);
    await tester.ensureVisible(find.text('收起简介'));
    await tester.tap(find.text('收起简介'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(api.movie.overview)).maxLines, 4);
  });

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
