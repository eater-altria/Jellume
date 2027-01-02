import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;
import 'package:media_kit/media_kit.dart';
import 'package:uuid/uuid.dart';

import '../core/api.dart';
import '../core/connect/artwork.dart';
import '../core/connect/connect.dart';
import '../core/connect/media_resolver.dart';
import '../core/connect/queue_membership.dart';
import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/subtitles.dart';
import 'playback_fields.dart';
import 'queue.dart';

String connectLabel(Object? value, [String fallback = '', String secret = '']) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > 512 ||
      (secret.isNotEmpty && value.contains(secret)) ||
      RegExp(
        r'[/\\=]|[\x00-\x1f]|%[0-9a-f]{2}|(?:token|password|api.key|authorization)\s*:',
        caseSensitive: false,
      ).hasMatch(value)) {
    return fallback;
  }
  return String.fromCharCodes(value.trim().runes.take(96));
}

Json connectQueueState(PlaybackQueue queue) => {
  'match': true,
  'currentId': queue.entryId(queue.currentEntry),
  'mode': queue.effectiveMode,
  'modes': PlaybackQueue.modes,
  ...connectQueuePage(queue, queue.initialOffset),
};

Future<Json> connectQueueMatch(
  ConnectBus bus,
  PlaybackQueue queue,
  ConnectCommand command, {
  String? currentSource,
}) async {
  command.check();
  if (command.browser || !connectAllows(command.permissions, 'queue.match')) {
    throw const ConnectFailure('forbidden');
  }
  final keys = connectQueueRequestKeys(command.payload);
  final revision = command.payload['revision'] as int;
  final server = queue.api.server;
  void check() {
    command.check();
    queue.checkRevision(revision);
    if (!sameConnectAccount(server, bus.app.active)) {
      throw const ConnectFailure('stale');
    }
  }

  check();
  final result = await queue.matchKeys(
    keys,
    scope: command.scope,
    currentSource: currentSource,
    resolveIdentity: (shared) async {
      final id = await resolveConnectServerId(bus.app, server, shared);
      if (!sameConnectAccount(server, bus.app.active)) {
        throw const ConnectFailure('stale');
      }
      if (id.trim().isEmpty) throw const ConnectFailure('sourceMissing');
      return id;
    },
  );
  check();
  return {
    'revision': revision,
    'entries': result.entries,
    if (result.ambiguous.isNotEmpty) 'ambiguous': result.ambiguous,
  };
}

Json connectQueuePage(PlaybackQueue queue, Object? offset) {
  final list = queue.entries;
  if (offset is! int || offset < 0 || offset >= list.length) {
    throw const ConnectFailure('invalid');
  }
  final secret = queue.api.server.token;
  final rows = list.skip(offset).take(PlaybackQueue.pageSize);
  final art = [
    for (final e in rows)
      if (ConnectLibraryArt.describe(queue.api, e) case final hint?)
        {'id': queue.entryId(e), ...hint},
  ];
  return {
    'revision': queue.revision,
    'offset': offset,
    'total': list.length,
    if (art.isNotEmpty) 'queueArt': art,
    'items': [
      for (final e in rows)
        {
          'id': queue.entryId(e),
          'title': connectLabel(e.name, '…', secret),
          'subtitle': connectLabel(
            [
              e.seriesName,
              e.episodeCode,
            ].where((v) => v.isNotEmpty).join(' · '),
            '',
            secret,
          ),
        },
    ],
  };
}

Json? connectLibraryArt(MediaApi api, MediaItem item) =>
    ConnectLibraryArt.describe(api, item);

bool connectSeekable(MediaItem item, Json? source, Duration duration) =>
    duration.inMilliseconds > 0 &&
    item.type != 'TvChannel' &&
    item.type != 'LiveTvChannel' &&
    source?['IsInfiniteStream'] != true &&
    source?['LiveStreamId'] == null &&
    source?['CanSeek'] != false &&
    item.data['IsLive'] != true;

final class ConnectTracks {
  final _ids = <Object, String>{};
  final actions = <String, Future<void> Function()>{};
  final audio = <Json>[], subtitles = <Json>[];
  String? audioId, subtitleId;

  void refresh({
    required Iterable<AudioTrack> audioTracks,
    required String selectedAudio,
    required Iterable<SubtitleTrack> nativeTracks,
    required String? selectedNative,
    required Iterable<ServerSubtitle> serverTracks,
    required int? selectedIndex,
    required Future<void> Function(AudioTrack) onAudio,
    required Future<void> Function(SubtitleTrack) onSubtitle,
    required Future<void> Function(ServerSubtitle) onServer,
    required String secret,
    required Json? source,
  }) {
    final active = <Object>{};
    String id(Object key) {
      active.add(key);
      return _ids.putIfAbsent(key, () => const Uuid().v4());
    }

    audio.clear();
    subtitles.clear();
    actions.clear();
    audioId = null;
    subtitleId = null;
    String label(Object? raw, [String fallback = '']) =>
        connectLabel(raw, fallback, secret);
    for (final t in audioTracks.take(96)) {
      final key = id(('a', t.id));
      final lang = label(t.language);
      final stream = t.id.startsWith('server:')
          ? objects(source?['MediaStreams'])
                .where(
                  (e) => e['Type'] == 'Audio' && 'server:${e['Index']}' == t.id,
                )
                .firstOrNull
          : null;
      audio.add({
        'id': key,
        'label': label(t.title, switch (t.id) {
          'auto' => '自动',
          'no' => '关闭',
          _ => lang.isEmpty ? '#${audio.length + 1}' : lang,
        }),
        'language': lang,
        'codec': label(t.codec ?? stream?['Codec']),
        'channels': label(
          (t.channels ??
                  t.channelscount ??
                  t.audiochannels ??
                  stream?['Channels'])
              ?.toString(),
        ),
      });
      actions[key] = () => onAudio(t);
      if (t.id == selectedAudio) audioId = key;
    }
    void subtitle(
      String key,
      String? title,
      String? language,
      bool selected,
      Future<void> Function() action,
    ) {
      final lang = label(language);
      subtitles.add({
        'id': key,
        'label': label(title, lang.isEmpty ? '#${subtitles.length + 1}' : lang),
        'language': lang,
      });
      actions[key] = action;
      if (selected) subtitleId = key;
    }

    for (final t in nativeTracks.take(128)) {
      final key = t.id == 'no' ? 'off' : id(('s', t.id));
      subtitle(
        key,
        switch (t.id) {
          'no' => '关闭',
          'auto' => '自动',
          _ => t.title,
        },
        t.language,
        selectedNative == t.id && selectedIndex == null,
        () => onSubtitle(t),
      );
    }
    for (final t in serverTracks.take(128)) {
      subtitle(
        id(('server', t.index, t.uri)),
        t.title,
        t.language,
        t.index != null && selectedIndex == t.index,
        () => onServer(t),
      );
    }
    _ids.removeWhere((key, _) => !active.contains(key));
  }

  Future<void> select(Object? key, {required bool isAudio}) {
    if (!(isAudio ? audio : subtitles).any((entry) => entry['id'] == key)) {
      throw const ConnectFailure('stale');
    }
    return actions[key]!();
  }
}

Json connectTechnical(
  String id,
  Json? media,
  String audioId,
  PlayerState state,
  Map<String, Object> metrics,
  int speed,
  String backend,
  String route,
  String? compatibility,
) {
  final source = playbackSourceFields(media, audioId);
  final decoded = playbackStateFields(state);
  Json project(Map<String, Object> values, Map<String, String> fields) => {
    for (final e in fields.entries)
      if (values[e.key] case final v?) e.value: '$v',
  };
  return {
    'playbackId': id,
    'source': project(
      {...source.tags, ...source.fields},
      const {
        'resolution': '分辨率',
        'video': '视频编码',
        'audio': '音频编码',
        'range': '动态范围',
        'dv_profile': 'Dolby Vision Profile',
        'average_fps': '帧率',
        'video_mbps': '视频码率 (Mbps)',
        'audio_kbps': '音频码率 (kbps)',
        'audio_channels': '声道',
        'container': '容器',
      },
    ),
    'decoder': {
      '播放器': backend,
      '播放链路': route,
      '兼容性处理': ?compatibility,
      if (decoded['decoded_width'] != null && decoded['decoded_height'] != null)
        '分辨率': '${decoded['decoded_width']}×${decoded['decoded_height']}',
      ...project(decoded, const {
        'video_codec': '视频编码',
        'audio_codec': '音频编码',
        'track_fps': '帧率',
        'pcm_channels': '声道',
        'pixel_format': '像素格式',
        'transfer': '传输函数',
      }),
      ...project(metrics, const {
        'hwdec-current': '硬件解码',
        'decoder_drops': '解码丢帧',
      }),
    },
    'output': project(metrics, const {
      'current-vo': '视频输出',
      'current-ao': '音频输出',
      'output_drops': '输出丢帧',
    }),
    'network': {
      if (speed > 0) '读取速度 (KiB/s)': '${speed ~/ 1024}',
      ...project(decoded, const {'ahead_ms': '缓冲 (ms)'}),
    },
  };
}

// Reject oversized dimensions before decoding. A new pixel buffer strips EXIF,
// comments and ICC metadata before any bytes leave the television.
String? connectThumbnail(Uint8List bytes) {
  if (bytes.length > 512 * 1024) return null;
  if (bytes.length < 12) return null;
  final img.Decoder decoder = switch (bytes.first) {
    0x89 => img.PngDecoder(),
    0x52 => img.WebPDecoder(),
    _ => img.JpegDecoder(),
  };
  final info = decoder.startDecode(bytes);
  if (info == null ||
      info.width > 1024 ||
      info.height > 1024 ||
      info.width <= 0 ||
      info.height <= 0) {
    return null;
  }
  final frame = decoder.decodeFrame(0);
  if (frame == null) return null;
  final resized = img.copyResize(
    frame,
    width: frame.width.clamp(1, 320),
    height: frame.height.clamp(1, 480),
    maintainAspect: true,
  );
  final clean = img.Image(width: resized.width, height: resized.height);
  img.compositeImage(clean, resized);
  final data = img.encodeJpg(clean, quality: 76);
  return data.length <= 96 * 1024 ? base64Encode(data) : null;
}

Future<String?> connectArtwork(
  MediaApi api,
  MediaItem item,
  RequestScope scope, {
  bool thumbnail = false,
}) async {
  final width = thumbnail ? 160 : 320;
  final url =
      api.artwork(item, 'Backdrop', width) ??
      api.artwork(item, 'Thumb', width) ??
      api.artwork(item, 'Primary', width);
  if (url == null) return null;
  final uri = Uri.parse(url);
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  final data = await readHttpBytes(
    api.client,
    uri,
    approvedServer: api.approvedHttpServer,
    scope: scope,
    headers: api.resourceHeaders(uri),
    limit: 512 * 1024,
    sizeError: '海报下载失败',
    addressError: '海报下载失败',
    requireOk: true,
    timeout: const Duration(seconds: 6),
  );
  scope.check();
  return compute(connectThumbnail, data);
}

/// All controllers share one bounded command stream. Re-check cancellation
/// after waiting for a preceding seek or track change.
final class ConnectPlayerCommands {
  Future<void> _tail = Future.value();
  int _pending = 0;
  Future<Json> run(ConnectCommand command, Future<Json> Function() apply) {
    if (_pending >= connectPendingLimit) {
      return Future.error(const ConnectFailure('busy'));
    }
    _pending++;
    final result = _tail
        .then((_) {
          command.check();
          return apply();
        })
        .whenComplete(() => _pending--);
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

/// Queue image downloads never wait behind playback commands. Cache only
/// sanitized thumbnails and discard all work when the player is detached.
final class ConnectQueueImages {
  final _cache = <String, Json>{};
  final _pending = <String, Future<Json>>{};
  final _active = <RequestScope>{};

  void clear() {
    for (final scope in _active) {
      scope.cancel();
    }
    _active.clear();
    _pending.clear();
    _cache.clear();
  }

  Future<Json> read(
    PlaybackQueue queue,
    MediaItem item,
    RequestScope command,
  ) async {
    command.check();
    final id = queue.entryId(item);
    final cached = _cache.remove(id);
    if (cached != null) return _cache[id] = cached;
    if (!_pending.containsKey(id) && _active.length >= 3) {
      throw const ConnectFailure('busy');
    }
    final fetch = _pending[id] ??= _load(queue, item, id, command);
    final result = await fetch;
    command.check();
    return result;
  }

  Future<Json> _load(
    PlaybackQueue queue,
    MediaItem item,
    String id,
    RequestScope parent,
  ) async {
    final scope = RequestScope.linked([parent]);
    _active.add(scope);
    try {
      final data = await connectArtwork(
        queue.api,
        item,
        scope,
        thumbnail: true,
      );
      scope.check();
      if (_cache.length >= 24) _cache.remove(_cache.keys.first);
      return _cache[id] = data == null
          ? {}
          : {'data': data, 'mime': 'image/jpeg'};
    } catch (_) {
      scope.check();
      return {};
    } finally {
      if (_active.remove(scope)) _pending.remove(id);
      scope.cancel();
    }
  }
}
