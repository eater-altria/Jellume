import 'dart:convert';
import 'dart:typed_data';

import '../core/files/file_source.dart';
import '../core/http_transport.dart';
import '../core/models.dart';
import 'matroska_ebml.dart';
import 'hevc_parameters.dart';

/// Read bounded container metadata only. All decoder candidates still go
/// through the normal device and native stream checks.
Future<List<Json>> probeFileTracks(
  FileSystemProvider provider,
  RemoteFile file,
  RequestScope scope,
) async {
  final mkv = file.extension == 'mkv' || file.extension == 'webm';
  if (!mkv && !const {'mp4', 'm4v', 'mov'}.contains(file.extension)) return [];
  final size = file.size!;
  final head = await provider.readRange(
    file,
    0,
    size.clamp(0, 256 * 1024),
    scope,
  );
  if (mkv) return matroskaTracks(head);
  // A non-fast-start MP4 places moov after mdat. Skip by box size instead
  // of scanning compressed payload or fetching the entire tail.
  var start = 0;
  for (var n = 0; n < 24 && start + 8 <= size; n++) {
    final data = start + 16 <= head.length
        ? Uint8List.sublistView(head, start)
        : await provider.readRange(
            file,
            start,
            (size - start).clamp(0, 256 * 1024),
            scope,
          );
    final box = _box(data, 0);
    if (box.end > size - start) break;
    if (box.id == 'moov') {
      if (box.end > 2 * 1024 * 1024) {
        final probe = _SparseMoov(provider, file, scope, start, box.end, data);
        try {
          final compact = await probe.collect('moov', box.start, box.end);
          return mp4Tracks(compact);
        } on FormatException {
          return [];
        }
      }
      final buffer = box.end <= data.length
          ? data
          : await provider.readRange(file, start, box.end, scope);
      return mp4Tracks(Uint8List.sublistView(buffer, box.start, box.end));
    }
    start += box.end;
    if (start >= head.length && n > 8) break;
  }
  return [];
}

/// Keep the synchronous parser as the only track decoder. For large moov
/// boxes, copy only the metadata tree it needs, skipping sample tables
/// by their declared lengths. All offsets are relative to the moov header.
final class _SparseMoov {
  _SparseMoov(
    this.provider,
    this.file,
    this.scope,
    this.base,
    this.size,
    this.window,
  );
  final FileSystemProvider provider;
  final RemoteFile file;
  final RequestScope scope;
  final int base, size;
  Uint8List window;
  int windowStart = 0;
  int requests = 8, remaining = 512 * 1024, boxes = 1024;

  static const children = {
    'moov': {'trak'},
    'trak': {'tkhd', 'mdia', 'udta'},
    'mdia': {'mdhd', 'hdlr', 'minf'},
    'minf': {'stbl'},
    'stbl': {'stsd'},
    'udta': {'name'},
  };

  Future<Uint8List> _read(int start, int length) async {
    scope.check();
    if (length > 128 * 1024 || length > size - start) {
      throw const FormatException();
    }
    if (start < windowStart || start - windowStart + length > window.length) {
      final count = length.clamp(32 * 1024, 128 * 1024).clamp(0, size - start);
      if (--requests < 0 || count > remaining) throw const FormatException();
      remaining -= count;
      window = await provider.readRange(file, base + start, count, scope);
      scope.check();
      if (window.length != count) throw const FormatException();
      windowStart = start;
    }
    final relative = start - windowStart;
    return Uint8List.sublistView(window, relative, relative + length);
  }

  Future<Uint8List> collect(String parent, int offset, int end) async {
    final output = BytesBuilder(copy: false);
    while (end - offset >= 8) {
      if (--boxes < 0) throw const FormatException();
      final header = await _read(offset, (end - offset).clamp(8, 16));
      final box = _box(header, 0);
      if (box.end > end - offset) throw const FormatException();
      final start = offset + box.start;
      offset += box.end;
      if (!children[parent]!.contains(box.id)) continue;
      final body = children.containsKey(box.id)
          ? await collect(box.id, start, offset)
          : await _read(start, offset - start);
      final bytes = ByteData(8)..setUint32(0, body.length + 8);
      output.add(bytes.buffer.asUint8List()..setRange(4, 8, box.id.codeUnits));
      output.add(body);
      if (parent == 'stbl' || parent == 'minf' || parent == 'udta') break;
    }
    return output.takeBytes();
  }
}

void _dolby(Json track, Uint8List data) {
  if (data.length < 5 || data[0] != 1) return;
  final profile = data[2] >> 1;
  if (!const {5, 7, 8}.contains(profile)) return;
  track.addAll({
    'DvProfile': profile,
    'DvLevel': ((data[2] & 1) << 5) | (data[3] >> 3),
    'DvBlSignalCompatibilityId': data[4] >> 4,
    'ElPresentFlag': (data[3] >> 1) & 1,
    'BlPresentFlag': data[3] & 1,
    'VideoRangeType': 'DOVI',
    'VideoRange': 'HDR',
  });
}

// Container fields are fallback evidence. Apply once, independently of
// whether the Dolby configuration appeared before or after the base layer.
final class _Colour {
  int? depth, primaries, transfer, matrix;
  Uint8List? config;

  void matroska(Uint8List data) {
    if (data.length > 4096) return;
    int? bits, p, t, m;
    try {
      var fields = 0;
      for (final field in ebmlFields(data)) {
        if (++fields > 64) return;
        final value = field.bytes;
        int code() => readUint(value, 0, value.length);
        switch (field.id) {
          case 0x55b1:
            m = code();
          case 0x55b2:
            bits = code();
          case 0x55ba:
            t = code();
          case 0x55bb:
            p = code();
        }
      }
    } on FormatException {
      return;
    }
    depth = bits;
    primaries = p;
    transfer = t;
    matrix = m;
  }

  void mp4(Uint8List data) {
    if (data.length < 10) return;
    final type = String.fromCharCodes(data, 0, 4);
    if (type != 'nclc' && !(type == 'nclx' && data.length >= 11)) return;
    primaries = readUint(data, 4, 2);
    transfer = readUint(data, 6, 2);
    matrix = readUint(data, 8, 2);
  }

  void apply(Json track) {
    if (track['Type'] != 'Video') return;
    final bytes = config;
    final sps = track['Codec'] == 'hevc' && bytes != null
        ? hevcParameters(bytes)
        : null;
    int? prefer(int? code, int? fallback) =>
        code == null || code == 2 ? fallback : code;
    final bits = sps?.depth ?? depth;
    if (bits != null && bits >= 8 && bits <= 16) track['BitDepth'] = bits;
    final p = prefer(sps?.primaries, primaries);
    final t = prefer(sps?.transfer, transfer);
    final m = prefer(sps?.matrix, matrix);
    final gamut = switch (p) {
      1 => 'bt709',
      9 => 'bt2020',
      12 => 'smpte432',
      _ => null,
    };
    final space = switch (m) {
      1 => 'bt709',
      9 => 'bt2020nc',
      10 => 'bt2020c',
      _ => null,
    };
    final curve = switch (t) {
      1 => 'bt709',
      6 => 'smpte170m',
      13 => 'iec61966-2-1',
      14 => 'bt2020-10',
      15 => 'bt2020-12',
      16 => 'smpte2084',
      18 => 'arib-std-b67',
      _ => null,
    };
    if (gamut != null) track['ColorPrimaries'] = gamut;
    if (space != null) track['ColorSpace'] = space;
    if (curve == null) return;
    track['ColorTransfer'] = curve;
    if (track['DvProfile'] != null) return;
    final hdr = t == 16 || t == 18;
    track['VideoRange'] = hdr ? 'HDR' : 'SDR';
    if (t == 16) {
      if (bits == 10 && p == 9) track['VideoRangeType'] = 'HDR10';
    } else {
      track['VideoRangeType'] = t == 18 ? 'HLG' : 'SDR';
    }
  }
}

List<Json> matroskaTracks(Uint8List data) {
  var i = 0;
  var segment = false;
  for (var blocks = 0; blocks < 128 && i < data.length; blocks++) {
    final width = vintWidth(data[i]);
    if (width > 4 || i + width >= data.length) break;
    final id = readUint(data, i, width);
    i += width;
    final bytes = vintWidth(data[i]);
    final length = readUint(data, i, bytes, vint: true);
    i += bytes;
    if (id == 0x18538067 && !segment) {
      segment = true;
      continue;
    }
    if (length > data.length - i) break;
    if (segment && id == 0x1654ae6b) {
      final tracks = <Json>[];
      for (final entry in ebmlFields(
        Uint8List.sublistView(data, i, i + length),
      )) {
        if (entry.id != 0xae) continue;
        if (tracks.length >= 128) return [];
        final track = <String, dynamic>{
          'Index': tracks.length,
          'IsExternal': false,
          'IsDefault': true,
        };
        final colour = _Colour();
        for (final field in ebmlFields(entry.bytes)) {
          final value = field.bytes;
          int integer() => readUint(value, 0, value.length);
          String text() => utf8
              .decode(value.take(256).toList(), allowMalformed: true)
              .replaceAll('\x00', '');
          switch (field.id) {
            case 0x63a2:
              colour.config = value;
            case 0x83:
              track['Type'] = switch (integer()) {
                1 => 'Video',
                2 => 'Audio',
                17 => 'Subtitle',
                _ => 'Unknown',
              };
            case 0x86:
              track['Codec'] = switch (text()) {
                'V_MPEGH/ISO/HEVC' => 'hevc',
                'V_MPEG4/ISO/AVC' => 'h264',
                'A_TRUEHD' => 'truehd',
                'A_AC3' => 'ac3',
                'A_EAC3' => 'eac3',
                'A_AAC' => 'aac',
                'A_DTS' => 'dts',
                'A_FLAC' => 'flac',
                'S_HDMV/PGS' => 'pgssub',
                'S_TEXT/UTF8' => 'srt',
                'S_TEXT/ASS' => 'ass',
                _ => 'unknown',
              };
            case 0x22b59c:
              track['Language'] ??= text();
            case 0x22b59d:
              track['Language'] = text();
            case 0x536e:
              track['Title'] = text();
            case 0x88:
              track['IsDefault'] = integer() == 1;
            case 0x55ab:
              track['IsHearingImpaired'] = integer() == 1;
            case 0x55af:
              track['IsCommentary'] = integer() == 1;
            case 0xe0 || 0xe1:
              for (final prop in ebmlFields(value)) {
                if (field.id == 0xe0 && prop.id == 0x55b0) {
                  colour.matroska(prop.bytes);
                }
                final key = switch (prop.id) {
                  0xb0 => 'Width',
                  0xba => 'Height',
                  0x9f => 'Channels',
                  _ => null,
                };
                if (key != null) {
                  track[key] = readUint(prop.bytes, 0, prop.bytes.length);
                }
              }
            case 0x41e4:
              final fields = ebmlFields(value);
              final type = fields
                  .where((f) => f.id == 0x41e7)
                  .firstOrNull
                  ?.bytes;
              final config = fields
                  .where((f) => f.id == 0x41ed)
                  .firstOrNull
                  ?.bytes;
              if (type != null &&
                  type.length == 4 &&
                  config != null &&
                  const {'dvcC', 'dvvC'}.contains(String.fromCharCodes(type))) {
                _dolby(track, config);
              }
          }
        }
        colour.apply(track);
        tracks.add(track);
      }
      return tracks;
    }
    i += length;
  }
  return [];
}

({String id, int start, int end}) _box(Uint8List data, int offset) {
  var size = readUint(data, offset, 4);
  final id = String.fromCharCodes(data, offset + 4, offset + 8);
  final header = size == 1 ? 16 : 8;
  if (size == 1) size = readUint(data, offset + 8, 8);
  if (size < header || size + offset <= offset) throw const FormatException();
  return (id: id, start: offset + header, end: offset + size);
}

Iterable<(String, Uint8List)> _children(
  Uint8List data, {
  int offset = 0,
}) sync* {
  for (var i = 0; offset + 8 <= data.length && i < 512; i++) {
    final box = _box(data, offset);
    if (box.end > data.length) throw const FormatException();
    yield (box.id, Uint8List.sublistView(data, box.start, box.end));
    offset = box.end;
  }
}

Uint8List _child(Uint8List data, String id) => _children(data)
    .firstWhere(
      (pair) => pair.$1 == id,
      orElse: () => throw const FormatException(),
    )
    .$2;

String? _mp4Language(Uint8List mdia) {
  for (final (id, value) in _children(mdia)) {
    if (id != 'mdhd' || value.isEmpty) continue;
    final offset = switch (value.first) {
      0 => 20,
      1 => 32,
      _ => null,
    };
    if (offset == null || value.length < offset + 2) return null;
    final packed = readUint(value, offset, 2);
    if (packed & 0x8000 != 0) return null;
    final codes = [
      for (final shift in [10, 5, 0]) (packed >> shift) & 31,
    ];
    if (codes.any((c) => c == 0 || c > 26)) return null;
    final language = String.fromCharCodes(codes.map((c) => c + 96));
    return language == 'und' ? null : language;
  }
  return null;
}

String? _mp4Title(Uint8List trak, Uint8List handler) {
  String? text(Uint8List value) {
    if (value.isEmpty || value.length > 1024) return null;
    final title = utf8
        .decode(value, allowMalformed: true)
        .split('\x00')
        .first
        .trim();
    return title.isEmpty ? null : title;
  }

  for (final (id, data) in _children(trak)) {
    if (id != 'udta') continue;
    for (final (field, value) in _children(data)) {
      if (field == 'name') return text(value);
    }
  }
  if (handler.length <= 24) return null;
  final title = text(Uint8List.sublistView(handler, 24));
  if (title == null || title.toLowerCase() == 'soundhandler') return null;
  return title;
}

// tkhd stores a, b, u, c, d, v, x, y, w in row order. Translation
// varies with the frame size. A non-orthogonal or malformed transform is
// represented by -1 so output routes requiring Rotation == 0 stay disabled.
int? _rotation(Uint8List trak) {
  for (final (name, data) in _children(trak)) {
    if (name != 'tkhd') continue;
    if (data.isEmpty) return -1;
    final offset = switch (data.first) {
      0 => 40,
      1 => 52,
      _ => -1,
    };
    if (offset < 0 || data.length < offset + 36) return -1;
    final matrix = ByteData.sublistView(data, offset, offset + 36);
    int at(int index) => matrix.getInt32(index * 4);
    if (at(2) != 0 || at(5) != 0 || at(8) != 0x40000000) return -1;
    return switch ((at(0), at(1), at(3), at(4))) {
      (65536, 0, 0, 65536) => 0,
      (0, 65536, -65536, 0) => 90,
      (-65536, 0, 0, -65536) => 180,
      (0, -65536, 65536, 0) => 270,
      _ => -1,
    };
  }
  return null;
}

List<Json> mp4Tracks(Uint8List moov) {
  final tracks = <Json>[];
  for (final (id, trak) in _children(moov)) {
    if (id != 'trak') continue;
    if (tracks.length >= 128) return [];
    final mdia = _child(trak, 'mdia');
    final hdlr = _child(mdia, 'hdlr');
    if (hdlr.length < 12) return [];
    final type = switch (String.fromCharCodes(hdlr, 8, 12)) {
      'vide' => 'Video',
      'soun' => 'Audio',
      'subt' || 'sbtl' || 'text' => 'Subtitle',
      _ => 'Unknown',
    };
    final stsd = _child(_child(_child(mdia, 'minf'), 'stbl'), 'stsd');
    final first = _children(stsd, offset: 8).firstOrNull;
    if (first == null) return [];
    final (tag, entry) = first;
    final track = <String, dynamic>{
      'Index': tracks.length,
      'IsExternal': false,
      'Type': type,
      'CodecTag': tag,
      'Codec': switch (tag) {
        'hvc1' || 'hev1' || 'dvhe' || 'dvh1' => 'hevc',
        'avc1' || 'avc3' => 'h264',
        'mp4a' => 'aac',
        'ac-3' => 'ac3',
        'ec-3' => 'eac3',
        'mlpa' => 'truehd',
        _ => tag,
      },
    };
    if (type == 'Video') {
      if (_rotation(trak) case final angle?) track['Rotation'] = angle;
      track['Width'] = readUint(entry, 24, 2);
      track['Height'] = readUint(entry, 26, 2);
      final colour = _Colour();
      for (final (name, value) in _children(entry, offset: 78)) {
        if (name == 'dvcC' || name == 'dvvC') _dolby(track, value);
        if (name == 'hvcC') colour.config = value;
        if (name == 'colr') colour.mp4(value);
      }
      colour.apply(track);
    } else if (type == 'Audio') {
      track['Channels'] = readUint(entry, 16, 2);
      if (_mp4Language(mdia) case final language?) track['Language'] = language;
      if (_mp4Title(trak, hdlr) case final title?) track['Title'] = title;
    }
    tracks.add(track);
  }
  return tracks;
}
