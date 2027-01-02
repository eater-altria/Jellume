import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/connect/state.dart';
import 'package:jellume/core/xunlei_subtitles.dart';
import 'package:jellume/player/subtitle_search.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/player/player_page.dart' show showPlaybackMenuSheet;
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/models.dart' show Server;
import 'package:jellume/ui/mobile_shell.dart';
import 'package:jellume/ui/connect/television.dart';
import 'package:jellume/ui/connect/input.dart';
import 'package:jellume/ui/connect/navigation.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

part 'connect_navigation_guards.dart';

class _Subtitles extends Fake implements XunleiSubtitles {
  final calls = <String>[];
  @override
  Future<List<SubtitleRelease>> search(String query, RequestScope work) async {
    calls.add(query);
    return [];
  }

  @override
  void close() {}
}

class _Host extends ChangeNotifier implements ConnectTelevision {
  @override
  int pairingRevision = 0;
  @override
  String get name => 'Fixture';
  @override
  String? get address => null;
  @override
  String? get errorCode => null;
  @override
  List<String> get addresses => [];
  @override
  bool get enabled => false;
  @override
  bool get listening => false;
  @override
  bool get accepting => false;
  @override
  int get onlineCount => devices.length;
  @override
  final devices = <ConnectDevice>[];
  bool requested = false;
  @override
  Future<void> showPairing({bool inputOnly = false}) async {
    requested = inputOnly;
  }

  @override
  void hidePairing() {}
  void pair() {
    devices.add(
      const ConnectDevice(
        id: 'one',
        name: 'Phone',
        type: 'web',
        online: true,
        permissions: {ConnectPermission.textInput},
      ),
    );
    pairingRevision++;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Bus implements ConnectBus {
  @override
  final _Host host = _Host();
  @override
  VoidCallback blockRemote() {
    blocked = true;
    return () => blocked = false;
  }

  _Bus(this.app);
  @override
  final AppState app;
  @override
  ConnectPlayer? get player => null;
  @override
  bool get television => true;
  @override
  bool blocked = false;
  @override
  final state = <String, dynamic>{};
  final handlers = <String, ConnectHandler>{};
  @override
  VoidCallback bind(
    String namespace,
    ConnectHandler handler, {
    void Function(String)? disconnected,
  }) {
    handlers[namespace] = handler;
    return () => handlers.remove(namespace);
  }

  @override
  void publish(String section, Json? value) => state[section] = value;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  Future<Json> key(
    String key, {
    int? revision,
    bool browser = false,
    Set<ConnectPermission> permissions = connectPermissions,
  }) async => handlers['navigation']!(
    ConnectCommand(
      'test',
      'navigation.key',
      {'key': key, 'revision': revision ?? state['navigation']['revision']},
      RequestScope(),
      permissions,
      browser: browser,
    ),
  );
}

Matcher fails(String code) =>
    throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', code));

void main() {
  _guardTests();
  testWidgets(
    'Remote actions follow TV focus, long presses, modal and permission boundaries',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final bus = _Bus(AppState(await SharedPreferences.getInstance()));
      final nav = ConnectNavigation(bus);
      final target = FocusNode();
      final controller = TextEditingController(text: 'hello');
      addTearDown(() {
        nav.dispose();
        bus.app.dispose();
        controller.dispose();
        target.dispose();
      });
      int taps = 0, held = 0;
      await tester.pumpWidget(
        ConnectScope(
          bus: bus,
          child: TvMode(
            enabled: true,
            child: MaterialApp(
              navigatorObservers: [nav],
              home: Scaffold(
                body: ConnectNavigationArea(
                  child: Column(
                    children: [
                      TvLongPress(
                        onTap: () => taps++,
                        onLongPress: () => held++,
                        child: TextButton(
                          autofocus: true,
                          onPressed: () => taps++,
                          child: const Text('one'),
                        ),
                      ),
                      ConnectPhysicalOnly(
                        child: TextButton(
                          onPressed: () => taps++,
                          child: const Text('local'),
                        ),
                      ),
                      TvKeyboardTarget(
                        label: 'field',
                        controller: controller,
                        focusNode: target,
                        connectField: ConnectField.search,
                        child: const Text('field'),
                      ),
                      TvKeyboardTarget(
                        label: 'secret',
                        controller: controller,
                        sensitive: true,
                        connectField: ConnectField.text,
                        child: const Text('private'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> press(String key) async {
        final result = bus.key(key);
        await tester.pumpAndSettle();
        await result;
      }

      await expectLater(bus.key('invalid'), fails('invalid'));
      final pending = bus.key('longSelect');
      await expectLater(bus.key('select'), fails('busy'));
      await tester.pumpAndSettle();
      await pending;
      expect(held, 1);
      expect(taps, 0);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await expectLater(bus.key('select'), fails('busy'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      expect(taps, 1);
      await press('select');
      expect(taps, 2);
      await press('down');
      await expectLater(bus.key('select'), fails('forbidden'));
      await press('down');
      expect(target.hasPrimaryFocus, isTrue);
      expect(bus.state['input']['currentText'], 'hello');
      await expectLater(
        Future<Json>.sync(
          () => bus.handlers['input']!(
            ConnectCommand('one', 'input.request', {}, RequestScope(), {
              ConnectPermission.navigation,
            }),
          ),
        ),
        fails('forbidden'),
      );
      final old = bus.state['navigation']['revision'] as int;
      await press('select');
      expect(find.byType(AlertDialog), findsOneWidget);
      await expectLater(bus.key('select', revision: old), fails('stale'));
      await bus.handlers['input']!(
        ConnectCommand(
          'one',
          'input.submit',
          {
            'inputSessionId': bus.state['input']['inputSessionId'],
            'revision': bus.state['input']['revision'],
            'text': 'かな',
            'selection': {'base': 0, 'extent': 2},
          },
          RequestScope(),
          {ConnectPermission.textInput},
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.text, 'かな');
      expect(bus.state['input'], isNull);
      await press('down');
      expect(bus.state['input'], isNull);
      await expectLater(bus.key('select'), fails('forbidden'));
      bus.blocked = true;
      await expectLater(bus.key('back'), fails('forbidden'));
      expect(taps, 2);
    },
  );

  testWidgets(
    'TV subtitle drafts never start requests and lose access on media changes',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final bus = _Bus(AppState(await SharedPreferences.getInstance()));
      final nav = ConnectNavigation(bus);
      final service = _Subtitles();
      var current = true;
      addTearDown(() {
        nav.dispose();
        bus.app.dispose();
        bus.host.dispose();
      });
      await tester.pumpWidget(
        ConnectScope(
          bus: bus,
          child: TvMode(
            enabled: true,
            child: MaterialApp(
              navigatorObservers: [nav],
              home: Scaffold(
                body: SubtitleSearch(
                  initialQuery: '电影',
                  service: service,
                  isCurrent: () => current,
                  onSelected: (_) => fail('unexpected download'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find
          .descendant(
            of: find.byType(TvKeyboardTarget),
            matching: find.byType(FocusableActionDetector),
          )
          .first;
      final element = tester.element(field);
      FocusManager.instance.rootScope.traversalDescendants
          .firstWhere(
            (node) =>
                node.context
                    ?.findAncestorWidgetOfExactType<
                      FocusableActionDetector
                    >() ==
                element.widget,
          )
          .requestFocus();
      await tester.pumpAndSettle();
      expect(bus.state['input']['fieldType'], 'subtitle');
      const rights = {
        ConnectPermission.textInput,
        ConnectPermission.playbackInfo,
        ConnectPermission.playbackControl,
      };
      Future<Json> send(
        String action, {
        Set<ConnectPermission> permissions = rights,
      }) async => bus.handlers['input']!(
        ConnectCommand(
          'one',
          'input.$action',
          {
            'inputSessionId': bus.state['input']['inputSessionId'],
            'revision': bus.state['input']['revision'],
            'text': '电影 第二季',
            'selection': {'base': 2, 'extent': 2},
          },
          RequestScope(),
          permissions,
        ),
      );
      await expectLater(
        send('edit', permissions: {ConnectPermission.textInput}),
        fails('forbidden'),
      );
      await send('edit');
      await tester.pumpAndSettle();
      expect(service.calls, isEmpty);
      await send('submit');
      await tester.pumpAndSettle();
      expect(service.calls, ['电影 第二季']);
      await bus.handlers['input']!(
        ConnectCommand('one', 'input.request', {}, RequestScope(), rights),
      );
      current = false;
      await expectLater(send('submit'), fails('noInput'));
      expect(service.calls, hasLength(1));
    },
  );
  for (final apple in [false, true]) {
    testWidgets(
      'Search QR restores focus, submits once and rejects stale events (apple=$apple)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final api = FixtureApi();
        final app = FixtureApp(await SharedPreferences.getInstance(), api);
        app.settings['defaultModule'] = 2;
        final bus = _Bus(app);
        final nav = ConnectNavigation(bus);
        addTearDown(() {
          nav.dispose();
          app.dispose();
          bus.host.dispose();
        });
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: ConnectScope(
              bus: bus,
              child: TvMode(
                enabled: true,
                appleTv: apple,
                child: MaterialApp(
                  theme: tvTheme(ThemeData()),
                  navigatorObservers: [nav],
                  home: const MobileShell(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> press(String key) async {
          final result = bus.key(key);
          await tester.pumpAndSettle();
          await result;
        }

        expect(bus.state['navigation']['page'], 'search');
        await press('search');
        expect(bus.state['input']['fieldType'], 'search');
        Json data() => {
          'inputSessionId': bus.state['input']['inputSessionId'],
          'revision': bus.state['input']['revision'],
          'text': '喜剧',
          'selection': {'base': 2, 'extent': 2},
        };
        Future<Json> send(String key, Json payload) async =>
            bus.handlers['input']!(
              ConnectCommand('one', 'input.$key', payload, RequestScope(), {
                ConnectPermission.textInput,
              }),
            );
        final old = data();
        await press('right');
        expect(bus.state['input'], isNull);
        await expectLater(bus.key('select'), fails('forbidden'));
        await tester.sendKeyEvent(
          LogicalKeyboardKey.select,
          platform: apple ? 'ios' : 'android',
        );
        await tester.pumpAndSettle();
        expect(find.byType(TvConnectPage), findsOneWidget);
        expect(bus.host.requested, isTrue);
        bus.host.pair();
        await tester.pumpAndSettle();
        expect(find.byType(TvConnectPage), findsNothing);
        expect(bus.blocked, isFalse);
        expect(bus.state['input']['fieldType'], 'search');
        await expectLater(send('edit', old), fails('stale'));
        await send('edit', data());
        await tester.pumpAndSettle();
        expect(
          api.calls.where((c) => c.params.containsKey('SearchTerm')),
          isEmpty,
        );
        await send('submit', data());
        await tester.pumpAndSettle();
        expect(
          api.calls.where(
            (c) =>
                c.params['SearchTerm'] == '喜剧' &&
                c.params['IncludeItemTypes'] == 'Movie,Series,BoxSet',
          ),
          hasLength(1),
        );
        expect(bus.state['input'], isNull);
        await press('back');
        await press('left');
        await expectLater(bus.key('select'), fails('forbidden'));
        await press('right');
        await press('right');
        await press('right');
        await press('select');
        expect(bus.state['navigation']['page'], 'settings');
        await press('down');
        await press('select');
        expect(bus.state['navigation']['page'], 'settings');
        await expectLater(bus.key('select'), fails('forbidden'));
      },
    );
  }
}
