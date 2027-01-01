import 'dart:typed_data';

import 'matroska_ebml.dart';

typedef HevcParameters = ({
  int depth,
  int? primaries,
  int? transfer,
  int? matrix,
});

/// Parse only base-layer SPS units from an HEVCDecoderConfigurationRecord.
/// Never search arbitrary payload for a byte pattern or infer HDR from profile.
HevcParameters? hevcParameters(Uint8List config) {
  if (config.length < 23 ||
      config.length > 65536 ||
      config[0] != 1 ||
      config[22] > 32 ||
      config[21] & 3 == 2) {
    return null;
  }
  try {
    var offset = 23;
    var units = 0;
    var sequences = 0;
    HevcParameters? result;
    for (var i = 0; i < config[22]; i++) {
      if (offset + 3 > config.length) return null;
      final type = config[offset++] & 63;
      final count = readUint(config, offset, 2);
      offset += 2;
      units += count;
      if (units > 128) return null;
      for (var j = 0; j < count; j++) {
        final length = readUint(config, offset, 2);
        offset += 2;
        final end = offset + length;
        if (length < 2 || end > config.length) return null;
        if (config[offset] >> 1 != type || (config[offset + 1] & 7) == 0) {
          return null;
        }
        if (type == 33) {
          if (++sequences > 8 ||
              length > 4096 ||
              config[offset] != 0x42 ||
              config[offset + 1] != 1) {
            return null;
          }
          final sps = _sps(Uint8List.sublistView(config, offset + 2, end));
          if (result != null && result != sps) return null;
          result = sps;
        }
        offset = end;
      }
    }
    if (offset != config.length) return null;
    if (result != null) return result;
    // hev1 can carry parameter sets in-band only.
    if (config[17] & 0xf8 != 0xf8) return null;
    return (
      depth: 8 + (config[17] & 7),
      primaries: null,
      transfer: null,
      matrix: null,
    );
  } on FormatException {
    return null;
  }
}

final class _Bits {
  _Bits(this.bytes);
  final Uint8List bytes;
  int position = 0;

  void skip(int count) {
    if (count < 0 || position + count > bytes.length * 8) {
      throw const FormatException();
    }
    position += count;
  }

  int read(int count) {
    final start = position;
    skip(count);
    var value = 0;
    for (var i = start; i < position; i++) {
      value = (value << 1) | ((bytes[i >> 3] >> (7 - (i & 7))) & 1);
    }
    return value;
  }

  bool flag() => read(1) != 0;

  // bit_rate_value_minus1 and cpb_size_value_minus1 (including DU
  // variants) can reach 2^32 - 2. They never drive allocation or loops.
  void skipHrdValue() {
    var zeros = 0;
    while (!flag()) {
      if (++zeros > 31) throw const FormatException();
    }
    skip(zeros);
  }

  int ue([int max = 65535]) {
    var zeros = 0;
    while (!flag()) {
      if (++zeros > 16) throw const FormatException();
    }
    final value = (1 << zeros) - 1 + read(zeros);
    if (value > max) throw const FormatException();
    return value;
  }
}

HevcParameters _sps(Uint8List payload) {
  final rbsp = Uint8List(payload.length);
  var used = 0;
  var zeros = 0;
  for (var i = 0; i < payload.length; i++) {
    final byte = payload[i];
    if (zeros == 2 && byte <= 3) {
      if (byte != 3 || i + 1 == payload.length || payload[i + 1] > 3) {
        throw const FormatException();
      }
      zeros = 0;
      continue;
    }
    zeros = byte == 0 ? zeros + 1 : 0;
    rbsp[used++] = byte;
  }
  final b = _Bits(Uint8List.sublistView(rbsp, 0, used));
  b.skip(4);
  final layers = b.read(3);
  if (layers > 6) throw const FormatException();
  b.skip(1 + 96); // temporal nesting, general profile_tier_level
  final flags = [for (var i = 0; i < layers; i++) b.read(2)];
  if (layers > 0) b.skip(2 * (8 - layers));
  for (final f in flags) {
    if (f & 2 != 0) b.skip(88);
    if (f & 1 != 0) b.skip(8);
  }
  b.ue(15);
  final chroma = b.ue(3);
  if (chroma == 3) b.skip(1);
  if (b.ue() == 0 || b.ue() == 0) throw const FormatException();
  if (b.flag()) {
    for (var i = 0; i < 4; i++) {
      b.ue();
    }
  }
  final depth = 8 + b.ue(8);
  b.ue(8);
  final pocBits = 4 + b.ue(12);
  final first = b.flag() ? 0 : layers;
  for (var i = first; i <= layers; i++) {
    b.ue(16);
    b.ue(16);
    b.ue();
  }
  for (var i = 0; i < 6; i++) {
    b.ue(6);
  }
  if (b.flag() && b.flag()) _skipScalingLists(b);
  b.skip(2);
  if (b.flag()) {
    b.skip(8);
    b.ue(3);
    b.ue(3);
    b.skip(1);
  }
  _skipReferenceSets(b);
  if (b.flag()) {
    final count = b.ue(32);
    b.skip(count * (pocBits + 1));
  }
  b.skip(2);
  int? primaries, transfer, matrix;
  if (b.flag()) {
    if (b.flag() && b.read(8) == 255) b.skip(32);
    if (b.flag()) b.skip(1);
    if (b.flag()) {
      b.skip(4);
      if (b.flag()) {
        primaries = b.read(8);
        transfer = b.read(8);
        matrix = b.read(8);
      }
    }
    if (b.flag()) {
      b.ue(5);
      b.ue(5);
    }
    b.skip(3);
    if (b.flag()) {
      for (var i = 0; i < 4; i++) {
        b.ue();
      }
    }
    if (b.flag()) {
      b.skip(64);
      if (b.flag()) b.ue();
      if (b.flag()) _skipHrd(b, layers);
    }
    if (b.flag()) {
      b.skip(3);
      for (var i = 0; i < 5; i++) {
        b.ue();
      }
    }
  }
  // Unsupported extensions must not leave partially parsed colour hints.
  if (b.flag() || !b.flag()) throw const FormatException();
  final padding = used * 8 - b.position;
  if (padding > 7 || b.read(padding) != 0) throw const FormatException();
  return (
    depth: depth,
    primaries: primaries,
    transfer: transfer,
    matrix: matrix,
  );
}

void _skipScalingLists(_Bits b) {
  for (var size = 0; size < 4; size++) {
    for (var m = 0; m < 6; m += size == 3 ? 3 : 1) {
      if (!b.flag()) {
        b.ue(m);
        continue;
      }
      // Signed Exp-Golomb has the same length as its unsigned codeNum.
      if (size > 1) b.ue(255);
      final count = size == 0 ? 16 : 64;
      for (var k = 0; k < count; k++) {
        b.ue(256);
      }
    }
  }
}

void _skipReferenceSets(_Bits b) {
  final sets = b.ue(64);
  var previous = 0;
  for (var i = 0; i < sets; i++) {
    if (i > 0 && b.flag()) {
      b.skip(1);
      b.ue();
      var kept = 0;
      for (var j = 0; j <= previous; j++) {
        if (b.flag() || b.flag()) kept++;
      }
      if (kept > 16) throw const FormatException();
      previous = kept;
    } else {
      final negative = b.ue(16);
      previous = negative + b.ue(16 - negative);
      for (var j = 0; j < previous; j++) {
        b.ue();
        b.skip(1);
      }
    }
  }
}

void _skipHrd(_Bits b, int layers) {
  final nal = b.flag(), vcl = b.flag();
  final sub = (nal || vcl) && b.flag();
  if (nal || vcl) b.skip(8 + 15 + (sub ? 19 + 4 : 0));
  for (var i = 0; i <= layers; i++) {
    final fixed = b.flag() || b.flag();
    if (fixed) b.ue();
    final lowDelay = !fixed && b.flag();
    final count = lowDelay ? 1 : b.ue(31) + 1;
    for (final present in [nal, vcl]) {
      if (!present) continue;
      for (var j = 0; j < count; j++) {
        b.skipHrdValue();
        b.skipHrdValue();
        if (sub) {
          b.skipHrdValue();
          b.skipHrdValue();
        }
        b.skip(1);
      }
    }
  }
}
