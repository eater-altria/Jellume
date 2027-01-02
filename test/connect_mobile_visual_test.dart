import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jellume/core/models.dart' show MediaPage, MediaItem, Server;
import 'package:jellume/ui/components.dart' show AppScope;
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/connect/mobile.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/connect/tabs.dart';
import 'package:jellume/ui/tab_bar_glass.dart';
import 'package:jellume/ui/theme.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
// The public layout object does not expose the native device's edge signal.
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/widgets/surfaces/vertical_bar_regions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/connect_screens.dart';
import 'support/fixture_api.dart' show FixtureApp, FixtureApi;

class _ResumeApp extends FixtureApp {
  _ResumeApp(SharedPreferences preferences) : super(preferences, FixtureApi()) {
    servers = [
      const Server(
        id: 'fixture',
        name: 'Fixture',
        address: 'https://fixture.invalid',
        protocol: 'jellyfin',
        userId: 'demo',
        userName: 'Viewer',
        token: 'test',
        deviceId: 'test',
        remoteServerId: 'test-host',
      ),
    ];
  }

  void clearAccount() {
    servers = [];
    notifyListeners();
  }

  @override
  Future<MediaPage> resumePage(
    Server server,
    int offset,
    RequestScope scope,
  ) async => MediaPage([
    for (final id in ['one', 'two'])
      MediaItem({
        'Id': id,
        'Name': id == 'one' ? '海边的夏天' : '北方的灯塔',
        'Type': 'Movie',
        'RunTimeTicks': 63000000000,
        'UserData': {'PlaybackPositionTicks': 24000000000},
      }),
  ], 2);
}

class _Fake extends ChangeNotifier implements ConnectController {
  @override
  ConnectStatus status = ConnectStatus.connected;
  @override
  bool get connected => status == ConnectStatus.connected;
  @override
  String? get code =>
      status == ConnectStatus.awaitingApproval ? '123456' : null;
  @override
  String? get errorCode => null;
  @override
  final devices = const [
    ConnectDevice(
      id: 'a',
      name: '客厅 Apple TV',
      type: 'tvOS',
      online: true,
      remembered: true,
    ),
    ConnectDevice(id: 'b', name: 'Bedroom', type: 'Android TV', online: true),
  ];
  @override
  ConnectDevice? get device => connected ? devices.first : null;
  @override
  Set<ConnectPermission> permissions = connectPermissions;
  @override
  final Json state = {
    'navigation': {
      'actions': [
        'back',
        'home',
        'select',
        'longSelect',
        'up',
        'down',
        'left',
        'right',
        'search',
      ],
      'revision': 5,
    },
  };
  Future<Json> Function(Json)? page, thumbnail;
  final thumbCalls = <Json>[];
  final sent = <(String, Json)>[];
  Completer<Json>? edit;
  String? paired, reconnected, forgotten;
  @override
  Future<void> pair(String link) async {
    paired = link;
  }

  @override
  Future<void> reconnect(String id) async {
    reconnected = id;
  }

  @override
  Future<void> forget(String id) async {
    forgotten = id;
  }

  @override
  Future<Json> sendScoped(String action, Json payload, RequestScope scope) =>
      send(action, payload);
  @override
  Future<Json> send(String action, [Json payload = const {}]) async {
    if (action == 'queue.thumbnail') {
      thumbCalls.add(payload);
      return await thumbnail?.call(payload) ?? {};
    }
    sent.add((action, payload));
    if (action == 'queue.page' && page != null) return page!(payload);
    if (action == 'input.edit' && edit != null) return edit!.future;
    return {'revision': 1};
  }

  @override
  Future<void> discover() async {
    discoveries++;
  }

  int discoveries = 0, stops = 0, disconnects = 0;
  @override
  Future<void> stopDiscovery() async => stops++;
  @override
  Future<void> disconnect() async => disconnects++;
  void publish() => notifyListeners();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  void play() {
    state['playback'] = {
      'playbackId': 'movie',
      'title': '海边的夏天',
      'year': 2026,
      'resolution': '4K',
      'playing': true,
      'positionMs': 2800000,
      'durationMs': 8400000,
      'seekable': true,
      'actions': [
        for (final a in [
          'seek',
          'next',
          'previous',
          'setPlaying',
          'audio',
          'subtitle',
          'rate',
          'danmaku',
          'setting',
          'audioDelay',
          'subtitleDelay',
        ])
          'playback.$a',
      ],
      'subtitleId': 'sub',
      'audioId': 'a',
      'subtitleTracks': [
        {'id': 'off', 'label': '关闭'},
        {'id': 'sub', 'label': '简体中文'},
      ],
      'audioTracks': [
        {'id': 'a', 'label': '日本語', 'codec': 'AAC', 'channels': '5.1'},
      ],
      'danmaku': true,
      'settings': [
        {
          'id': 'danmaku.size',
          'value': 24,
          'label': '字号',
          'min': 12,
          'max': 48,
          'step': 1,
        },
      ],
    };
    state['queue'] = {
      'revision': 7,
      'currentId': 'a',
      'mode': 'sequential',
      'modes': ['sequential', 'shuffle'],
      'items': [
        {'id': 'a', 'title': '海边的夏天'},
        for (int i = 1; i < 10; i++)
          {'id': 'q$i', 'title': '北方的灯塔', 'subtitle': 'S01 E$i'},
      ],
    };
    publish();
  }

  void input({bool sensitive = false}) {
    state['input'] = {
      'inputSessionId': 'field',
      'isSensitive': sensitive,
      'label': '搜索',
      'currentText': '',
      'selection': {'base': 0, 'extent': 0},
      'revision': 0,
      'maxLength': 100,
      'submitAction': 'search',
    };
    publish();
  }
}

class _EmptyDiscovery extends _Fake implements ConnectDiscoveryStatus {
  @override
  bool localNetworkDenied = false;
  @override
  String? get errorCode => status == ConnectStatus.error ? 'network' : null;
  @override
  List<ConnectDevice> get devices => const [];
  @override
  ConnectDevice? get device => null;
}

class _Bus implements ConnectBus {
  _Bus(this.app, this.client);
  @override
  ConnectPlayer? get player => null;
  @override
  bool get television => false;
  @override
  final AppState app;
  @override
  final _Fake client;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WriteFailure extends Fake implements SharedPreferences {
  _WriteFailure(this.failWithException);
  final bool failWithException;

  @override
  String? getString(String key) => null;
  @override
  int? getInt(String key) => null;
  @override
  double? getDouble(String key) => null;
  @override
  bool? getBool(String key) => null;
  @override
  Future<bool> setBool(String key, bool value) async {
    if (failWithException) throw StateError('private platform diagnostic');
    return false;
  }
}

const key = ValueKey('capture');
Future<void> _mount(
  WidgetTester t,
  _Fake c, {
  Size size = const Size(390, 844),
  double scale = 1,
  Brightness brightness = Brightness.light,
  String lang = 'zh-Hans',
  String testFont = 'RemoteTest',
  bool settings = false,
  SharedPreferences? preferences,
  JellumeStrip? strip,
  VoidCallback? browse,
  AppState? app,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final bus = _Bus(
    app ?? AppState(preferences ?? await SharedPreferences.getInstance()),
    c,
  );
  final theme = createAppTheme(
    Color(AppState.defaults['accentColor'] as int),
    brightness,
  );
  await t.pumpWidget(
    RepaintBoundary(
      key: key,
      child: ConnectScope(
        bus: bus,
        browseLibrary: browse,
        child: AppScope(
          state: bus.app,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: testFont),
            ),
            locale: appLocale(lang),
            supportedLocales: appSupportedLocales,
            localizationsDelegates: const [
              AppStrings.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  padding: strip == null
                      ? const EdgeInsets.only(top: 32, bottom: 14)
                      : EdgeInsets.only(right: strip.width, bottom: 34),
                ),
                child: liquid.GlassVerticalBar(
                  data: strip,
                  child: settings
                      ? const ConnectSettingsPage()
                      : const ConnectPage(),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder f) async {
  await t.tap(f.last);
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'reopen retries discovery, only explicit denial hints at settings',
    (t) async {
      final c = _EmptyDiscovery()..status = ConnectStatus.error;
      await _mount(t, c);
      expect(c.discoveries, 1);
      expect(find.textContaining('本地网络访问受限'), findsNothing);
      c.localNetworkDenied = true;
      c.publish();
      await t.pumpAndSettle();
      expect(find.textContaining('本地网络访问受限'), findsOneWidget);
      expect(find.byTooltip('扫码连接').hitTestable(), findsOneWidget);
      await tap(t, find.text('重新查找'));
      expect(c.discoveries, 2);
    },
  );

  testWidgets('portrait tablet keeps the remote, playback and queue in reach', (
    t,
  ) async {
    final c = _Fake()..play();
    await _mount(t, c, size: const Size(834, 1210));
    expect(t.getCenter(find.byType(Slider)).dy, greaterThan(635));
    expect(find.text('字幕').hitTestable(), findsOneWidget);
    await tap(t, find.byIcon(Icons.settings_remote_outlined));
    final home = find.byTooltip('首页');
    expect(t.getCenter(home).dy, greaterThan(695));
    expect(find.text('海边的夏天').hitTestable(), findsOneWidget);
    await tap(t, find.byIcon(Icons.format_list_bulleted_rounded));
    final card = t.getRect(find.byKey(const ValueKey('queue-now-playing')));
    expect(card.width, inInclusiveRange(600, 700));
    expect(
      t.getTopLeft(find.byKey(const ValueKey('queue-edit'))).dy,
      greaterThan(card.bottom),
    );
    t.view.physicalSize = const Size(1210, 834);
    await t.pumpAndSettle();
    final landscapeCard = t.getRect(
      find.byKey(const ValueKey('queue-now-playing')),
    );
    expect(
      t.getCenter(find.byKey(const ValueKey('queue-edit'))).dx,
      greaterThan(landscapeCard.right),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'short queue editing leaves two complete removal targets above tabs',
    (t) async {
      final c = _Fake()..play();
      await _mount(t, c, size: const Size(320, 568));
      await tap(t, find.byIcon(Icons.format_list_bulleted_rounded));
      final handles = find.byType(ReorderableDragStartListener);
      expect(
        t.getBottomLeft(handles.at(1)).dy,
        lessThanOrEqualTo(t.getTopLeft(find.byType(TabBarGlass)).dy),
      );
      await tap(t, find.text('编辑'));
      final targets = find.byTooltip('移除').hitTestable();
      expect(targets.evaluate().length, greaterThanOrEqualTo(2));
      expect(
        t.getBottomLeft(targets.at(1)).dy,
        lessThanOrEqualTo(t.getTopLeft(find.byType(TabBarGlass)).dy),
      );
    },
  );

  testWidgets('narrow remote keeps the four transport tools aligned', (
    t,
  ) async {
    final c = _Fake()..play();
    // The default Ahem test font paints every Latin glyph one em wide.
    // Use the bundled proportional font to exercise the English labels.
    await t.runAsync(() async {
      final font = File(
        'tvos/Runner/SubtitleResources/Fonts/NotoSansSC-Regular.otf',
      );
      await (FontLoader(
        'TransportTest',
      )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
    });
    await _mount(
      t,
      c,
      size: const Size(320, 568),
      lang: 'en',
      testFont: 'TransportTest',
    );
    final audio = find.text('Audio');
    expect(audio.hitTestable(), findsOneWidget);
    expect(t.widget<Text>(audio).semanticsLabel, 'Audio tracks');
    expect(
      t.getTopLeft(audio).dy,
      closeTo(t.getTopLeft(find.text('Speed')).dy, 1),
    );
    expect(
      t.getBottomLeft(audio).dy,
      lessThan(t.getTopLeft(find.byType(TabBarGlass)).dy),
    );
    await tap(t, audio);
    expect(find.text('Audio tracks'), findsOneWidget);
  });

  testWidgets('discovery waits for a result before showing no devices', (
    t,
  ) async {
    final c = _EmptyDiscovery()..status = ConnectStatus.discovering;
    await _mount(t, c);
    expect(find.text('正在查找电视'), findsOneWidget);
    expect(find.text('未发现设备'), findsNothing);
    c.status = ConnectStatus.disconnected;
    c.publish();
    await t.pumpAndSettle();
    expect(find.text('未发现设备'), findsOneWidget);
    expect(find.text('正在查找电视'), findsNothing);
  });

  testWidgets(
    'Duo uses the native strip and masks the entire window during input',
    (t) async {
      final regions = VerticalBarRegions.instance;
      regions.debugReset();
      addTearDown(regions.debugReset);
      regions.edge.value = liquid.GlassVerticalBarEdge.trailing;
      final c = _Fake()..play();
      await _mount(
        t,
        c,
        size: const Size(466, 678),
        strip: const JellumeStrip(
          edge: liquid.GlassVerticalBarEdge.trailing,
          width: 84,
          top: 170,
        ),
      );
      expect(find.byType(TabBarGlass), findsNothing);
      final tab = find.byType(JellumeTabs);
      expect(t.widget<JellumeTabs>(tab).vertical, isTrue);
      final queue = find.descendant(
        of: tab,
        matching: find.byIcon(Icons.format_list_bulleted_rounded),
      );
      expect(t.getRect(queue.first).left, greaterThanOrEqualTo(382));
      await tap(t, queue.hitTestable());
      expect(t.widget<JellumeTabs>(tab).selected, 2);
      c.input();
      await t.pumpAndSettle();
      final barrier = find.descendant(
        of: find.byType(ConnectPage),
        matching: find.byType(ModalBarrier),
      );
      expect(t.getSize(barrier), const Size(466, 678));
      expect(queue.hitTestable(), findsNothing);
      await t.tapAt(const Offset(428, 400));
      await t.pumpAndSettle();
      expect(t.widget<JellumeTabs>(tab).selected, 2);
      expect(find.byType(EditableText), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'short portrait layouts keep playback visible across the old size boundary',
    (t) async {
      final c = _Fake()..play();
      await _mount(t, c, size: const Size(360, 668));
      await tap(t, find.byIcon(Icons.settings_remote_outlined));
      double? previous;
      for (final height in [
        656.0,
        660.0,
        664.0,
        668.0,
        672.0,
        676.0,
        680.0,
        684.0,
        688.0,
      ]) {
        t.view.physicalSize = Size(360, height);
        await t.pumpAndSettle();
        final title = find.text('海边的夏天');
        final top = t.getTopLeft(find.byTooltip('首页')).dy;
        if (previous != null) expect((top - previous).abs(), lessThan(12));
        previous = top;
        expect(
          t.getBottomLeft(title).dy,
          lessThan(t.getTopLeft(find.byType(TabBarGlass)).dy),
        );
        expect(t.takeException(), isNull);
      }
    },
  );

  testWidgets('touch, repeat, revision changes and mode preference', (t) async {
    final c = _Fake();
    await _mount(t, c);
    await t.tap(find.byIcon(Icons.keyboard_arrow_up).first);
    expect(c.sent.single.$1, 'navigation.key');
    expect(c.sent.single.$2, {'key': 'select', 'revision': 5});
    await tap(t, find.byTooltip('方向键模式'));
    expect(
      (await SharedPreferences.getInstance()).getBool('connect.directional'),
      true,
    );
    final gesture = await t.startGesture(
      t.getCenter(find.byIcon(Icons.keyboard_arrow_up)),
    );
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 340));
    expect(c.sent.last.$2['key'], 'up');
    final n = c.sent.length;
    c.state['navigation']['revision'] = 9;
    c.publish();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await gesture.up();
    expect(c.sent.length, n);
  });
  testWidgets('leaving and re-entering an armed pad cannot select or repeat', (
    t,
  ) async {
    final c = _Fake();
    await _mount(t, c);
    final pad = find.byKey(const ValueKey('connect-gesture-area'));
    final center = t.getCenter(pad);
    final drag = await t.startGesture(center);
    await t.pump(const Duration(milliseconds: 650));
    await drag.moveTo(t.getRect(pad).topCenter - const Offset(0, 10));
    await t.pump();
    await drag.moveTo(center + const Offset(85, 0));
    await t.pump(const Duration(milliseconds: 600));
    await drag.up();
    await t.pumpAndSettle();
    expect(c.sent, isEmpty);
    await t.longPress(pad);
    expect(c.sent.single.$2['key'], 'longSelect');
    c.sent.clear();
    await tap(t, find.byTooltip('方向键模式'));
    final circle = t.getRect(pad);
    final hold = await t.startGesture(circle.topCenter + const Offset(0, 3));
    await hold.moveBy(const Offset(0, -8));
    await t.pump(const Duration(milliseconds: 950));
    await hold.up();
    await t.pumpAndSettle();
    expect(c.sent, isEmpty);
  });

  for (final classic in [false, true]) {
    testWidgets('a second pointer disarms the whole pad, classic=$classic', (
      t,
    ) async {
      final c = _Fake();
      await _mount(t, c);
      if (classic) await tap(t, find.byTooltip('方向键模式'));
      final pad = find.byKey(const ValueKey('connect-gesture-area'));
      final first = await t.startGesture(
        t.getRect(pad).topCenter + const Offset(0, 30),
      );
      final second = await t.startGesture(t.getCenter(pad));
      await t.pump();
      await second.up();
      await t.pump(const Duration(milliseconds: 920));
      await first.up();
      await t.pumpAndSettle();
      expect(c.sent, isEmpty);
      await t.tapAt(t.getCenter(pad));
      await t.pumpAndSettle();
      expect(c.sent.single.$2['key'], 'select');
    });
  }
  testWidgets('a held direction cannot resume after app suspension', (t) async {
    final c = _Fake();
    await _mount(t, c);
    await tap(t, find.byTooltip('方向键模式'));
    final gesture = await t.startGesture(
      t.getCenter(find.byIcon(Icons.keyboard_arrow_up)),
    );
    await t.pump(const Duration(milliseconds: 600));
    expect(c.sent, isNotEmpty);
    final before = c.sent.length;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump(const Duration(seconds: 1));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(milliseconds: 700));
    await gesture.up();
    await t.pumpAndSettle();
    expect(c.sent.length, before);
  });
  testWidgets('IME composition, UTF16 selection, expiry and sensitive fields', (
    t,
  ) async {
    final c = _Fake();
    await _mount(t, c);
    c.input(sensitive: true);
    await t.pump();
    expect(find.byType(TextField), findsNothing);
    c.input();
    await t.pumpAndSettle();
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await t.pump(const Duration(milliseconds: 500));
    expect(c.sent, isEmpty);
    await t.enterText(find.byType(TextField), '你🙂');
    await t.pump(const Duration(milliseconds: 200));
    expect(c.sent.single.$2['selection'], {'base': 3, 'extent': 3});
    await t.enterText(find.byType(TextField), '不会发送');
    c.state.remove('input');
    c.publish();
    await t.pumpAndSettle();
    expect(c.sent.length, 1);
  });
  testWidgets('release seeks once and queue uses stable ids', (t) async {
    final c = _Fake()..play();
    await _mount(t, c);
    final g = await t.startGesture(t.getCenter(find.byType(Slider)));
    await g.moveBy(const Offset(50, 0));
    c.state['playback']['positionMs'] = 100;
    c.publish();
    await t.pump();
    expect(c.sent, isEmpty);
    await g.up();
    await t.pumpAndSettle();
    expect(c.sent.single.$1, 'playback.seek');
    expect(c.sent.single.$2['positionMs'], greaterThan(4200000));
    await tap(t, find.text('播放队列'));
    await tap(t, find.text('S01 E2'));
    expect(c.sent.last.$1, 'queue.play');
    expect(c.sent.last.$2, {'id': 'q2', 'revision': 7});
  });

  testWidgets(
    'cancelling a slider drag restores the authoritative clock without a seek',
    (t) async {
      final c = _Fake()..play();
      c.state['playback']['playing'] = false;
      await _mount(t, c);
      final slider = find.byType(Slider);
      final drag = await t.startGesture(t.getCenter(slider));
      await drag.moveBy(const Offset(62, 0));
      await t.pump();
      expect(t.widget<Slider>(slider).value, greaterThan(4200000));
      await drag.cancel();
      await t.pumpAndSettle();
      expect(c.sent, isEmpty);
      expect(t.widget<Slider>(slider).value, 2800000);
      await t.tapAt(t.getCenter(slider));
      await t.pumpAndSettle();
      expect(c.sent.single.$1, 'playback.seek');
    },
  );

  testWidgets(
    'a packet between touch and paint cannot redirect a playback intent',
    (t) async {
      final c = _Fake()..play();
      await _mount(t, c);
      final pause = t
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '暂停',
            ),
          )
          .onPressed!;
      c.state['playback']['playing'] = false;
      c.publish();
      pause();
      expect(c.sent.single.$2['playing'], isFalse);
      c.sent.clear();
      final slider = find.byType(Slider);
      final drag = await t.startGesture(t.getCenter(slider));
      await drag.moveBy(const Offset(40, 0));
      c.state['playback']['playbackId'] = 'next';
      c.publish();
      pause();
      await drag.up();
      await t.pumpAndSettle();
      pause();
      expect(c.sent, isEmpty);
      await tap(t, find.byTooltip('播放'));
      expect(c.sent.single.$2, {'playbackId': 'next', 'playing': true});
    },
  );
  for (final overlay in [false, true]) {
    testWidgets(
      'slider cannot commit across an interruption, keyboard=$overlay',
      (t) async {
        final c = _Fake()..play();
        await _mount(t, c);
        final drag = await t.startGesture(t.getCenter(find.byType(Slider)));
        await drag.moveBy(const Offset(75, 0));
        await t.pump();
        if (overlay) {
          c.input();
          await t.pump();
          expect(find.byType(TextField), findsOneWidget);
        } else {
          c.state['playback']['seekable'] = false;
          c.publish();
          await t.pump();
          c.state['playback']['seekable'] = true;
          c.publish();
          await t.pump();
        }
        await drag.up();
        await t.pumpAndSettle();
        expect(c.sent.where((call) => call.$1 == 'playback.seek'), isEmpty);
      },
    );
  }
  testWidgets('scaled landscape and small settings', (t) async {
    for (final size in [
      const Size(320, 568),
      const Size(740, 350),
      const Size(1024, 768),
    ]) {
      await _mount(t, _Fake()..play(), size: size, scale: 1.8);
      expect(t.takeException(), isNull);
    }
  });
  testWidgets('swipes, diagonal hits, disabled actions and rotation', (
    t,
  ) async {
    final c = _Fake()..play();
    await _mount(t, c, size: const Size(844, 390));
    await tap(t, find.text('遥控器'));
    final start = t.getCenter(find.byIcon(Icons.keyboard_arrow_up));
    await t.dragFrom(start + const Offset(0, 45), const Offset(0, -80));
    await t.pump(const Duration(milliseconds: 360));
    expect(c.sent.first.$2['key'], 'up');
    await tap(t, find.byTooltip('方向键模式'));
    final center = t.getCenter(find.text('确认'));
    await t.tapAt(center + const Offset(58, 45));
    await t.pump();
    expect(c.sent.last.$2['key'], 'right');
    final count = c.sent.length;
    c.permissions = {ConnectPermission.playbackInfo};
    c.publish();
    await t.pumpAndSettle();
    expect(find.text('电视暂不可操作'), findsOneWidget);
    await t.tapAt(center);
    expect(c.sent.length, count);
  });
  testWidgets(
    'over-limit emoji paste stays editable until its UTF-16 range fits',
    (t) async {
      final c = _Fake()..input();
      c.state['input']['maxLength'] = 5;
      await _mount(t, c);
      final field = find.byType(TextField);
      await t.enterText(field, '👩‍🚀星');
      await t.pump(const Duration(milliseconds: 230));
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      expect(c.sent, isEmpty);
      expect(t.widget<TextField>(field).controller!.text, '👩‍🚀星');
      expect(find.text('文字过长，请缩短后再发送。'), findsOneWidget);
      await t.enterText(field, '👩‍🚀');
      await t.pump(const Duration(milliseconds: 230));
      expect(c.sent.single.$2['text'], '👩‍🚀');
      expect(c.sent.single.$2['selection'], {'base': 5, 'extent': 5});
      expect(find.text('文字过长，请缩短后再发送。'), findsNothing);
    },
  );
  testWidgets(
    'TV rejection preserves the draft for correction and cancellation',
    (t) async {
      final c = _Fake()
        ..input()
        ..edit = Completer<Json>();
      c.state['input']['owner'] = 'mine';
      await _mount(t, c);
      final field = find.byType(TextField);
      await t.enterText(field, 'https://example.invalid/');
      await t.pump(const Duration(milliseconds: 200));
      c.edit!.completeError(const ConnectFailure('invalid'));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(field).controller!.text,
        'https://example.invalid/',
      );
      expect(find.text('请移除网址、文件路径或敏感信息后重试。'), findsOneWidget);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      expect(c.sent, hasLength(1));
      c.edit = null;
      await t.enterText(field, '修正');
      await t.pump(const Duration(milliseconds: 200));
      expect(c.sent.last.$2['text'], '修正');
      await tap(t, find.text('取消'));
      expect(c.sent.last.$1, 'input.cancel');
      expect(c.sent.last.$2, {'inputSessionId': 'field', 'revision': 1});
      expect(field, findsNothing);
    },
  );
  testWidgets('cancel queued behind a rejected edit still releases ownership', (
    t,
  ) async {
    final c = _Fake()
      ..input()
      ..edit = Completer<Json>();
    c.state['input']['owner'] = 'mine';
    await _mount(t, c);
    await t.enterText(find.byType(TextField), 'https://example.invalid/');
    await t.pump(const Duration(milliseconds: 200));
    await tap(t, find.text('取消'));
    expect(c.sent, hasLength(1));
    c.edit!.completeError(const ConnectFailure('invalid'));
    await t.pumpAndSettle();
    expect(c.sent.last.$1, 'input.cancel');
    expect(c.sent.last.$2, {'inputSessionId': 'field', 'revision': 0});
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets('another owner cancels a pending debounce before it can send', (
    t,
  ) async {
    final c = _Fake()..input();
    await _mount(t, c);
    await t.enterText(find.byType(TextField), '旧输入');
    c.state['input']['owner'] = 'other';
    c.publish();
    await t.pump();
    await t.pump(const Duration(milliseconds: 240));
    expect(c.sent, isEmpty);
    expect(find.byType(TextField), findsNothing);
    c.input();
    c.state['input']['inputSessionId'] = 'new';
    c.publish();
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '新输入');
    await t.pump(const Duration(milliseconds: 200));
    expect(c.sent.single.$2['inputSessionId'], 'new');
  });
  testWidgets('cancel waits for the last edit revision and hides input', (
    t,
  ) async {
    final c = _Fake()
      ..input()
      ..edit = Completer<Json>();
    await _mount(t, c);
    await t.enterText(find.byType(TextField), '朝');
    await t.pump(const Duration(milliseconds: 180));
    await tap(t, find.text('取消'));
    expect(c.sent.length, 1);
    c.edit!.complete({'revision': 8});
    await t.pumpAndSettle();
    expect(c.sent.last.$1, 'input.cancel');
    expect(c.sent.last.$2, {'inputSessionId': 'field', 'revision': 8});
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets('an explicit search submits the latest committed text once', (
    t,
  ) async {
    final c = _Fake()..input();
    await _mount(t, c);
    await t.enterText(find.byType(TextField), '字幕');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(c.sent.single.$1, 'input.submit');
    expect(c.sent.single.$2['text'], '字幕');
    c.state['input']['owner'] = 'other';
    c.publish();
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets('scan cancellation, scan pairing and saved device reconnect', (
    t,
  ) async {
    const channel = MethodChannel('app.altriayu.jellume/connect');
    final handler = t.binding.defaultBinaryMessenger;
    addTearDown(() => handler.setMockMethodCallHandler(channel, null));
    final c = _Fake()..status = ConnectStatus.disconnected;
    await _mount(t, c);
    handler.setMockMethodCallHandler(channel, (call) async => null);
    await tap(t, find.text('扫码连接'));
    expect(c.paired, isNull);
    handler.setMockMethodCallHandler(channel, (call) async => 'test-pairing');
    await tap(t, find.text('扫码连接'));
    expect(c.paired, 'test-pairing');
    await tap(t, find.text('客厅 Apple TV'));
    expect(c.reconnected, 'a');
  });
  testWidgets('technical subscription exists only while details are open', (
    t,
  ) async {
    final c = _Fake()..play();
    await _mount(t, c);
    await tap(t, find.byTooltip('更多操作'));
    await tap(t, find.text('播放技术信息'));
    expect(c.sent.single.$1, 'info.subscribe');
    expect(c.sent.single.$2['enabled'], true);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    expect(c.sent.last.$2['enabled'], false);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(c.sent.last.$2['enabled'], true);
    await tap(t, find.byTooltip('返回'));
    expect(c.sent.last.$2['enabled'], false);
  });
  testWidgets('full circular remote shortcut responds near its edge', (
    t,
  ) async {
    final c = _Fake();
    await _mount(t, c);
    final home = find.byTooltip('首页');
    final rect = t.getRect(home);
    expect(rect.size, const Size.square(76));
    await t.tapAt(rect.center + const Offset(29, 0));
    await t.pumpAndSettle();
    expect(c.sent.single.$2['key'], 'home');
  });
  testWidgets('foreground device picker starts a fresh discovery', (t) async {
    final c = _Fake()..status = ConnectStatus.disconnected;
    await _mount(t, c);
    expect(c.discoveries, 1);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(c.discoveries, 2);
  });
  testWidgets(
    'TV progress interpolates, pauses and remains locked during a drag',
    (t) async {
      final c = _Fake()..play();
      await _mount(t, c);
      c.state['playback']['positionMs'] = 5000;
      c.publish();
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(t.widget<Slider>(find.byType(Slider)).value, closeTo(5500, 30));
      c.state['playback']['playing'] = false;
      c.publish();
      await t.pumpAndSettle();
      expect(t.widget<Slider>(find.byType(Slider)).value, 5000);
    },
  );
  testWidgets(
    'queue reorder preserves the stable target, scroll offset and revision',
    (t) async {
      final c = _Fake()..play();
      c.state['queue']['currentId'] = 'q2';
      await _mount(t, c);
      await tap(t, find.text('播放队列'));
      final list = t.widget<SliverReorderableList>(
        find.byType(SliverReorderableList).first,
      );
      list.onReorderItem!(1, 0);
      expect(c.sent.single.$1, 'queue.move');
      expect(c.sent.single.$2, {'id': 'q4', 'beforeId': 'q3', 'revision': 7});
      await t.drag(find.byType(CustomScrollView), const Offset(0, -230));
      await t.pumpAndSettle();
      double offset() => t
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .pixels;
      final before = offset();
      expect(before, greaterThan(0));
      await tap(t, find.byIcon(Icons.settings_remote_outlined));
      await tap(t, find.byIcon(Icons.format_list_bulleted_rounded));
      expect(offset(), closeTo(before, 1));
    },
  );
  testWidgets('queue hero, editing and transport follow the TV', (t) async {
    final c = _Fake()..play();
    final queue = object(c.state['queue']);
    c.state['queue'] = {
      ...queue,
      'items': (queue['items'] as List).take(3).toList(),
    };
    await _mount(t, c);
    await tap(t, find.text('播放队列'));
    final card = find.byKey(const ValueKey('queue-now-playing'));
    final bounds = t.getRect(card);
    expect(bounds.left, closeTo(16, 1));
    expect(bounds.width / bounds.height, closeTo(1.56, .03));
    expect(find.text('2'), findsOneWidget);
    expect(find.text('从媒体库添加').hitTestable(), findsOneWidget);
    expect(find.byType(ReorderableDragStartListener), findsNWidgets(2));
    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
    await tap(t, find.byTooltip('暂停'));
    expect(c.sent.single.$1, 'playback.setPlaying');
    expect(c.sent.single.$2, {'playbackId': 'movie', 'playing': false});
    c.state['playback']['playing'] = false;
    c.publish();
    await t.pumpAndSettle();
    expect(find.text('已暂停'), findsOneWidget);
    await tap(t, find.byTooltip('播放'));
    expect(c.sent.last.$2['playing'], true);
    await tap(t, find.text('编辑'));
    expect(find.byTooltip('移除'), findsNWidgets(2));
    await tap(t, find.byTooltip('移除').first);
    expect(c.sent.last.$1, 'queue.remove');
    expect(c.sent.last.$2, {'id': 'q1', 'revision': 7});
    c.permissions = const {ConnectPermission.playbackInfo};
    c.publish();
    await t.pumpAndSettle();
    expect(find.byTooltip('移除'), findsNothing);
    expect(find.text('编辑'), findsNothing);
    expect(find.text('从媒体库添加'), findsNothing);
    expect(find.byTooltip('播放'), findsNothing);
    expect(find.byType(ReorderableDragStartListener), findsNothing);
    await tap(t, card);
    expect(find.byType(Slider), findsOneWidget);
  });

  testWidgets(
    'queue accommodates small screens, long titles and enlarged text',
    (t) async {
      for (final size in [
        const Size(320, 568),
        const Size(844, 390),
        const Size(1024, 768),
      ]) {
        final c = _Fake()..play();
        c.state['playback']['title'] = '一部名字很长的影片' * 10;
        await _mount(t, c, size: size, scale: 1.8);
        await tap(t, find.byIcon(Icons.format_list_bulleted_rounded));
        expect(
          find.byKey(const ValueKey('queue-now-playing'), skipOffstage: false),
          findsOneWidget,
          reason: 'queue at $size',
        );
        final edit = find.text('编辑', skipOffstage: false);
        expect(edit, findsOneWidget, reason: 'edit exists at $size');
        await Scrollable.ensureVisible(t.element(edit), alignment: .45);
        await t.pumpAndSettle();
        await tap(t, find.text('编辑'));
        expect(t.takeException(), isNull);
        expect(find.text('完成'), findsOneWidget);
      }
    },
  );
  for (final (name, size, dark, scale) in [
    ('normal', const Size(390, 844), false, 1.0),
    ('small', const Size(320, 568), false, 1.5),
    ('landscape', const Size(740, 360), true, 1.0),
    ('tablet', const Size(834, 1194), true, 1.0),
    ('dark', const Size(390, 844), true, 1.0),
  ]) {
    testWidgets('idle TV offers real account resume in $name', (t) async {
      if (captureConnectScreens) await loadConnectFonts(t);
      SharedPreferences.setMockInitialValues({});
      final app = _ResumeApp(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      final c = _Fake();
      await _mount(
        t,
        c,
        app: app,
        size: size,
        scale: scale,
        brightness: dark ? Brightness.dark : Brightness.light,
      );
      await tap(t, find.byIcon(Icons.play_circle_outline));
      expect(find.text('电视已连接'), findsOneWidget);
      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('剩余 1 小时 5 分钟'), findsWidgets);
      if (captureConnectScreens) {
        await t.runAsync(
          () => precacheImage(
            const AssetImage('assets/remote/connected.webp'),
            t.element(find.text('电视已连接')),
          ),
        );
        await t.pumpAndSettle();
        await captureConnectScreen(t, key, 'idle-$name');
      }
      expect(t.takeException(), isNull);
      if (name == 'normal') {
        expect(find.text('海边的夏天').hitTestable(), findsOneWidget);
        expect(find.text('剩余 1 小时 5 分钟').hitTestable(), findsWidgets);
        await tap(t, find.text('海边的夏天'));
        final request = c.sent
            .singleWhere((event) => event.$1 == 'media.play')
            .$2;
        expect(request['positionMs'], 2400000);
        expect(request['reference']['item'], 'one');
        expect(jsonEncode(request), isNot(contains('fixture.invalid')));
      }
    });
  }
  testWidgets('idle removes the resume shelf after account or grant loss', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final app = _ResumeApp(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    final c = _Fake();
    await _mount(t, c, app: app);
    await tap(t, find.byIcon(Icons.play_circle_outline));
    expect(find.text('海边的夏天'), findsOneWidget);
    c.permissions = {ConnectPermission.playbackInfo};
    c.publish();
    await t.pumpAndSettle();
    expect(find.text('继续观看'), findsNothing);
    c.permissions = connectPermissions;
    c.publish();
    await t.pumpAndSettle();
    expect(find.text('海边的夏天'), findsOneWidget);
    app.clearAccount();
    await t.pumpAndSettle();
    expect(find.text('海边的夏天'), findsNothing);
    expect(find.text('继续观看'), findsNothing);
    expect(find.text('浏览媒体库'), findsOneWidget);
    expect(c.sent, isEmpty);
  });
  testWidgets('empty and disconnected views do not retain playback controls', (
    t,
  ) async {
    final c = _Fake()..play();
    await _mount(t, c);
    c.state.remove('playback');
    c.publish();
    await t.pumpAndSettle();
    expect(find.text('电视已连接'), findsOneWidget);
    expect(find.text('选一部影片，在电视上播放'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    await tap(t, find.text('使用遥控器'));
    expect(find.text('电视已连接'), findsNothing);
    c.status = ConnectStatus.disconnected;
    c.publish();
    await t.pumpAndSettle();
    expect(find.text('连接电视'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
  });
  testWidgets('library uses shell navigation without a disconnect', (t) async {
    final c = _Fake();
    bool opened = false;
    await _mount(t, c, browse: () => opened = true);
    await tap(t, find.byIcon(Icons.play_circle_outline));
    await tap(t, find.text('浏览媒体库'));
    expect(opened, true);
    expect(c.sent, isEmpty);
  });
  testWidgets(
    'volume labels follow the actual backend and unsupported actions are hidden',
    (t) async {
      final c = _Fake()..play();
      final playback = c.state['playback'];
      playback['volumeKind'] = 'player';
      playback['volume'] = 75;
      playback['actions'].add('playback.volume');
      await _mount(t, c);
      await tap(t, find.byTooltip('更多操作'));
      expect(find.textContaining('播放器音量'), findsOneWidget);
      playback['volumeKind'] = 'system';
      c.publish();
      await t.pump();
      expect(find.textContaining('电视系统媒体音量'), findsOneWidget);
      playback['actions'].remove('playback.volume');
      c.publish();
      await t.pump();
      expect(find.textContaining('电视系统媒体音量'), findsNothing);
    },
  );
  testWidgets(
    'settings persist independent connection preferences and target',
    (t) async {
      final c = _Fake();
      await _mount(t, c, settings: true);
      final stops = c.stops;
      await tap(t, find.text('自动发现'));
      expect(c.stops, stops + 1);
      await tap(t, find.text('自动重连'));
      expect(c.disconnects, 0);
      await tap(t, find.text('触觉反馈'));
      await tap(t, find.text('播放目标偏好'));
      await tap(t, find.text('客厅 Apple TV'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('connect.autoDiscover'), false);
      expect(prefs.getBool('connect.haptics'), false);
      expect(prefs.getString('connect.preferredTarget'), 'a');
    },
  );
  for (final throws in [false, true]) {
    testWidgets(
      'setting write failures stay local and redacted (throws=$throws)',
      (t) async {
        final c = _Fake();
        await _mount(t, c, settings: true, preferences: _WriteFailure(throws));
        final stops = c.stops;
        await tap(t, find.text('自动发现'));
        expect(c.stops, stops + 1);
        expect(find.text('设置保存失败'), findsOneWidget);
        expect(find.textContaining('private platform'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('opting out applies to a retry already in progress', (t) async {
    final c = _Fake()..status = ConnectStatus.reconnecting;
    await _mount(t, c, settings: true);
    await tap(t, find.text('自动重连'));
    expect(c.disconnects, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('connect.autoReconnect'), isFalse);
  });
  testWidgets('opting out also releases a sleeping TV recovery timer', (
    t,
  ) async {
    final c = _EmptyDiscovery()..status = ConnectStatus.error;
    await _mount(t, c, settings: true);
    await tap(t, find.text('自动重连'));
    expect(c.disconnects, 1);
  });
  testWidgets('disconnect cancels held direction and hides metadata', (
    t,
  ) async {
    final c = _Fake()..play();
    await _mount(t, c);
    await tap(t, find.byIcon(Icons.settings_remote_outlined));
    await tap(t, find.byTooltip('方向键模式'));
    final g = await t.startGesture(
      t.getCenter(find.byIcon(Icons.keyboard_arrow_right)),
    );
    await t.pump(const Duration(milliseconds: 600));
    final n = c.sent.length;
    expect(n, greaterThan(0));
    c.status = ConnectStatus.disconnected;
    c.publish();
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    expect(c.sent.length, n);
    expect(find.text('海边的夏天'), findsNothing);
    await g.up();
  });
  testWidgets('Android scan result waits for Flutter resumed before pairing', (
    t,
  ) async {
    const channel = MethodChannel('app.altriayu.jellume/connect');
    final handler = t.binding.defaultBinaryMessenger;
    final result = Completer<String>();
    addTearDown(() => handler.setMockMethodCallHandler(channel, null));
    handler.setMockMethodCallHandler(channel, (call) => result.future);
    final c = _Fake()..status = ConnectStatus.disconnected;
    await _mount(t, c);
    await t.tap(find.text('扫码连接'));
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      result.complete('test-pairing');
      await t.idle();
      expect(c.paired, isNull);
    } finally {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await t.pumpAndSettle();
    expect(c.paired, 'test-pairing');
  });
  testWidgets('invalidated scan results cannot pair on a replacement screen', (
    t,
  ) async {
    const channel = MethodChannel('app.altriayu.jellume/connect');
    final handler = t.binding.defaultBinaryMessenger;
    addTearDown(() => handler.setMockMethodCallHandler(channel, null));
    for (final action in ['replace', 'switch', 'dispose', 'hide']) {
      final result = Completer<String>();
      handler.setMockMethodCallHandler(channel, (call) => result.future);
      final c = _Fake()..status = ConnectStatus.disconnected;
      await _mount(t, c);
      await t.tap(find.text('扫码连接'));
      await t.pump();
      final next = _Fake()..status = ConnectStatus.disconnected;
      switch (action) {
        case 'replace':
          await _mount(t, next);
        case 'switch':
          c.status = ConnectStatus.connected;
          c.publish();
        case 'dispose':
          await t.pumpWidget(const SizedBox());
        case 'hide':
          Navigator.of(t.element(find.byType(ConnectPage)))
              .push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
          await t.pumpAndSettle();
      }
      result.complete('obsolete');
      await t.pumpAndSettle();
      expect(c.paired, isNull, reason: action);
      expect(next.paired, isNull);
    }
  });
  testWidgets(
    'queue thumbnails merge visible requests, wait for idle and stop when hidden',
    (t) async {
      final c = _Fake()..play();
      final hold = Completer<Json>();
      c.thumbnail = (_) => hold.future;
      await _mount(t, c);
      expect(c.thumbCalls, isEmpty);
      await tap(t, find.text('播放队列'));
      await t.pump(const Duration(seconds: 1));
      expect(c.thumbCalls.single, {'revision': 7, 'id': 'q1'});
      c.publish();
      await t.pump(const Duration(seconds: 2));
      expect(c.thumbCalls.length, 1);
      hold.complete({});
      await t.pump();
      for (int i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
      expect(c.thumbCalls.length, greaterThan(1));
      expect(
        c.thumbCalls.map((q) => q['id']).toSet().length,
        c.thumbCalls.length,
      );
      expect(c.thumbCalls.any((q) => q['id'] == 'q9'), false);
      final count = c.thumbCalls.length;
      await tap(t, find.byIcon(Icons.settings_remote_outlined));
      await t.pump(const Duration(seconds: 1));
      expect(c.thumbCalls.length, count);
    },
  );
  testWidgets(
    'idle queue supports play, move, and forward and backward pages',
    (t) async {
      final c = _Fake();
      Json item(int n) => {'id': 'm$n', 'title': 'Item $n'};
      c.state['queue'] = {
        'revision': 5,
        'total': 5,
        'offset': 1,
        'items': [item(1), item(2)],
      };
      c.page = (data) async {
        final n = data['offset'] as int;
        return {
          'revision': 5,
          'total': 5,
          'offset': n,
          'items': [for (int i = n; i < 5; i++) item(i)],
        };
      };
      await _mount(t, c);
      await tap(t, find.text('播放队列'));
      await tap(t, find.text('Item 2'));
      expect(c.sent.single.$2, {'revision': 5, 'id': 'm2'});
      await tap(t, find.text('加载前面的项目'));
      expect(find.text('Item 0'), findsOneWidget);
      final list = t.widget<SliverReorderableList>(
        find.byType(SliverReorderableList),
      );
      list.onReorderItem!(0, 2);
      await t.pumpAndSettle();
      expect(c.sent.last.$2, {'revision': 5, 'id': 'm0', 'beforeId': 'm3'});
      expect(find.text('Item 4'), findsOneWidget);
      await tap(t, find.text('编辑'));
      expect(find.text('清空队列'), findsOneWidget);
    },
  );
  testWidgets('playing next finds the adjacent anchor across a page boundary', (
    t,
  ) async {
    final c = _Fake()..play();
    c.state['queue'] = {
      'revision': 12,
      'currentId': 'current',
      'total': 4,
      'offset': 0,
      'items': [
        {'id': 'first', 'title': 'first'},
        {'id': 'current', 'title': 'current'},
      ],
    };
    c.page = (data) async => {
      'revision': 12,
      'total': 4,
      'offset': 2,
      'items': [
        {'id': 'next', 'title': 'next'},
        {'id': 'last', 'title': 'last'},
      ],
    };
    await _mount(t, c);
    await tap(t, find.text('播放队列'));
    await t.longPress(find.text('first'));
    await t.pumpAndSettle();
    await tap(t, find.text('下一部播放'));
    expect(c.sent.last.$1, 'queue.move');
    expect(c.sent.last.$2, {'revision': 12, 'id': 'first', 'beforeId': 'next'});
  });

  testWidgets('queue revision changes reject a late forward page', (t) async {
    final c = _Fake();
    final response = Completer<Json>();
    c.page = (_) => response.future;
    c.state['queue'] = {
      'revision': 1,
      'offset': 0,
      'total': 2,
      'items': [
        {'id': 'one', 'title': 'First'},
      ],
    };
    await _mount(t, c);
    await tap(t, find.text('播放队列'));
    await tap(t, find.text('加载更多'));
    c.state['queue'] = {
      'revision': 2,
      'offset': 0,
      'total': 1,
      'items': [
        {'id': 'third', 'title': 'New'},
      ],
    };
    c.publish();
    response.complete({
      'revision': 1,
      'offset': 1,
      'total': 2,
      'items': [
        {'id': 'two', 'title': 'Late'},
      ],
    });
    await t.pumpAndSettle();
    expect(find.text('New'), findsOneWidget);
    expect(find.text('Late'), findsNothing);
  });
  testWidgets(
    'old thumbnails cannot populate an updated queue and failure uses fallback',
    (t) async {
      final c = _Fake()..play();
      final image = Completer<Json>();
      c.thumbnail = (_) => image.future;
      await _mount(t, c);
      await tap(t, find.text('播放队列'));
      await t.pump(const Duration(milliseconds: 500));
      expect(c.thumbCalls.single['revision'], 7);
      c.state['queue']['revision'] = 8;
      c.publish();
      await t.pump();
      c.thumbnail = (_) async => {};
      image.complete({'mime': 'image/jpeg', 'data': 'bad'});
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(c.thumbCalls.last['revision'], 8);
      expect(find.byIcon(Icons.movie_outlined), findsWidgets);
    },
  );
  testWidgets(
    'pending queue without current media allows removal and clearing the final entry',
    (t) async {
      final c = _Fake();
      c.state['queue'] = {
        'revision': 3,
        'items': [
          {'id': 'pending', 'title': 'Pending'},
        ],
      };
      await _mount(t, c);
      await tap(t, find.text('播放队列'));
      await t.drag(find.text('Pending'), const Offset(-320, 0));
      await t.pumpAndSettle();
      expect(c.sent.single.$1, 'queue.remove');
      expect(c.sent.single.$2, {'revision': 3, 'id': 'pending'});
      await tap(t, find.text('编辑'));
      await tap(t, find.text('清空队列'));
      await tap(t, find.text('确认'));
      expect(c.sent.last.$1, 'queue.clear');
      expect(c.sent.last.$2, {'revision': 3});
    },
  );
  if (!captureConnectScreens) return;
  testWidgets('capture mobile surfaces', (t) async {
    await loadConnectFonts(t);
    Future<void> shot(String name) => captureConnectScreen(t, key, name);

    final c = _Fake()..status = ConnectStatus.disconnected;
    await _mount(t, c);
    await shot('devices');
    c.status = ConnectStatus.awaitingApproval;
    c.publish();
    await shot('pairing');
    c.status = ConnectStatus.connected;
    c.publish();
    await t.pumpAndSettle();
    await t.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const rect = Rect.fromLTWH(0, 0, 400, 340);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xff57899d), Color(0xffffd5a9), Color(0xff245d76)],
          ).createShader(rect),
      );
      canvas.drawCircle(
        const Offset(245, 130),
        55,
        Paint()..color = const Color(0xffffeed5),
      );
      canvas.drawRect(
        const Rect.fromLTWH(0, 153, 400, 200),
        Paint()..color = const Color(0xff418392),
      );
      final art = await recorder.endRecording().toImage(400, 340);
      c.state['artwork'] = {
        'playbackId': 'movie',
        'data': base64Encode(
          (await art.toByteData(format: ui.ImageByteFormat.png))!.buffer
              .asUint8List(),
        ),
      };
      art.dispose();
    });
    c.play();
    await t.pump();
    await t.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    final payload = img.decodePng(base64Decode(c.state['artwork']['data']))!;
    c.thumbnail = (data) async => {
      'mime': 'image/jpeg',
      'data': base64Encode(img.encodeJpg(img.copyResize(payload, width: 160))),
    };
    await shot('playing');
    for (final label in ['字幕', '音轨', '弹幕']) {
      await tap(t, find.text(label));
      await shot(label);
      await tap(t, find.byTooltip('返回'));
    }
    c.state['queue'] = {
      ...object(c.state['queue']),
      'revision': 42,
      'items': [
        {'id': 'a', 'title': '海边的夏天'},
        {'id': 'q1', 'title': '北方的灯塔 与风一起远行的人'},
        {'id': 'q2', 'title': '夜航'},
      ],
    };
    c.publish();
    await tap(t, find.text('播放队列'));
    for (int i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 240));
    }
    await t.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
    await shot('queue');
    await tap(t, find.text('编辑'));
    await shot('queue-edit');
    await tap(t, find.text('完成'));
    await tap(t, find.text('遥控器'));
    await shot('touch');
    await tap(t, find.byTooltip('方向键模式'));
    await shot('directional');
    c.input();
    await shot('keyboard');
    for (final e in [
      ('dark', 390, 844, 1.0, 'zh-Hans'),
      ('small', 320, 568, 1.0, 'zh-Hans'),
      ('small-en', 320, 568, 1.0, 'en'),
      ('large', 390, 844, 1.65, 'zh-Hant'),
      ('tablet', 1024, 768, 1.0, 'ja'),
      ('portrait-tablet', 834, 1210, 1.0, 'zh-Hans'),
      ('landscape', 844, 390, 1.0, 'en'),
      ('compact-landscape', 568, 320, 1.0, 'zh-Hans'),
      ('short', 360, 676, 1.0, 'zh-Hans'),
    ]) {
      final sample = _Fake()
        ..play()
        ..thumbnail = c.thumbnail
        ..state['artwork'] = c.state['artwork']
        ..state['queue'] = c.state['queue'];
      await _mount(
        t,
        sample,
        size: Size(e.$2.toDouble(), e.$3.toDouble()),
        scale: e.$4,
        brightness: e.$1 == 'dark' ? Brightness.dark : Brightness.light,
        lang: e.$5,
      );
      await t.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await shot('${e.$1}-playing');
      await tap(t, find.byIcon(Icons.format_list_bulleted_rounded));
      for (int i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 240));
      }
      await t.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await shot('${e.$1}-queue');
      final edit = find.byKey(const ValueKey('queue-edit'));
      if (edit.hitTestable().evaluate().isNotEmpty) {
        await tap(t, edit);
        await shot('${e.$1}-queue-edit');
      }
      await tap(t, find.byIcon(Icons.settings_remote_outlined));
      await shot(e.$1);
      await tap(t, find.byIcon(Icons.control_camera));
      await shot('${e.$1}-directional');
    }
    await _mount(t, _Fake(), settings: true);
    await shot('settings');
  });
}
