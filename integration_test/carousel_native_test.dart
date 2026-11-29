import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/theme.dart';

import '../test/support/fixture_api.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('light carousel lenses select and open the displayed movie', (
    tester,
  ) async {
    await Glass.initialize();
    final server = Server.fromJson({
      ...fixtureServer.toJson(),
      'address': const String.fromEnvironment(
        'FIXTURE_URL',
        defaultValue: 'http://127.0.0.1:5277/proxy',
      ),
      'userId': 'fixture-user',
    });
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [server]
      ..activeId = server.id;
    addTearDown(app.dispose);
    final items = await Future.wait([
      for (final id in ['movie-0', 'movie-1'])
        app.api(server).item(id, RequestScope()),
    ]);

    Future<void> show(
      Brightness brightness,
      List<MediaItem> movies, {
      bool highContrast = false,
    }) async {
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: createAppTheme(const Color(0xff0a84ff), brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(highContrast: highContrast),
              child: child!,
            ),
            home: Scaffold(
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: HeroCarousel(
                    server: server,
                    items: movies,
                    active: false,
                    onChanged: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> capture(String name) async {
      final artwork = find.descendant(
        of: find.byType(HeroCarousel),
        matching: find.byWidgetPredicate(
          (w) => w is RawImage && w.image != null,
        ),
      );
      for (var i = 0; i < 50 && artwork.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(artwork, findsWidgets);
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await binding.takeScreenshot(name);
    }

    await show(Brightness.light, items);
    if (Platform.isAndroid) {
      await binding.convertFlutterSurfaceToImage();
      await tester.pump();
    }
    await capture('carousel-first');
    await tester.tap(find.byTooltip('下一张'));
    await tester.pumpAndSettle();
    await show(Brightness.dark, items);
    expect(find.text('2 / 2'), findsOneWidget);
    await capture('carousel-second');
    await tester.tap(find.text('查看详情').hitTestable());
    await tester.pumpAndSettle();
    expect(
      tester.widget<DetailPage>(find.byType(DetailPage)).initial.id,
      items[1].id,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('上一张'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    await show(Brightness.dark, [items.first], highContrast: true);
    for (final label in ['上一张', '下一张']) {
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (w) => w is IconButton && w.tooltip == label,
              ),
            )
            .onPressed,
        isNull,
      );
    }
    expect(
      find.descendant(
        of: find.byType(ArtworkControlGlass),
        matching: find.byWidgetPredicate(
          (w) => w is Material && w.color == Colors.white,
        ),
      ),
      findsNWidgets(2),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
