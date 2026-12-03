import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:jellume/player/dlna.dart';
import 'package:xml/xml.dart';

/// A renderer on the simulator's loopback interface. Discovery and AVTransport
/// still cross real sockets. No packets are sent to household TVs.
class FixtureRenderer {
  final HttpServer _http;
  final RawDatagramSocket _udp;
  final commands = <String>[];
  Uri? media;
  int? rangeStatus;
  int queries = 0, seeks = 0;
  String position = '00:00:00';
  bool stoppedOnTv = false;
  bool advertise = true, rejectPlay = false;

  FixtureRenderer._(this._http, this._udp);
  static Future<FixtureRenderer> start() async {
    final local = InternetAddress.loopbackIPv4;
    final tv = FixtureRenderer._(
      await HttpServer.bind(local, 0),
      await RawDatagramSocket.bind(local, 0),
    );
    tv._udp.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = tv._udp.receive();
      if (!tv.advertise ||
          packet == null ||
          !ascii.decode(packet.data).contains('MediaRenderer:1')) {
        return;
      }
      final reply = ascii.encode(
        'HTTP/1.1 200 OK\r\n'
        'LOCATION: http://127.0.0.1:${tv._http.port}/device.xml\r\n\r\n',
      );
      tv._udp.send(reply, packet.address, packet.port);
      tv._udp.send(reply, packet.address, packet.port);
    });
    tv._http.listen(tv._handle);
    return tv;
  }

  DlnaDiscovery discover() => DlnaDiscovery(
    localAddress: InternetAddress.loopbackIPv4,
    destination: InternetAddress.loopbackIPv4,
    port: _udp.port,
    window: const Duration(milliseconds: 400),
  );

  Future<void> _handle(HttpRequest req) async {
    const service = 'urn:schemas-upnp-org:service:AVTransport:1';
    if (req.uri.path == '/device.xml') {
      req.response.write(
        '<root xmlns="urn:schemas-upnp-org:device-1-0"><device>'
        '<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>'
        '<friendlyName>Fixture TV</friendlyName><UDN>uuid:flutter-test-tv</UDN>'
        '<serviceList><service><serviceType>$service</serviceType>'
        '<controlURL>/control</controlURL></service></serviceList></device></root>',
      );
    } else {
      final xml = XmlDocument.parse(await utf8.decodeStream(req));
      final action = req.headers
          .value('soapaction')!
          .replaceAll('"', '')
          .split('#')
          .last;
      commands.add(action);
      var fields = '';
      if (action == 'GetTransportInfo') {
        final state = stoppedOnTv
            ? 'STOPPED'
            : ++queries == 1
            ? 'TRANSITIONING'
            : 'PLAYING';
        fields = '<CurrentTransportState>$state</CurrentTransportState>';
      } else if (action == 'GetPositionInfo') {
        fields = '<TrackURI>$media</TrackURI><RelTime>$position</RelTime>';
      } else if (action == 'Seek' && ++seeks > 1) {
        position = xml.findAllElements('Target').single.innerText;
      } else if (action == 'Stop') {
        position = '00:00:00';
      }
      if (action == 'SetAVTransportURI') {
        media = Uri.parse(xml.findAllElements('CurrentURI').single.innerText);
      }
      if (action == 'Play' && !rejectPlay) {
        final bytes = await http.get(media!, headers: {'Range': 'bytes=0-63'});
        rangeStatus = bytes.bodyBytes.length == 64 ? bytes.statusCode : -1;
      }
      if (rejectPlay && action == 'Play') {
        req.response.statusCode = 500;
        req.response.write(
          '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">'
          '<s:Body><s:Fault><detail><UPnPError xmlns="urn:schemas-upnp-org:control-1-0">'
          '<errorCode>701</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>',
        );
      } else {
        req.response.write(
          '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">'
          '<s:Body><u:${action}Response xmlns:u="$service">$fields</u:${action}Response></s:Body></s:Envelope>',
        );
      }
    }
    await req.response.close();
  }

  Future<void> close() async {
    _udp.close();
    await _http.close(force: true);
  }
}
