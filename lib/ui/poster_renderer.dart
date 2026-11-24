import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import '../core/api.dart';
import '../core/library_poster_export.dart';
import '../core/models.dart';
import '../core/poster_image_writer.dart';
import 'poster_compression.dart';
import '../l10n/strings.dart';

/// A 3-column contact sheet at native export resolution, independent of screen
/// size and UI image preferences. Only one row and three covers are live.
class PosterRenderer {
  static const width = 2160, margin = 48, gap = 24;
  static const posterWidth = 672, posterHeight = 1008;
  static const rowHeight = 1160, headerHeight = 280, footerHeight = 96;
  static const defaultItemsPerFile = 18;
  static int heightForItems(int count) => count <= 0
      ? 0
      : headerHeight + ((count + 2) ~/ 3) * rowHeight + footerHeight;
  static const background = Color(0xff111820);
  final AppStrings strings;
  const PosterRenderer(this.strings);

  Future<PosterExportResult> export({
    required MediaApi api,
    required String title,
    required List<MediaItem> items,
    required RequestScope scope,
    required void Function(int completed, int missing) onProgress,
    int itemsPerFile = defaultItemsPerFile,
    PosterExportFormat format = PosterExportFormat.jpeg,
    Directory? temporaryDirectory,
  }) async {
    if (itemsPerFile < 1) {
      throw ArgumentError.value(itemsPerFile, 'itemsPerFile');
    }
    scope.check();
    final parent = temporaryDirectory ?? await getTemporaryDirectory();
    // A grace period lets native share recipients finish copying. Only our
    // uniquely named, expired export directories are eligible for cleanup.
    await for (final entry in parent.list(followLinks: false)) {
      if (entry is! Directory ||
          !entry.uri.pathSegments
              .where((part) => part.isNotEmpty)
              .last
              .startsWith('library-poster-')) {
        continue;
      }
      try {
        final shared = File('${entry.path}/.shared');
        final timestamp = await shared.exists()
            ? await shared.stat()
            : await entry.stat();
        if (DateTime.now().difference(timestamp.modified) >
            const Duration(days: 1)) {
          await entry.delete(recursive: true);
        }
      } on FileSystemException {
        /* OS cache eviction may race cleanup. */
      }
      scope.check();
    }
    final directory = await parent.createTemp('library-poster-');
    final files = <PosterExportFile>[];
    var missing = 0, completed = 0;
    PosterImageWriter? writer;
    try {
      for (var start = 0; start < items.length; start += itemsPerFile) {
        scope.check();
        final end = math.min(start + itemsPerFile, items.length);
        final height = heightForItems(end - start);
        final index = files.length + 1;
        final actualFormat = format.forHeight(height);
        final file = File(
          '${directory.path}/posters-${index.toString().padLeft(3, '0')}.${actualFormat.extension}',
        );
        final partial = '${file.path}.part';
        final previews = <PosterExportPreview>[];
        Future<Uint8List> strip(
          int stripHeight,
          void Function(Canvas) draw,
        ) async {
          final preview = File('${file.path}.preview-${previews.length}.png');
          final bytes = await _strip(stripHeight, draw, preview);
          previews.add(
            PosterExportPreview(preview, 720, (stripHeight / 3).ceil()),
          );
          return bytes;
        }

        writer = await PosterImageWriter.open(
          partial,
          width,
          height,
          format: actualFormat,
        );
        await writer.add(
          await strip(headerHeight, (canvas) {
            _text(
              canvas,
              'JELLUME  /  ${strings.text('影视珍藏')}',
              48,
              35,
              width: 2064,
              size: 26,
              color: const Color(0xffb1c8dc),
            );
            _text(canvas, title, 48, 80, width: 2064, size: 64, maxLines: 1);
            _text(
              canvas,
              strings.text('共 {0} 部 · 第 {1}–{2} 部', [
                items.length,
                start + 1,
                end,
              ]),
              48,
              180,
              width: 2064,
              size: 30,
              color: const Color(0xffb1c8dc),
            );
          }),
        );
        for (var row = start; row < end; row += 3) {
          scope.check();
          final covers = <ui.Image?>[];
          final rowItems = items.sublist(row, math.min(row + 3, end));
          try {
            for (final item in rowItems) {
              ui.Image? cover;
              try {
                final bytes = await api.posterBytes(item, scope);
                scope.check();
                if (bytes != null) cover = await _decode(bytes, scope);
              } on ApiException catch (error) {
                // Expired credentials must not look like a successful export.
                if (error.status == 401 || error.status == 403) rethrow;
              } catch (_) {
                scope.check();
              }
              covers.add(cover);
              scope.check();
              if (cover == null) missing++;
              completed++;
              onProgress(completed, missing);
            }
            final rgba = await strip(rowHeight, (canvas) {
              for (var column = 0; column < rowItems.length; column++) {
                final item = rowItems[column], cover = covers[column];
                final x = (margin + column * (posterWidth + gap)).toDouble();
                final rect = Rect.fromLTWH(
                  x,
                  0,
                  posterWidth.toDouble(),
                  posterHeight.toDouble(),
                );
                canvas.save();
                canvas.clipRRect(
                  RRect.fromRectAndRadius(rect, const Radius.circular(18)),
                );
                canvas.drawRect(rect, Paint()..color = const Color(0xff243342));
                if (cover != null) {
                  paintImage(
                    canvas: canvas,
                    rect: rect,
                    image: cover,
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.high,
                  );
                } else {
                  _text(
                    canvas,
                    strings.text('暂无海报'),
                    x + 40,
                    450,
                    width: posterWidth - 80,
                    size: 40,
                    color: const Color(0xffb1c8dc),
                  );
                }
                canvas.restore();
                _text(
                  canvas,
                  item.localizedName(strings),
                  x,
                  posterHeight + 16,
                  width: posterWidth.toDouble(),
                  size: 34,
                  maxLines: 2,
                );
                _text(
                  canvas,
                  '${row + column + 1}'.padLeft(3, '0') +
                      (item.year > 0 ? '  /  ${item.year}' : ''),
                  x,
                  posterHeight + 103,
                  width: posterWidth.toDouble(),
                  size: 24,
                  color: const Color(0xffb1c8dc),
                );
              }
            });
            scope.check();
            await writer.add(rgba);
          } finally {
            for (final cover in covers) {
              cover?.dispose();
            }
          }
        }
        await writer.add(
          await strip(footerHeight, (canvas) {
            _text(
              canvas,
              'JELLUME  ·  ${index.toString().padLeft(2, '0')} / ${(items.length / itemsPerFile).ceil().toString().padLeft(2, '0')}',
              48,
              30,
              width: 2064,
              size: 26,
              color: const Color(0xffb1c8dc),
            );
          }),
        );
        scope.check();
        await writer.finish();
        writer = null;
        await File(partial).rename(file.path);
        files.add(
          PosterExportFile(
            file,
            width,
            height,
            start + 1,
            end,
            previews: previews,
            format: actualFormat,
            bytes: await file.length(),
          ),
        );
      }
      scope.check();
      return PosterExportResult(directory, files, items.length, missing);
    } catch (_) {
      writer?.dispose();
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<ui.Image> _decode(Uint8List bytes, RequestScope scope) async {
    final compressed = await compressPoster(bytes, scope);
    final codec = await ui.instantiateImageCodec(compressed.bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  Future<Uint8List> _strip(
    int height,
    void Function(Canvas) draw,
    File preview,
  ) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(background, BlendMode.src);
    draw(canvas);
    final picture = recorder.endRecording();
    ui.Image? image;
    ui.Image? thumbnail;
    ui.Picture? thumbnailPicture;
    try {
      image = await picture.toImage(width, height);
      final thumbnailRecorder = ui.PictureRecorder();
      final thumbnailCanvas = Canvas(thumbnailRecorder)..scale(1 / 3);
      thumbnailCanvas.drawPicture(picture);
      thumbnailPicture = thumbnailRecorder.endRecording();
      thumbnail = await thumbnailPicture.toImage(720, (height / 3).ceil());
      final thumbnailBytes = await thumbnail.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (thumbnailBytes == null) throw const FormatException('长图生成失败');
      await preview.writeAsBytes(thumbnailBytes.buffer.asUint8List());
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bytes == null) throw const FormatException('长图生成失败');
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      image?.dispose();
      thumbnail?.dispose();
      thumbnailPicture?.dispose();
      picture.dispose();
    }
  }

  void _text(
    Canvas canvas,
    String text,
    double x,
    double y, {
    required double width,
    required double size,
    int maxLines = 1,
    Color color = const Color(0xfff4f7fa),
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: size, height: 1.15),
      ),
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: '…',
      locale: strings.locale,
    )..layout(maxWidth: width);
    painter.paint(canvas, Offset(x, y));
    painter.dispose();
  }
}
