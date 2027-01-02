import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart' show JellumeApp;
import 'package:jellume/ui/components.dart' show Glass;
import 'package:jellume/ui/tv_mode.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The camera driver boots a read-only AVD and supplies exactly one fixture
// reverse. The production app owns every route, scan, connection and action.
const _phone = Server(
  id: 'connect-phone-library',
  remoteServerId: 'synthetic-server',
  name: 'Phone library',
  address: 'http://127.0.0.1:5277/proxy/en',
  protocol: 'jellyfin',
  userId: 'fixture-user',
  userName: 'fixture',
  token: 'synthetic-token',
  deviceId: 'connect-phone-fixture',
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode ||
      !Platform.isAndroid ||
      !const bool.fromEnvironment('CONNECT_CAMERA_PHONE')) {
    throw StateError('Use the dedicated debug camera test build');
  }
  final process = await File('/proc/self/cmdline').readAsBytes();
  final name = utf8.decode(process.takeWhile((byte) => byte != 0).toList());
  Future<String> property(String key) async {
    final value = await Process.run('/system/bin/getprop', [key]);
    return value.exitCode == 0 ? value.stdout.toString().trim() : '';
  }

  final avd = await property('ro.boot.qemu.avd_name');
  final emulator =
      await property('ro.kernel.qemu') == '1' ||
      await property('ro.boot.qemu') == '1' ||
      await property('ro.hardware') == 'ranchu';
  if (name != 'app.altriayu.jellume.performance' ||
      !emulator ||
      avd.isNotEmpty && avd != 'Jellume_Connect_Phone' ||
      await TvMode.detectAndroidTv()) {
    throw StateError('The isolated camera phone emulator is required');
  }
  MediaKit.ensureInitialized();
  await Glass.initialize();
  FlutterSecureStorage.setMockInitialValues({});
  SharedPreferences.setMockInitialValues({
    'connect.autoDiscover': false,
    'connect.autoReconnect': false,
  });
  final app = AppState(await SharedPreferences.getInstance())
    ..servers = [_phone]
    ..activeId = _phone.id
    ..settings['language'] = 'en';
  runApp(JellumeApp(app: app));
}
