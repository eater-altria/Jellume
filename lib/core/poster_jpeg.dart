import 'dart:io';
import 'dart:typed_data';
import 'package:image/image.dart' as img;

/// Streaming baseline JPEG: each 8-pixel block-row is an independent restart
/// interval. Reuses the image package's DCT/Huffman encoder and keeps only one
/// block-row encoded at a time. T.81 B.2.4.4 / E.1.3 restart markers reset DC
/// prediction, so no complete tall bitmap or JPEG buffer is needed.
class PosterJpegEncoder {
  final RandomAccessFile file;
  final int width, height;
  final img.JpegEncoder _encoder = img.JpegEncoder(quality: 90);
  int _rows = 0, _restart = 0;
  bool _started = false;
  PosterJpegEncoder(this.file, this.width, this.height) {
    if (width < 1 || width > 65535 || height < 1 || height > 65535) {
      throw ArgumentError('JPEG dimensions must fit its 16-bit header');
    }
  }

  void add(Uint8List rgba) {
    final stride = width * 4;
    if (rgba.length % stride != 0) {
      throw const FormatException('Invalid JPEG strip');
    }
    final rows = rgba.length ~/ stride;
    if (_rows + rows > height || (rows % 8 != 0 && _rows + rows != height)) {
      throw const FormatException('Unaligned JPEG strip');
    }
    for (var y = 0; y < rows; y += 8) {
      final blockHeight = rows - y < 8 ? rows - y : 8;
      final block = img.Image.fromBytes(
        width: width,
        height: blockHeight,
        bytes: rgba.buffer,
        bytesOffset: rgba.offsetInBytes + y * stride,
        numChannels: 4,
      );
      final jpeg = _encoder.encode(block, chroma: img.JpegChroma.yuv444);
      final (header, scan) = _headers(jpeg);
      if (!_started) {
        file.writeFromSync(header);
        _started = true;
      } else {
        file.writeFromSync([0xff, 0xd0 + _restart]);
        _restart = (_restart + 1) % 8;
      }
      // Each block-row's entropy data is already byte-stuffed and padded.
      // Omit its SOI/header/EOI; the final image has just one frame and scan.
      file.writeFromSync(jpeg, scan, jpeg.length - 2);
      _rows += blockHeight;
    }
  }

  (Uint8List, int) _headers(Uint8List jpeg) {
    final output = BytesBuilder(copy: false)..add([0xff, 0xd8]);
    var offset = 2;
    var frame = false;
    while (offset + 4 <= jpeg.length) {
      if (jpeg[offset] != 0xff) {
        throw const FormatException('Invalid JPEG header');
      }
      final marker = jpeg[offset + 1];
      final length = jpeg[offset + 2] * 256 + jpeg[offset + 3];
      final end = offset + 2 + length;
      if (length < 2 || end > jpeg.length) {
        throw const FormatException('Invalid JPEG segment');
      }
      if (marker == 0xc0) {
        final segment = Uint8List.fromList(jpeg.sublist(offset, end));
        segment[5] = height >> 8;
        segment[6] = height & 255;
        output.add(segment);
        frame = true;
      } else if (marker == 0xda) {
        if (!frame) throw const FormatException('Missing JPEG frame');
        final interval = (width + 7) ~/ 8;
        output.add([0xff, 0xdd, 0, 4, interval >> 8, interval & 255]);
        output.add(jpeg.sublist(offset, end));
        return (output.takeBytes(), end);
      } else {
        output.add(jpeg.sublist(offset, end));
      }
      offset = end;
    }
    throw const FormatException('Missing JPEG scan');
  }

  void finish() {
    if (_rows != height || !_started) {
      throw const FormatException('Incomplete JPEG');
    }
    file.writeFromSync([0xff, 0xd9]);
  }
}
