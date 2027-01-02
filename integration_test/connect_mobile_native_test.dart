import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/connect/interfaces.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/connect/media_resolver.dart';
import 'package:jellume/core/connect/queue_membership.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/models.dart' show MediaItem;
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/connect_state.dart'
    show connectQueueMatch, connectQueueState;
import 'package:jellume/player/queue.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/entry.dart';
import 'package:jellume/ui/connect/mobile.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/connect/tabs.dart';
import 'package:jellume/ui/disconnected_page.dart' show MediaSearchField;
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/tab_bar_glass.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _fixture = Uri.parse('http://127.0.0.1:5277/proxy/');

Future<String> _cover(int tag, int width) async {
  final response = await http.get(
    _fixture.resolve('Items/movie-$tag/Images/Primary?tag=art-$tag'),
  );
  expect(response.statusCode, 200);
  final picture = img.decodeJpg(response.bodyBytes)!;
  final bytes = img.encodeJpg(
    img.copyResize(picture, width: width),
    quality: 78,
  );
  expect(bytes.length, lessThanOrEqualTo(96 * 1024));
  return base64Encode(bytes);
}

const _language = String.fromEnvironment(
  'CONNECT_CAPTURE_LANGUAGE',
  defaultValue: 'zh-Hans',
);
const _english = _language == 'en';
const _titles = _english
    ? ['A Summer by the Sea', 'Northern Light and the Wind', 'Night Crossing']
    : ['海边的夏天', '北方的灯塔 与风一起远行的人', '夜航'];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Connect mobile routes and private WebSocket session', (
    tester,
  ) async {
    final tr = AppStrings(appLocale(_language)!).text;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    MediaKit.ensureInitialized();
    await Glass.initialize();
    final app = AppState(await SharedPreferences.getInstance());
    await app.load();
    app.settings = {
      ...AppState.defaults,
      'language': _language,
      'themeMode': 'light',
    };
    final server = await app.connect(
      name: _english ? 'Local Cinema' : '本地合成影院',
      address: _fixture.resolve(_english ? '/proxy/en' : '/proxy').toString(),
      protocol: 'jellyfin',
      username: 'fixture',
      password: 'fixture',
      scope: RequestScope(),
    );
    await app.select(server);
    final art = await _cover(0, 480);
    final thumbs = [
      for (var i = 0; i < _titles.length; i++) await _cover(i, 144),
    ];

    final decision = Completer<ConnectDecision>();
    ConnectApproval? pending;
    final tv = ConnectService(
      app,
      television: true,
      appleTv: Platform.isIOS,
      // The simulated TV has no device picker. Select one adapter explicitly.
      interfaces: () async =>
          (await ConnectInterfaces().list()).take(1).toList(),
      approve: (request) {
        if (pending != null) return Future.value(ConnectDecision.deny);
        pending = request;
        return decision.future;
      },
    );
    // Keep the native scanner, discovery, advertising and system media
    // notifications isolated. Both ends still use the real encrypted socket.
    const channel = MethodChannel('app.altriayu.jellume/connect');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var scans = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'scan' && scans++ == 0) {
        return tv.host.link?.toString();
      }
      if (call.method == 'deviceName') return _english ? 'Test phone' : '测试手机';
      return null;
    });
    addTearDown(() async {
      if (!decision.isCompleted) decision.complete(ConnectDecision.deny);
      try {
        await tester.pumpWidget(const SizedBox.shrink());
        await tv.host.disable();
      } finally {
        tv.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    // Only the app owns the inbound platform channel. Start the host directly.
    await tv.host.setName(
      (_english ? 'Living Room ' : '客厅 ') +
          (Platform.isIOS ? 'Apple TV' : 'Android TV'),
    );
    await tv.host.showPairing();
    expect(
      tv.host.listening,
      isTrue,
      reason: 'Simulator needs a private Wi-Fi or Ethernet interface',
    );
    final keys = <String>[];
    tv.publish('navigation', {
      'page': 'home',
      'revision': 1,
      'actions': [
        'up',
        'down',
        'left',
        'right',
        'select',
        'longSelect',
        'home',
        'back',
        'search',
      ],
    });
    tv.bind('navigation', (cmd) {
      if (cmd.payload['revision'] != 1) throw const ConnectFailure('stale');
      keys.add(cmd.payload['key'] as String);
      return {};
    });
    final playback = <String, dynamic>{
      'playbackId': 'summer',
      'title': _titles.first,
      'year': 2026,
      'resolution': '4K',
      'playing': true,
      'seekable': true,
      'hasNext': true,
      'hasPrevious': false,
      'positionMs': 1960000,
      'durationMs': 6240000,
      'rate': 1,
      'actions': [
        for (final a in [
          'setPlaying',
          'seek',
          'next',
          'audio',
          'subtitle',
          'danmaku',
          'setting',
          'rate',
          'audioDelay',
          'subtitleDelay',
        ])
          'playback.$a',
      ],
      'subtitleId': 'zh',
      'audioId': 'ja',
      'subtitleTracks': [
        {'id': 'off', 'label': _english ? 'Off' : '关闭'},
        {'id': 'zh', 'label': _english ? 'Chinese' : '简体中文'},
        {'id': 'en', 'label': 'English'},
      ],
      'audioTracks': [
        {
          'id': 'ja',
          'label': _english ? 'Japanese' : '日本語',
          'codec': 'AAC',
          'channels': '5.1',
        },
        {
          'id': 'zh',
          'label': _english ? 'Mandarin' : '普通话',
          'codec': 'AAC',
          'channels': '2.0',
        },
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
    tv.bind('playback', (cmd) {
      if (cmd.payload['playbackId'] != 'summer') {
        throw const ConnectFailure('stale');
      }
      if (cmd.action != 'playback.setPlaying') {
        throw const ConnectFailure('unsupported');
      }
      playback['playing'] = cmd.payload['playing'];
      tv.publish('playback', {...playback});
      return {};
    });
    final initial = [
      for (var i = 0; i < _titles.length; i++)
        MediaItem({
          'Id': 'movie-$i',
          'Type': 'Movie',
          'Name': _titles[i],
          'MediaSources': [
            {'Id': 'source-movie-$i'},
          ],
        }),
    ];
    final queue = PlaybackQueue(app.api(server), initial.first, initial);
    addTearDown(queue.dispose);
    // Keep deterministic protocol revisions for the fixture. The real queue
    // allocates its own opaque entry IDs and process-wide revision numbers.
    var revision = 0;
    void publishQueue() => tv.publish('queue', {
      ...connectQueueState(queue),
      'revision': ++revision,
    });
    void checkRevision(ConnectCommand cmd) {
      cmd.check();
      if (cmd.payload['revision'] != revision) {
        throw const ConnectFailure('conflict');
      }
    }

    final matched = <String>{};
    final removed = <String>[];
    tv.bind('queue', (cmd) async {
      checkRevision(cmd);
      final payload = {...cmd.payload, 'revision': queue.revision};
      switch (cmd.action) {
        case 'queue.match':
          final result = await connectQueueMatch(
            tv,
            queue,
            ConnectCommand(
              cmd.deviceId,
              cmd.action,
              payload,
              cmd.scope,
              cmd.permissions,
              browser: cmd.browser,
            ),
          );
          checkRevision(cmd);
          for (final row in result['entries'] as List) {
            matched.add(object(row)['key'] as String);
          }
          return {...result, 'revision': revision};
        case 'queue.remove':
          queue.edit(cmd.action, payload);
          removed.add(cmd.payload['id'] as String);
          publishQueue();
          return {};
        case 'queue.thumbnail':
          final index = initial.indexOf(queue.resolve(cmd.payload['id']));
          if (index < 0) return {};
          return {'mime': 'image/jpeg', 'data': thumbs[index]};
        default:
          throw const ConnectFailure('unsupported');
      }
    });
    String? receivedItem;
    tv.bind('media', (cmd) async {
      checkRevision(cmd);
      if (cmd.action != 'media.enqueue' || cmd.payload['next'] != false) {
        throw const ConnectFailure('conflict');
      }
      final ref = ConnectMediaReference.parse(cmd.payload['reference']);
      final resolved = await ConnectMediaResolver(
        app,
        (_, _) async => throw const ConnectFailure('ambiguous'),
        cmd.scope,
      ).resolve(ref, allowSwitch: false);
      checkRevision(cmd);
      queue.insert(
        resolved.item,
        sourceId: resolved.sourceId,
        next: false,
        expected: queue.revision,
      );
      receivedItem = resolved.item.id;
      publishQueue();
      return {};
    });
    final field = <String, dynamic>{
      'inputSessionId': 'search',
      'fieldType': 'search',
      'label': _english ? 'Search movies' : '搜索影片',
      'currentText': '',
      'selection': {'base': 0, 'extent': 0},
      'revision': 0,
      'maxLength': 100,
      'submitAction': 'search',
      'isSensitive': false,
    };
    String? submitted;
    tv.bind('input', (cmd) {
      if (cmd.action == 'input.request') {
        tv.publish('input', {...field});
        return {};
      }
      if (cmd.payload['inputSessionId'] != 'search' ||
          cmd.payload['revision'] != field['revision']) {
        throw const ConnectFailure('stale');
      }
      final revision = (field['revision'] as int) + 1;
      if (cmd.action == 'input.submit') {
        submitted = cmd.payload['text'] as String;
        tv.publish('input', null);
      } else if (cmd.action == 'input.edit') {
        field.addAll({
          'currentText': cmd.payload['text'],
          'selection': cmd.payload['selection'],
          'revision': revision,
          'owner': cmd.deviceId,
        });
        tv.publish('input', {...field});
      } else {
        throw const ConnectFailure('unsupported');
      }
      return {'revision': revision};
    });

    Future<void> frames([int count = 6]) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> until(bool Function() ready, String step) async {
      for (var i = 0; i < 150; i++) {
        if (ready()) return;
        await frames(1);
      }
      fail('Timed out during $step');
    }

    Future<void> tap(Finder finder) async {
      await until(
        () => finder.evaluate().isNotEmpty,
        finder.describeMatch(Plurality.one),
      );
      await tester.tap(finder.last);
      await frames();
    }

    await tester.pumpWidget(JellumeApp(app: app));
    final entry = find.byType(ConnectButton);
    await until(
      () =>
          find.byType(HeroCarousel).evaluate().isNotEmpty &&
          entry.evaluate().isNotEmpty,
      'home',
    );
    await frames(12);
    final context = tester.element(entry.first);
    final client = ConnectScope.read(context)!.client;
    final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    const target = String.fromEnvironment('CONNECT_CAPTURE_DEVICE');
    final device =
        const {'duo', 'ipad', 'ios', 'android-small'}.contains(target)
        ? target
        : Platform.isAndroid
        ? (tablet ? 'android-tablet' : 'android')
        : (tablet ? 'ipad' : 'ios');
    if (Platform.isAndroid) {
      await binding.convertFlutterSurfaceToImage();
      await tester.pump();
    }
    Future<void> shot(String name) async {
      await frames();
      expect(
        client.code == null && client.status != ConnectStatus.awaitingApproval,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('connect-$device-$name');
    }

    final heading = find.descendant(
      of: find.byType(HomePage),
      matching: find.byType(PageTitle),
    );
    expect(heading, findsOneWidget);
    expect(tester.widget<PageTitle>(heading).actions, [isA<ConnectButton>()]);
    final headingText = tr('现在，开始放映');
    final title = find.text(headingText);
    expect(title, findsOneWidget);
    if (MediaQuery.sizeOf(context).width >= 320 &&
        MediaQuery.textScalerOf(context).scale(28) <= 31) {
      final render = tester.renderObject<RenderParagraph>(title);
      expect(
        render
            .getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: headingText.length),
            )
            .map((box) => box.top.round())
            .toSet(),
        hasLength(1),
      );
    }
    Future<void> connectTab(int index) async {
      final tabs = find.descendant(
        of: find.byType(ConnectPage),
        matching: find.byType(JellumeTabs),
      );
      final group = tester.widget<JellumeTabs>(tabs);
      expect(group.tabs, hasLength(3));
      final bar = find.descendant(
        of: find.byType(ConnectPage),
        matching: find.byType(TabBarGlass),
      );
      if (group.vertical) {
        expect(bar, findsNothing);
        await tap(
          find
              .descendant(
                of: tabs,
                matching: find.bySemanticsLabel(group.tabs[index].label),
              )
              .hitTestable(),
        );
        expect(tester.widget<JellumeTabs>(tabs).selected, index);
        return;
      }
      expect(tester.widget<TabBarGlass>(bar).count, 3);
      await tester.tapAt(
        Alignment((2 * index + 1) / 3 - 1, 0).withinRect(tester.getRect(bar)),
      );
      await frames();
      expect(tester.widget<TabBarGlass>(bar).index, index);
    }

    await shot('home');
    await tap(entry);
    await shot('devices');
    await tap(find.text(tr('扫码连接')));
    await until(
      () => pending != null && client.status == ConnectStatus.awaitingApproval,
      'approval',
    );
    await frames(2);
    expect(scans, 1);
    // Boolean assertions keep the transient comparison code out of diagnostics.
    expect(client.code != null && pending!.code == client.code, isTrue);
    expect(find.text(tr('请在电视上核对验证码并允许连接')), findsOneWidget);
    decision.complete(ConnectDecision.once);
    await until(
      () => client.connected && client.state['navigation'] != null,
      'connected',
    );
    tv.host.hidePairing();
    expect(client.permissions, containsAll(connectPermissions));
    await connectTab(1);
    await until(
      () => find.text(tr('继续观看')).evaluate().isNotEmpty,
      'idle resume shelf',
    );
    expect(find.text(tr('电视已连接')), findsOneWidget);
    await frames(12);
    await shot('idle');
    await tap(find.text(tr('使用遥控器')));
    await shot('touch');
    await tap(find.byIcon(Icons.keyboard_arrow_up));
    await until(() => keys.contains('select'), 'touch select');
    await tap(find.byTooltip(tr('方向键模式')));
    await shot('directional');
    await tap(find.byIcon(Icons.keyboard_arrow_up));
    await until(() => keys.contains('up'), 'direction key');
    await tap(find.byTooltip(tr('触控板模式')));
    tv.publish('playback', {...playback});
    tv.publish('artwork', {
      'playbackId': 'summer',
      'mime': 'image/jpeg',
      'data': art,
    });
    publishQueue();
    await until(
      () =>
          client.state['artwork'] != null &&
          find.byIcon(Icons.pause_rounded).evaluate().isNotEmpty,
      'now playing',
    );
    await shot('playing');
    await tap(find.byIcon(Icons.pause_rounded));
    await until(
      () => object(client.state['playback'])['playing'] == false,
      'pause acknowledgement',
    );
    for (final panel in [
      ('字幕', 'subtitles'),
      ('音轨', 'audio'),
      ('弹幕', 'danmaku'),
    ]) {
      await tap(find.text(tr(panel.$1)));
      expect(find.byTooltip(tr('返回')), findsWidgets);
      await shot(panel.$2);
      await tap(find.byTooltip(tr('返回')));
    }
    await connectTab(2);
    await until(() => find.text(_titles[1]).evaluate().isNotEmpty, 'queue');
    expect(object(client.state['queue'])['match'], isTrue);
    await frames(10);
    final add = find.text(tr('从媒体库添加'));
    expect(find.text('2'), findsOneWidget);
    // Slivers on small phones may not build the last row until scrolled.
    final scroller = find
        .descendant(
          of: find.byType(ConnectPage),
          matching: find.byType(Scrollable),
        )
        .first;
    if (add.hitTestable().evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        add,
        95,
        scrollable: scroller,
        maxScrolls: 8,
      );
      await frames();
      expect(add, findsOneWidget);
      expect(add.hitTestable(), findsOneWidget);
      await shot('queue-add');
      tester.state<ScrollableState>(scroller).position.jumpTo(0);
      await frames();
    } else {
      expect(add, findsOneWidget);
      expect(add.hitTestable(), findsOneWidget);
    }
    await tap(find.byTooltip(tr('播放')));
    await until(
      () => object(client.state['playback'])['playing'] == true,
      'resume from queue',
    );
    await shot('queue');
    await tap(find.text(tr('编辑')));
    await shot('queue-edit');
    await tap(find.text(tr('完成')));
    await tap(find.byTooltip(tr('暂停')));
    await until(
      () => object(client.state['playback'])['playing'] == false,
      'pause from queue',
    );
    final cards = find.byType(MediaCard).hitTestable();
    Finder toggle(String id) => find.byKey(ValueKey('queue-picker-toggle-$id'));
    Future<void> openPicker() async {
      await tester.scrollUntilVisible(
        add,
        95,
        scrollable: scroller,
        maxScrolls: 8,
      );
      await frames();
      await tap(add.hitTestable());
      await until(() => cards.evaluate().isNotEmpty, 'queue media library');
    }

    Future<void> expectToggle(String id, bool added, int expected) async {
      final icon = find.descendant(
        of: toggle(id),
        matching: find.byIcon(
          added ? Icons.remove_circle_outline : Icons.add_circle_outline,
        ),
      );
      await until(
        () =>
            object(client.state['queue'])['revision'] == expected &&
            toggle(id).hitTestable().evaluate().isNotEmpty &&
            tester.widget<IconButton>(toggle(id)).onPressed != null &&
            icon.evaluate().isNotEmpty,
        'queue picker toggle $id after revision $expected',
      );
      await frames(2);
      expect(icon, findsOneWidget);
      expect(find.byType(ConnectPage), findsNothing);
      expect([
        for (final row in object(client.state['queue'])['items'] as List)
          object(row)['id'],
      ], orderedEquals(queue.entries.map(queue.entryId)));
    }

    Future<void> returnToQueue(int count) async {
      await tester.binding.handlePopRoute();
      await until(
        () => find.byType(ConnectPage).evaluate().isNotEmpty,
        'explicit return from queue library',
      );
      await frames();
      tester.state<ScrollableState>(scroller).position.jumpTo(0);
      await frames();
      expect(find.text('$count'), findsOneWidget);
      expect(find.byTooltip(tr('播放')).hitTestable(), findsOneWidget);
      expect(
        object(client.state['queue'])['currentId'],
        queue.entryId(initial.first),
      );
      expect(object(client.state['playback'])['playing'], isFalse);
    }

    await openPicker();
    final chosen = tester.widget<MediaCard>(cards.first).item.id;
    await expectToggle(chosen, false, 1);
    await shot('queue-library');
    await tap(cards.first);
    await tap(find.text(tr('添加到电视播放队列')).hitTestable());
    await until(
      () =>
          receivedItem == chosen &&
          object(client.state['queue'])['revision'] == 2,
      'queue append',
    );
    await expectToggle(chosen, true, 2);
    expect(receivedItem, chosen);
    expect((object(client.state['queue'])['items'] as List).length, 4);
    await shot('queue-library-added');
    await returnToQueue(3);

    // A newly opened picker must recover membership from the TV.
    matched.clear();
    await openPicker();
    await expectToggle(chosen, true, 2);
    expect(
      matched,
      contains(connectQueueKeys(server, queue.entries.last).single),
    );
    final search = find.descendant(
      of: find.byType(MediaSearchField),
      matching: find.byType(EditableText),
    );
    Future<void> searchFor(String term, String id) async {
      tester
          .state<EditableTextState>(search)
          .updateEditingValue(
            TextEditingValue(
              text: term,
              selection: TextSelection.collapsed(offset: term.length),
            ),
          );
      await until(
        () => find.byKey(ValueKey(id)).evaluate().isNotEmpty,
        'queue library search $id',
      );
      await frames();
    }

    // The fixture applies its English response localization after searching.
    await searchFor('星际漫游', initial.first.id);
    final current = toggle(initial.first.id);
    await until(
      () => find
          .descendant(
            of: current,
            matching: find.byIcon(Icons.equalizer_rounded),
          )
          .evaluate()
          .isNotEmpty,
      'current queue item',
    );
    await frames();
    expect(matched, contains(connectQueueKeys(server, initial.first).single));
    expect(tester.widget<IconButton>(current).onPressed, isNull);
    expect(find.byIcon(Icons.remove_circle_outline), findsNothing);
    expect(removed, isEmpty);
    const series = '群星之间';
    await searchFor(series, 'series-1');
    await tap(find.byKey(const ValueKey('series-1')));
    const first = 'episode-1', second = 'episode-2';
    await until(() => toggle(first).evaluate().isNotEmpty, 'series picker');
    await frames();
    if (toggle(second).hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const ValueKey(first))),
        alignment: .22,
      );
      await frames();
    }
    await expectToggle(first, false, 2);
    await expectToggle(second, false, 2);
    Future<void> flip(String id, bool added, int expected) async {
      final list = Scrollable.of(tester.element(toggle(id))).position;
      final offset = list.pixels;
      await tap(toggle(id).hitTestable());
      await expectToggle(id, added, expected);
      expect(Scrollable.of(tester.element(toggle(id))).position, same(list));
      expect(list.pixels, closeTo(offset, 1));
      expect(find.text(tr('在电视下一部播放')), findsNothing);
    }

    await flip(first, true, 3);
    final firstRow = queue.entryId(queue.entries.last);
    await flip(second, true, 4);
    final secondRow = queue.entryId(queue.entries.last);
    await expectToggle(first, true, 4);
    expect(queue.entries.skip(4).map((item) => item.id), [first, second]);
    await shot('queue-episodes-added');
    await flip(first, false, 5);
    await expectToggle(second, true, 5);
    expect(removed, [firstRow]);
    expect(queue.entryId(queue.entries.last), secondRow);
    await shot('queue-episodes-removed');
    await flip(first, true, 6);
    expect(queue.entries.skip(4).map((item) => item.id), [second, first]);
    expect(queue.entryId(queue.entries.last), isNot(firstRow));
    expect(queue.entryId(queue.entries[4]), secondRow);
    await tester.binding.handlePopRoute();
    await frames();
    expect(tester.widget<EditableText>(search).controller.text, series);
    expect(
      find.byKey(const ValueKey('series-1')).hitTestable(),
      findsOneWidget,
    );
    await returnToQueue(5);
    await tester.scrollUntilVisible(
      find.text(queue.entries.last.name),
      95,
      scrollable: scroller,
      maxScrolls: 10,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text(queue.entries.last.name)),
      alignment: .86,
    );
    await frames();
    expect(find.text(queue.entries.last.name).hitTestable(), findsOneWidget);
    await shot('queue-updated');

    // All eight episodes fit on a tall phone. Exercise a genuinely scrolled
    // list as well, including a second removal with an unrelated row ID.
    await openPicker();
    const deep = 'movie-60';
    final library = Scrollable.of(tester.element(cards.first));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey(deep)),
      150,
      scrollable: find.byWidgetPredicate(
        (w) => w is Scrollable && w.controller == library.widget.controller,
      ),
      maxScrolls: 20,
    );
    await frames();
    await expectToggle(deep, false, 6);
    expect(library.position.pixels, greaterThan(0));
    await flip(deep, true, 7);
    final addedRow = queue.entryId(queue.entries.last);
    await flip(deep, false, 8);
    expect(removed, [firstRow, addedRow]);
    expect(queue.entries.skip(4).map((item) => item.id), [second, first]);
    await returnToQueue(5);
    await connectTab(0);
    await shot('remote');
    await tap(find.byTooltip(tr('键盘')));
    final editable = find.byType(EditableText);
    await until(() => editable.evaluate().isNotEmpty, 'keyboard');
    const query = _english ? 'Summer' : '海边';
    tester
        .state<EditableTextState>(editable.last)
        .updateEditingValue(
          const TextEditingValue(
            text: query,
            selection: TextSelection.collapsed(offset: query.length),
          ),
        );
    await until(() => field['currentText'] == query, 'text edit');
    await shot('keyboard');
    await tap(find.text(tr('搜索')));
    await until(
      () => submitted == query && client.state['input'] == null,
      'search submission',
    );
    await app.setSetting('themeMode', 'dark');
    await frames();
    expect(
      Theme.of(tester.element(find.byType(ConnectPage))).brightness,
      Brightness.dark,
    );
    await shot('dark');
    await connectTab(1);
    await shot('dark-playing');
    final session = client.device?.id;
    await tap(find.byTooltip(tr('收起')));
    expect(find.byType(ConnectPage), findsNothing);
    await app.setSetting('themeMode', 'light');
    await frames();
    await shot('collapsed');
    Future<void> mainTab(String label, int index) async {
      final bar = find.byType(TabBarGlass);
      final vertical = find.byType(liquid.GlassTabBar);
      final rail = find.byType(NavigationRail);
      if (bar.evaluate().isNotEmpty) {
        final count = tester.widget<TabBarGlass>(bar).count;
        await tester.tapAt(
          Alignment(
            (2 * index + 1) / count - 1,
            0,
          ).withinRect(tester.getRect(bar)),
        );
        await frames();
      } else if (vertical.evaluate().isNotEmpty) {
        await tap(
          find
              .descendant(of: vertical, matching: find.bySemanticsLabel(label))
              .hitTestable(),
        );
      } else if (rail.evaluate().isNotEmpty) {
        await tap(
          find.descendant(of: rail, matching: find.text(label)).hitTestable(),
        );
      } else {
        await tap(find.byTooltip(label));
      }
    }

    await mainTab(tr('搜索'), 2);
    expect(find.byType(HeroCarousel), findsNothing);
    await shot('search');
    await mainTab(tr('首页'), 0);
    await tap(entry);
    expect(find.byIcon(Icons.play_arrow_rounded), findsWidgets);
    expect(client.connected && client.device?.id == session, isTrue);
    expect(tv.host.onlineCount, 1);
    expect(scans, 1);
    await shot('reopened');
    await client.disconnect();
    await until(() => tv.host.onlineCount == 0, 'disconnect');
  });
}
