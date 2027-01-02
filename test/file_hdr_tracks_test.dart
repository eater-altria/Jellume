import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/ios_dolby_playback.dart';
import 'package:jellume/core/tvos_media_compatibility.dart';
import 'package:jellume/player/android_dolby_player.dart';
import 'package:jellume/player/android_tv_surface.dart';
import 'package:jellume/player/file_tracks.dart';
import 'package:jellume/player/hevc_parameters.dart';

// Write a single-layer Main 10 SPS with explicit VUI colour_description.
// Keep this independent of encoder binaries, external files and the parser.
Uint8List _config(
  int transfer, {
  int primary = 9,
  int matrix = 9,
  int depth = 10,
  int? hrdRate,
}) {
  final bits = StringBuffer();
  void write(int value, int n) =>
      bits.write(value.toRadixString(2).padLeft(n, '0'));
  void ue(int value) {
    final n = (value + 1).bitLength;
    bits.write('0' * (n - 1));
    write(value + 1, n);
  }

  write(1, 8);
  write(2, 8);
  write(0, 32);
  write(0, 48);
  write(120, 8);
  ue(0);
  ue(1);
  ue(640);
  ue(360);
  write(0, 1);
  ue(depth - 8);
  ue(depth - 8);
  ue(4);
  write(0, 1);
  for (final value in [4, 0, 0, 0, 3, 0, 3, 0, 0]) {
    ue(value);
  }
  write(0, 4); // No scaling lists, AMP, SAO or PCM.
  ue(0);
  write(0, 3);
  write(1, 1); // VUI
  write(0, 2);
  write(1, 1);
  write(5, 3);
  write(0, 1);
  write(1, 1);
  write(primary, 8);
  write(transfer, 8);
  write(matrix, 8);
  write(0, 5);
  write(hrdRate == null ? 0 : 1, 1);
  if (hrdRate != null) {
    write(1, 32);
    write(60, 32);
    write(0, 1);
    write(1, 1); // HRD present
    write(4, 3); // NAL only, no sub-picture parameters
    write(0, 23);
    write(1, 1); // Fixed frame rate
    ue(0);
    ue(0);
    ue(hrdRate);
    ue(625000);
    write(0, 1);
  }
  write(0, 2);
  write(1, 1);
  while (bits.length % 8 != 0) {
    bits.write('0');
  }
  final data = bits.toString();
  final nal = <int>[0x42, 1];
  for (var i = 0; i < data.length; i += 8) {
    final b = int.parse(data.substring(i, i + 8), radix: 2);
    if (nal.last == 0 && nal[nal.length - 2] == 0 && b <= 3) nal.add(3);
    nal.add(b);
  }
  return Uint8List.fromList([
    1,
    2,
    ...List.filled(10, 0),
    120,
    0xf0,
    0,
    0xfc,
    0xfd,
    0xfa,
    0xfa,
    0,
    0,
    0x0f,
    1,
    33,
    0,
    1,
    0,
    nal.length,
    ...nal,
  ]);
}

List<int> _box(String name, List<int> data) => [
  ...(ByteData(4)..setUint32(0, data.length + 8)).buffer.asUint8List(),
  ...ascii.encode(name),
  ...data,
];

Map<String, dynamic> _mp4(List<int> config, {int? transfer, bool dv = false}) {
  final sample = _box('hvc1', [
    ...List.filled(78, 0),
    if (dv) ..._box('dvvC', [1, 0, 14, 7, 96]),
    ..._box('hvcC', config),
    if (transfer != null)
      ..._box('colr', [...ascii.encode('nclx'), 0, 9, 0, transfer, 0, 9, 0]),
  ]);
  final table = _box(
    'stbl',
    _box('stsd', [...List.filled(7, 0), 1, ...sample]),
  );
  return mp4Tracks(
    Uint8List.fromList(
      _box(
        'trak',
        _box('mdia', [
          ..._box('hdlr', [...List.filled(8, 0), ...ascii.encode('vide')]),
          ..._box('minf', table),
        ]),
      ),
    ),
  ).single;
}

List<int> _field(int id, List<int> value) => [
  if (id > 255) id >> 8,
  id & 255,
  if (value.length < 127) 128 + value.length else ...[0x40, value.length],
  ...value,
];

Map<String, dynamic> _mkv(List<int> config, {int? transfer}) {
  final video = _field(0xae, [
    ..._field(0x63a2, config),
    ..._field(0x83, [1]),
    ..._field(0x86, ascii.encode('V_MPEGH/ISO/HEVC')),
    ..._field(
      0xe0,
      _field(0x55b0, [
        ..._field(0x55b2, [10]),
        ..._field(0x55bb, [9]),
        ..._field(0x55b1, [9]),
        if (transfer != null) ..._field(0x55ba, [transfer]),
      ]),
    ),
  ]);
  return matroskaTracks(
    Uint8List.fromList([
      0x18,
      0x53,
      0x80,
      0x67,
      0xff,
      0x16,
      0x54,
      0xae,
      0x6b,
      0x40,
      video.length,
      ...video,
    ]),
  ).single;
}

class _Ranges extends Fake implements FileSystemProvider {
  _Ranges(this.bytes);
  final Uint8List bytes;
  final reads = <(int, int)>[];

  @override
  Future<Uint8List> readRange(
    RemoteFile file,
    int start,
    int length,
    RequestScope scope,
  ) async {
    scope.check();
    reads.add((start, length));
    return bytes.sublist(start, start + length);
  }

  Future<List<Map<String, dynamic>>> probe() => probeFileTracks(
    this,
    RemoteFile(path: 'sample.mp4', isDirectory: false, size: bytes.length),
    RequestScope(),
  );
}

Uint8List _atom(String type, List<List<int>> parts) {
  final length = parts.fold(8, (sum, v) => sum + v.length);
  final result = Uint8List(length);
  ByteData.sublistView(result).setUint32(0, length);
  result.setAll(4, ascii.encode(type));
  var cursor = 8;
  for (final part in parts) {
    result.setAll(cursor, part);
    cursor += part.length;
  }
  return result;
}

Uint8List _track({
  int version = 0,
  List<int> transform = const [1, 0, 0, 1],
  bool audio = false,
  Uint8List? table,
}) {
  final offset = version == 0 ? 40 : 52;
  final tkhd = ByteData(offset + 44)..setUint8(0, version);
  for (final (i, value) in transform.indexed) {
    tkhd.setInt32(offset + [0, 4, 12, 16][i], value * 65536);
  }
  tkhd.setInt32(offset + 32, 0x40000000);
  tkhd.setInt32(offset + 24, 2160 * 65536);
  final sample = audio
      ? _box('mp4a', [...List.filled(16, 0), 0, 2, ...List.filled(10, 0)])
      : _box('hvc1', [
          ...List.filled(24, 0),
          15,
          0,
          8,
          112,
          ...List.filled(50, 0),
          ..._box('dvvC', [1, 0, 16, 5, 16]),
          ..._box('hvcC', _config(16)),
        ]);
  final stsd = _box('stsd', [...List.filled(7, 0), 1, ...sample]);
  return _atom('trak', [
    _box('tkhd', tkhd.buffer.asUint8List()),
    _atom('mdia', [
      _box('hdlr', [
        ...List.filled(8, 0),
        ...ascii.encode(audio ? 'soun' : 'vide'),
      ]),
      _atom('minf', [
        _atom('stbl', [stsd, ?table]),
      ]),
    ]),
  ]);
}

void main() {
  test('10 Mbps HRD retains PQ and rejects truncated or oversized codes', () {
    final record = _config(16, hrdRate: 156249);
    final pq = _mp4(record);
    expect(pq['VideoRangeType'], 'HDR10');
    for (final hdr in [false, true]) {
      final plan = TvMediaCompatibility(
        {
          'Container': 'mp4',
          'MediaStreams': [pq],
        },
        TvDecoderCapabilities({'hevcHardware': true, 'hdr10': hdr}),
        null,
        null,
      );
      expect(plan.playableVideo, hdr);
    }
    expect(_mkv(record)['ColorTransfer'], 'smpte2084');
    expect(hevcParameters(_config(16, hrdRate: 0xfffffffe))?.transfer, 16);
    expect(hevcParameters(_config(16, hrdRate: 0xffffffff)), isNull);
    for (var i = 28; i < record.length; i++) {
      final cut = record.sublist(0, i)..[27] = i - 28;
      expect(hevcParameters(cut), isNull);
    }
  });

  test('tkhd v0 and v1 protect size-dependent native output', () {
    for (final version in [0, 1]) {
      for (final (matrix, angle) in [
        ([1, 0, 0, 1], 0),
        ([0, 1, -1, 0], 90),
        ([-1, 0, 0, -1], 180),
        ([0, -1, 1, 0], 270),
        ([-1, 0, 0, 1], -1),
      ]) {
        final tracks = mp4Tracks(_track(version: version, transform: matrix));
        final source = {'Container': 'mp4', 'MediaStreams': tracks};
        expect(tracks.single['Rotation'], angle);
        expect(
          tvSurfacePlan(source, const Size(1920, 1080)) != null,
          angle == 0,
        );
        expect(
          androidDolbyCandidate(
            source,
            hardware: true,
            transcode: false,
            television: false,
          ),
          angle == 0,
        );
        expect(iosDolbySource(source), angle == 0);
      }
    }
  });

  test('large front and tail moov skip stsz and retain later tracks', () async {
    const count = 648000;
    final sizes = ByteData(12 + 4 * count)..setUint32(8, count);
    final stsz = _atom('stsz', [sizes.buffer.asUint8List()]);
    final mdat = _atom('mdat', [Uint8List(300000)]);
    for (final tail in [false, true]) {
      for (final large in [false, true]) {
        final moov = _atom('moov', [
          _track(table: large ? stsz : null),
          _track(audio: true),
        ]);
        final bytes = Uint8List(mdat.length + moov.length)
          ..setAll(0, tail ? mdat : moov)
          ..setAll(tail ? mdat.length : moov.length, tail ? moov : mdat);
        final input = _Ranges(bytes);
        final tracks = await input.probe();
        expect(tracks.first['DvProfile'], 8);
        expect(tracks.first['ColorTransfer'], 'smpte2084');
        expect(tracks.last['Index'], 1);
        expect(tracks.last['Codec'], 'aac');
        expect(input.reads.length, (tail ? 2 : 1) + (large ? 1 : 0));
        if (large) {
          expect(
            iosDolbySource({'Container': 'mp4', 'MediaStreams': tracks}),
            isTrue,
          );
          expect(input.reads.last.$1, greaterThan(2500000));
          expect(input.reads.last.$2, lessThanOrEqualTo(32768));
        }
      }
    }
  });

  test(
    'sparse probe stops at the read budget without publishing partial tracks',
    () async {
      final bytes = _atom('moov', [
        _track(),
        for (var i = 0; i < 24; i++) _atom('free', [Uint8List(100000)]),
        _track(audio: true),
      ]);
      final input = _Ranges(bytes);
      expect(await input.probe(), isEmpty);
      expect(input.reads.length, 9);
      expect(
        input.reads.fold<int>(0, (n, r) => n + r.$2),
        lessThanOrEqualTo(768 * 1024),
      );
    },
  );

  test(
    'large moov rejects a child outside its parent before reading it',
    () async {
      final bytes = _atom('moov', [
        _track(),
        _atom('free', [Uint8List(2200000)]),
      ]);
      ByteData.sublistView(bytes).setUint32(8, bytes.length);
      final input = _Ranges(bytes);
      expect(await input.probe(), isEmpty);
      expect(input.reads.length, 1);
    },
  );

  test('SPS wins over conflicting container colour and depth hints', () {
    for (final probe in [_mp4, _mkv]) {
      final pq = probe(_config(16), transfer: 1);
      expect(pq['BitDepth'], 10);
      expect(pq['VideoRangeType'], 'HDR10');
      expect(pq['ColorTransfer'], 'smpte2084');
      expect(pq['ColorPrimaries'], 'bt2020');
      expect(pq['ColorSpace'], 'bt2020nc');
      final hlg = probe(_config(18), transfer: 16);
      expect(hlg['VideoRangeType'], 'HLG');
      expect(hlg['ColorTransfer'], 'arib-std-b67');
      final sdr = probe(_config(1, primary: 1, matrix: 1), transfer: 16);
      expect(sdr['BitDepth'], 10);
      expect(sdr['VideoRange'], 'SDR');
      expect(sdr['ColorPrimaries'], 'bt709');
      expect(probe(_config(1, depth: 8))['BitDepth'], 8);
    }
  });
  test('no HDR inference from depth, matrix or primaries alone', () {
    expect(_mkv([1, 2])['VideoRange'], isNull);
    expect(_mp4(_config(2))['VideoRangeType'], isNull);
    expect(_mp4(_config(16, primary: 1))['VideoRangeType'], isNull);
    expect(_mkv([], transfer: 16)['VideoRangeType'], 'HDR10');
    expect(_mp4([1, 2], transfer: 18)['VideoRangeType'], 'HLG');
    final dv = _mp4(_config(16), dv: true);
    expect(dv['VideoRangeType'], 'DOVI');
    expect(dv['DvProfile'], 7);
  });
  test('conflicting SPS units and malformed trailing arrays are discarded', () {
    final pq = _config(16);
    final hlg = _config(18);
    final mixed = Uint8List.fromList([...pq, ...hlg.skip(26)])..[25] = 2;
    expect(hevcParameters(mixed), isNull);
    final broken = Uint8List.fromList([...pq, 34, 0, 1, 0, 4])..[22] = 2;
    expect(hevcParameters(broken), isNull);
    expect(_mp4(broken, transfer: 1)['VideoRangeType'], 'SDR');
    expect(_mkv(_config(2), transfer: 18)['VideoRangeType'], 'HLG');
    final before = pq.sublist(0);
    hevcParameters(pq);
    expect(pq, before);
  });
  test('invalid hvcC and truncated SPS do not publish partial parameters', () {
    final config = _config(16);
    for (var i = 0; i < config.length; i++) {
      final shorter = config.sublist(0, i);
      if (i >= 28) shorter[27] = i - 28;
      expect(hevcParameters(shorter), isNull);
    }
    for (final malformed in [
      Uint8List(65537),
      config.sublist(0)..[0] = 0,
      config.sublist(0)..[22] = 255,
      config.sublist(0)..[24] = 255,
      config.sublist(0)..[27] = 255,
      config.sublist(0)..[28] = 0x40,
      config.sublist(0)..[30] = 0x0f,
      config.sublist(0)..last = 0,
    ]) {
      expect(hevcParameters(malformed), isNull);
      expect(_mp4(malformed)['VideoRangeType'], isNull);
    }
  });
}
