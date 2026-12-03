import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/dlna.dart';
import 'package:jellume/player/dlna_relay.dart';
import 'package:xml/xml.dart';

void main() {
  final local = InternetAddress.loopbackIPv4;
  final description = Uri.parse('http://127.0.0.1:4321/tv/root.xml');
  const service = 'urn:schemas-upnp-org:service:AVTransport:2';
  const xml =
      '<root><device><deviceType>urn:schemas-upnp-org:device:MediaRenderer:2</deviceType>'
      '<friendlyName>A &amp; B</friendlyName><UDN>uuid:tv</UDN><serviceList><service>'
      '<serviceType>$service</serviceType><controlURL>av/control</controlURL>'
      '</service></serviceList></device></root>';
  test('renderer resolves relative control URLs and confines endpoints to the responding TV', () {
    final tv = DlnaRenderer.parse(xml, description, local).single;
    expect(tv.name, 'A & B');
    expect(tv.service, service);
    expect(tv.control.path, '/tv/av/control');
    expect(
      DlnaRenderer.parse(
        xml.replaceFirst('av/control', '//other.test/control'),
        description,
        local,
      ),
      isEmpty,
    );
    expect(
      DlnaRenderer.parse(
        xml.replaceFirst('device:MediaRenderer', 'device:MediaServer'),
        description,
        local,
      ),
      isEmpty,
    );
    final meta = XmlDocument.parse(
      dlnaMetadata('A <B> & C', description, 'video/mp4'),
    );
    expect(meta.findAllElements('dc:title').single.innerText, 'A <B> & C');
  });
  test('multicast search on loopback discovers and deduplicates an advertised renderer', () async {
    final loopback = (await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: true,
    )).firstWhere((nic) => nic.addresses.any((ip) => ip == local));
    final multicast = InternetAddress('239.255.255.250');
    final receiver = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    addTearDown(receiver.close);
    receiver.joinMulticast(multicast, loopback);
    final responder = await RawDatagramSocket.bind(local, 0);
    addTearDown(responder.close);
    final server = await HttpServer.bind(local, 0);
    addTearDown(() => server.close(force: true));
    var reads = 0;
    server.listen((req) {
      reads++;
      req.response.write(xml);
      req.response.close();
    });
    receiver.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = receiver.receive();
      if (packet == null) return;
      expect(
        ascii.decode(packet.data),
        contains('ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n'),
      );
      final reply = ascii.encode(
        'HTTP/1.1 200 OK\r\nlocation: http://127.0.0.1:${server.port}/tv/root.xml\r\n\r\n',
      );
      responder.send(reply, packet.address, packet.port);
      responder.send(reply, packet.address, packet.port);
    });
    final found = <DlnaRenderer>[];
    final discovery = DlnaDiscovery(
      localAddress: local,
      port: receiver.port,
      window: const Duration(milliseconds: 600),
    );
    await discovery.search(found.add);
    expect(found.single.name, 'A & B');
    expect(found.single.control.path, '/tv/av/control');
    expect(reads, 1);
  });
  test('closing discovery interrupts the scan', () async {
    final tv = await RawDatagramSocket.bind(local, 0);
    addTearDown(tv.close);
    final discovery = DlnaDiscovery(
      localAddress: local,
      destination: local,
      port: tv.port,
      window: const Duration(minutes: 1),
    );
    final job = discovery.search((_) => fail('unexpected device'));
    await tv.firstWhere((event) => event == RawSocketEvent.read);
    discovery.close();
    await job.timeout(const Duration(seconds: 1));
  });
  test('relay forwards ranges to one authenticated source and keeps redirects and credentials private', () async {
    final origin = await HttpServer.bind(local, 0);
    addTearDown(() => origin.close(force: true));
    final api = MediaApi(
      Server(
        id: 'test',
        name: 'fixture',
        protocol: 'jellyfin',
        userId: 'u',
        userName: 'fixture',
        token: 'fixture-secret',
        deviceId: 'test',
        address: 'http://127.0.0.1:${origin.port}/proxy',
      ),
    );
    final tv = DlnaRenderer.parse(xml, description, local).single;
    final relay = DlnaRelay(api, tv, 'movie', {
      'Id': 'source-2',
      'Container': 'mp4',
    });
    addTearDown(relay.close);
    final seen = <HttpRequest>[];
    bool redirect = false;
    origin.listen((req) async {
      seen.add(req);
      if (redirect) {
        req.response.statusCode = 302;
        req.response.headers.set('location', '/never-forward');
      } else {
        req.response.statusCode = 206;
        req.response.headers.set('content-range', 'bytes 1-2/4');
        req.response.headers.set('x-emby-token', 'fixture-secret');
        req.response.contentLength = 2;
        if (req.method == 'GET') req.response.add([1, 2]);
      }
      await req.response.close();
    });
    final url = await relay.open();
    expect(url.toString(), isNot(contains('fixture-secret')));
    expect((await http.get(url.replace(path: '/other'))).statusCode, 404);
    expect((await http.post(url)).statusCode, 404);
    expect(seen, isEmpty);
    final head = await http.head(url, headers: {'Range': 'bytes=1-2'});
    expect(head.headers['content-length'], '2');
    expect(relay.firstRead.isCompleted, isFalse);
    final body = await http.get(url, headers: {'Range': 'bytes=1-2'});
    expect(body.statusCode, 206);
    expect(body.bodyBytes, [1, 2]);
    expect(body.headers['content-range'], 'bytes 1-2/4');
    expect(body.headers['x-emby-token'], isNull);
    final request = seen.last;
    expect(request.uri.path, '/proxy/Videos/movie/stream');
    expect(request.uri.queryParameters['MediaSourceId'], 'source-2');
    expect(request.headers.value('x-emby-token'), 'fixture-secret');
    expect(request.headers.value('range'), 'bytes=1-2');
    redirect = true;
    final rejected = await http.get(url);
    expect(rejected.statusCode, 502);
    expect(rejected.headers['location'], isNull);
    expect(seen.length, 3);
    relay.close();
    await expectLater(http.get(url), throwsA(isA<http.ClientException>()));
  });
}
