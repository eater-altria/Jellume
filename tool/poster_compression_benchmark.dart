// Run: flutter test tool/poster_compression_benchmark.dart
// Synthetic artwork only. Keeps both output formats in .tmp for inspection.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/library_poster_export.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/poster_compression.dart';
import 'package:jellume/ui/poster_renderer.dart';
import '../test/poster_compression_test.dart' show detailedImage;
import '../test/support/fixture_api.dart' show fixtureServer;

class _Api extends MediaApi {
  final Uint8List original;
  _Api(this.original) : super(fixtureServer);
  @override
  Future<Uint8List?> posterBytes(MediaItem item, RequestScope scope) async =>
      original;
}

void main() {
  testWidgets(
    '75 detailed synthetic posters: local compression and format size',
    (tester) async {
      await tester.runAsync(() async {
        final directory = Directory('.tmp/poster-compression-benchmark');
        await directory.create(recursive: true);
        final original = img.encodePng(detailedImage(1440, 2160));
        final compressed = await compressPoster(original, RequestScope());
        final report = <String, Object>{
          'source': {
            'width': 1440,
            'height': 2160,
            'pngBytes': original.length,
          },
          'compressedSource': {
            'width': compressed.width,
            'height': compressed.height,
            'jpegBytes': compressed.bytes.length,
          },
          'titles': 75,
        };
        for (final format in PosterExportFormat.values) {
          final watch = Stopwatch()..start();
          final result = await const PosterRenderer(AppStrings.source).export(
            api: _Api(original),
            title: '75 部合成影视 · 压缩验证',
            items: List.generate(
              75,
              (i) => MediaItem({
                'Id': '$i',
                'Name': 'Synthetic movie ${i + 1}',
                'ProductionYear': 2026,
              }),
            ),
            scope: RequestScope(),
            onProgress: (_, _) {},
            itemsPerFile: 75,
            format: format,
            temporaryDirectory: directory,
          );
          final file = result.files.single;
          report[format.extension] = {
            'width': file.width,
            'height': file.height,
            'bytes': file.bytes,
            'elapsedMs': watch.elapsedMilliseconds,
            'path': file.file.path,
          };
        }
        await File(
          '${directory.path}/result.json',
        ).writeAsString(const JsonEncoder.withIndent('  ').convert(report));
        expect(
          (report['jpg'] as Map)['bytes'],
          lessThan((report['png'] as Map)['bytes'] as int),
        );
        // Keep a compact evidence record in the test output too.
        // ignore: avoid_print
        print(jsonEncode(report));
      });
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
