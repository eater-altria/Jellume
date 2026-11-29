import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'support/fixture_api.dart';

class _ExternalArtwork extends MediaApi {
  final String address;
  _ExternalArtwork(super.server, this.address);
  @override
  String? artwork(MediaItem item, [String type = 'Primary', int width = 600]) =>
      address;
}

void main() {
  test(
    'export artwork retains proxy prefix, isolates credentials, blocks cross-origin redirects, and cancels downloads',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final external = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final observed = <HttpRequest>[];
      final ports = <int>[];
      final externalRequests = <HttpRequest>[];
      var redirect = false, stall = false;
      var arrived = Completer<void>();
      final originAddress = 'http://127.0.0.1:${origin.port}/proxy';
      final externalAddress = 'http://127.0.0.1:${external.port}/poster';
      origin.listen((request) async {
        observed.add(request);
        ports.add(request.connectionInfo!.remotePort);
        if (!arrived.isCompleted) arrived.complete();
        if (stall) return;
        if (redirect) {
          request.response.statusCode = 302;
          request.response.headers.set('location', externalAddress);
        } else {
          request.response.add([1, 2, 3]);
        }
        await request.response.close();
      });
      external.listen((request) async {
        externalRequests.add(request);
        request.response.add([4, 5]);
        await request.response.close();
      });
      try {
        final server = Server.fromJson({
          ...fixtureServer.toJson(),
          'address': originAddress,
        });
        final api = MediaApi(server);
        final item = MediaItem({
          'Id': 'poster',
          'ImageTags': {'Primary': 'v1'},
        });
        expect(await api.posterBytes(item, RequestScope()), [1, 2, 3]);
        expect(observed.single.uri.path, '/proxy/Items/poster/Images/Primary');
        expect(observed.single.uri.queryParameters['maxWidth'], '720');
        expect(observed.single.uri.queryParameters['api_key'], isNull);
        expect(observed.single.headers.value('x-emby-token'), 'synthetic');
        expect(await api.posterBytes(item, RequestScope()), [1, 2, 3]);
        expect(ports, [ports.first, ports.first]);
        redirect = true;
        await expectLater(
          api.posterBytes(item, RequestScope()),
          throwsFormatException,
        );
        expect(externalRequests, isEmpty);
        expect(
          await _ExternalArtwork(
            server,
            externalAddress,
          ).posterBytes(item, RequestScope()),
          [4, 5],
        );
        expect(
          externalRequests.single.uri.queryParameters.containsKey('api_key'),
          false,
        );
        expect(externalRequests.single.headers.value('x-emby-token'), isNull);
        expect(externalRequests.single.headers.value('authorization'), isNull);
        stall = true;
        arrived = Completer<void>();
        final scope = RequestScope();
        final job = api.posterBytes(item, scope);
        final failure = expectLater(job, throwsA(isA<Cancelled>()));
        await arrived.future;
        scope.cancel();
        await failure.timeout(const Duration(seconds: 2));
      } finally {
        await origin.close(force: true);
        await external.close(force: true);
        HttpOverrides.global = previous;
      }
    },
  );
}
