import 'dart:io' show Platform;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fixture_api.dart';

final _movie = MediaItem({
  'Id': 'glass-example',
  'Name': '合成影片',
  'Type': 'Movie',
  'Overview': '这一段合成简介用于检查滚动时面板的颜色。' * 15,
});

class _MovieApi extends FixtureApi {
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => _movie;
  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([media('合成推荐')], 1);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'detail glass retains its backdrop throughout Android top stretch',
    (tester) async {
      await Glass.initialize();
      expect(Glass.shadersReady, isTrue);
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        _MovieApi(),
      );
      app.settings['themeMode'] = 'light';
      addTearDown(app.dispose);
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  DetailPage(server: fixtureServer, initial: _movie),
            ),
          );
      await tester.pumpAndSettle();

      final scroll = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(DetailPage),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(scroll.maxScrollExtent, greaterThan(0));

      // A blank patch beside the short title travels with the overview card.
      // Average its channels, so glyphs and the rounded rim cannot mask a black fill.
      await binding.convertFlutterSurfaceToImage();
      await tester.pumpAndSettle();
      Future<double> sample(String name) async {
        final title = tester.getRect(find.byType(SelectableText).first);
        final size = tester.view.physicalSize / tester.view.devicePixelRatio;
        final bytes = await binding.takeScreenshot('detail-pull-$name');
        final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
        final image = (await codec.getNextFrame()).image;
        try {
          final x = ((size.width - 54) * image.width / size.width).round();
          final y = (title.center.dy * image.height / size.height).round();
          final pixels = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          var sum = 0;
          for (var row = y - 3; row <= y + 3; row++) {
            for (var col = x - 3; col <= x + 3; col++) {
              final i = (row * image.width + col) * 4;
              sum +=
                  pixels.getUint8(i) +
                  pixels.getUint8(i + 1) +
                  pixels.getUint8(i + 2);
            }
          }
          return sum / (49 * 3);
        } finally {
          image.dispose();
          codec.dispose();
        }
      }

      final rest = await sample('rest');
      expect(rest, greaterThan(190));
      final gesture = await tester.startGesture(const Offset(150, 170));
      await gesture.moveBy(const Offset(0, 40));
      for (final dy in [90.0, 110.0]) {
        await gesture.moveBy(Offset(0, dy));
        await tester.pumpAndSettle();
        final active = find.byWidgetPredicate(
          (widget) =>
              widget is StretchEffect &&
              widget.axis == Axis.vertical &&
              widget.stretchStrength.abs() > 0,
        );
        expect(
          active,
          findsOneWidget,
          reason: 'the gesture must exercise Android stretch',
        );
        expect(scroll.pixels, scroll.minScrollExtent);
        expect(
          await sample('held-${dy.toInt()}'),
          closeTo(rest, 22),
          reason: 'overview darkened during the pull',
        );
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(await sample('released'), closeTo(rest, 10));
      await tester.drag(
        find.byType(SelectableText).first,
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(0));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isAndroid,
  );
}
