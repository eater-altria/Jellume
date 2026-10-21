import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/theme.dart';
import '../test/library_cover_test.dart' show coverLibrary, posterItem;
import '../test/support/fixture_api.dart';

class _ImageApi extends FixtureApi {
  final Uri root;
  _ImageApi(this.root);
  @override
  String image(
    String id,
    String type, {
    String? tag,
    int width = 600,
    int? index,
  }) => root
      .resolve('Items/$id/Images/$type')
      .replace(queryParameters: {'tag': tag ?? ''})
      .toString();
}

Widget _localized(FixtureApp app, Widget home, {String language = 'zh-Hans'}) =>
    AppScope(
      state: app,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: createAppTheme(const Color(0xff0a84ff), Brightness.light),
        locale: appLocale(language),
        supportedLocales: appSupportedLocales,
        localizationsDelegates: const [
          AppStrings.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: home,
      ),
    );

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  Future<void> capture(WidgetTester tester, String name) async {
    // A decoded image can be ready before the native raster thread presents it.
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 350)),
    );
    await tester.pump();
    await binding.takeScreenshot(name);
  }

  testWidgets(
    'real library images: forced collage avoids server cover, UI switch and failed cover fall back',
    (tester) async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String, int>{};
      final images = <Uint8List>[];
      for (final color in [
        Colors.indigo,
        Colors.teal,
        Colors.orange,
        Colors.pink,
        Colors.blue,
      ]) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawPaint(Paint()..color = color);
        canvas.drawCircle(
          const Offset(65, 50),
          35,
          Paint()..color = Colors.white.withValues(alpha: .6),
        );
        canvas.drawRect(
          const Rect.fromLTWH(15, 120, 90, 12),
          Paint()..color = Colors.white.withValues(alpha: .4),
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(120, 180);
        images.add(
          (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List(),
        );
        image.dispose();
        picture.dispose();
      }
      server.listen((r) async {
        final path = r.uri.path;
        requests.update(path, (n) => n + 1, ifAbsent: () => 1);
        if (path.contains('/missing/')) {
          r.response.statusCode = 404;
        } else {
          final id = path.split('/')[2];
          final index = id.startsWith('poster-')
              ? int.parse(id.substring(7)) % 4
              : 4;
          r.response.headers.contentType = ContentType('image', 'png');
          r.response.add(images[index]);
        }
        await r.response.close();
      });
      SharedPreferences.setMockInitialValues({});
      final api = _ImageApi(Uri.parse('http://127.0.0.1:${server.port}/'));
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      app.settings.addAll({
        'showPreviewImage': true,
        'libraryCoverSource': 'collage',
      });
      final cover = ValueNotifier(api.artwork(coverLibrary)!);
      final content = ValueNotifier((count: 4, name: coverLibrary.name));
      final composition = Listenable.merge([cover, content]);
      final serverPath = Uri.parse(cover.value).path;
      Future<void> waitFor(bool Function() predicate) async {
        for (var i = 0; i < 100 && !predicate(); i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(predicate(), true);
      }

      int decoded() => tester
          .widgetList<RawImage>(
            find.descendant(
              of: find.byType(LibraryTile),
              matching: find.byType(RawImage),
            ),
          )
          .where((w) => w.image != null)
          .length;
      try {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        await tester.pumpWidget(
          _localized(
            app,
            Builder(
              builder: (context) => Scaffold(
                body: Ambient(
                  child: SafeArea(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Padding(
                          padding: EdgeInsets.all(20),
                          child: Text('我的媒体', style: TextStyle(fontSize: 24)),
                        ),
                        SizedBox(
                          height: 116,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 20),
                              child: ListenableBuilder(
                                listenable: composition,
                                builder: (_, _) => LibraryTile(
                                  server: fixtureServer,
                                  library: MediaItem({
                                    ...coverLibrary.data,
                                    'Name': content.value.name,
                                  }),
                                  items: List.generate(
                                    content.value.count,
                                    posterItem,
                                  ),
                                  cover: cover.value,
                                  onTap: () {},
                                ),
                              ),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  const SettingsDetail(group: 'list'),
                            ),
                          ),
                          child: const Text('打开列表设置'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await waitFor(() => decoded() == 4);
        expect(requests.containsKey(serverPath), false);
        await capture(tester, 'library-cover-collage');
        await tester.tap(find.text('打开列表设置'));
        await tester.pumpAndSettle();
        final choice = find.descendant(
          of: find.byKey(const ValueKey('setting/libraryCoverSource')),
          matching: find.byType(DropdownButton<Object>),
        );
        await tester.tap(choice);
        await tester.pumpAndSettle();
        await tester.tap(find.text('服务器封面').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await waitFor(() => decoded() == 1 && (requests[serverPath] ?? 0) > 0);
        expect(app.libraryCoverSource, 'server');
        await capture(tester, 'library-cover-server');
        cover.value = api.image('missing', 'Primary');
        await tester.pump();
        await waitFor(
          () =>
              (requests['/Items/missing/Images/Primary'] ?? 0) > 0 &&
              decoded() == 4,
        );
        expect(find.text('合成电影库'), findsOneWidget);
        await capture(tester, 'library-cover-server-fallback');
        final failedRequests = requests['/Items/missing/Images/Primary'];
        await app.setSetting('libraryCoverSource', 'collage');
        await tester.pumpAndSettle();
        expect(decoded(), 4);
        expect(requests['/Items/missing/Images/Primary'], failedRequests);
        for (var count = 1; count <= 4; count++) {
          content.value = (count: count, name: coverLibrary.name);
          await tester.pump();
          await waitFor(() => decoded() == count);
          await capture(tester, 'library-collage-$count-posters');
        }
        content.value = (count: 4, name: '电影与纪录片合集：跨越星海的漫长旅程');
        await tester.pumpAndSettle();
        await capture(tester, 'library-collage-long-title');
        content.value = (count: 0, name: '暂无封面的媒体库');
        await tester.pumpAndSettle();
        expect(decoded(), 0);
        await capture(tester, 'library-collage-empty');
        api.onViews = (_) async => MediaPage([
          for (var i = 0; i < 3; i++)
            MediaItem({
              'Id': 'lib-ui-$i',
              'Name': ['电影', '剧集', '纪录片'][i],
              'Type': 'CollectionFolder',
              'CollectionType': i == 1 ? 'tvshows' : 'movies',
              'ImageTags': {'Primary': 'library-$i'},
            }),
        ], 3);
        api.onQuery = (_, _) async =>
            MediaPage(List.generate(4, posterItem), 4);
        await tester.pumpWidget(JellumeApp(app: app));
        await waitFor(() => find.byType(LibraryTile).evaluate().length >= 2);
        await tester.ensureVisible(find.text('我的媒体'));
        await tester.pumpAndSettle();
        await capture(tester, 'library-collage-home');
        expect(requests.keys.any((path) => path.contains('/lib-ui-')), false);
        await app.setSetting('showPreviewImage', false);
        await tester.pumpAndSettle();
        expect(decoded(), 0);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.binding.setSurfaceSize(null);
        await server.close(force: true);
        cover.dispose();
        content.dispose();
        app.dispose();
        HttpOverrides.global = previousOverrides;
      }
    },
  );

  for (final language in ['zh-Hans', 'zh-Hant', 'ja', 'en']) {
    for (final width in [390.0, 900.0]) {
      testWidgets(
        'library cover source in $language at $width with large text',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final app = FixtureApp(
            await SharedPreferences.getInstance(),
            FixtureApi(),
          );
          await tester.binding.setSurfaceSize(Size(width, 844));
          await tester.pumpWidget(
            _localized(
              app,
              const SettingsDetail(group: 'list'),
              language: language,
            ),
          );
          await tester.pumpAndSettle();
          final select = tester.widget<DropdownButton<Object>>(
            find.descendant(
              of: find.byKey(const ValueKey('setting/libraryCoverSource')),
              matching: find.byType(DropdownButton<Object>),
            ),
          );
          expect(select.items!.length, 2);
          expect(tester.takeException(), isNull);
          await capture(
            tester,
            'library-cover-settings-$language-${width.toInt()}',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.binding.setSurfaceSize(null);
          app.dispose();
        },
      );
    }
  }
}
