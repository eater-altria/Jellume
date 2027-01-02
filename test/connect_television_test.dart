import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/connect/television.dart';
import 'package:jellume/ui/link_qr.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

import 'support/connect_screens.dart';

class _Host extends ChangeNotifier
    implements ConnectTelevision, ConnectDiscoveryStatus {
  @override
  bool localNetworkDenied = false;
  void denyNetwork() {
    localNetworkDenied = true;
    notifyListeners();
  }

  @override
  String name = 'Demo TV';
  @override
  bool enabled = true, accepting = true, listening = true;
  @override
  int pairingRevision = 0;
  @override
  String? errorCode;
  void requestSelection() {
    address = null;
    listening = false;
    errorCode = 'selectNetwork';
    hidePairing();
    notifyListeners();
  }

  @override
  String? address = '192.0.2.1';
  @override
  List<String> get addresses => ['192.0.2.1', '192.0.2.2'];
  @override
  Uri? link;
  @override
  DateTime? expiresAt;
  @override
  List<ConnectDevice> devices = [
    ConnectDevice(
      id: 'demo',
      type: 'ios',
      name: 'Test phone',
      online: true,
      remembered: true,
      permissions: connectPermissions,
      lastSeen: DateTime(2026),
    ),
    const ConnectDevice(
      id: 'other',
      type: 'browser',
      name: 'Tablet',
      online: true,
      inputOnly: true,
      permissions: {ConnectPermission.textInput},
    ),
  ];
  @override
  int get onlineCount => devices.where((d) => d.online).length;
  bool input = false;
  int refreshes = 0;
  @override
  Future<void> showPairing({bool inputOnly = false}) async {
    if (!enabled) return;
    input = inputOnly;
    link = Uri.parse('http://192.0.2.1/#demo');
    expiresAt = DateTime.now().add(const Duration(minutes: 3));
    notifyListeners();
  }

  @override
  void hidePairing() {
    link = null;
    notifyListeners();
  }

  @override
  Future<void> refreshPairing() async {
    refreshes++;
  }

  @override
  Future<void> setAccepting(bool value) async {
    accepting = value;
    notifyListeners();
  }

  @override
  Future<void> disable() async {
    enabled = listening = false;
    hidePairing();
  }

  @override
  Future<void> enable({String? address}) async {
    enabled = listening = true;
    errorCode = null;
    localNetworkDenied = false;
    this.address = address ?? this.address;
    notifyListeners();
  }

  @override
  Future<void> revokeAll() async {
    devices.clear();
    notifyListeners();
  }

  @override
  void disconnect(String id) {
    devices.removeWhere((d) => d.id == id);
    notifyListeners();
  }

  Set<ConnectPermission>? granted;
  @override
  Future<void> grant(String id, Set<ConnectPermission> permissions) async {
    granted = permissions;
  }

  @override
  Future<void> setName(String value) async {
    name = value;
    notifyListeners();
  }

  @override
  Future<void> revoke(String id) async => disconnect(id);

  void expire() {
    expiresAt = DateTime.now().subtract(const Duration(seconds: 1));
    notifyListeners();
  }

  void paired() {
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
  bool get television => true;
  @override
  bool blocked = false;
  @override
  VoidCallback blockRemote() {
    blocked = true;
    return () => blocked = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_Bus> _open(
  WidgetTester tester, {
  bool input = false,
  double scale = 1,
  ThemeData? theme,
  Key? capture,
  bool apple = false,
}) async {
  final bus = _Bus();
  await tester.pumpWidget(
    ConnectScope(
      bus: bus,
      child: TvMode(
        enabled: true,
        appleTv: apple,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: capture == null
                ? child!
                : RepaintBoundary(key: capture, child: child),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => TvConnectPage(inputOnly: input),
                  ),
                ),
                child: const Text('origin'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tap(tester, 'origin');
  return bus;
}

Future<void> tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void _expectInGrantViewport(WidgetTester tester, Finder item) {
  final viewport = tester.getRect(
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(SingleChildScrollView),
    ),
  );
  final rect = tester.getRect(item);
  expect(rect.top, greaterThanOrEqualTo(viewport.top - 0.01));
  expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + 0.01));
}

void _expectGrantFocus(WidgetTester tester, ConnectPermission current) {
  for (final permission in connectPermissions) {
    final row = find.byKey(ValueKey(permission));
    final element = tester.element(row);
    final box = tester.widget<DecoratedBox>(row);
    final active = permission == current;
    expect(Focus.of(element).hasFocus, active, reason: permission.name);
    expect(box.position, DecorationPosition.foreground);
    expect(
      (box.decoration as BoxDecoration).border,
      active
          ? Border.all(color: tvFocusColor(Theme.of(element)), width: 3)
          : null,
      reason: permission.name,
    );
    expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
    if (active) _expectInGrantViewport(tester, row);
  }
}

Finder get qr =>
    find.byWidgetPredicate((w) => w is CustomPaint && w.painter is LinkQr);

void main() {
  if (captureConnectScreens) {
    testWidgets('capture TV pairing with a non-routable synthetic QR', (
      tester,
    ) async {
      await loadConnectFonts(tester);
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      for (final apple in [false, true]) {
        final name = apple ? 'apple-tv' : 'android-tv';
        tester.view.physicalSize = apple
            ? const Size(1920, 1080)
            : const Size(960, 540);
        final key = ValueKey(name);
        final theme = createAppTheme(
          Color(AppState.defaults['accentColor'] as int),
          apple ? Brightness.dark : Brightness.light,
        );
        await _open(
          tester,
          apple: apple,
          capture: key,
          theme: tvTheme(
            theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'RemoteTest'),
            ),
          ),
        );
        expect(qr, findsOneWidget);
        await captureConnectScreen(tester, key, '$name-pairing');
        final scope = RequestScope();
        final response = approveConnect(
          tester.element(find.byType(TvConnectPage)),
          ConnectApproval(
            const ConnectDevice(id: 'fixture', name: '测试手机', type: 'ios'),
            '123456',
            scope,
          ),
        );
        await captureConnectScreen(tester, key, '$name-approval');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(await response, ConnectDecision.deny);
        scope.cancel();
        await tap(tester, '管理授权范围');
        _expectGrantFocus(tester, ConnectPermission.navigation);
        _expectInGrantViewport(tester, find.text('远程配置需要单独扫码授权。'));
        await captureConnectScreen(tester, key, '$name-grants');
        await _press(tester, LogicalKeyboardKey.arrowDown);
        await _press(tester, LogicalKeyboardKey.select);
        _expectGrantFocus(tester, ConnectPermission.textInput);
        await captureConnectScreen(tester, key, '$name-grants-next');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }
  testWidgets(
    'a Bonjour restriction preserves QR and can be retried explicitly',
    (tester) async {
      final host = (await _open(tester)).host;
      host.denyNetwork();
      await tester.pumpAndSettle();
      expect(qr, findsOneWidget);
      expect(find.textContaining('本地网络访问受限'), findsOneWidget);
      await tap(tester, '刷新二维码');
      expect(host.localNetworkDenied, isFalse);
      expect(find.textContaining('本地网络访问受限'), findsNothing);
      expect(qr, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'physical approval, denial, cancellation and input-only restrictions',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('origin'))),
      );
      final context = tester.element(find.text('origin'));
      final scope = RequestScope();
      Future<ConnectDecision> prompt(String type, {bool input = false}) =>
          approveConnect(
            context,
            ConnectApproval(
              ConnectDevice(id: 'demo', type: type, name: 'Demo'),
              '123456',
              scope,
              inputOnly: input,
            ),
          );
      final first = prompt('ios');
      await tester.pumpAndSettle();
      expect(find.text('123456'), findsOneWidget);
      expect(find.text('始终允许此设备'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('123456'), findsNothing);
      expect(await first, ConnectDecision.deny);
      final web = prompt('browser');
      await tester.pumpAndSettle();
      expect(find.text('始终允许此设备'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('123456'), findsNothing);
      expect(await web, ConnectDecision.once);
      final input = prompt('android', input: true);
      await tester.pumpAndSettle();
      expect(find.text('仅本次允许'), findsNothing);
      expect(find.text('始终允许此设备'), findsNothing);
      await tap(tester, '仅允许本次输入');
      expect(await input, ConnectDecision.inputOnly);
      final expired = prompt('ios');
      await tester.pumpAndSettle();
      scope.cancel();
      await tester.pumpAndSettle();
      expect(await expired, ConnectDecision.deny);
      expect(find.text('origin'), findsOneWidget);
    },
  );
  testWidgets(
    'QR route isolates remote input, refreshes and returns without disconnecting peers',
    (tester) async {
      final bus = await _open(tester, input: true);
      expect(bus.blocked, isTrue);
      expect(bus.host.input, isTrue);
      expect(qr, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(bus.host.refreshes, 1);
      bus.host.paired();
      await tester.pumpAndSettle();
      expect(find.text('origin'), findsOneWidget);
      expect(bus.host.link, isNull);
      expect(bus.host.onlineCount, 2);
      expect(bus.blocked, isFalse);
    },
  );
  testWidgets('network choice precedes QR and is usable with the remote', (
    tester,
  ) async {
    final host = (await _open(tester, input: true)).host;
    host.requestSelection();
    await tester.pumpAndSettle();
    expect(find.text('请选择手机能访问的局域网地址。'), findsOneWidget);
    expect(find.text('选择网络地址'), findsOneWidget);
    expect(find.text('切换网络地址'), findsNothing);
    expect(qr, findsNothing);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(host.listening, isFalse);
    expect(qr, findsNothing);
    await _press(tester, LogicalKeyboardKey.enter);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(host.address, '192.0.2.2');
    expect(host.input, isTrue);
    expect(qr, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('can switch address, pause, resume and explicitly turn off', (
    tester,
  ) async {
    final host = (await _open(tester)).host;
    await tap(tester, '切换网络地址');
    await tap(tester, '192.0.2.2');
    expect(host.address, '192.0.2.2');
    await tap(tester, '暂停接受新连接');
    expect(qr, findsNothing);
    await tap(tester, '恢复接受新连接');
    expect(qr, findsOneWidget);
    await tap(tester, '关闭 Jellume Connect');
    await tap(tester, '确认');
    expect(host.enabled, isFalse);
    expect(qr, findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });
  testWidgets(
    'permissions exclude configuration and revocation needs confirmation',
    (tester) async {
      final host = (await _open(tester)).host;
      await tap(tester, '管理授权范围');
      await tap(tester, '界面导航');
      await tap(tester, '保存');
      expect(
        host.granted,
        connectPermissions.difference({ConnectPermission.navigation}),
      );
      await tap(tester, '撤销全部授权');
      await tap(tester, '取消');
      expect(host.devices, hasLength(2));
      await tap(tester, '撤销全部授权');
      await tap(tester, '确认');
      expect(host.devices, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );

  for (final largeText in [false, true]) {
    testWidgets(
      'TV grants keep focus and the separate configuration notice in view '
      '(large text $largeText)',
      (tester) async {
        await tester.binding.setSurfaceSize(
          largeText ? const Size(520, 420) : const Size(960, 540),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final host = (await _open(
          tester,
          scale: largeText ? 1.7 : 1,
          apple: largeText,
          theme: tvTheme(largeText ? ThemeData.dark() : ThemeData.light()),
        )).host;
        final trigger = find.text('管理授权范围');
        await tester.ensureVisible(trigger);
        await tester.pumpAndSettle();
        Focus.of(tester.element(trigger)).requestFocus();
        await tester.pumpAndSettle();
        await _press(tester, LogicalKeyboardKey.enter);
        final notice = find.text('远程配置需要单独扫码授权。');
        _expectGrantFocus(tester, ConnectPermission.navigation);
        if (!largeText) _expectInGrantViewport(tester, notice);
        await _press(tester, LogicalKeyboardKey.arrowDown);
        _expectGrantFocus(tester, ConnectPermission.textInput);
        await _press(tester, LogicalKeyboardKey.select);
        _expectGrantFocus(tester, ConnectPermission.textInput);
        expect(
          tester
              .widget<CheckboxListTile>(find.byType(CheckboxListTile).at(1))
              .value,
          isFalse,
        );
        await _press(tester, LogicalKeyboardKey.arrowUp);
        _expectGrantFocus(tester, ConnectPermission.navigation);
        for (final permission in connectPermissions.skip(1)) {
          await _press(tester, LogicalKeyboardKey.arrowDown);
          _expectGrantFocus(tester, permission);
        }
        _expectInGrantViewport(tester, notice);
        await _press(tester, LogicalKeyboardKey.arrowDown);
        expect(Focus.of(tester.element(find.text('取消'))).hasFocus, isTrue);
        await _press(tester, LogicalKeyboardKey.arrowUp);
        _expectGrantFocus(tester, ConnectPermission.queueManagement);
        await _press(tester, LogicalKeyboardKey.arrowDown);
        await _press(tester, LogicalKeyboardKey.arrowRight);
        expect(Focus.of(tester.element(find.text('保存'))).hasFocus, isTrue);
        await _press(tester, LogicalKeyboardKey.enter);
        expect(
          host.granted,
          connectPermissions.difference({ConnectPermission.textInput}),
        );
        expect(Focus.of(tester.element(trigger)).hasFocus, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'rename, per-device revoke and physical back preserve other sessions',
    (tester) async {
      final bus = await _open(tester);
      await tester.ensureVisible(find.byType(TvKeyboardTarget).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TvKeyboardTarget).first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '  Living room  ');
      await tap(tester, '确认');
      expect(bus.host.name, 'Living room');
      await tap(tester, '撤销配对');
      await tap(tester, '确认');
      expect(bus.host.devices.single.name, 'Tablet');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(bus.blocked, isFalse);
      expect(bus.host.onlineCount, 1);
      expect(bus.host.enabled, isTrue);
    },
  );

  testWidgets('hide invalidates QR and resume reopens input pairing', (
    tester,
  ) async {
    final bus = await _open(tester, input: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(bus.host.link, isNull);
    expect(qr, findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(bus.host.input, isTrue);
    expect(qr, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'pair success while a prompt covers the route never pops the prompt',
    (tester) async {
      final bus = await _open(tester);
      await tap(tester, '关闭 Jellume Connect');
      bus.host.paired();
      await tester.pumpAndSettle();
      expect(find.text('取消'), findsOneWidget);
      await tap(tester, '取消');
      expect(find.text('origin'), findsOneWidget);
      expect(bus.host.enabled, isTrue);
      expect(bus.blocked, isFalse);
    },
  );

  testWidgets('large text and narrow layout keep the last action reachable', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(520, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus = await _open(tester, scale: 1.7);
    expect(qr, findsOneWidget);
    await tap(tester, '撤销全部授权');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(bus.host.devices, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'revocation while editing cannot grant access to a stale device',
    (tester) async {
      final host = (await _open(tester)).host;
      await tap(tester, '管理授权范围');
      host.disconnect('demo');
      await tester.pumpAndSettle();
      await tap(tester, '保存');
      expect(host.granted, isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'expired code is refreshed once while a delayed host retains it',
    (tester) async {
      final host = (await _open(tester)).host;
      host.expire();
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(host.refreshes, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'browser excludes media launch even for an older grant and temporary input has no permission editor',
    (tester) async {
      final host = (await _open(tester)).host;
      host.devices.add(
        const ConnectDevice(
          id: 'browser',
          type: 'browser',
          name: 'Web',
          online: true,
          permissions: connectPermissions,
        ),
      );
      host.disconnect('demo');
      await tester.pumpAndSettle();
      expect(find.text('管理授权范围'), findsOneWidget);
      expect(find.textContaining('选片播放'), findsNothing);
      await tap(tester, '管理授权范围');
      expect(find.text('选片播放'), findsNothing);
      await tap(tester, '界面导航');
      await tap(tester, '保存');
      expect(
        host.granted,
        connectPermissions.difference({
          ConnectPermission.mediaLaunch,
          ConnectPermission.navigation,
        }),
      );
      host.disconnect('browser');
      await tester.pumpAndSettle();
      expect(find.text('管理授权范围'), findsNothing);
      expect(find.text('断开连接'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'explicit shutdown survives reentry until the user enables pairing',
    (tester) async {
      final host = (await _open(tester, input: true)).host;
      await tap(tester, '关闭 Jellume Connect');
      await tap(tester, '确认');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(tester, 'origin');
      expect(host.enabled, isFalse);
      expect(host.link, isNull);
      expect(qr, findsNothing);
      expect(find.text('切换网络地址'), findsNothing);
      expect(find.text('开启 Jellume Connect'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(host.enabled, isTrue);
      expect(host.input, isTrue);
      expect(qr, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );
}
