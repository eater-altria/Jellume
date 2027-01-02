import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/theme.dart';

import '../test/support/fixture_api.dart';

class _PosterApi extends FixtureApi {
  final Uri root;
  _PosterApi(this.root);
  @override
  String image(
    String id,
    String type, {
    String? tag,
    int width = 600,
    int? index,
  }) => root
      .resolve('Items/$id/Images/$type')
      .replace(queryParameters: {'maxWidth': '$width'})
      .toString();
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  Future<void> capture(WidgetTester tester, String name) async {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    await binding.takeScreenshot(name);
  }

  testWidgets(
    'whole library export, bounded PNG strips, scrolling and native share',
    (tester) async {
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final images = <Uint8List>[];
      for (var i = 0; i < 6; i++) {
        final recorder = ui.PictureRecorder();
        // Intentionally ignore the requested maxWidth=720 at the HTTP server.
        final canvas = Canvas(recorder)..scale(2);
        final color = [
          Colors.indigo,
          Colors.teal,
          Colors.deepOrange,
          Colors.purple,
          Colors.blue,
          Colors.pink,
        ][i];
        canvas.drawPaint(
          Paint()..color = Color.lerp(color, Colors.black, .55)!,
        );
        canvas.drawCircle(
          const Offset(350, 340),
          270,
          Paint()
            ..shader = RadialGradient(
              colors: [color, color.withValues(alpha: .1)],
            ).createShader(const Rect.fromLTWH(80, 70, 540, 540)),
        );
        canvas.drawCircle(
          const Offset(350, 340),
          180,
          Paint()
            ..color = Colors.white.withValues(alpha: .75)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4,
        );
        canvas.drawRect(
          const Rect.fromLTWH(90, 680, 450, 4),
          Paint()..color = Colors.white70,
        );
        final text = TextPainter(
          text: TextSpan(
            text: 'COLLECTION\n0${i + 1}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 60,
              height: 1.3,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        text.paint(canvas, const Offset(90, 730));
        text.dispose();
        final picture = recorder.endRecording();
        final image = await picture.toImage(1344, 2016);
        images.add(
          (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
              .asUint8List(),
        );
        image.dispose();
        picture.dispose();
      }
      var downloads = 0;
      server.listen((request) async {
        if (request.uri.queryParameters['maxWidth'] == '720') downloads++;
        final index = int.tryParse(request.uri.pathSegments[1]) ?? 0;
        if (index == 2) {
          request.response.statusCode = 404;
        } else if (index == 3) {
          request.response.add([1, 2, 3]);
        } else {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(images[index % images.length]);
        }
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));
      final api = _PosterApi(Uri.parse('http://127.0.0.1:${server.port}/'));
      final items = List.generate(
        31,
        (i) => MediaItem({
          'Id': '$i',
          'Name': i == 1
              ? '漫长的电影名称 · A Very Long Synthetic Movie Title'
              : '光影珍藏 ${i + 1}',
          'Type': 'Movie',
          'ProductionYear': 2000 + i,
          'ImageTags': {'Primary': 'synthetic'},
        }),
      );
      api.onQuery = (params, _) async {
        final offset = (params['StartIndex'] as int?) ?? 0;
        return MediaPage(items.skip(offset).take(7).toList(), items.length);
      };
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      // Real servers may return Folder, UserView or omit Type/CollectionType.
      // Exercise the actual home-card navigation instead of mounting Browse.
      api.onViews = (_) async => MediaPage([
        MediaItem({'Id': 'root', 'Name': '合成影视库', 'Type': 'Folder'}),
      ], 1);
      addTearDown(app.dispose);
      Future<void> mount(Size size) async {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: createAppTheme(const Color(0xff0a84ff), Brightness.light),
              locale: appLocale('zh-Hans'),
              supportedLocales: appSupportedLocales,
              localizationsDelegates: const [
                AppStrings.delegate,
                ...GlobalMaterialLocalizations.delegates,
              ],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.5)),
                child: child!,
              ),
              home: Scaffold(body: HomePage(server: fixtureServer)),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      addTearDown(() => tester.binding.setSurfaceSize(null));
      await mount(const Size(390, 844));
      if (Platform.isAndroid) {
        await binding.convertFlutterSurfaceToImage();
        await tester.pump();
      }
      await Scrollable.ensureVisible(
        tester.element(find.byType(LibraryTile)),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(LibraryTile));
      await tester.pumpAndSettle();
      await capture(tester, 'poster-export-library-entry');
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出海报长图'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await capture(tester, 'poster-export-phone-start');
      expect(find.text('影视库总部数：31 部'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('poster-count')), '30');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('导出说明'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView).last)
            .controller!
            .offset,
        greaterThan(0),
      );
      expect(find.text('开始导出').hitTestable(), findsOneWidget);
      await tester.tap(find.text('开始导出'));
      for (var i = 0; i < 300 && find.text('分享全部').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pumpAndSettle();
      expect(find.text('导出结果').hitTestable(), findsOneWidget);
      expect(find.text('已生成 2 张长图 · 共 31 部'), findsOneWidget);
      expect(find.textContaining('2 部海报缺失'), findsOneWidget);
      expect(downloads, 31);
      expect(
        api.calls
            .where((c) => c.params['Limit'] == 200)
            .map((c) => c.params['StartIndex']),
        [0, 7, 14, 21, 28, 0, 7, 14, 21, 28],
      );
      final exportScroll = find
          .descendant(
            of: find.byType(CustomScrollView).last,
            matching: find.byType(Scrollable),
          )
          .first;
      for (var i = 0; i < 12 && find.byType(Image).evaluate().isEmpty; i++) {
        await tester.drag(exportScroll, const Offset(0, -400));
        await tester.pumpAndSettle();
      }
      final preview = tester.widget<Image>(find.byType(Image).first);
      final provider = preview.image as ResizeImage;
      final exported = File(
        (provider.imageProvider as FileImage).file.path
            .split('.preview-')
            .first,
      );
      final bytes = await exported.readAsBytes();
      expect(exported.path, endsWith('.jpg'));
      final header = img.JpegDecoder().startDecode(bytes)!;
      expect(header.width, 2160);
      expect(header.height, 11976);
      // Native viewers can downsample tall textures. The file keeps full dimensions.
      final codec = await ui.instantiateImageCodec(bytes);
      final decoded = (await codec.getNextFrame()).image;
      expect(decoded.width, greaterThan(1000));
      expect(decoded.height, greaterThan(4000));
      decoded.dispose();
      codec.dispose();
      await capture(tester, 'poster-export-phone-result');
      final scroll = tester.state<ScrollableState>(exportScroll);
      await tester.scrollUntilVisible(
        find.text('第 2 张 · 31–31'),
        500,
        maxScrolls: 60,
        scrollable: exportScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('第 2 张 · 31–31'), findsOneWidget);
      await capture(tester, 'poster-export-phone-end');
      scroll.position.jumpTo(0);
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpAndSettle();
      scroll.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await capture(tester, 'poster-export-tablet-result');
      // Optional interactive native acceptance: close the iOS/Android share sheet
      // after inspecting it. No recipient is selected and no message is sent.
      if (const bool.fromEnvironment('POSTER_SHARE_CHECK')) {
        await tester.binding.setSurfaceSize(null);
        await tester.pumpAndSettle();
        scroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(
          tester.element(find.text('分享全部')),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('分享全部'));
        debugPrint('POSTER_NATIVE_SHARE_READY');
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(seconds: 1));
          final button = tester.widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, '分享全部'),
          );
          if (button.onPressed != null) break;
        }
        expect(
          tester
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, '分享全部'),
              )
              .onPressed,
          isNotNull,
        );
      }
      await tester.pumpWidget(const SizedBox());
      final temp = await getTemporaryDirectory();
      expect(temp.path, isNotEmpty);
    },
  );
}
