import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';

import 'support/trakt_fixture.dart';

import 'package:jellume/ui/connect/media.dart';
import 'package:jellume/ui/connect/pending_queue.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _server = Server(
  id: 'phone',
  name: 'test',
  address: 'https://synthetic.invalid',
  userId: 'example',
  userName: 'demo',
  token: 'fixture',
  deviceId: 'local',
  remoteServerId: 'server',
  protocol: 'emby',
);

final _item = MediaItem({
  'Id': 'a',
  'Type': 'Movie',
  'MediaSources': [
    {'Id': 'cut'},
  ],
});
final _reference = ConnectMediaReference.create(_server, _item, 'cut');

class _Api extends Fake implements MediaApi {
  @override
  Server get server => _server;
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => _item;
}

class _App extends AppState {
  _App(super.preferences, {super.traktApi, this.library}) {
    servers = [_server];
  }
  final MediaApi? library;
  @override
  MediaApi api(Server server) => library ?? _Api();
}

final _nas = Server(
  id: 'nas',
  name: 'NAS',
  address: 'https://nas.invalid/',
  protocol: 'webdav',
  userId: 'local',
  userName: '',
  token: '',
  deviceId: 'phone',
  fileSource: FileConnection.webDav(address: 'https://nas.invalid/'),
);
final _episode = MediaItem({
  'Id': 'episode',
  'Type': 'Episode',
  'SeriesId': 'series',
  'ParentIndexNumber': 2,
  'IndexNumber': 7,
  'MediaSources': [
    for (final cut in ['1080p', '2160p'])
      {'Id': 'local-$cut', 'Name': cut, 'Path': 'series/$cut.mkv', 'Size': 200},
  ],
});

class _Catalog extends Fake implements FileCatalog {
  @override
  Future<MediaItem> item(String serverId, String itemId) async => _episode;
  @override
  Future<RemoteFile> fileForSource(String serverId, String sourceId) async =>
      RemoteFile(
        path: 'series/${sourceId.substring(6)}.mkv',
        isDirectory: false,
        size: 200,
      );
}

class _Files extends Fake implements FileMediaService {
  @override
  final FileCatalog catalog = _Catalog();
}

class _NasApp extends _App {
  _NasApp(super.preferences) {
    servers = [_nas];
  }
  @override
  final FileMediaService files = _Files();
}

class _Player extends Fake implements ConnectPlayer {
  @override
  Server get server => _server;
  @override
  MediaItem get item => _item;
  @override
  String sourceId = 'cut';
  @override
  String playbackId = 'local';
  @override
  Duration position = const Duration(seconds: 10);
  final started = Completer<void>();
  int pauses = 0;
  String? refusal;
  RequestScope? playScope;
  Duration? requested;
  String? selected;
  @override
  Future<void> pauseForHandoff(String expectedPlaybackId) async {
    // The request may complete while WidgetTester is pumping a frame.
    expectSync(expectedPlaybackId, playbackId);
    if (refusal case final code?) throw ConnectFailure(code);
    pauses++;
  }

  @override
  Future<void> play(
    MediaItem target, {
    required String? sourceId,
    required Duration? position,
    required bool restart,
    RequestScope? scope,
  }) {
    playScope = scope;
    selected = sourceId;
    requested = position;
    return started.future;
  }
}

class _SeekPlayer extends _Player implements ConnectHandoffPlayer {
  @override
  bool playing = true, handoffSeekable = true;
  @override
  int seekRevision = 0;
  final seeks = <Duration>[];
  final aligned = Completer<void>();

  @override
  Future<void> alignForHandoff({
    required String expectedPlaybackId,
    required int expectedSeekRevision,
    required Duration expectedPosition,
    required Duration target,
    required RequestScope scope,
  }) async {
    expectSync(playing && handoffSeekable, isTrue);
    expectSync(expectedPlaybackId, playbackId);
    expectSync(expectedPosition, position);
    expectSync(expectedSeekRevision, seekRevision);
    final version = ++seekRevision;
    seeks.add(target);
    await aligned.future;
    scope.check();
    if (version != seekRevision) throw const ConnectFailure('conflict');
    position = target;
  }
}

class _Client extends ChangeNotifier with Fake implements ConnectController {
  @override
  bool connected = true;
  @override
  ConnectDevice? device = const ConnectDevice(id: 'tv', type: 'tv', name: 'TV');
  @override
  Set<ConnectPermission> permissions = connectPermissions;
  @override
  Json state = {
    'playback': {'playbackId': 'remote'},
  };
  final calls = <String>[];
  final requests = <Json>[];
  var response = Completer<Json>();
  Completer<void>? verificationGate;
  bool publishStart = true;
  String? verificationError;
  VoidCallback? duringVerification;
  int finalPosition = 11000;
  int? seekRevision;
  bool seekable = true;
  final aligned = Completer<Json>();
  void advance(int milliseconds) {
    finalPosition = milliseconds;
    state['playback'] = {
      ...object(state['playback']),
      'positionMs': milliseconds,
    };
    notifyListeners();
  }

  String? lastReadFailure;
  VoidCallback? beforeLastReadFailure;
  String? handoffFailure;
  VoidCallback? beforeHandoffReply;
  RequestScope? sentScope;
  Json finalReference = _reference.data;
  void dropConnection() {
    connected = false;
    notifyListeners();
  }

  @override
  Future<Json> sendScoped(String action, Json payload, RequestScope scope) {
    scope.check();
    sentScope = scope;
    // Simulate a late response from a transport that cannot retract a
    // committed request. The waiting UI must still release its owner.
    return send(action, payload);
  }

  @override
  Future<Json> send(String action, [Json payload = const {}]) async {
    calls.add(action);
    requests.add(payload);
    if (action == 'playback.seek') return aligned.future;
    if (action == 'playback.handoff') {
      beforeHandoffReply?.call();
      if (handoffFailure case final code?) throw ConnectFailure(code);
    }
    if (action == 'media.current') {
      if (calls.first == 'media.play') {
        duringVerification?.call();
        if (verificationGate case final gate?) await gate.future;
        if (verificationError case final code?) throw ConnectFailure(code);
        return {'reference': finalReference, 'positionMs': 10000};
      }
      if (calls.length > 2 && lastReadFailure != null) {
        beforeLastReadFailure?.call();
        throw ConnectFailure(lastReadFailure!);
      }
      return {
        'reference': calls.length > 2 ? finalReference : _reference.data,
        'positionMs': calls.length > 2 ? finalPosition : 5000 * calls.length,
        if (seekRevision != null) ...{
          'seekRevision': seekRevision,
          'playing': true,
          'seekable': seekable,
        },
      };
    }
    if (action == 'media.play') {
      final result = await response.future;
      if (publishStart && result['playbackId'] is String) {
        state['playback'] = {'playbackId': result['playbackId']};
        notifyListeners();
      }
      return result;
    }

    return {};
  }
}

class _Bus extends Fake implements ConnectBus {
  _Bus(this.app);
  @override
  final AppState app;
  @override
  final _Client client = _Client();
  _Player fixture = _Player();
  bool attached = true;
  @override
  ConnectPlayer? get player => attached ? fixture : null;
  @override
  final ValueNotifier<bool> localPlayback = ValueNotifier(false);
  @override
  bool television = false;
  @override
  bool blocked = false;
  late ConnectHandler handler;
  @override
  VoidCallback bind(
    String namespace,
    ConnectHandler h, {
    void Function(String)? disconnected,
  }) {
    if (namespace == 'media') handler = h;
    return () {};
  }

  @override
  final Json state = {
    'queue': {'revision': 3},
  };
  @override
  void publish(String section, Json? value) {
    if (value == null) {
      state.remove(section);
    } else {
      state[section] = value;
    }
  }

  @override
  VoidCallback blockRemote() {
    blocked = true;
    return () => blocked = false;
  }

  Future<Json> send(
    String action,
    Json payload, {
    Set<ConnectPermission> permissions = connectPermissions,
    RequestScope? scope,
  }) async => handler(
    ConnectCommand(
      'test',
      action,
      payload,
      scope ?? RequestScope(),
      permissions,
    ),
  );
}

class _Launch extends NavigatorObserver {
  MaterialPageRoute<dynamic>? pushed;
  VoidCallback? onPush;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is MaterialPageRoute) {
      pushed = route;
      onPush?.call();
    }
  }
}

class _Library extends _Api {
  final film = MediaItem({
    ...movie(seconds: 60).data,
    'MediaSources': [
      {'Id': 'cut'},
    ],
  });
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => film;
  @override
  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) async => {'Id': 'server'};
}

void main() {
  late _Bus bus;
  late BuildContext context;
  late GlobalKey<NavigatorState> navigator;
  late _Launch observer;
  Future<void> mount(WidgetTester tester, {AppState? app}) async {
    observer = _Launch();
    SharedPreferences.setMockInitialValues({});
    bus = _Bus(app ?? _App(await SharedPreferences.getInstance()));
    navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ConnectScope(
        bus: bus,
        child: MaterialApp(
          navigatorKey: navigator,
          navigatorObservers: [observer],
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('phone pauses only after a successful media.play response', (
    tester,
  ) async {
    await mount(tester);
    final pending = handoffToTv(context);
    await tester.pump();
    expect(bus.client.calls, ['media.play']);
    expect(bus.client.requests.single['positionMs'], 10000);
    expect(bus.fixture.pauses, 0);
    bus.client.response.complete({'playbackId': 'target'});
    await pending;
    expect(bus.fixture.pauses, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('正在等待电视接续播放…'), findsNothing);
  });

  Json tvReading({
    int revision = 0,
    int position = 10000,
    bool seekable = true,
  }) => {
    'playbackId': 'target',
    'positionMs': position,
    'seekRevision': revision,
    'seekable': seekable,
    'playing': true,
  };

  testWidgets(
    'TV advertises guarded seeks only for a fully authorized handoff',
    (tester) async {
      await mount(tester);
      bus.television = true;
      bus.fixture = _SeekPlayer();
      final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
      addTearDown(bridge.dispose);
      final query = {'playbackId': 'local'};
      final limited = await bus.send(
        'media.current',
        query,
        permissions: {...connectPermissions}
          ..remove(ConnectPermission.playbackControl),
      );
      expect(limited.containsKey('seekRevision'), isFalse);
      final available = await bus.send('media.current', query);
      expect(available['seekRevision'], 0);
      expect(available['seekable'], isTrue);
      final opening = bus.send('media.play', {
        'reference': _reference.data,
        'restart': false,
        'positionMs': 10000,
      });
      await tester.pump();
      bus.fixture.started.complete();
      expect(await opening, {...tvReading(), 'playbackId': 'local'});
    },
  );

  for (final mode in [
    'ordinary',
    'slow',
    'failure',
    'manualPhone',
    'manualTv',
    'duringSeek',
    'live',
    'older',
  ]) {
    testWidgets('phone to TV calibration respects $mode', (tester) async {
      await mount(tester);
      final phone = _SeekPlayer();
      bus.fixture = phone;
      final transfer = handoffToTv(context);
      await tester.pump();
      // Advance in ordinary one-second samples, without a discontinuity.
      final steps = mode == 'ordinary' ? 4 : 7;
      for (var i = 0; i < steps; i++) {
        phone.position += const Duration(seconds: 1);
        await tester.pump(const Duration(seconds: 1));
      }
      if (mode == 'manualPhone') phone.seekRevision++;
      bus.client.response.complete(
        mode == 'older'
            ? {'playbackId': 'target'}
            : tvReading(
                revision: mode == 'manualTv' ? 1 : 0,
                seekable: mode != 'live',
              ),
      );
      await tester.pump();
      final calibrates = ['slow', 'failure', 'duringSeek'].contains(mode);
      if (calibrates) {
        expect(phone.pauses, 0);
        expect(bus.client.calls, ['media.play', 'playback.seek']);
        expect(bus.client.requests.last, {
          'playbackId': 'target',
          'positionMs': 17000,
          'expectedPositionMs': 10000,
          'expectedSeekRevision': 0,
        });
        if (mode == 'duringSeek') phone.seekRevision++;
        if (mode == 'failure') {
          bus.client.aligned.completeError(const ConnectFailure('timeout'));
        } else {
          bus.client.aligned.complete(tvReading(revision: 1, position: 17000));
        }
      }
      await transfer;
      expect(
        phone.pauses,
        ['ordinary', 'slow', 'older'].contains(mode) ? 1 : 0,
      );
      expect(
        bus.client.calls.where((action) => action == 'media.play'),
        hasLength(1),
      );
      expect(
        bus.client.calls.where((action) => action == 'playback.seek'),
        hasLength(calibrates ? 1 : 0),
      );
      final retire = ['live', 'manualPhone', 'duringSeek'].contains(mode);
      expect(bus.client.calls.contains('playback.handoff'), retire);
      if (retire) {
        expect(
          bus.client.requests.last['expectedSeekRevision'],
          mode == 'duringSeek' ? 1 : 0,
        );
      }
    });
  }

  for (final mode in [
    'ordinary',
    'slow',
    'failure',
    'manualPhone',
    'manualTv',
    'duringSeek',
    'live',
    'lostSeek',
  ]) {
    testWidgets('TV to phone calibration respects $mode', (tester) async {
      await mount(tester);
      final phone = _SeekPlayer();
      bus.fixture = phone;
      bus.client.seekRevision = 3;
      bus.client.seekable = mode != 'live';
      final transfer = handoffFromTv(context);
      await tester.pump();
      expect(phone.requested, const Duration(seconds: 10));
      final steps = mode == 'ordinary' ? 4 : 7;
      for (var i = 1; i <= steps; i++) {
        bus.client.advance(10000 + i * 1000);
        await tester.pump(const Duration(seconds: 1));
      }
      if (mode == 'manualPhone') phone.seekRevision++;
      if (mode == 'manualTv') bus.client.seekRevision = 4;
      if (mode == 'lostSeek') bus.client.seekable = false;
      phone.started.complete();
      await tester.pump();
      final calibrates = ['slow', 'failure', 'duringSeek'].contains(mode);
      if (calibrates) {
        expect(bus.client.calls.contains('playback.handoff'), isFalse);
        expect(phone.seeks, [const Duration(seconds: 17)]);
        if (mode == 'duringSeek') phone.seekRevision++;
        if (mode == 'failure') {
          phone.aligned.completeError(const ConnectFailure('timeout'));
        } else {
          phone.aligned.complete();
        }
      }
      await transfer;
      expect(phone.seeks, hasLength(calibrates ? 1 : 0));
      final transferred = mode == 'slow' || mode == 'ordinary';
      expect(bus.client.calls.contains('playback.handoff'), transferred);
      if (transferred) {
        expect(bus.client.requests.last, {
          'playbackId': 'remote',
          'expectedPositionMs': bus.client.finalPosition,
          'expectedSeekRevision': 3,
        });
        expect(
          bus.client.calls.where((a) => a == 'media.current'),
          hasLength(calibrates ? 4 : 3),
        );
      }
      expect(
        phone.pauses,
        ['manualTv', 'live', 'lostSeek'].contains(mode) ? 1 : 0,
      );
    });
  }

  final cancelWait = find.byKey(const ValueKey('connect-wait-cancel'));
  testWidgets('cancel a slow handoff and ignore its reply during a new one', (
    tester,
  ) async {
    await mount(tester);
    final first = handoffToTv(context);
    await tester.pump();
    final scope = bus.client.sentScope!;
    final lateReply = bus.client.response;
    expect(scope.cancelled, isFalse);
    await tester.pump(const Duration(milliseconds: 499));
    expect(cancelWait, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('正在等待电视接续播放…'), findsOneWidget);
    expect(tester.getSemantics(cancelWait).label, '取消');
    expect(tester.getSize(cancelWait).height, greaterThanOrEqualTo(48));
    expect(navigator.currentState!.canPop(), isFalse);
    await tester.tap(cancelWait);
    await tester.pump();
    expect(scope.cancelled, isTrue);
    expect(cancelWait, findsNothing);
    await first;
    expect(bus.fixture.pauses, 0);
    expect(bus.client.calls, ['media.play']);

    bus.client.response = Completer<Json>();
    final second = handoffToTv(context);
    await tester.pump();
    expect(bus.client.sentScope, isNot(same(scope)));
    lateReply.complete({'playbackId': 'retired'});
    await tester.pump();
    expect(bus.fixture.pauses, 0);
    expect(bus.client.sentScope!.cancelled, isFalse);
    bus.client.response.complete({'playbackId': 'current'});
    await second;
    expect(bus.fixture.pauses, 1);
    expect(bus.client.calls, ['media.play', 'media.play']);
  });

  for (final change in [
    'route',
    'detach',
    'instance',
    'account',
    'disconnect',
  ]) {
    testWidgets('withdraw unconfirmed handoff on $change', (tester) async {
      await mount(tester);
      bus.localPlayback.value = true;
      final pending = handoffToTv(context);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 550));
      expect(cancelWait, findsOneWidget);
      final scope = bus.client.sentScope!;
      switch (change) {
        case 'route':
          await tester.pumpWidget(const SizedBox());
        case 'detach':
          bus.attached = false;
          bus.localPlayback.value = false;
        case 'instance':
          bus.fixture.playbackId = 'replacement';
        case 'account':
          bus.app.servers = [_nas];
          bus.app.notifyListeners();
        case 'disconnect':
          bus.client.dropConnection();
      }
      await tester.pump(const Duration(milliseconds: 250));
      expect(scope.cancelled, isTrue);
      await pending;
      await tester.pump();
      expect(cancelWait, findsNothing);
      bus.client.response.complete({'playbackId': 'late'});
      await tester.pump();
      expect(bus.client.calls, ['media.play']);
      expect(bus.fixture.pauses, 0);
    });
  }

  testWidgets(
    'closing the source after TV acknowledgement never stops the TV',
    (tester) async {
      await mount(tester);
      bus.localPlayback.value = true;
      final gate = bus.client.verificationGate = Completer<void>();
      bus.client.publishStart = false;
      final pending = handoffToTv(context);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final cancel = tester.widget<TextButton>(cancelWait).onPressed!;
      bus.client.response.complete({'playbackId': 'target'});
      await tester.pump();
      expect(bus.client.calls, ['media.play', 'media.current']);
      // The acknowledgement microtask schedules removal. Paint that frame
      // while verification is still blocked and the source is still open.
      await tester.pump();
      expect(cancelWait, findsNothing);
      cancel();
      bus.attached = false;
      bus.localPlayback.value = false;
      await tester.pump(const Duration(seconds: 1));
      expect(bus.client.sentScope!.cancelled, isFalse);
      gate.complete();
      await pending;
      expect(bus.client.calls, ['media.play', 'media.current']);
      expect(bus.fixture.pauses, 0);
    },
  );

  for (final toTv in [true, false]) {
    testWidgets('duplicate handoff gets feedback, to TV $toTv', (tester) async {
      await mount(tester);
      final transfer = toTv ? handoffToTv : handoffFromTv;
      final first = transfer(context);
      await tester.pump();
      final before = bus.client.calls.toList();
      await transfer(context);
      await tester.pump();
      expect(find.text('正在接续播放，请稍候'), findsOneWidget);
      expect(bus.client.calls, before);
      if (toTv) {
        bus.client.response.complete({'playbackId': 'target'});
      } else {
        bus.fixture.started.complete();
      }
      await first;
      expect(bus.fixture.pauses, toTv ? 1 : 0);
    });
  }
  for (final reason in [
    'lateState',
    'transition',
    'differentCut',
    'noId',
    'replaced',
    'switched',
    'sourceSeek',
  ]) {
    testWidgets('TV start verification before pausing the phone: $reason', (
      tester,
    ) async {
      await mount(tester);
      bus.client.publishStart = false;
      if (reason == 'replaced') bus.client.verificationError = 'stale';
      bus.client.duringVerification = () {
        if (reason == 'transition') bus.client.state.remove('playback');
        if (reason == 'differentCut') {
          bus.client.finalReference = {..._reference.data, 'version': 'a' * 64};
        }
        if (reason == 'switched') {
          bus.client.state['playback'] = {'playbackId': 'newer'};
        }
        if (reason == 'sourceSeek') {
          bus.fixture.position = const Duration(minutes: 2);
        }
      };
      final pending = handoffToTv(context);
      await tester.pump();
      bus.client.response.complete({
        if (reason != 'noId') 'playbackId': 'target',
      });
      await pending;
      expect(
        bus.fixture.pauses,
        const {'lateState', 'transition'}.contains(reason) ? 1 : 0,
      );
      expect(bus.client.calls, [
        'media.play',
        if (reason != 'noId') 'media.current',
        if (reason == 'sourceSeek') 'playback.handoff',
      ]);
      if (reason != 'noId') {
        expect(bus.client.requests[1], {'playbackId': 'target'});
      }
    });
  }
  for (final change in ['account', 'cut', 'detach']) {
    testWidgets('a late TV startup cannot acknowledge another $change', (
      tester,
    ) async {
      await mount(tester);
      bus.television = true;
      final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
      addTearDown(bridge.dispose);
      final result = expectLater(
        bus.send('media.play', {'reference': _reference.data, 'restart': true}),
        throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'stale')),
      );
      await tester.pump();
      expect(bus.fixture.selected, 'cut');
      switch (change) {
        case 'account':
          bus.app.servers = [
            Server.fromJson({
              ..._server.toJson(),
              'remoteServerId': 'new-server',
            }),
          ];
        case 'cut':
          bus.fixture.sourceId = 'another';
        case 'detach':
          bus.attached = false;
      }
      bus.fixture.started.complete();
      await result;
      expect(bus.fixture.pauses, 0);
    });
  }
  for (final mode in ['failure', 'switch']) {
    testWidgets('source keeps playing on $mode', (tester) async {
      await mount(tester);
      final pending = handoffToTv(context);
      await tester.pump();
      if (mode == 'failure') {
        bus.client.response.completeError(const ConnectFailure('unavailable'));
      } else {
        bus.fixture.playbackId = 'another';
        bus.client.response.complete({});
      }
      await pending;
      expect(bus.fixture.pauses, 0);
    });
  }
  testWidgets('TV pauses after local startup using latest progress', (
    tester,
  ) async {
    await mount(tester);
    final pending = handoffFromTv(context);
    await tester.pump();
    expect(bus.client.calls, ['media.current', 'media.current']);
    expect(bus.fixture.requested, const Duration(seconds: 10));
    bus.fixture.started.complete();
    await pending;
    expect(bus.client.calls.last, 'playback.handoff');
    expect(bus.client.requests.last, {
      'playbackId': 'remote',
      'expectedPositionMs': 11000,
    });
    expect(bus.fixture.playScope?.cancelled, true);
    expect(bus.fixture.selected, 'cut');
  });
  testWidgets(
    'TV bridge validates permissions, revision and startup acknowledgement',
    (tester) async {
      await mount(tester);
      bus.television = true;
      final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
      addTearDown(bridge.dispose);
      final payload = {
        'reference': _reference.data,
        'restart': false,
        'positionMs': 12000,
      };
      await expectLater(
        bus.send('media.play', payload, permissions: {}),
        throwsA(isA<ConnectFailure>()),
      );
      await expectLater(
        bus.send('media.play', {...payload, 'url': 'arbitrary'}),
        throwsA(isA<ConnectFailure>()),
      );
      await expectLater(
        bus.send('media.enqueue', {
          'reference': _reference.data,
          'next': true,
          'revision': 2,
        }),
        throwsA(
          isA<ConnectFailure>().having((e) => e.code, 'code', 'conflict'),
        ),
      );
      var completed = false;
      final pending = bus.send('media.play', payload).then((_) {
        completed = true;
      });
      await tester.pump();
      expect(bus.fixture.requested, const Duration(seconds: 12));
      expect(completed, isFalse);
      bus.fixture.started.complete();
      await pending;
      expect(completed, isTrue);
    },
  );
  testWidgets('local by default and no silent retarget to a different TV', (
    tester,
  ) async {
    await mount(tester);
    expect(await chooseMediaTarget(context, _server, _item, 'cut'), isTrue);
    await bus.app.preferences.setString('connect.preferredTarget', 'other');
    expect(await chooseMediaTarget(context, _server, _item, 'cut'), isTrue);
    expect(bus.client.calls, isEmpty);
  });

  testWidgets('multiple candidates block remote input until physical back', (
    tester,
  ) async {
    await mount(tester);
    bus.television = true;
    bus.app.servers.add(_server);
    final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
    addTearDown(bridge.dispose);
    final payload = {'reference': _reference.data, 'restart': false};
    final pending = bus.send('media.play', payload);
    final cancelled = expectLater(
      pending,
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'cancelled')),
    );
    await tester.pumpAndSettle();
    expect(bus.blocked, isTrue);
    expect(find.text('选择本机媒体源'), findsOneWidget);
    await expectLater(
      bus.send('media.play', payload),
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'busy')),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await cancelled;
    expect(bus.blocked, isFalse);
    expect(bus.fixture.requested, isNull);
  });
  testWidgets('TV to phone startup failure does not send pause', (
    tester,
  ) async {
    await mount(tester);
    final pending = handoffFromTv(context);
    await tester.pump();
    bus.fixture.started.completeError(const ConnectFailure('unavailable'));
    await pending;
    expect(bus.client.calls, ['media.current', 'media.current']);
  });

  testWidgets(
    'a temporary QR with a matching TV id never inherits the playback target',
    (tester) async {
      await mount(tester);
      await bus.app.preferences.setString('connect.preferredTarget', 'tv');
      expect(bus.client.device!.remembered, isFalse);
      expect(hasPreferredTv(context), isFalse);
      expect(await chooseMediaTarget(context, _server, _item, 'cut'), isTrue);
      expect(bus.client.calls, isEmpty);
    },
  );

  testWidgets(
    'bottom sheet exposes the selected TV, local override and queue commands',
    (tester) async {
      await mount(tester);
      bus.client.device = const ConnectDevice(
        id: 'tv',
        type: 'tv',
        name: 'TV',
        remembered: true,
      );
      bus.client.state['queue'] = {'revision': 3};
      await bus.app.preferences.setString('connect.preferredTarget', 'tv');
      expect(hasPreferredTv(context), isTrue);
      final pending = chooseMediaTarget(
        context,
        _server,
        _item,
        'cut',
        showMenu: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('在 TV 播放'), findsOneWidget);
      expect(find.text('添加到电视播放队列'), findsOneWidget);
      await tester.tap(find.text('在此设备播放'));
      await tester.pumpAndSettle();
      expect(await pending, isTrue);
      expect(bus.client.calls, isEmpty);
    },
  );

  testWidgets(
    'detail command cannot stack a route above an attached TV player',
    (tester) async {
      await mount(tester);
      bus.television = true;
      final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
      addTearDown(bridge.dispose);
      await expectLater(
        bus.send('media.detail', {'reference': _reference.data}),
        throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'busy')),
      );
      await tester.pumpAndSettle();
      expect(observer.pushed, isNull);
      expect(navigator.currentState!.canPop(), isFalse);
      expect(bus.fixture.requested, isNull);
    },
  );

  testWidgets('Connect does not replace a hidden mobile player', (
    tester,
  ) async {
    await mount(tester);
    bus.localPlayback.value = true;
    await handoffFromTv(context);
    await tester.pump();
    expect(bus.client.calls, isEmpty);
    expect(bus.fixture.requested, isNull);
    expect(find.text('请先退出本机播放器，再接续电视播放'), findsOneWidget);
  });
  for (final mode in ['seek', 'version']) {
    testWidgets('phone $mode during startup preserves the source session', (
      tester,
    ) async {
      await mount(tester);
      final pending = handoffToTv(context);
      await tester.pump();
      if (mode == 'seek') {
        bus.fixture.position = const Duration(minutes: 20);
      } else {
        bus.fixture.sourceId = 'another';
      }
      bus.client.response.complete({'playbackId': 'target'});
      await pending;
      expect(bus.fixture.pauses, 0);
      expect(bus.client.calls, ['media.play', 'playback.handoff']);
      expect(bus.client.requests.last['playbackId'], 'target');
    });
    testWidgets(
      'TV $mode during startup retains source and retires target reporting',
      (tester) async {
        await mount(tester);
        final pending = handoffFromTv(context);
        await tester.pump();
        if (mode == 'seek') {
          bus.client.finalPosition = 0;
        } else {
          bus.client.finalReference = {..._reference.data, 'version': 'a' * 64};
        }
        bus.fixture.started.complete();
        await pending;
        expect(bus.client.calls, [
          'media.current',
          'media.current',
          'media.current',
        ]);
        expect(bus.fixture.pauses, 1);
      },
    );
  }
  for (final code in [
    'busy',
    'conflict',
    'stale',
    'disconnected',
    'timeout',
    'failed',
    'cancelled',
  ]) {
    final rejected = const {'busy', 'conflict', 'stale'}.contains(code);
    testWidgets('TV final pause $code only retires phone on explicit refusal', (
      tester,
    ) async {
      await mount(tester);
      bus.client.handoffFailure = code;
      final pending = handoffFromTv(context);
      await tester.pump();
      expect(bus.fixture.playScope?.cancelled, false);
      bus.fixture.started.complete();
      await pending;
      expect(bus.client.calls, [
        'media.current',
        'media.current',
        'media.current',
        'playback.handoff',
      ]);
      expect(bus.client.requests.last, {
        'playbackId': 'remote',
        'expectedPositionMs': 11000,
      });
      expect(bus.fixture.pauses, rejected ? 1 : 0);
    });
    testWidgets(
      'phone final pause $code only retires acknowledged TV on explicit refusal',
      (tester) async {
        await mount(tester);
        bus.fixture.refusal = code;
        final pending = handoffToTv(context);
        await tester.pump();
        bus.client.response.complete({'playbackId': 'target'});
        await pending;
        expect(bus.fixture.pauses, 0);
        expect(bus.client.calls, [
          'media.play',
          if (rejected) 'playback.handoff',
        ]);
        if (rejected) {
          expect(bus.client.requests.last, {
            'playbackId': 'target',
            'expectedPositionMs': 10000,
          });
        }
      },
    );
  }
  for (final code in ['timeout', 'disconnected']) {
    testWidgets(
      'third read $code retires unchanged receiver without pausing TV',
      (tester) async {
        await mount(tester);
        bus.client.lastReadFailure = code;
        final pending = handoffFromTv(context);
        await tester.pump();
        bus.fixture.started.complete();
        await pending;
        expect(bus.fixture.pauses, 1);
        expect(bus.client.calls, [
          'media.current',
          'media.current',
          'media.current',
        ]);
      },
    );
  }
  for (final change in ['id', 'account', 'seek', 'source', 'detach']) {
    testWidgets('failed final read preserves receiver after $change', (
      tester,
    ) async {
      await mount(tester);
      bus.client.lastReadFailure = 'timeout';
      bus.client.beforeLastReadFailure = () {
        switch (change) {
          case 'id':
            bus.fixture.playbackId = 'other';
          case 'account':
            bus.app.servers = [_nas];
          case 'seek':
            bus.fixture.position += const Duration(seconds: 30);
          case 'source':
            bus.fixture.sourceId = 'other';
          case 'detach':
            bus.attached = false;
        }
      };
      final pending = handoffFromTv(context);
      await tester.pump();
      bus.fixture.started.complete();
      await pending;
      expect(bus.client.calls, [
        'media.current',
        'media.current',
        'media.current',
      ]);
      expect(bus.fixture.pauses, 0);
    });
  }
  for (final change in ['id', 'source', 'seek']) {
    testWidgets(
      'TV rejection after target $change does not pause newer playback',
      (tester) async {
        await mount(tester);
        bus.client.handoffFailure = 'busy';
        bus.client.beforeHandoffReply = () {
          switch (change) {
            case 'id':
              bus.fixture.playbackId = 'new';
            case 'source':
              bus.fixture.sourceId = 'different';
            case 'seek':
              bus.fixture.position += const Duration(seconds: 30);
          }
        };
        final pending = handoffFromTv(context);
        await tester.pump();
        bus.fixture.started.complete();
        await pending;
        expect(bus.client.calls.last, 'playback.handoff');
        expect(bus.fixture.pauses, 0);
      },
    );
  }
  testWidgets(
    'local refusal without acknowledged target ID never guesses from TV state',
    (tester) async {
      await mount(tester);
      bus.fixture.refusal = 'busy';
      final pending = handoffToTv(context);
      await tester.pump();
      bus.client.response.complete({});
      await pending;
      expect(bus.client.calls, ['media.play']);
    },
  );
  for (final online in [true, false]) {
    testWidgets(
      'new player keeps manual position and local Trakt plan, online=$online',
      (tester) async {
        final server = TraktFixture()
          ..seed()
          ..online = online;
        final library = _Library();
        final app = _App(
          await SharedPreferences.getInstance(),
          traktApi: server.api(),
          library: library,
        );
        await app.trakt.load();
        await app.trakt.configure(enabled: true);
        addTearDown(app.dispose);
        await mount(tester, app: app);
        bus.television = true;
        bus.attached = false;
        final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
        addTearDown(bridge.dispose);
        final scope = RequestScope();
        final ref = ConnectMediaReference.create(
          _server,
          library.film,
          'cut',
          stableId: 'server',
        );
        late MaterialPageRoute<dynamic> route;
        late PlayerPage page;
        // Trakt's fixture uses asynchronous HTTP streams. Let them drain
        // before mounting the platform player on the next Flutter frame.
        final error = await tester.runAsync<Object>(() async {
          final pushed = Completer<void>();
          observer.onPush = pushed.complete;
          final pending = bus
              .send('media.play', {
                'reference': ref.data,
                'restart': false,
                'positionMs': 12000,
              }, scope: scope)
              .then<Object>((v) => v, onError: (Object e) => e);
          await Future.any([pushed.future, pending])
              .timeout(const Duration(seconds: 4));
          if (observer.pushed == null) return pending;
          route = observer.pushed!;
          page = route.builder(context) as PlayerPage;
          scope.cancel();
          scheduleMicrotask(() => page.onConnectStarted!(true));
          return pending.timeout(const Duration(seconds: 2));
        });
        expect(
          error,
          isA<ConnectFailure>().having((e) => e.code, 'code', 'cancelled'),
        );
        expect(page.traktPlan, isNotNull);
        expect(page.traktPlan!.online, online);
        expect(page.connectPosition, const Duration(seconds: 12));
        expect(page.restart, isFalse);
        expect(route.isActive, isTrue);
        navigator.currentState!.removeRoute(route);
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'idle TV receives resolved version in pending queue at revision zero',
    (tester) async {
      await mount(tester);
      bus.television = true;
      bus.attached = false;
      bus.state.clear();
      final pending = ConnectPendingQueue(bus, () => navigator.currentState);
      addTearDown(pending.dispose);
      final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
      addTearDown(bridge.dispose);
      final message = {
        'reference': _reference.data,
        'revision': 0,
        'next': false,
      };
      await bus.send('media.enqueue', message);
      expect(object(bus.state['queue'])['total'], 1);
      await expectLater(
        bus.send('media.enqueue', message),
        throwsA(
          isA<ConnectFailure>().having((e) => e.code, 'code', 'conflict'),
        ),
      );
      final queue = takeConnectQueue(bus, bus.app.api(_server), _item, 'cut')!;
      expect(queue.sourceFor(_item), 'cut');
      queue.dispose();
      expect(observer.pushed, isNull);
    },
  );
  testWidgets(
    'a cross-server append preserves the current account and pending IDs',
    (tester) async {
      await mount(tester);
      bus.television = true;
      bus.attached = false;
      bus.state.clear();
      final other = Server.fromJson({
        ..._server.toJson(),
        'id': 'other',
        'remoteServerId': 'second-server',
      });
      bus.app.servers.add(other);
      final pending = ConnectPendingQueue(bus, () => navigator.currentState);
      addTearDown(pending.dispose);
      final bridge = ConnectMediaBridge(bus, () => navigator.currentState);
      addTearDown(bridge.dispose);
      await bus.send('media.enqueue', {
        'reference': _reference.data,
        'revision': 0,
        'next': false,
      });
      final prior = object(bus.state['queue']);
      await expectLater(
        bus.send('media.enqueue', {
          'reference': ConnectMediaReference.create(other, _item, 'cut').data,
          'revision': prior['revision'],
          'next': true,
        }),
        throwsA(
          isA<ConnectFailure>().having((e) => e.code, 'code', 'wrongAccount'),
        ),
      );
      expect(bus.app.active, same(_server));
      expect(bus.state['queue'], prior);
      expect(navigator.currentState!.canPop(), isFalse);
      final queue = takeConnectQueue(bus, bus.app.api(_server), _item, null)!;
      addTearDown(queue.dispose);
      expect(
        queue.entryId(queue.currentEntry),
        objects(prior['items']).single['id'],
      );
      expect(queue.sourceFor(queue.currentEntry), 'cut');
    },
  );
  for (final mode in ['choose', 'cancel', 'switch', 'lightweight']) {
    testWidgets('phone version sheet for file episode with no source: $mode', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = _NasApp(await SharedPreferences.getInstance());
      await mount(tester, app: app);
      final item = mode == 'lightweight'
          ? MediaItem({..._episode.data}..remove('MediaSources'))
          : _episode;
      final pending = chooseMediaTarget(
        context,
        _nas,
        item,
        null,
        showMenu: true,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('在 TV 播放'));
      await tester.pumpAndSettle();
      expect(find.text('选择播放版本'), findsOneWidget);
      expect(bus.client.calls, isEmpty);
      if (mode == 'cancel') {
        await tester.binding.handlePopRoute();
      } else {
        if (mode == 'switch') app.servers = [_server];
        bus.client.response.complete({});
        await tester.tap(find.text('2160p'));
      }
      await tester.pumpAndSettle();
      expect(await pending, isFalse);
      if (mode == 'switch' || mode == 'cancel') {
        expect(bus.client.calls, isEmpty);
      } else {
        expect(bus.client.calls, ['media.play']);
        final reference = object(bus.client.requests.single['reference']);
        expect(reference['path'], 'series/2160p.mkv');
        expect(reference['season'], 2);
        expect(reference['episode'], 7);
        expect(reference.toString(), isNot(contains('local-2160p')));
      }
    });
  }
  for (final missing in [
    ConnectPermission.mediaLaunch,
    ConnectPermission.playbackControl,
    ConnectPermission.playbackInfo,
  ]) {
    testWidgets(
      'both handoff directions require ${missing.name} before sending',
      (tester) async {
        await mount(tester);
        bus.client.permissions = {...connectPermissions}..remove(missing);
        bus.client.response.complete({});
        bus.fixture.started.complete();
        await handoffToTv(context);
        await handoffFromTv(context);
        expect(bus.client.calls, isEmpty);
        expect(bus.fixture.pauses, 0);
        expect(bus.fixture.requested, isNull);
      },
    );
  }
  for (final queue in [true, false]) {
    testWidgets(
      'ordinary launch without playback info, queue permission=$queue',
      (tester) async {
        await mount(tester);
        bus.client.permissions = {
          ConnectPermission.mediaLaunch,
          if (queue) ConnectPermission.queueManagement,
        };
        bus.client.state = {};
        final pending = chooseMediaTarget(
          context,
          _server,
          _item,
          'cut',
          showMenu: true,
        );
        await tester.pumpAndSettle();
        expect(find.text('添加到电视播放队列'), findsNothing);
        expect(find.text('在电视下一部播放'), findsNothing);
        bus.client.response.complete({});
        await tester.tap(find.text('在 TV 播放'));
        await tester.pumpAndSettle();
        expect(await pending, isFalse);
        expect(bus.client.calls, ['media.play']);
      },
    );
  }
}
