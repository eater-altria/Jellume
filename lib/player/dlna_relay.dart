import 'dart:io';

import '../core/api.dart';
import '../core/models.dart';
import 'dlna.dart';
import 'media_relay.dart';

class DlnaRelay extends MediaRelay {
  DlnaRelay(
    MediaApi api,
    DlnaRenderer renderer,
    String itemId,
    Json media, {
    void Function(String)? onDiagnostic,
  }) : super.forPeer(
         api,
         api.url('/Videos/${Uri.encodeComponent(itemId)}/stream', {
           'Static': true,
           'MediaSourceId': media['Id'],
         }),
         media,
         bindAddress: renderer.localAddress,
         peer: renderer.control.host,
         onDiagnostic: onDiagnostic,
       );

  @override
  void addResponseHeaders(HttpRequest incoming) {
    final out = incoming.response;
    out.headers.set('transferMode.dlna.org', 'Streaming');
    if (incoming.headers.value('getcontentfeatures.dlna.org') == '1') {
      out.headers.set(
        'contentFeatures.dlna.org',
        'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000',
      );
    }
  }
}
