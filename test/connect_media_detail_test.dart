import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/media.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart' show drain;

const _server = Server(
  id: 'tv',
  name: 'TV',
  address: 'https://library.invalid',
  protocol: 'jellyfin',
  userId: 'viewer',
  userName: 'viewer',
  token: 'synthetic',
  deviceId: 'tv',
  remoteServerId: 'library',
);
final _film = MediaItem({'Id': 'film', 'Name': 'Film', 'Type': 'Movie'});

class _Api extends MediaApi {
  _Api(this.removed) : super(_server);
  final bool removed;
  int reads = 0, lookups = 0;
  final starts = <Json>[];
  @override
  Future<MediaItem> item(String id, RequestScope scope) async {
    reads++;
    return _film;
  }

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    if (!path.endsWith('/PlaybackInfo')) return {};
    final options = object(body);
    if (options['IsPlayback'] == false) {
      lookups++;
      return {
        'MediaSources': [
          {'Id': 'one', 'Name': 'one'},
          if (!removed || lookups == 1) {'Id': 'two', 'Name': 'two'},
        ],
      };
    }
    starts.add(options);
    return {};
  }

  @override
  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async => '{}';
}

class _App extends AppState {
  _App(super.preferences, this.library) {
    servers = [_server];
    settings = {...AppState.defaults, 'showPreviewImage': false};
  }
  final _Api library;
  @override
  MediaApi api(Server server) => library;
}

class _Bus extends Fake implements ConnectBus {
  _Bus(this.app);
  @override
  final AppState app;
  @override
  bool television = true, blocked = false;
  @override
  final ValueNotifier<bool> localPlayback = ValueNotifier(false),
      observing = ValueNotifier(false),
      technical = ValueNotifier(false);
  @override
  ConnectPlayer? player;
  @override
  final Json state = {};
  late ConnectHandler media;
  @override
  VoidCallback bind(
    String namespace,
    ConnectHandler handler, {
    void Function(String)? disconnected,
  }) {
    if (namespace == 'media') media = handler;
    return () {};
  }

  @override
  VoidCallback blockRemote() {
    blocked = true;
    return () => blocked = false;
  }

  @override
  VoidCallback attachPlayer(ConnectPlayer value) {
    player = value;
    return () => player = null;
  }

  @override
  void setLocalPlayback(bool value) => localPlayback.value = value;
  @override
  void publish(String section, Json? value) {}
}

void main() {
  for (final removed in [false, true]) {
    testWidgets(
      'media.detail keeps version two across a sparse item refresh, removed=$removed',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final api = _Api(removed);
        final app = _App(await SharedPreferences.getInstance(), api);
        final bus = _Bus(app);
        final nav = GlobalKey<NavigatorState>();
        final bridge = ConnectMediaBridge(bus, () => nav.currentState);
        addTearDown(bridge.dispose);
        addTearDown(app.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1920, 1080);
        addTearDown(tester.view.reset);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('app.altriayu.jellume/tvos_playback'),
          (_) async => <String, Object>{},
        );
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: ConnectScope(
              bus: bus,
              child: TvMode(
                enabled: true,
                appleTv: true,
                reduceMotion: true,
                child: MaterialApp(navigatorKey: nav, home: const Scaffold()),
              ),
            ),
          ),
        );
        final ref = ConnectMediaReference.create(_server, _film, null);
        final pending = bus.media(
          ConnectCommand(
            'phone',
            'media.detail',
            {'reference': ref.data},
            RequestScope(),
            connectPermissions,
          ),
        );
        await tester.pumpAndSettle();
        expect(bus.blocked, isTrue);
        await tester.tap(find.textContaining('two'));
        await tester.pumpAndSettle();
        await pending;
        expect(find.byType(DetailPage), findsOneWidget);
        expect(api.reads, 2);
        expect(api.lookups, 2);
        expect(api.starts, isEmpty);
        if (removed) {
          expect(find.text('服务器没有返回可用的媒体版本'), findsOneWidget);
          expect(
            tester
                .widget<GlassActionButton>(
                  find.widgetWithText(GlassActionButton, '播放'),
                )
                .onPressed,
            isNull,
          );
          expect(find.byType(PlayerPage), findsNothing);
        } else {
          await tester.tap(find.widgetWithText(GlassActionButton, '播放'));
          await tester.pumpAndSettle();
          expect(find.byType(PlayerPage), findsOneWidget);
          expect(api.starts, isNotEmpty);
          expect(
            api.starts.map((v) => v['MediaSourceId']),
            everyElement('two'),
          );
        }
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(drain);
        await tester.pump();
      },
    );
  }
}
