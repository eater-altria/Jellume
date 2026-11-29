import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'library_poster_export.dart';
import 'poster_jpeg.dart';

/// Encodes strips on a worker, with one acknowledged strip in flight. Neither
/// the full bitmap nor the compressed PNG is retained in the UI isolate.
class PosterImageWriter {
  final Future<void> _exited;
  final ReceivePort _port;
  final StreamIterator<dynamic> _replies;
  final SendPort _commands;
  PosterImageWriter._(this._exited, this._port, this._replies, this._commands);

  static Future<PosterImageWriter> open(
    String path,
    int width,
    int height, {
    PosterExportFormat format = PosterExportFormat.png,
  }) async {
    final port = ReceivePort();
    final replies = StreamIterator<dynamic>(port);
    final exitPort = ReceivePort();
    final done = Completer<void>();
    exitPort.listen((_) {
      port.sendPort.send(null);
      done.complete();
      exitPort.close();
    });
    try {
      await Isolate.spawn(
        _encode,
        (port.sendPort, path, width, height, format),
        onExit: exitPort.sendPort,
        onError: port.sendPort,
      );
      if (!await replies.moveNext() || replies.current is! SendPort) {
        _throwFailure(replies.current);
      }
      return PosterImageWriter._(
        done.future,
        port,
        replies,
        replies.current as SendPort,
      );
    } catch (_) {
      exitPort.close();
      port.close();
      await replies.cancel();
      rethrow;
    }
  }

  static Never _throwFailure(Object? failure) {
    if (failure is FileSystemException) throw failure;
    throw const FormatException('长图生成失败');
  }

  Future<void> add(Uint8List rgba) async {
    _commands.send(TransferableTypedData.fromList([rgba]));
    await _acknowledge();
  }

  Future<void> _acknowledge() async {
    if (!await _replies.moveNext() || _replies.current != true) {
      _throwFailure(_replies.current);
    }
  }

  Future<void> finish() async {
    try {
      _commands.send(null);
      await _acknowledge();
    } finally {
      await dispose();
    }
  }

  Future<void> dispose() async {
    _commands.send(false);
    await _exited;
    _port.close();
    await _replies.cancel();
  }
}

Future<void> _encode(
  (SendPort, String, int, int, PosterExportFormat) args,
) async {
  final (reply, path, width, height, format) = args;
  final commands = ReceivePort();
  RandomAccessFile? file;
  try {
    file = File(path).openSync(mode: FileMode.write);
    final jpeg = format == PosterExportFormat.jpeg
        ? PosterJpegEncoder(file, width, height)
        : null;
    final png = _PngChunks(file);
    Sink<List<int>>? compressor;
    if (jpeg == null) {
      file.writeFromSync([137, 80, 78, 71, 13, 10, 26, 10]);
      final header = ByteData(13)
        ..setUint32(0, width)
        ..setUint32(4, height)
        ..setUint8(8, 8)
        ..setUint8(9, 6);
      png.chunk('IHDR', header.buffer.asUint8List());
      compressor = ZLibEncoder(level: 6).startChunkedConversion(png);
    }
    final stride = width * 4;
    final scanline = Uint8List(stride + 1); // Filter 0 preserves exact pixels.
    var rows = 0;
    reply.send(commands.sendPort);
    await for (final command in commands) {
      if (command == false) break;
      if (command == null) {
        if (rows != height) throw const FormatException('Incomplete poster');
        if (jpeg != null) {
          jpeg.finish();
        } else {
          compressor!.close();
          png.chunk('IEND', const []);
        }
        file!.flushSync();
        file.closeSync();
        file = null;
        reply.send(true);
        break;
      }
      final pixels = (command as TransferableTypedData)
          .materialize()
          .asUint8List();
      if (pixels.length % stride != 0 ||
          rows + pixels.length ~/ stride > height) {
        throw const FormatException('Invalid poster strip');
      }
      if (jpeg != null) {
        jpeg.add(pixels);
        rows += pixels.length ~/ stride;
      } else {
        for (var offset = 0; offset < pixels.length; offset += stride) {
          scanline.setRange(1, scanline.length, pixels, offset);
          compressor!.add(scanline);
          rows++;
        }
      }
      reply.send(true);
    }
  } catch (error) {
    reply.send(
      error is FileSystemException ? error : const FormatException('长图生成失败'),
    );
  } finally {
    file?.closeSync();
    commands.close();
  }
}

class _PngChunks implements Sink<List<int>> {
  final RandomAccessFile file;
  _PngChunks(this.file);
  static final _crcTable = List<int>.generate(256, (n) {
    for (var k = 0; k < 8; k++) {
      n = (n & 1) != 0 ? 0xedb88320 ^ (n >> 1) : n >> 1;
    }
    return n;
  });

  void chunk(String type, List<int> bytes) {
    final tag = ascii.encode(type);
    var crc = 0xffffffff;
    for (final value in tag) {
      crc = _crcTable[(crc ^ value) & 255] ^ (crc >> 8);
    }
    for (final value in bytes) {
      crc = _crcTable[(crc ^ value) & 255] ^ (crc >> 8);
    }
    file.writeFromSync(
      (ByteData(4)..setUint32(0, bytes.length)).buffer.asUint8List(),
    );
    file.writeFromSync(tag);
    file.writeFromSync(bytes);
    file.writeFromSync(
      (ByteData(4)..setUint32(0, crc ^ 0xffffffff)).buffer.asUint8List(),
    );
  }

  @override
  void add(List<int> data) => chunk('IDAT', data);
  @override
  void close() {}
}
