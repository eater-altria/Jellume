import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/connect/artwork.dart';
import 'package:jellume/core/connect/protocol.dart';
import 'package:jellume/core/connect/state.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/connect_state.dart';
import 'package:jellume/player/queue.dart';

MediaApi _api({
  String id = 'phone',
  String remote = 'server-identity',
  String protocol = 'jellyfin',
  String user = 'alice',
  bool pending = false,
  String? token,
}) => MediaApi(
  Server(
    address: 'https://$id.invalid/proxy',
    name: 'Synthetic source',
    id: id,
    deviceId: 'local-$id',
    token: token ?? 'token-$id',
    userId: user,
    userName: 'sample',
    remoteServerId: remote,
    protocol: protocol,
    needsHttpConsent: pending,
  ),
);

void main() {
  final movie = MediaItem({
    'Id': 'movie',
    'Name': 'Sample',
    'BackdropImageTags': ['private-tag'],
    'ImageTags': {'Primary': 'not-a-backdrop'},
  });
  final episode = MediaItem({
    'Id': 'episode',
    'Name': 'Episode',
    'Type': 'Episode',
    'ParentBackdropItemId': 'series',
    'ImageTags': {'Primary': 'still'},
  });
  final tv = _api(id: 'tv');

  for (final kind in ['jellyfin', 'emby']) {
    test('$kind uses only the phone endpoint and local authorization', () {
      final phone = _api(protocol: kind);
      final host = _api(id: 'television', protocol: kind);
      final hint = ConnectLibraryArt.describe(host, movie)!;
      expect(hint.keys, unorderedEquals(['item', 'role', 'identity']));
      final data = jsonEncode(hint);
      for (final secret in [
        'private-tag',
        'television',
        'alice',
        'server-identity',
        'token-',
        '.invalid',
        'https:',
      ]) {
        expect(data, isNot(contains(secret)));
      }
      final url = Uri.parse(
        ConnectLibraryArt.resolve(phone, hint, width: 1080)!,
      );
      expect(url.host, 'phone.invalid');
      expect(url.path, '/proxy/Items/movie/Images/Backdrop/0');
      expect(url.queryParameters, {'maxWidth': '1080', 'quality': '90'});
      expect(phone.resourceHeaders(url)['X-Emby-Token'], 'token-phone');
      expect(
        host.artwork(movie, 'Backdrop', 332),
        host.image(
          'movie',
          'Backdrop',
          width: 332,
          index: 0,
          tag: 'private-tag',
        ),
      );
      expect(
        host.artwork(episode, 'Thumb'),
        host.image('episode', 'Primary', tag: 'still'),
      );
      final inherited = ConnectLibraryArt.describe(host, episode)!;
      expect(inherited['item'], 'series');
      expect(
        ConnectLibraryArt.resolve(phone, inherited, width: 4400),
        phone.image('series', 'Backdrop', width: 1280, index: 0),
      );
    });
  }

  test('rejects other users, unapproved endpoints and malformed item IDs', () {
    final hint = ConnectLibraryArt.describe(tv, movie)!;
    for (final api in [
      _api(user: 'bob'),
      _api(remote: 'other'),
      _api(remote: ''),
      _api(user: ''),
      _api(protocol: 'emby'),
      _api(pending: true),
      _api(token: ''),
    ]) {
      expect(ConnectLibraryArt.resolve(api, hint, width: 360), isNull);
    }
    for (final value in [
      {...hint, 'item': '..'},
      {...hint, 'item': 'http://other.invalid/'},
      {...hint, 'item': '%2e%2e'},
      {...hint, 'item': 'token-phone'},
      {...hint, 'role': 'Backdrop/../../Items'},
      {...hint, 'tag': 'signed'},
      {...hint, 'identity': null},
    ]) {
      expect(ConnectLibraryArt.resolve(_api(), value, width: 360), isNull);
    }
    for (final field in ['../../bad', 'token-tv', 'sample/file']) {
      expect(
        ConnectLibraryArt.describe(tv, MediaItem({...movie.data, 'Id': field})),
        isNull,
      );
    }
  });

  test(
    'queue art uses entry IDs and is projected only for native launch peers',
    () {
      final queue = PlaybackQueue(tv, movie, [movie, episode]);
      addTearDown(queue.dispose);
      final page = connectQueuePage(queue, 0);
      expect(objects(page['queueArt']).map((e) => e['id']), [
        queue.entryId(movie),
        queue.entryId(episode),
      ]);
      final snapshot = {
        'playback': connectSection('playback', {
          'playbackId': 'player',
          'libraryArt': {
            ...ConnectLibraryArt.describe(tv, movie)!,
            'token': 'private',
          },
        }),
        'queue': connectSection('queue', connectQueueState(queue)),
      };
      expect(jsonEncode(snapshot), isNot(contains('private')));
      for (final browser in [false, true]) {
        for (final launch in [false, true]) {
          final grants = {
            ConnectPermission.playbackInfo,
            if (launch) ConnectPermission.mediaLaunch,
          };
          final state = projectConnectState(
            snapshot,
            'peer',
            grants,
            technical: false,
            blocked: false,
            browser: browser,
          );
          final allow = launch && !browser;
          expect(object(state['playback']).containsKey('libraryArt'), allow);
          expect(object(state['queue']).containsKey('queueArt'), allow);
          expect(
            projectConnectArt(
              page,
              grants,
              browser: browser,
            ).containsKey('queueArt'),
            allow,
          );
          expect(object(state['queue'])['items'], page['items']);
        }
      }
    },
  );
}
