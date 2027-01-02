import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:uuid/uuid.dart';

import '../core/connect/media_resolver.dart'
    show checkConnectFile, connectFileStamp;
import '../core/files/file_catalog.dart';
import '../core/files/file_library_api.dart';
import '../core/files/file_source.dart';
import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/subtitles.dart';
import 'file_range.dart';
import 'file_tracks.dart';

final class FilePlayback {
  FilePlayback._(this.source, this.range, this._subtitles);
  final Json source;
  final FileRangeSource range;
  final Map<Uri, RemoteFile> _subtitles;
  static const _text = {'srt', 'vtt', 'ass', 'ssa'};

  static Map<Uri, RemoteFile> _matchSidecars(
    (List<RemoteFile>, RemoteFile, String) input,
  ) {
    final (entries, file, rule) = input;
    final folder = file.parent;
    final candidates = entries
        .where((s) => s.isSubtitle && s.parent == folder)
        .toList();
    // VobSub needs both files. A standalone text .sub works in mpv.
    final paired = {
      for (final s in candidates)
        if (s.extension == 'idx')
          s.path.toLowerCase().replaceFirst(RegExp(r'\.idx$'), '.sub'),
    };
    final matches =
        candidates
            .where(
              (s) =>
                  s.extension != 'idx' &&
                  !paired.contains(s.path.toLowerCase()) &&
                  matchesExternalSubtitleRule(file.path, s.path, rule),
            )
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    return {
      for (final subtitle in matches)
        Uri(
          scheme: 'sidecar',
          path: sha256.convert(utf8.encode(subtitle.path)).toString(),
        ): subtitle,
    };
  }

  static Future<FilePlayback> resolve(
    FileLibraryApi api,
    Json selected,
    RequestScope work, {
    required String rule,
  }) async {
    work.check();
    final indexed = await api.catalog.fileForSource(
      api.server.id,
      string(selected['Id']),
    );
    work.check();
    checkConnectFile(selected, indexed);
    final file = await api.provider.resolvePlaybackSource(indexed.path, work);
    work.check();
    if (!file.isVideo || file.path != indexed.path) {
      throw const FileFailure(FileError.unsafePath);
    }
    checkConnectFile(selected, file);
    final range = FileRangeSource(api.provider, file);
    final media = <String, dynamic>{
      ...selected,
      'Path': file.path,
      'Container': file.extension,
      'Size': file.size,
      'SupportsDirectPlay': true,
      'SupportsTranscoding': false,
    }..remove(connectFileStamp);
    // Supplemental probes must never make the video depend on permission
    // to enumerate siblings or on a successful container parse.
    final optional = RequestScope.linked([work]);
    final timer = Timer(const Duration(seconds: 4), optional.cancel);
    final sidecars = <Uri, RemoteFile>{};
    try {
      final probes = Future.wait<void>([
        if (objects(media['MediaStreams']).isEmpty)
          probeFileTracks(api.provider, file, optional).then((streams) {
            optional.check();
            if (streams.isNotEmpty) media['MediaStreams'] = streams;
          }),
        if (rule != 'none')
          api.provider.listDirectory(file.parent, optional).then((
            entries,
          ) async {
            optional.check();
            final input = (entries, file, rule);
            final matches = entries.length > 512
                ? await compute(
                    _matchSidecars,
                    input,
                    debugLabel: 'Subtitle discovery',
                  )
                : _matchSidecars(input);
            optional.check();
            sidecars.addAll(matches);
          }),
      ]);
      await Future.any([probes, optional.whenCancelled]);
    } on Exception {
      work.check();
    } on RangeError {
      work.check();
    } finally {
      timer.cancel();
      optional.cancel();
    }
    work.check();
    return FilePlayback._(media, range, sidecars);
  }

  static String _language(String stem, String name) {
    if (!name.toLowerCase().startsWith('${stem.toLowerCase()}.')) return '';
    final suffix = name.substring(stem.length + 1).toLowerCase().split('.')
      ..removeLast();
    for (final part in suffix) {
      final tag = part.replaceAll('_', '-');
      if (const {
        'sdh',
        'cc',
        'forced',
        'default',
        'signs',
        'full',
        'commentary',
      }.contains(tag)) {
        continue;
      }
      if (matchesSubtitleLanguage(tag, 'zh-Hans') ||
          const {'zh-cn', 'zh-sg'}.contains(tag)) {
        return 'zh-Hans';
      }
      if (matchesSubtitleLanguage(tag, 'zh-Hant') ||
          const {'zh-hk', 'zh-tw', 'zh-mo'}.contains(tag)) {
        return 'zh-Hant';
      }
      if (const {'zh', 'chi', 'zho', '中文', 'chinese'}.contains(tag)) {
        return 'zh';
      }
      if (const {'eng', 'english', '英文'}.contains(tag)) return 'en';
      if (const {'jpn', 'japanese', '日文'}.contains(tag)) return 'ja';
      if (RegExp(r'^[a-z]{2,3}(?:-[a-z]{2,4})?$').hasMatch(tag)) return tag;
    }
    return '';
  }

  List<ServerSubtitle> tracks({required bool apple}) {
    final video = range.file.name;
    final stem = video.substring(0, video.lastIndexOf('.'));
    return [
      for (final entry in _subtitles.entries)
        if (!apple || _text.contains(entry.value.extension))
          ServerSubtitle(
            // Stable across directory reorder and insertions. Reserve low
            // indices for embedded tracks.
            index:
                0x40000000 |
                int.parse(entry.key.path.substring(0, 7), radix: 16),
            isExternal: true,
            title: entry.value.name,
            language: _language(stem, entry.value.name),
            uri: entry.key,
          ),
    ];
  }

  Future<Uint8List> readSubtitle(
    ServerSubtitle track,
    RequestScope work,
  ) async {
    final entry = _subtitles[track.uri];
    if (entry == null) throw const FileFailure(FileError.notFound);
    final provider = range.provider;
    final file = await provider.resolvePlaybackSource(entry.path, work);
    work.check();
    if (file.path != entry.path || !file.isSubtitle) {
      throw const FileFailure(FileError.unsafePath);
    }
    final size = file.size!;
    if (size > 16 * 1024 * 1024) throw const FormatException('字幕文件过大');
    return provider.readRange(file, 0, size, work);
  }
}

/// Serial, coalesced local checkpoints. A later session for this same item
/// supersedes callbacks from an older decoder still shutting down.
final class FileProgress {
  FileProgress(
    this.catalog,
    this.serverId,
    this.itemId, {
    required String sourceId,
  }) {
    _claim(_itemKey);
    bind(sourceId);
  }
  final FileCatalog catalog;
  final String serverId, itemId;
  late String _playbackId;
  bool _completed = false;
  String? _boundSource;
  late final _itemKey = (catalog, serverId, 'item:$itemId');
  static final _owners = <(FileCatalog, String, String), FileProgress>{};
  Timer? _timer;
  Future<void>? _writing;
  final _pending = <({Json patch, String sourceId, String playbackId})>[];

  void _claim((FileCatalog, String, String) key) {
    final previous = _owners[key];
    if (previous != null && previous != this) {
      previous.pause();
      previous._retired = true;
    }
    _owners[key] = this;
  }

  // The item ID can change during first match. A new playback of the same
  // physical file must supersede a session opened under the old ID too.
  void bind(String sourceId) {
    if (!current || sourceId == _boundSource) return;
    if (_boundSource != null) {
      _owners.remove((catalog, serverId, 'source:$_boundSource'));
    }
    _boundSource = sourceId;
    _playbackId = const Uuid().v4();
    _completed = false;
    _claim((catalog, serverId, 'source:$sourceId'));
  }

  bool _retired = false;
  bool get current => !_retired;

  void start(Json? Function() snapshot) {
    pause();
    if (!current) return;
    _timer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => save(snapshot()),
    );
  }

  void pause() => _timer?.cancel();

  void handoff() {
    pause();
    _pending.clear();
  }

  void replay() {
    if (!_completed) return;
    _completed = false;
    _playbackId = const Uuid().v4();
  }

  void save(Json? patch) {
    if (patch == null || !current) return;
    final sourceId = _boundSource!;
    if (patch['Played'] == true) _completed = true;
    // Capture the version before awaiting SQLite. Never coalesce completion
    // into a later checkpoint or move a pending write onto another file.
    if (_pending.isNotEmpty &&
        _pending.last.playbackId == _playbackId &&
        _pending.last.patch['Played'] == patch['Played']) {
      _pending.removeLast();
    }
    _pending.add((patch: patch, sourceId: sourceId, playbackId: _playbackId));
    _writing ??= _drain();
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty && current) {
      final next = _pending.removeAt(0);
      try {
        await catalog.patchUserData(
          serverId,
          itemId,
          next.patch,
          sourceId: next.sourceId,
          playbackId: next.playbackId,
        );
      } on Exception {
        // A removed library or unavailable disk must not block teardown.
      }
    }
    _writing = null;
  }

  Future<void> flush() async {
    pause();
    await _writing;
    _retired = true;
    _owners.removeWhere((_, owner) => owner == this);
  }
}
