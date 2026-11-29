import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/library_cover_collage.dart';
import 'package:jellume/ui/settings.dart';
import 'support/fixture_api.dart';

final coverLibrary = MediaItem({
  'Id': 'cover-library',
  'Name': '合成电影库',
  'Type': 'CollectionFolder',
  'CollectionType': 'movies',
  'ImageTags': {'Primary': 'library-tag'},
});
MediaItem posterItem(int index, {bool image = true}) => MediaItem({
  'Id': 'poster-$index',
  'Name': '合成影片 $index',
  'Type': 'Movie',
  if (image) 'ImageTags': {'Primary': 'poster-tag-$index'},
});
List<String> tileUrls(WidgetTester tester) => tester
    .widgetList<Artwork>(
      find.descendant(
        of: find.byType(LibraryTile),
        matching: find.byType(Artwork),
      ),
    )
    .map((w) => w.url)
    .nonNulls
    .toList();

Widget libraryCoverScene(
  FixtureApp app, {
  List<MediaItem>? items,
  String? cover,
  VoidCallback? tap,
  MediaItem? library,
  double textScale = 1,
  Brightness brightness = Brightness.light,
  bool highContrast = false,
}) => AppScope(
  state: app,
  child: MaterialApp(
    theme: ThemeData(brightness: brightness),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        highContrast: highContrast,
      ),
      child: child!,
    ),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          height: 116,
          child: LibraryTile(
            server: fixtureServer,
            library: library ?? coverLibrary,
            cover: cover,
            items: items ?? List.generate(5, posterItem),
            onTap: tap ?? () {},
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'one to four posters fill the tile in equal non-overlapping slots',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings.addAll({
        'showPreviewImage': true,
        'libraryCoverSource': 'collage',
      });
      for (var count = 1; count <= 4; count++) {
        await tester.pumpWidget(
          libraryCoverScene(app, items: List.generate(count, posterItem)),
        );
        await tester.pumpAndSettle();
        final bounds = tester.getRect(find.byType(LibraryTile));
        final slots = find.descendant(
          of: find.byType(LibraryCoverCollage),
          matching: find.byType(Artwork),
        );
        final rects = [
          for (final element in slots.evaluate())
            tester.getRect(find.byWidget(element.widget)),
        ];
        expect(rects.length, count);
        expect(rects.first.left, closeTo(bounds.left, .1));
        expect(rects.last.right, closeTo(bounds.right, .1));
        for (var i = 0; i < rects.length; i++) {
          expect(rects[i].width, closeTo(rects.first.width, .1));
          expect(rects[i].height, closeTo(bounds.height, .1));
          if (i > 0) expect(rects[i].overlaps(rects[i - 1]), false);
        }
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );

  testWidgets(
    'long collage titles stay inside the cover with readable contrast in accessible themes',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings.addAll({
        'showPreviewImage': true,
        'libraryCoverSource': 'collage',
      });
      const title = '电影与纪录片合集：跨越星海的漫长旅程以及更多故事';
      final longLibrary = MediaItem({...coverLibrary.data, 'Name': title});
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          libraryCoverScene(
            app,
            library: longLibrary,
            brightness: brightness,
            textScale: 2,
            highContrast: true,
          ),
        );
        await tester.pumpAndSettle();
        final bounds = tester.getRect(find.byType(LibraryTile));
        final label = tester.getRect(find.text(title));
        expect(bounds.contains(label.topLeft), true);
        expect(bounds.contains(label.bottomRight), true);
        expect(
          tester.widget<Text>(find.text(title)).style!.color,
          Colors.white,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );

  test(
    'library cover preference defaults safely and persists independently of media previews',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      expect(app.libraryCoverSource, 'server');
      await app.setSetting('preferEmbeddedCover', false);
      expect(app.libraryCoverSource, 'server');
      await app.setSetting('libraryCoverSource', 'collage');
      final restored = AppState(prefs);
      await restored.load();
      expect(restored.libraryCoverSource, 'collage');
      expect(restored.flag('preferEmbeddedCover'), false);
      await restored.resetSettings();
      expect(restored.libraryCoverSource, 'server');
      await restored.setSetting('libraryCoverSource', 'unknown');
      expect(restored.libraryCoverSource, 'server');
      app.dispose();
      restored.dispose();
    },
  );

  testWidgets(
    'collage skips the library image, deduplicates available posters and updates with items',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings.addAll({
        'showPreviewImage': true,
        'libraryCoverSource': 'collage',
      });
      final api = app.api(fixtureServer);
      final cover = api.artwork(coverLibrary)!;
      final items = [
        posterItem(0, image: false),
        posterItem(1),
        posterItem(1),
        ...List.generate(5, (i) => posterItem(i + 2)),
      ];
      await tester.pumpWidget(
        libraryCoverScene(app, items: items, cover: cover),
      );
      await tester.pumpAndSettle();
      expect(tileUrls(tester), [
        for (var i = 1; i <= 4; i++) api.artwork(posterItem(i)),
      ]);
      expect(tileUrls(tester), isNot(contains(cover)));
      await tester.pumpWidget(
        libraryCoverScene(app, items: [posterItem(9)], cover: cover),
      );
      await tester.pumpAndSettle();
      expect(tileUrls(tester), [api.artwork(posterItem(9))]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );

  testWidgets(
    'settings provide exactly two sources and switch the current library tile without refetching data',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      app.settings['showPreviewImage'] = true;
      final cover = api.artwork(coverLibrary)!;
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    SizedBox(
                      height: 116,
                      child: LibraryTile(
                        server: fixtureServer,
                        library: coverLibrary,
                        items: List.generate(4, posterItem),
                        cover: cover,
                        onTap: () {},
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsDetail(group: 'list'),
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
      );
      await tester.pumpAndSettle();
      expect(tileUrls(tester), contains(cover));
      final before = api.calls.length;
      await tester.tap(find.text('打开列表设置'));
      await tester.pumpAndSettle();
      final choice = find.descendant(
        of: find.byKey(const ValueKey('setting/libraryCoverSource')),
        matching: find.byType(DropdownButton<Object>),
      );
      final select = tester.widget<DropdownButton<Object>>(choice);
      expect(select.items!.map((v) => v.value), ['server', 'collage']);
      await tester.tap(choice);
      await tester.pumpAndSettle();
      await tester.tap(find.text('库内封面拼图').last);
      await tester.pumpAndSettle();
      expect(app.libraryCoverSource, 'collage');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(tileUrls(tester), isNot(contains(cover)));
      expect(tileUrls(tester).length, 4);
      expect(api.calls.length, before);
      await app.setSetting('libraryCoverSource', 'server');
      await tester.pumpAndSettle();
      expect(tileUrls(tester), contains(cover));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );

  testWidgets(
    'absent server covers retain collage fallback; empty libraries and disabled images stay usable',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings['showPreviewImage'] = true;
      var taps = 0;
      await tester.pumpWidget(
        libraryCoverScene(app, items: [posterItem(1)], tap: () => taps++),
      );
      await tester.pumpAndSettle();
      expect(tileUrls(tester).length, 1);
      await tester.pumpWidget(
        libraryCoverScene(app, items: [], tap: () => taps++),
      );
      await tester.pumpAndSettle();
      expect(tileUrls(tester), isEmpty);
      expect(find.byIcon(CupertinoIcons.film), findsOneWidget);
      await tester.tap(find.byType(LibraryTile));
      expect(taps, 1);
      await app.setSetting('showPreviewImage', false);
      await tester.pumpWidget(
        libraryCoverScene(
          app,
          cover: app.api(fixtureServer).artwork(coverLibrary),
        ),
      );
      await tester.pumpAndSettle();
      expect(tileUrls(tester), isEmpty);
      expect(find.text('合成电影库'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );
}
