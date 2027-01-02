import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/player/connect_state.dart';
import 'package:jellume/player/queue.dart';

import 'support/fixture_api.dart';

class _ImageApi extends FixtureApi {
  int reads = 0;
  Uri? uri;
  @override
  late final http.Client client = MockClient((request) async {
    reads++;
    uri = request.url;
    return http.Response.bytes([
      ...img.encodeJpg(img.Image(width: 120, height: 80)),
      ...utf8.encode('private'),
    ], 200);
  });
}

Matcher failure(String code) =>
    throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', code));

void main() {
  final first = media('first'),
      second = media('second'),
      third = media('third');
  late PlaybackQueue queue;
  setUp(() => queue = PlaybackQueue(FixtureApi(), first, [first, second]));
  tearDown(() => queue.dispose());

  test(
    'two controllers edit the same revision without deleting a moved item',
    () {
      final revision = queue.revision;
      final id = queue.entryId(second);
      queue.insert(third, sourceId: 'version', next: true, expected: revision);
      expect(queue.sourceFor(third), 'version');
      expect(queue.adjacent(1), third);
      expect(queue.automaticNext(first, sourceId: ''), third);
      expect(
        () => queue.edit('queue.remove', {'id': id, 'revision': revision}),
        failure('conflict'),
      );
      expect(
        () => queue.insert(
          third,
          sourceId: 'other',
          next: false,
          expected: queue.revision,
        ),
        failure('conflict'),
      );
      queue.edit('queue.move', {
        'id': id,
        'beforeId': queue.entryId(third),
        'revision': queue.revision,
      });
      expect(queue.adjacent(1), second);
      expect(queue.automaticNext(first, sourceId: ''), second);
      expect(queue.entryId(second), id);
      queue.select(second);
      expect(
        () =>
            queue.edit('queue.remove', {'id': id, 'revision': queue.revision}),
        failure('invalid'),
      );
      queue.edit('queue.clear', {'revision': queue.revision});
      expect(queue.entries, [second]);
      expect(queue.sourceFor(third), isNull);
      expect(queue.resolve(id), second);
    },
  );

  test(
    'a failed local selection is only a navigation origin until decoder motion',
    () {
      queue.insert(
        third,
        sourceId: null,
        next: false,
        expected: queue.revision,
      );
      final revision = queue.revision;
      expect(queue.adjacent(1, from: second), third);
      expect(queue.adjacent(-1, from: second), first);
      expect(queue.currentEntry, first);
      expect(queue.revision, revision);
      queue.edit('queue.remove', {
        'id': queue.entryId(second),
        'revision': revision,
      });
      expect(queue.adjacent(1, from: second), third);
      expect(queue.currentEntry, first);
    },
  );
  test('duplicate supplied items retain independent stable entry ids', () {
    final list = PlaybackQueue(FixtureApi(), first, [first, second, second]);
    addTearDown(list.dispose);
    expect(list.items.length, 3);
    expect(list.items.map(list.entryId).toSet(), hasLength(3));
    final last = list.items.last;
    list.select(second, entry: last);
    expect(list.currentEntry, last);
    expect(list.adjacent(1), isNull);
    list.edit('queue.remove', {
      'revision': list.revision,
      'id': list.entryId(second),
    });
    expect(list.items, [first, last]);
  });

  test('modes and manual selection share the same entries', () {
    void mode(String value) =>
        queue.edit('queue.mode', {'revision': queue.revision, 'mode': value});
    mode('single');
    expect(queue.automaticNext(first, sourceId: ''), isNull);
    expect(queue.adjacent(1), second);
    mode('repeatOne');
    expect(queue.automaticNext(first, sourceId: ''), first);
    queue.select(second);
    mode('repeatAll');
    expect(queue.adjacent(1), first);
    expect(queue.automaticNext(second, sourceId: ''), first);
    mode('shuffle');
    expect(queue.entries.first, second);
    expect(queue.entries.toSet(), {first, second});
    final old = queue.entryId(second);
    queue.replace(third, 'edition');
    expect(() => queue.resolve(old), failure('stale'));
    expect(queue.entries, [third]);
  });

  test(
    'bounded queue includes current item and never exposes raw file ids',
    () {
      final items = List.generate(900, (i) => media('/private/$i'));
      final long = PlaybackQueue(FixtureApi(), items.last, items);
      addTearDown(long.dispose);
      final state = connectQueueState(long);
      expect(state['offset'], 880);
      expect(state['total'], 900);
      expect(objects(state['items']), hasLength(20));
      final page = connectQueuePage(long, 80);
      expect(page['offset'], 80);
      expect(page['total'], 900);
      expect(page['revision'], state['revision']);
      expect(objects(page['items']), hasLength(80));
      final id = objects(page['items']).first['id'];
      expect(long.resolve(id), items[80]);
      expect(() => connectQueuePage(long, -1), failure('invalid'));
      expect(() => connectQueuePage(long, 900), failure('invalid'));
      expect(objects(state['items']).last['id'], state['currentId']);
      expect(jsonEncode(state), isNot(contains('/private')));
      long.insert(first, sourceId: null, next: false, expected: long.revision);
      expect(long.entries.length, 901);
      expect(long.resolve(id), items[80]);
      long.edit('queue.remove', {'id': id, 'revision': long.revision});
      expect(() => long.resolve(id), failure('stale'));
    },
  );

  test(
    'two clients seek in order and a cancelled pending action never runs',
    () async {
      final commands = ConnectPlayerCommands();
      final gate = Completer<void>();
      final events = <String>[];
      Future<Json> seek(String device, RequestScope scope) => commands.run(
        ConnectCommand(device, 'playback.seek', {}, scope, {}),
        () async {
          events.add(device);
          await gate.future;
          return {};
        },
      );
      final cancelled = RequestScope();
      final a = seek('phone', RequestScope());
      final b = seek('tablet', RequestScope());
      final c = expectLater(
        seek('disconnected', cancelled),
        throwsA(isA<Cancelled>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events, ['phone']);
      cancelled.cancel();
      gate.complete();
      await Future.wait<void>([a, b, c]);
      expect(events, ['phone', 'tablet']);
      await seek('phone', RequestScope());
      expect(events.last, 'phone');
    },
  );

  test('live and unknown duration streams cannot seek', () {
    const duration = Duration(seconds: 10);
    expect(connectSeekable(first, {}, duration), isTrue);
    expect(connectSeekable(first, {}, Duration.zero), isFalse);
    for (final source in [
      {'IsInfiniteStream': true},
      {'LiveStreamId': 'id'},
      {'CanSeek': false},
    ]) {
      expect(connectSeekable(first, source, duration), isFalse);
    }
  });

  test(
    'tracks use opaque ids, reject cross-kind and stale selections',
    () async {
      const url = 'https://fixture.invalid/sub?token=synthetic';
      final tracks = ConnectTracks();
      final calls = <String>[];
      void refresh(String audio) => tracks.refresh(
        audioTracks: [
          AudioTrack(
            audio,
            'synthetic',
            'en',
            codec: 'aac',
            channels: 'stereo',
          ),
        ],
        selectedAudio: audio,
        nativeTracks: [
          SubtitleTrack.no(),
          SubtitleTrack.uri(url, title: '/private/file'),
        ],
        selectedNative: null,
        serverTracks: [
          ServerSubtitle(
            isExternal: true,
            index: 7,
            title: 'title',
            language: 'en',
            uri: Uri.parse(url),
          ),
        ],
        selectedIndex: 7,
        secret: 'synthetic',
        source: null,
        onAudio: (t) async => calls.add(t.id),
        onSubtitle: (t) async => calls.add(t.id),
        onServer: (t) async => calls.add(t.title),
      );
      refresh('a');
      final id = tracks.audioId;
      expect(
        jsonEncode([tracks.audio, tracks.subtitles]),
        isNot(matches(RegExp('synthetic|private|https'))),
      );
      await tracks.select(id, isAudio: true);
      await tracks.select(tracks.subtitleId, isAudio: false);
      await tracks.select('off', isAudio: false);
      expect(calls, ['a', 'title', 'no']);
      refresh('a');
      expect(tracks.audioId, id);
      expect(() => tracks.select(id, isAudio: false), failure('stale'));
      refresh('b');
      expect(() => tracks.select(id, isAudio: true), failure('stale'));
    },
  );

  test('technical state separates original source and decoded and output properties', () {
    final state = connectTechnical(
      'p',
      {
        'Path': 'https://fixture.invalid',
        'MediaStreams': [
          {
            'Type': 'Video',
            'Codec': 'hevc',
            'VideoRangeType': 'HDR10',
            'DvProfile': 7,
            'Width': 3840,
            'Height': 2160,
          },
        ],
      },
      'auto',
      const PlayerState(width: 1920, height: 1080),
      {'current-vo': 'gpu', 'decoder_drops': 4, 'unsafe': 'private'},
      2048,
      'mpv',
      'DirectPlay',
      null,
    );
    expect(object(state['source'])['分辨率'], '3840×2160');
    expect(object(state['decoder'])['分辨率'], '1920×1080');
    expect(object(state['output']), {'视频输出': 'gpu'});
    expect(jsonEncode(state), isNot(matches(RegExp('https|private'))));
  });

  test('thumbnail is bounded and strips trailing data', () {
    final png = img.encodePng(img.Image(width: 160, height: 90));
    expect(connectThumbnail(png), startsWith('/9j/'));
    final jpg = img.encodeJpg(img.Image(width: 500, height: 640));
    final data = connectThumbnail(
      Uint8List.fromList([...jpg, ...utf8.encode('synthetic')]),
    );
    final bytes = base64Decode(data!);
    expect(bytes.length, lessThanOrEqualTo(96 * 1024));
    expect(latin1.decode(bytes), isNot(contains('synthetic')));
    expect(img.decodeJpg(bytes)!.width, lessThanOrEqualTo(320));
    expect(connectThumbnail(Uint8List(512 * 1024 + 1)), isNull);
    expect(
      connectThumbnail(img.encodeJpg(img.Image(width: 1025, height: 1))),
      isNull,
    );
  });

  test(
    'now playing prefers a landscape backdrop over the portrait poster',
    () async {
      final api = _ImageApi();
      final item = MediaItem({
        'Id': 'film',
        'ImageTags': {'Primary': 'poster', 'Thumb': 'small'},
        'BackdropImageTags': ['scene'],
      });
      expect(await connectArtwork(api, item, RequestScope()), isNotNull);
      expect(api.uri!.path, endsWith('/Images/Backdrop/0'));
      expect(api.uri!.queryParameters['maxWidth'], '320');
      expect(api.reads, 1);
    },
  );

  test('queue thumbnails request small artwork on demand and cache sanitized pixels', () async {
    final api = _ImageApi();
    final item = MediaItem({
      'Id': 'a',
      'BackdropImageTags': ['artwork'],
    });
    final q = PlaybackQueue(api, item, []);
    addTearDown(q.dispose);
    final images = ConnectQueueImages();
    expect(api.reads, 0);
    final result = await images.read(q, item, RequestScope());
    expect(result['mime'], 'image/jpeg');
    expect(result.keys, unorderedEquals(['mime', 'data']));
    expect(
      latin1.decode(base64Decode(result['data'])),
      isNot(contains('private')),
    );
    expect(api.uri!.path, endsWith('/Images/Backdrop/0'));
    expect(api.uri!.queryParameters['maxWidth'], '160');
    expect(await images.read(q, item, RequestScope()), same(result));
    expect(api.reads, 1);
    images.clear();
    await images.read(q, item, RequestScope());
    expect(api.reads, 2);
  });
}
