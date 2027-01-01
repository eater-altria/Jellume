import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/file_messages.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/files/scrape_pages.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _bundled = '正在使用应用提供的访问令牌';
const _personal = '正在使用个人访问令牌';
const _restore = '清除个人令牌并恢复使用应用提供的令牌？';
const _restored = '已恢复使用应用提供的令牌';

class _Access extends ChangeNotifier implements FileMediaService {
  _Access({required this.hasBundledToken, this.hasPersonalToken = false});

  @override
  final bool hasBundledToken;
  @override
  bool hasPersonalToken;
  @override
  bool get hasToken => hasPersonalToken || hasBundledToken;

  final writes = <String>[];

  @override
  Future<void> ready() async {}

  @override
  Future<void> saveToken(String token, RequestScope scope) async {
    scope.check();
    writes.add(token);
    if (token.isNotEmpty && token != 'synthetic') {
      throw const MetadataFailure(MatchIssue.credentials);
    }
    hasPersonalToken = token.isNotEmpty;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _mount(WidgetTester tester, _Access files, {bool? apple}) async {
  SharedPreferences.setMockInitialValues({});
  final app = AppState(
    await SharedPreferences.getInstance(),
    filesFactory: (_) => files,
  );
  addTearDown(app.dispose);
  final tv = apple != null;
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: apple == true,
        lightweightRendering: apple == false,
        child: MaterialApp(
          theme: tv
              ? tvTheme(ThemeData(), lightweightRendering: apple == false)
              : ThemeData(),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                autofocus: tv,
                onPressed: () => showTmdbSettings(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  test('TMDB status and fallback messages have three localized variants', () {
    for (final key in [
      _bundled,
      _personal,
      _restore,
      _restored,
      '无需额外配置。若要改用个人令牌，请在下方输入并验证。',
    ]) {
      expect(fileMessages[key], hasLength(3), reason: key);
      expect(fileMessages[key], everyElement(isNotEmpty), reason: key);
    }
  });

  testWidgets(
    'Personal override is never prefilled and clearing restores bundled access',
    (tester) async {
      final files = _Access(hasBundledToken: true);
      await _mount(tester, files);
      await _tap(tester, 'Open');
      expect(find.text(_bundled), findsOneWidget);
      expect(find.text('清除令牌'), findsNothing);
      final input = find.byType(TextField);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      expect(tester.widget<TextField>(input).obscureText, isTrue);
      await tester.enterText(input, '  synthetic  ');
      await _tap(tester, '验证并保存');
      expect(files.writes, ['synthetic']);
      await _tap(tester, 'Open');
      expect(find.text(_personal), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      await _tap(tester, '清除令牌');
      expect(find.text(_restore), findsOneWidget);
      await _tap(tester, '取消');
      expect(files.writes, ['synthetic']);
      expect(find.text(_personal), findsOneWidget);
      await _tap(tester, '清除令牌');
      await _tap(tester, '清除');
      expect(files.writes, ['synthetic', '']);
      expect(files.hasToken, isTrue);
      expect(files.hasPersonalToken, isFalse);
      await _tap(tester, 'Open');
      expect(find.text(_bundled), findsOneWidget);
      expect(find.text('清除令牌'), findsNothing);
    },
  );

  testWidgets(
    'Clearing a personal-only credential keeps the original confirmation',
    (tester) async {
      final files = _Access(hasBundledToken: false, hasPersonalToken: true);
      await _mount(tester, files);
      await _tap(tester, 'Open');
      expect(find.text(_personal), findsOneWidget);
      await _tap(tester, '清除令牌');
      expect(find.text('清除 TMDB 访问令牌？'), findsOneWidget);
      expect(find.text(_restore), findsNothing);
      await _tap(tester, '清除');
      expect(files.hasToken, isFalse);
      await _tap(tester, 'Open');
      expect(find.text('未配置访问令牌'), findsOneWidget);
      expect(find.text('清除令牌'), findsNothing);
    },
  );

  testWidgets('Empty and rejected overrides leave the default intact', (
    tester,
  ) async {
    final files = _Access(hasBundledToken: true);
    await _mount(tester, files);
    await _tap(tester, 'Open');
    await _tap(tester, '验证并保存');
    expect(files.writes, isEmpty);
    expect(find.text('请输入 TMDB 访问令牌'), findsWidgets);
    await tester.enterText(find.byType(TextField), 'invalid-placeholder');
    await _tap(tester, '验证并保存');
    expect(files.writes, ['invalid-placeholder']);
    expect(find.text(_bundled), findsOneWidget);
    expect(find.text('清除令牌'), findsNothing);
    expect(find.text('请检查 TMDB 访问令牌'), findsWidgets);
  });

  for (final apple in [false, true]) {
    testWidgets(
      'TV cancel returns focus to clear and Back restores launcher apple=$apple',
      (tester) async {
        final files = _Access(hasBundledToken: true, hasPersonalToken: true);
        await _mount(tester, files, apple: apple);
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: apple ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        final select = apple
            ? LogicalKeyboardKey.enter
            : LogicalKeyboardKey.select;
        final launcher = FocusManager.instance.primaryFocus;
        await press(select);
        expect(
          tester
              .widget<TvKeyboardTarget>(find.byType(TvKeyboardTarget))
              .sensitive,
          isTrue,
        );
        await press(LogicalKeyboardKey.arrowDown);
        await press(LogicalKeyboardKey.arrowDown);
        final trigger = FocusManager.instance.primaryFocus;
        await press(select);
        expect(find.text(_restore), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(trigger));
        expect(files.writes, isEmpty);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(launcher));
      },
    );
  }
}
