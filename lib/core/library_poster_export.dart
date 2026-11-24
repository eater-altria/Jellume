import 'dart:io';
import 'api.dart';
import 'models.dart';

enum PosterExportFormat {
  jpeg,
  png;

  String get extension => this == jpeg ? 'jpg' : 'png';
  String get mimeType => this == jpeg ? 'image/jpeg' : 'image/png';
  // JPEG's frame header has a 16-bit height. Keep the requested dimensions
  // using PNG when necessary, rather than shrinking or splitting the image.
  PosterExportFormat forHeight(int height) =>
      this == jpeg && height > 65535 ? png : this;
}

/// Snapshot metadata before drawing. Raw offsets must not use deduplicated
/// counts. Unknown totals are exhausted with an empty page (servers may cap
/// the requested page size). A repeated page is an error, never silent success.
Future<List<MediaItem>> loadLibraryPosters(
  MediaApi api,
  MediaItem library,
  RequestScope scope, {
  void Function(int count)? onProgress,
}) async {
  final result = <MediaItem>[];
  final seen = <String>{};
  var offset = 0;
  while (true) {
    scope.check();
    final page = await api.query({
      'ParentId': library.id,
      'Recursive': true,
      'IncludeItemTypes': switch (library.collectionType) {
        'movies' => 'Movie',
        'tvshows' => 'Series',
        'musicvideos' => 'MusicVideo',
        'homevideos' => 'Video',
        _ => 'Movie,Series,MusicVideo,Video',
      },
      'GroupItemsIntoCollections': false,
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'Fields': 'PrimaryImageAspectRatio,ProductionYear',
      'StartIndex': offset,
      'Limit': 200,
    }, scope);
    scope.check();
    if (page.rawCount == 0) {
      if (page.total != null && offset < page.total!) {
        throw const FormatException('影视库在导出时发生变化，请重试');
      }
      break;
    }
    final incoming = page.items.where((item) => seen.add(item.id)).toList();
    if (incoming.isEmpty) {
      throw const FormatException('影视库分页没有继续前进，请重试');
    }
    result.addAll(incoming);
    offset += page.rawCount;
    onProgress?.call(result.length);
    if (page.total != null && offset >= page.total!) break;
  }
  return result;
}

class PosterExportResult {
  final Directory directory;
  final List<PosterExportFile> files;
  final int count, missing;
  const PosterExportResult(
    this.directory,
    this.files,
    this.count,
    this.missing,
  );

  Future<void> delete() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}

class PosterExportFile {
  final File file;
  final int width, height, first, last;
  final List<PosterExportPreview> previews;
  final PosterExportFormat format;
  final int bytes;
  const PosterExportFile(
    this.file,
    this.width,
    this.height,
    this.first,
    this.last, {
    this.previews = const [],
    this.format = PosterExportFormat.png,
    this.bytes = 0,
  });
}

class PosterExportPreview {
  final File file;
  final int width, height;
  const PosterExportPreview(this.file, this.width, this.height);
}
