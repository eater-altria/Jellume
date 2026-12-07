import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/tvos_playback.dart';

const _caps = {
  'hevcHardware': true,
  'dolbyVision': true,
  'hdr10': true,
  'hlg': true,
};
const _master =
    '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=71530000,FRAME-RATE=23.976,VIDEO-RANGE=PQ,CODECS="hvc1.2.4.L153.B0,ac-3"\nmain.m3u8?signature=a%2Fb\n';
const _variant = '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,\n0.m4s\n';
const _p7 = {
  'Codec': 'hevc',
  'Profile': 'Main 10',
  'DvProfile': 7,
  'DvLevel': 6,
  'VideoRangeType': 'DOVIWithEL',
  'BlPresentFlag': 1,
  'ElPresentFlag': 1,
  'DvBlSignalCompatibilityId': 6,
  'RealFrameRate': 23.976,
  'BitDepth': 10,
  'Level': 153,
  'Width': 3840,
  'Height': 2160,
};
Json _audio(int index, String codec, [String language = 'eng']) => {
  'Type': 'Audio',
  'Index': index,
  'Codec': codec,
  'Language': language,
  'Channels': codec == 'truehd' ? 8 : 6,
};
Json _source(String container, Json video, [List<Json>? audio]) => {
  'Id': 'version',
  'Container': container,
  'Bitrate': 71530000,
  'SupportsDirectPlay': true,
  'MediaStreams': [
    {'Type': 'Video', 'Index': 0, ...video},
    ...audio ?? [_audio(1, 'aac')],
    {'Type': 'Subtitle', 'Index': 9, 'Codec': 'pgssub'},
    {'Type': 'Subtitle', 'Index': 10, 'Codec': 'subrip'},
  ],
};

class _Fixture extends MediaApi {
  final Json source;
  String master, variant;
  String? copyQuery;
  final requests = <Json>[];
  final urls = <Uri>[];
  final deleted = <String?>[];
  void Function()? onVariant;
  _Fixture(
    this.source, {
    this.master = _master,
    this.variant = _variant,
    this.copyQuery,
  }) : super(
         Server.fromJson({
           'id': 'synthetic',
           'address': 'https://server.invalid/proxy',
           'protocol': 'jellyfin',
           'token': 'synthetic-token',
           'userId': 'u',
           'deviceId': 'tv',
         }),
       );

  @override
  late final http.Client client = MockClient((request) async {
    final url = request.url;
    urls.add(url);
    if (request.method == 'DELETE') {
      deleted.add(url.queryParameters['PlaySessionId']);
      return http.Response('', 204);
    }
    if (url.path.endsWith('/PlaybackInfo')) {
      final body = object(jsonDecode(request.body));
      requests.add(body);
      final index = body['AudioStreamIndex'] ?? 1;
      final profile = object(body['DeviceProfile']);
      final codec = objects(profile['TranscodingProfiles'])
          .single['VideoCodec'];
      final current = 'attempt-${requests.length}';
      final copy = body['AllowVideoStreamCopy'] == true;
      final query = copy
          ? copyQuery ??
                'SegmentContainer=mp4&VideoCodec=$codec&AudioCodec=aac,ac3,eac3,alac,mp3&hevc-rangetype=HDR10'
          : 'SegmentContainer=mp4&VideoCodec=$codec&AudioCodec=aac&AllowVideoStreamCopy=false';
      return http.Response(
        jsonEncode({
          'PlaySessionId': current,
          'MediaSources': [
            {
              ...source,
              'DefaultAudioStreamIndex': index,
              'SupportsTranscoding': true,
              'TranscodingUrl':
                  '/Videos/item/master.m3u8?$query&AudioStreamIndex=$index&PlaySessionId=$current',
            },
          ],
        }),
        200,
      );
    }
    if (url.path.endsWith('master.m3u8')) return http.Response(master, 200);
    if (url.path.endsWith('main.m3u8')) {
      onVariant?.call();
      return http.Response(variant, 200);
    }
    fail('unexpected request');
  });

  Future<TvPlaybackPlan> plan({
    Json? capabilities = _caps,
    bool known = true,
    int? audio,
    int? subtitle,
    String? language,
    int? maxBitrate,
    RequestScope? scope,
    TvPlaybackStage stage = TvPlaybackStage.direct,
  }) => negotiateTvPlayback(
    api: this,
    itemId: 'item',
    scope: scope ?? RequestScope(),
    knownSource: known ? source : null,
    preferredAudioIndex: audio,
    preferredAudioLanguage: language,
    maxBitrate: maxBitrate,
    subtitleIndex: subtitle,
    minimumStage: stage,
    capabilities: capabilities,
  );
}

void main() {
  for (final scenario in [
    (
      'mp4',
      {'Codec': 'h264', 'Level': 41, 'BitDepth': 8},
      TvPlaybackStage.direct,
    ),
    (
      'mp4',
      {'Codec': 'hevc', 'VideoRangeType': 'HDR10'},
      TvPlaybackStage.direct,
    ),
    ('mov', {'Codec': 'hevc', 'VideoRangeType': 'HLG'}, TvPlaybackStage.direct),
    ('m4v', {'Codec': 'hevc', 'DvProfile': 5}, TvPlaybackStage.direct),
    (
      'mp4',
      {'Codec': 'hevc', 'DvProfile': 8, 'DvBlSignalCompatibilityId': 1},
      TvPlaybackStage.direct,
    ),
    (
      'mkv',
      {'Codec': 'hevc', 'VideoRangeType': 'HDR10'},
      TvPlaybackStage.remux,
    ),
    ('m2ts', {'Codec': 'h264'}, TvPlaybackStage.remux),
    ('mkv', {'Codec': 'vc1'}, TvPlaybackStage.transcode),
    ('mp4', {'Codec': 'h264', 'BitDepth': 10}, TvPlaybackStage.transcode),
    ('mkv', {'Codec': 'hevc', 'Width': 7680}, TvPlaybackStage.transcode),
    (
      'mkv',
      {'Codec': 'hevc', 'DvProfile': 7, 'BlPresentFlag': 0},
      TvPlaybackStage.transcode,
    ),
  ]) {
    test(
      'matrix ${scenario.$1} ${scenario.$2} -> ${scenario.$3.name}',
      () async {
        final api = _Fixture(_source(scenario.$1, scenario.$2));
        final plan = await api.plan();
        expect(plan.stage, scenario.$3);
        expect(
          plan.requiresEncodingCleanup,
          scenario.$3 != TvPlaybackStage.direct,
        );
        expect(plan.uri.path, startsWith('/proxy/'));
      },
    );
  }

  test('REMUX P7 selects same-language AC-3 and checks actual PQ fMP4 without fetching video', () async {
    final api = _Fixture(
      _source('mkv', _p7, [
        _audio(1, 'truehd'),
        _audio(2, 'ac3'),
        _audio(3, 'dts'),
      ]),
    );
    api.source['Path'] = 'private media title';
    final plan = await api.plan(known: false, subtitle: 9);
    expect(plan.stage, TvPlaybackStage.remux);
    expect(plan.audioIndex, 2);
    expect(plan.playMethod, 'DirectStream');
    expect(plan.playSessionId, 'attempt-2');
    expect(plan.nextStage, TvPlaybackStage.transcode);
    final request = api.requests.last;
    expect(request['AudioStreamIndex'], 2);
    expect(request['MediaSourceId'], 'version');
    expect(request['SubtitleStreamIndex'], -1);
    expect(request['AllowVideoStreamCopy'], true);
    expect(request['AllowAudioStreamCopy'], true);
    expect(request['EnableDirectPlay'], false);
    expect(request['EnableDirectStream'], true);
    expect(request['MaxStreamingBitrate'], greaterThan(71530000));
    final profile = object(request['DeviceProfile']);
    expect(objects(profile['TranscodingProfiles']).single['Container'], 'mp4');
    expect(
      objects(profile['TranscodingProfiles']).single['VideoCodec'],
      'hevc',
    );
    final hevc = objects(profile['CodecProfiles']).first;
    expect(
      objects(hevc['Conditions'])
          .firstWhere((c) => c['Property'] == 'VideoRangeType')['Value'],
      'HDR10',
    );
    expect(api.urls.last.query, 'signature=a%2Fb');
    expect(api.urls.map((u) => u.path.split('/').last), [
      'PlaybackInfo',
      'PlaybackInfo',
      'master.m3u8',
      'main.m3u8',
    ]);
    expect(plan.diagnostic, contains('manifest=PQ/hvc1 initMap=true'));
    expect(plan.diagnostic, isNot(contains('private')));
    expect(plan.diagnostic, isNot(contains('synthetic-token')));
    expect(api.deleted, isEmpty);
  });

  test(
    'honors explicit DTS-HD MA or language and converts only the audio',
    () async {
      final api = _Fixture(
        _source(
          'mp4',
          {'Codec': 'hevc'},
          [
            _audio(1, 'eac3', 'eng'),
            {..._audio(4, 'dts', 'jpn'), 'Profile': 'DTS-HD MA'},
          ],
        ),
      );
      for (final plan in [
        await api.plan(audio: 4, subtitle: 10),
        await api.plan(language: 'jpn', subtitle: 10),
      ]) {
        expect(plan.audioIndex, 4);
        expect(plan.stage, TvPlaybackStage.remux);
        expect(plan.playMethod, 'Transcode');
      }
      for (final request in api.requests) {
        expect(request['AllowVideoStreamCopy'], true);
        expect(request['AllowAudioStreamCopy'], false);
        expect(request['SubtitleStreamIndex'], 10);
      }
    },
  );

  test('pinning an alternate native track remuxes even in MP4', () async {
    final api = _Fixture(
      _source(
        'mp4',
        {'Codec': 'hevc'},
        [_audio(1, 'ac3'), _audio(3, 'aac', 'chi')],
      ),
    );
    expect((await api.plan(language: 'chi')).stage, TvPlaybackStage.remux);
    expect(api.requests.single['AudioStreamIndex'], 3);
  });

  test(
    'rejects HEVC TS, ignored HDR condition, and ignored copy constraints',
    () async {
      for (final query in [
        'SegmentContainer=ts&VideoCodec=hevc&hevc-rangetype=HDR10',
        'SegmentContainer=mp4&VideoCodec=hevc',
        'SegmentContainer=mp4&VideoCodec=hevc&hevc-rangetype=HDR10,DOVIWithEL',
        'SegmentContainer=mp4&VideoCodec=hevc&hevc-rangetype=HDR10&AllowVideoStreamCopy=false',
      ]) {
        final api = _Fixture(_source('mkv', _p7), copyQuery: query);
        final plan = await api.plan();
        expect(plan.stage, TvPlaybackStage.transcode);
        expect(api.requests.length, 2);
        expect(api.urls.every((u) => u.path.endsWith('PlaybackInfo')), isTrue);
        expect(plan.nextStage, isNull);
      }
    },
  );

  test('rejects wrong HDR signal, missing initialization map, and external URI; deletes old encoding', () async {
    for (final scenario in [
      (_master.replaceFirst('PQ', 'SDR'), _variant),
      (_master.replaceFirst('hvc1.2', 'dvh1.07'), _variant),
      (_master, '#EXTM3U\n#EXTINF:4,\n0.ts'),
      (
        _master.replaceFirst('main.m3u8', 'https://external.invalid/main.m3u8'),
        _variant,
      ),
      (
        _master,
        _variant.replaceFirst('init.mp4', 'https://external.invalid/init.mp4'),
      ),
    ]) {
      final api = _Fixture(
        _source('mkv', _p7),
        master: scenario.$1,
        variant: scenario.$2,
      );
      final plan = await api.plan();
      expect(plan.stage, TvPlaybackStage.transcode);
      expect(api.deleted, ['attempt-1']);
      expect(api.urls.every((u) => u.host == 'server.invalid'), true);
    }
  });

  test('selects the muxed PQ media playlist when server adds an SDR variant', () async {
    final api = _Fixture(
      _source('mkv', _p7),
      master:
          '$_master#EXT-X-STREAM-INF:BANDWIDTH=71530000,VIDEO-RANGE=SDR,CODECS="hvc1.1,ac-3"\nsdr.m3u8',
    );
    final plan = await api.plan();
    expect(plan.uri.path, endsWith('/main.m3u8'));
    expect(plan.uri.query, 'signature=a%2Fb');
  });

  test(
    'cancelled manifest check cleans up and never negotiates a replacement',
    () async {
      final scope = RequestScope();
      final api = _Fixture(_source('mkv', _p7))..onVariant = scope.cancel;
      await expectLater(api.plan(scope: scope), throwsA(isA<Cancelled>()));
      expect(api.deleted, ['attempt-1']);
      expect(api.requests.length, 1);
    },
  );

  test(
    'HDR master without valid frame rate can only bypass a muxed master',
    () async {
      final master = _master.replaceFirst('FRAME-RATE=23.976,', '');
      final api = _Fixture(_source('mkv', _p7), master: master);
      expect((await api.plan()).uri.path, endsWith('/main.m3u8'));
      api.master = master.replaceFirst(
        'VIDEO-RANGE=PQ',
        'AUDIO="external",VIDEO-RANGE=PQ',
      );
      expect((await api.plan()).stage, TvPlaybackStage.transcode);
      expect(api.deleted, ['attempt-2']);
    },
  );

  test('proxy resolution preserves server-signed query escapes and duplicate HLS options', () {
    final api = _Fixture(_source('mp4', {'Codec': 'h264'}));
    const query = 'sig=a%2Fb&option=one&option=two&ApiKey=server-key';
    final media = api.resolveMedia('/Videos/item/master.m3u8?$query');
    expect(media.query, query);
    expect(media.path, '/proxy/Videos/item/master.m3u8');
    final authenticated = api.resolveMedia(
      '/Videos/item/master.m3u8?sig=a%2Fb&option=a&option=b',
    );
    expect(
      authenticated.query,
      'sig=a%2Fb&option=a&option=b&api_key=synthetic-token',
    );
  });

  test('Jellyfin 10.11 HLS accepts inactive SubtitleMethod=Encode', () async {
    final api = _Fixture(
      _source('mkv', {'Codec': 'hevc', 'VideoRangeType': 'HDR10'}),
      copyQuery: 'SegmentContainer=mp4&VideoCodec=hevc&AudioCodec=ac3&SubtitleMethod=Encode&hevc-profile=main10&hevc-rangetype=SDR,HDR10&TranscodeReasons=ContainerNotSupported',
    );
    expect((await api.plan()).stage, TvPlaybackStage.remux);
    api.copyQuery = '${api.copyQuery}&SubtitleStreamIndex=9';
    expect((await api.plan()).stage, TvPlaybackStage.transcode);
  });

  test('server bitrate policy and unsupported delivered audio cannot masquerade as remux', () async {
    for (final extra in [
      'TranscodeReasons=ContainerBitrateExceedsLimit',
      'AudioCodec=truehd',
    ]) {
      final api = _Fixture(
        _source('mkv', {'Codec': 'hevc'}),
        copyQuery: 'SegmentContainer=mp4&VideoCodec=hevc&$extra',
      );
      expect((await api.plan()).stage, TvPlaybackStage.transcode);
    }
  });

  test(
    'lightweight cached source discovers streams without forcing conversion',
    () async {
      final api = _Fixture(_source('mp4', {'Codec': 'h264'}));
      final plan = await negotiateTvPlayback(
        api: api,
        itemId: 'item',
        scope: RequestScope(),
        knownSource: {'Id': 'version'},
        capabilities: _caps,
      );
      expect(plan.stage, TvPlaybackStage.direct);
      expect(api.requests.single['MediaSourceId'], 'version');
    },
  );

  for (final (id, range, output, signal) in [
    (1, 'DOVIWithHDR10', 'HDR10', 'PQ'),
    (4, 'DOVIWithHLG', 'HLG', 'HLG'),
  ]) {
    test('DV 8.$id preserves the $output base layer without a DV display', () async {
      final caps = {
        'hevcHardware': true,
        'hdr10': id == 1,
        'hlg': id == 4,
        'dolbyVision': false,
      };
      final source = {
        'Codec': 'hevc',
        'DvProfile': 8,
        'DvBlSignalCompatibilityId': id,
        'VideoRangeType': range,
      };
      final file = _Fixture(_source('mp4', {...source, 'CodecTag': 'hvc1'}));
      expect(
        (await file.plan(capabilities: caps)).stage,
        TvPlaybackStage.direct,
      );
      final api = _Fixture(
        _source('mkv', source),
        copyQuery:
            'SegmentContainer=mp4&VideoCodec=hevc&hevc-rangetype=$output&TranscodeReasons=VideoRangeTypeNotSupported',
        master: _master.replaceFirst('VIDEO-RANGE=PQ', 'VIDEO-RANGE=$signal'),
      );
      final plan = await api.plan(capabilities: caps);
      expect(plan.stage, TvPlaybackStage.remux);
      expect(plan.diagnostic, contains('manifest=$signal/hvc1'));
      final codec = objects(
        api.requests.single['DeviceProfile']['CodecProfiles'],
      ).first;
      expect(objects(codec['Conditions']).first['Value'], output);
      expect(api.requests.single['AllowVideoStreamCopy'], true);
    });
  }

  test(
    'no base-layer remux for Profile 5, conflicting P8 signals or absent BL',
    () async {
      for (final video in [
        {
          'DvProfile': 5,
          'DvBlSignalCompatibilityId': 1,
          'VideoRangeType': 'DOVIWithHDR10',
        },
        {
          'DvProfile': 8,
          'DvBlSignalCompatibilityId': 1,
          'VideoRangeType': 'DOVIWithHLG',
        },
        {'DvProfile': 8, 'DvBlSignalCompatibilityId': 1, 'BlPresentFlag': 0},
      ]) {
        final api = _Fixture(_source('mkv', {'Codec': 'hevc', ...video}));
        expect(
          (await api.plan(capabilities: {..._caps, 'dolbyVision': false}))
              .stage,
          TvPlaybackStage.transcode,
        );
        expect(api.urls.length, 1);
      }
    },
  );

  test('capability probe and user bitrate constrain the profile', () async {
    final api = _Fixture(
      _source('mp4', {'Codec': 'hevc', 'VideoRangeType': 'HDR10'}),
    );
    final plan = await api.plan(
      capabilities: {'hevcHardware': false},
      maxBitrate: 8000000,
    );
    expect(plan.stage, TvPlaybackStage.transcode);
    final request = api.requests.single;
    expect(request['MaxStreamingBitrate'], 8000000);
    expect(request['AllowVideoStreamCopy'], false);
    expect(
      objects(request['DeviceProfile']['TranscodingProfiles'])
          .single['VideoCodec'],
      'h264',
    );
  });
}
