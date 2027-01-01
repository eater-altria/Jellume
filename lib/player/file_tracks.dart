import 'dart:convert';
import 'dart:typed_data';

import '../core/files/file_source.dart';
import '../core/http_transport.dart';
import '../core/models.dart';
import 'matroska_ebml.dart';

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
      if (box.end > 2 * 1024 * 1024) break;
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
        for (final field in ebmlFields(entry.bytes)) {
          final value = field.bytes;
          int integer() => readUint(value, 0, value.length);
          String text() => utf8
              .decode(value.take(256).toList(), allowMalformed: true)
              .replaceAll('\x00', '');
          switch (field.id) {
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
      track['Width'] = readUint(entry, 24, 2);
      track['Height'] = readUint(entry, 26, 2);
      for (final (name, value) in _children(entry, offset: 78)) {
        if (name == 'dvcC' || name == 'dvvC') _dolby(track, value);
        if (name == 'hvcC' && value.length >= 19) {
          track['BitDepth'] = 8 + (value[17] & 7);
        }
      }
    } else if (type == 'Audio') {
      track['Channels'] = readUint(entry, 16, 2);
      if (_mp4Language(mdia) case final language?) track['Language'] = language;
      if (_mp4Title(trak, hdlr) case final title?) track['Title'] = title;
    }
    tracks.add(track);
  }
  return tracks;
}
