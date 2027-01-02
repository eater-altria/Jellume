import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final platform in ['ios', 'tvos']) {
    test('$platform bundles localized Connect permissions', () {
      final root = '$platform/Runner';
      final project = File('$root.xcodeproj/project.pbxproj')
          .readAsStringSync();
      expect(project, contains('ConnectBridge.swift in Sources'));
      expect(project, contains('InfoPlist.strings in Resources'));
      final info = File('$root/Info.plist').readAsStringSync();
      expect(info, contains('<key>NSBonjourServices</key>'));
      expect(info, contains('<string>_jellume._tcp</string>'));
      for (final locale in ['en', 'zh-Hans', 'zh-Hant', 'ja']) {
        final path = '$locale.lproj/InfoPlist.strings';
        expect(project, contains(path));
        final localized = File('$root/$path').readAsStringSync();
        expect(localized, contains('NSLocalNetworkUsageDescription'));
        for (final text in [info, localized]) {
          expect(text.contains('NSCameraUsageDescription'), platform == 'ios');
        }
      }
    });
  }

  test('Apple Bonjour TXT and route lifecycle', () async {
    final swift = await Process.start('xcrun', ['swift', '-']);
    final errors = swift.stderr.transform(utf8.decoder).join();
    final output = swift.stdout.transform(utf8.decoder).join();
    for (final path in [
      'ios/Runner/ConnectBridge.swift',
      'test/connect_apple.swift',
    ]) {
      swift.stdin.writeln(File(path).readAsStringSync());
    }
    await swift.stdin.close();
    expect(await swift.exitCode, 0, reason: '${await errors}\n${await output}');
  }, skip: !Platform.isMacOS);
}
