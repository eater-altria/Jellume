import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/library_poster_export.dart';
import 'package:jellume/core/poster_image_writer.dart';
import 'package:jellume/ui/poster_compression.dart';

// Fine detail and gradients exercise actual compression, not a flat-color PNG.
img.Image detailedImage(int width, int height) {
  final result = img.Image(width: width, height: height);
  var seed = 1234567;
  for (final pixel in result) {
    seed = (seed * 1664525 + 1013904223) & 0xffffffff;
    final grain = (seed >> 24) % 48;
    pixel.setRgb(
      30 + pixel.x * 150 ~/ width + grain,
      40 + pixel.y * 140 ~/ height + grain,
      70 + grain,
    );
  }
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'unresized server artwork is locally resized and JPEG compressed',
    (tester) async {
      await tester.runAsync(() async {
        final original = img.encodePng(detailedImage(1440, 2160));
        final compressed = await compressPoster(original, RequestScope());
        expect(compressed.width, 720);
        expect(compressed.height, 1080);
        final decoded = img.decodeJpg(compressed.bytes)!;
        expect(decoded.width, 720);
        expect(decoded.height, 1080);
        expect(compressed.bytes.length, lessThan(original.length ~/ 3));
        expect(decoded.exif.isEmpty, true);
      });
    },
  );

  testWidgets(
    'small, landscape, transparent and extreme-aspect sources stay bounded',
    (tester) async {
      await tester.runAsync(() async {
        for (final (w, h, expectedW, expectedH) in [
          (120, 180, 120, 180),
          (1440, 720, 720, 360),
          (100, 10000, 21, 2160),
        ]) {
          final original = img.Image(width: w, height: h, numChannels: 4);
          final compressed = await compressPoster(
            img.encodePng(original),
            RequestScope(),
          );
          expect((compressed.width, compressed.height), (expectedW, expectedH));
          final decoded = img.decodeJpg(compressed.bytes)!;
          final pixel = decoded.getPixel(0, 0);
          expect(pixel.r, closeTo(36, 3));
          expect(pixel.g, closeTo(51, 3));
          expect(pixel.b, closeTo(66, 3));
        }
        await expectLater(
          compressPoster(Uint8List.fromList([0, 1, 2]), RequestScope()),
          throwsA(anything),
        );
        final rotated = img.Image(width: 1440, height: 2160);
        rotated.exif.imageIfd.orientation = 6;
        final oriented = await compressPoster(
          img.encodeJpg(rotated),
          RequestScope(),
        );
        expect(oriented.width, lessThanOrEqualTo(720));
        expect(oriented.height, lessThanOrEqualTo(2160));
        final cancelled = RequestScope()..cancel();
        await expectLater(
          compressPoster(Uint8List(0), cancelled),
          throwsA(isA<Cancelled>()),
        );
      });
    },
  );

  test(
    'streamed JPEG preserves dimensions and pixels across strips and restart wrap',
    () async {
      final root = await Directory.systemTemp.createTemp('poster-jpeg-test-');
      try {
        const width = 37, height = 1001; // Non-MCU width and partial final row.
        final original = detailedImage(width, height);
        final file = File('${root.path}/test.jpg');
        final writer = await PosterImageWriter.open(
          file.path,
          width,
          height,
          format: PosterExportFormat.jpeg,
        );
        final rgba = original.getBytes(order: img.ChannelOrder.rgba);
        for (var row = 0; row < height; row += 64) {
          final end = row + 64 < height ? row + 64 : height;
          await writer.add(
            Uint8List.sublistView(rgba, row * width * 4, end * width * 4),
          );
        }
        await writer.finish();
        final bytes = await file.readAsBytes();
        final decoded = img.decodeJpg(bytes)!;
        expect((decoded.width, decoded.height), (width, height));
        for (final y in [0, 7, 8, 63, 64, 511, 999, 1000]) {
          final expected = original.getPixel(20, y),
              actual = decoded.getPixel(20, y);
          expect(actual.r, closeTo(expected.r, 18));
          expect(actual.g, closeTo(expected.g, 18));
          expect(actual.b, closeTo(expected.b, 18));
        }
        // Check a second, independent decoder (Flutter's native codec).
        final codec = await ui.instantiateImageCodec(bytes);
        final image = (await codec.getNextFrame()).image;
        expect((image.width, image.height), (width, height));
        final nativePixels = (await image.toByteData())!.buffer.asUint8List();
        for (final y in [0, 7, 8, 63, 64, 511, 999, 1000]) {
          final expected = original.getPixel(20, y);
          final offset = (y * width + 20) * 4;
          expect(nativePixels[offset], closeTo(expected.r, 18));
          expect(nativePixels[offset + 1], closeTo(expected.g, 18));
          expect(nativePixels[offset + 2], closeTo(expected.b, 18));
        }
        image.dispose();
        codec.dispose();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'JPEG reduces detailed image size; PNG preserves very tall dimensions',
    () async {
      final root = await Directory.systemTemp.createTemp('poster-format-test-');
      try {
        final rgba = detailedImage(
          216,
          800,
        ).getBytes(order: img.ChannelOrder.rgba);
        for (final format in PosterExportFormat.values) {
          final writer = await PosterImageWriter.open(
            '${root.path}/${format.extension}',
            216,
            800,
            format: format,
          );
          await writer.add(rgba);
          await writer.finish();
        }
        expect(
          await File('${root.path}/jpg').length(),
          lessThan((await File('${root.path}/png').length()) ~/ 2),
        );
        expect(
          PosterExportFormat.jpeg.forHeight(65535),
          PosterExportFormat.jpeg,
        );
        expect(
          PosterExportFormat.jpeg.forHeight(65536),
          PosterExportFormat.png,
        );
        final file = File('${root.path}/tall.png');
        final writer = await PosterImageWriter.open(
          file.path,
          1,
          65536,
          format: PosterExportFormat.jpeg.forHeight(65536),
        );
        await writer.add(Uint8List(65536 * 4));
        await writer.finish();
        final info = img.PngDecoder().startDecode(await file.readAsBytes())!;
        expect((info.width, info.height), (1, 65536));
      } finally {
        await root.delete(recursive: true);
      }
    },
  );
}
