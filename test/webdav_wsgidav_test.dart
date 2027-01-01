import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/webdav_provider.dart';
import 'package:jellume/core/http_transport.dart';

void main() {
  const host = String.fromEnvironment('FILE_TEST_HOST');
  test('WsgiDAV round trip with synthetic media', () async {
    final p = WebDavProvider(
      FileConnection.webDav(
        address: 'http://$host:5268/dav/',
        username: 'fixture',
        password: 'fixture-pass',
      ),
    );
    addTearDown(p.disconnect);
    final scope = RequestScope();
    await p.testConnection(scope);
    final files = await p.listDirectory('影片 中文', scope);
    final video = await p.resolvePlaybackSource(
      files.singleWhere((f) => f.name == 'Film.2024.mp4').path,
      scope,
    );
    expect(ascii.decode(await p.readRange(video, 4, 4, scope)), 'ftyp');
    final subtitle = files.singleWhere((f) => f.name == 'Film.2024.zh.srt');
    expect(
      utf8.decode(await p.readRange(subtitle, 0, subtitle.size!, scope)),
      contains('中文字幕测试'),
    );
    final edge = await p.listDirectory('edge', scope);
    final special = edge.singleWhere((f) => f.name == '中文 #100% + &.bin');
    expect(await p.readRange(special, 65534, 3, scope), [254, 255, 33]);
    expect(
      await p
          .openRead(edge.singleWhere((f) => f.name == 'zero.bin'), scope)
          .toList(),
      isEmpty,
    );
    expect(await p.listDirectory('empty', scope), isEmpty);
    await expectLater(
      p.listDirectory('denied', scope),
      throwsA(
        isA<FileFailure>().having((e) => e.code, 'code', FileError.permission),
      ),
    );
    final root = await p.listDirectory('', scope);
    if (const bool.fromEnvironment('FILE_TEST_STRESS')) {
      expect(root.map((f) => f.name), containsAll(['many', 'large.bin']));
    }
    if (root.any((f) => f.name == 'many')) {
      final watch = Stopwatch()..start();
      final many = await p.listDirectory('many', scope);
      watch.stop();
      expect(many, hasLength(10000));
      expect(many.map((f) => f.name), containsAll(['00000.bin', '09999.bin']));
      // ignore: avoid_print
      print('DIRECTORY_BENCH webdav 10000 ${watch.elapsedMicroseconds} us');
    }
    if (root.any((f) => f.name == 'large.bin')) {
      final large = await p.stat('large.bin', scope);
      expect(large.size, (1 << 32) + 3);
      expect(await p.readRange(large, 1 << 32, 3, scope), ascii.encode('end'));
    }
  }, skip: host != '127.0.0.1');
  test('WsgiDAV reports invalid fixture credentials before listing', () async {
    final p = WebDavProvider(
      FileConnection.webDav(
        address: 'http://$host:5268/dav/',
        username: 'fixture',
        password: 'bad-fixture',
      ),
    );
    addTearDown(p.disconnect);
    await expectLater(
      p.testConnection(RequestScope()),
      throwsA(
        isA<FileFailure>().having(
          (e) => e.code,
          'code',
          FileError.authentication,
        ),
      ),
    );
  }, skip: host != '127.0.0.1');
}
