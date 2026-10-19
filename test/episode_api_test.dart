import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'episode_number_test.dart' show episode;
import 'support/fixture_api.dart';

void main() {
  test(
    'resume and next-up preserve optional indexes through both API protocols',
    () async {
      final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => fixture.close(force: true));
      final paths = <String>[];
      fixture.listen((request) async {
        paths.add(request.uri.path);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'Items': [episode(7).data, episode('12').data, episode(null).data],
            'TotalRecordCount': 3,
          }),
        );
        await request.response.close();
      });
      for (final protocol in ['jellyfin', 'emby']) {
        final api = MediaApi(
          Server.fromJson({
            ...fixtureServer.toJson(),
            'protocol': protocol,
            'address':
                'http://127.0.0.1:${fixture.port}/proxy${protocol == 'emby' ? '/emby' : ''}',
          }),
        );
        final scope = RequestScope();
        addTearDown(scope.cancel);
        for (final page in [
          await api.resume(0, scope),
          await api.nextUp(0, scope),
        ]) {
          expect(page.items.map((item) => item.episodeNumber), [7, 12, null]);
          expect(page.items.map((item) => item.episodeSummary), [
            '合成剧集 · 第7集',
            '合成剧集 · 第12集',
            '合成剧集',
          ]);
        }
      }
      expect(paths, [
        '/proxy/Users/u/Items/Resume',
        '/proxy/Shows/NextUp',
        '/proxy/emby/Users/u/Items/Resume',
        '/proxy/emby/Shows/NextUp',
      ]);
    },
  );
}
