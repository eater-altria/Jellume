import 'dart:convert';

import 'api.dart';
import 'http_transport.dart' show readHttpBytes;
import 'models.dart';

import 'tvos_media_compatibility.dart';
export 'tvos_media_compatibility.dart'
    show TvPlaybackStage, tvAudioLanguage, tvSupportsNativeAudio;

class TvPlaybackPlan {
  final Json source;
  final String playSessionId;
  final Uri uri;
  final int? audioIndex;
  final TvPlaybackStage stage;
  final String diagnostic;
  final String playMethod;

  const TvPlaybackPlan._(
    this.source,
    this.playSessionId,
    this.uri,
    this.audioIndex,
    this.stage,
    this.diagnostic,
    this.playMethod,
  );

  bool get requiresEncodingCleanup => stage != TvPlaybackStage.direct;
  TvPlaybackStage? get nextStage => switch (stage) {
    TvPlaybackStage.direct => TvPlaybackStage.remux,
    TvPlaybackStage.remux => TvPlaybackStage.transcode,
    TvPlaybackStage.transcode => null,
  };
}

TvPlaybackStage _later(TvPlaybackStage a, TvPlaybackStage b) =>
    a.index > b.index ? a : b;

Future<TvPlaybackPlan> negotiateTvPlayback({
  required MediaApi api,
  required String itemId,
  required RequestScope scope,
  String? sourceId,
  int? maxBitrate,
  TvPlaybackStage minimumStage = TvPlaybackStage.direct,
  int? preferredAudioIndex,
  String? preferredAudioLanguage,
  int? subtitleIndex,
  Json? knownSource,
  Json? capabilities,
  void Function(String message)? onDiagnostic,
}) async {
  final caps = TvDecoderCapabilities(capabilities);
  TvMediaCompatibility inspect(Json raw) => TvMediaCompatibility(
    raw,
    caps,
    preferredAudioIndex,
    preferredAudioLanguage,
  );
  var media =
      knownSource == null || (sourceId != null && knownSource['Id'] != sourceId)
      ? null
      : inspect(knownSource);
  // List responses can identify a media version without probing its streams.
  // Discover the authoritative streams before choosing a delivery method.
  if (media != null && media.videoCodec.isEmpty) media = null;
  var id = sourceId ?? string(knownSource?['Id']);
  final limit = maxBitrate ?? 1000000000;
  // An explicit quality limit follows the app's existing quality selection.
  final minimum = maxBitrate != null ? TvPlaybackStage.transcode : minimumStage;
  var stage = media == null
      ? TvPlaybackStage.direct
      : _later(minimum, media.minimumStage);
  while (true) {
    scope.check();
    final options = <String, dynamic>{
      'UserId': api.server.userId,
      'MaxStreamingBitrate': limit,
      'IsPlayback': true,
      if (id.isNotEmpty) 'MediaSourceId': id,
      'EnableDirectPlay': stage == TvPlaybackStage.direct,
      'EnableDirectStream': stage != TvPlaybackStage.transcode,
      'EnableTranscoding': true,
      'AllowVideoStreamCopy': stage != TvPlaybackStage.transcode,
      'AllowAudioStreamCopy': media?.convertsAudio != true,
      if (id.isNotEmpty) 'AudioStreamIndex': ?media?.audioIndex,
      // The session restores external SRT/VTT by server index. In particular
      // an unrelated default PGS track must not trigger video burn-in.
      'SubtitleStreamIndex': media?.externalSubtitleIndex(subtitleIndex) ?? -1,
    };
    final result = object(
      await api.post(
        '/Items/${Uri.encodeComponent(itemId)}/PlaybackInfo',
        body: {
          ...options,
          'DeviceProfile': tvDeviceProfile(caps, stage, limit, media),
        },
        params: api.server.protocol == 'emby' ? options : const {},
        scope: scope,
      ),
    );
    scope.check();
    final source = objects(result['MediaSources'])
        .where((s) => id.isEmpty || s['Id'] == id)
        .firstOrNull;
    if (source == null || string(source['Id']).isEmpty) {
      throw const FormatException('服务器没有返回可用的媒体版本');
    }
    id = string(source['Id']);
    final actual = inspect(source);
    final sessionId = string(result['PlaySessionId']);
    final summary = actual.description;
    onDiagnostic?.call(
      'PlaybackInfo stage=${stage.name} direct=${source['SupportsDirectPlay'] == true} directStream=${source['SupportsDirectStream'] == true} transcode=${source['SupportsTranscoding'] == true} $summary',
    );
    if (stage == TvPlaybackStage.direct &&
        minimum == TvPlaybackStage.direct &&
        source['SupportsDirectPlay'] == true &&
        actual.minimumStage == TvPlaybackStage.direct) {
      final direct = string(source['DirectStreamUrl']);
      final uri = direct.isEmpty
          ? api.url('/Videos/${Uri.encodeComponent(itemId)}/stream', {
              'Static': true,
              'MediaSourceId': id,
              'PlaySessionId': sessionId,
              'DeviceId': api.server.deviceId,
              'api_key': api.server.token,
            })
          : api.resolveMedia(
              direct,
              authenticate: source['AddApiKeyToDirectStreamUrl'] != false,
            );
      return TvPlaybackPlan._(
        source,
        sessionId,
        uri,
        actual.audioIndex,
        stage,
        'direct $summary',
        'DirectPlay',
      );
    }

    if (stage != TvPlaybackStage.direct &&
        stage.index >= actual.minimumStage.index) {
      final plan = _serverPlan(api, actual, sessionId, stage);
      if (plan != null) {
        final base = actual.baseLayerRange;
        if (stage != TvPlaybackStage.remux || base == null) return plan;
        final verified = await _checkBaseLayerRemux(
          api,
          plan,
          scope,
          onDiagnostic,
          base == 'HLG' ? 'HLG' : 'PQ',
        );
        if (verified != null) return verified;
      } else {
        onDiagnostic?.call(
          '${stage.name} rejected: incompatible server delivery parameters',
        );
      }
    }
    media = actual;
    if (stage == TvPlaybackStage.transcode) {
      throw const FormatException('服务器无法提供兼容的 Apple TV 播放流，请检查播放权限和 HLS 封装');
    }
    stage = _later(
      TvPlaybackStage.values[stage.index + 1],
      _later(minimum, actual.minimumStage),
    );
  }
}

TvPlaybackPlan? _serverPlan(
  MediaApi api,
  TvMediaCompatibility media,
  String sessionId,
  TvPlaybackStage stage,
) {
  final source = media.raw;
  if (source['SupportsTranscoding'] != true &&
      source['SupportsDirectStream'] != true) {
    return null;
  }
  var address = string(source['TranscodingUrl']);
  if (address.isEmpty && source['SupportsDirectStream'] == true) {
    address = string(source['DirectStreamUrl']);
  }
  if (address.isEmpty) return null;
  final uri = api.resolveMedia(
    address,
    authenticate:
        address != source['DirectStreamUrl'] ||
        source['AddApiKeyToDirectStreamUrl'] != false,
  );
  if (!uri.path.toLowerCase().endsWith('.m3u8')) return null;
  final query = {
    for (final kv in uri.queryParameters.entries)
      kv.key.toLowerCase(): kv.value.toLowerCase(),
  };
  final audio =
      int.tryParse(query['audiostreamindex'] ?? '') ??
      source['DefaultAudioStreamIndex'];
  if (media.audioIndex != null &&
      media.audioIndex != audio &&
      !(audio == null && media.audio.length == 1)) {
    return null;
  }
  // Jellyfin 10.11 emits SubtitleMethod=Encode even when there is no
  // subtitle stream selected. Only a nonnegative index requests burn-in.
  final burnIndex = int.tryParse(query['subtitlestreamindex'] ?? '') ?? -1;
  if (query['subtitlemethod'] == 'encode' && burnIndex >= 0) return null;

  final audioCodecs = query['audiocodec']?.split(',') ?? const <String>[];
  if (!media.acceptsOutputAudio(audioCodecs)) return null;
  final audioConversion =
      media.expectsAudioConversion(audioCodecs) ||
      media.chosenAudio != null && query['allowaudiostreamcopy'] == 'false';
  final codecs = (query['videocodec'] ?? '').split(',');
  final segment =
      query['segmentcontainer'] ??
      string(source['TranscodingContainer']).toLowerCase();
  final allowedCodecs = {'h264', if (media.caps.hevc) 'hevc'};
  if (stage == TvPlaybackStage.remux &&
      allowedCodecs.contains(media.videoCodec)) {
    allowedCodecs.add('copy');
  }
  if (!codecs.every(allowedCodecs.contains)) return null;
  final mpegTsAvc =
      segment == 'ts' && codecs.length == 1 && codecs.single == 'h264';
  if (segment != 'mp4' && segment != 'fmp4' && !mpegTsAvc) return null;

  final copyOff =
      query['allowvideostreamcopy'] == 'false' ||
      query['enableautostreamcopy'] == 'false';
  if (stage == TvPlaybackStage.remux) {
    if (copyOff ||
        !(codecs.contains(media.videoCodec) || codecs.contains('copy'))) {
      return null;
    }
    final reasons = (query['transcodereasons'] ?? '').split(',');
    final requiresVideoEncoding = reasons.any(
      (r) =>
          (r.startsWith('video') &&
              r != 'videocodectagnotsupported' &&
              !(r == 'videorangetypenotsupported' &&
                  media.baseLayerRange != null)) ||
          r == 'containerbitrateexceedslimit',
    );
    if (requiresVideoEncoding) return null;
    final base = media.baseLayerRange;
    if (base != null) {
      // Jellyfin EncodingJobInfo.GetRequestedRangeTypes gives the unqualified
      // VideoRangeType precedence over the codec-specific hevc-rangetype.
      final ranges = (query['videorangetype'] ?? query['hevc-rangetype'] ?? '')
          .split(',');
      if (!ranges.contains(base.toLowerCase()) ||
          ranges.any((r) => r.startsWith('dovi'))) {
        return null;
      }
    }
  } else if (!copyOff && codecs.contains(media.videoCodec)) {
    // A server that ignores the retry options may hand us the failed remux
    // again. Require an actual change before reopening the player.
    return null;
  }
  final method = stage == TvPlaybackStage.remux && !audioConversion
      ? 'DirectStream'
      : 'Transcode';
  return TvPlaybackPlan._(
    source,
    sessionId,
    uri,
    media.audioIndex,
    stage,
    '${stage.name} ${media.description} segment=$segment copyAllowed=${!copyOff} '
    'audioConversion=$audioConversion baseRequested=${stage == TvPlaybackStage.remux ? media.baseLayerRange ?? 'none' : 'none'}',
    method,
  );
}

// Probe Dolby Vision base-layer delivery. The requested stream options alone
// cannot establish what the server's installed ffmpeg actually produces.
Future<TvPlaybackPlan?> _checkBaseLayerRemux(
  MediaApi api,
  TvPlaybackPlan plan,
  RequestScope scope,
  void Function(String message)? onDiagnostic,
  String expectedRange,
) async {
  if (plan.playSessionId.isEmpty ||
      !api.base.isAbsolute ||
      plan.uri.origin != api.base.origin) {
    return null;
  }
  Future<List<String>> readPlaylist(Uri uri, int limit) async {
    final bytes = await readHttpBytes(
      api.client,
      uri,
      limit: limit,
      timeout: const Duration(seconds: 8),
      redirects: false,
      scope: scope,
      requireOk: true,
      sizeError: 'HLS 播放列表过长',
      addressError: 'HLS 播放列表地址无效',
    );
    final lines = const LineSplitter().convert(utf8.decode(bytes));
    if (lines.isEmpty || lines.first.trim() != '#EXTM3U') {
      throw const FormatException('HLS 播放列表格式无效');
    }
    return lines;
  }

  var opened = false;
  try {
    final master = await readPlaylist(plan.uri, 128 * 1024);
    final variants = [
      for (var i = 0; i < master.length; i++)
        if (master[i].startsWith('#EXT-X-STREAM-INF:')) i,
    ];
    for (final i in variants) {
      final attributes = _hlsAttributes(master[i]);
      final codecs = (attributes['CODECS'] ?? '').toLowerCase().split(',');
      if (attributes['VIDEO-RANGE'] != expectedRange ||
          !codecs.any((c) => c.trim().startsWith('hvc1.')) ||
          RegExp(
            r'(?:dvh1|dvhe)\.0?7\.',
            caseSensitive: false,
          ).hasMatch(master[i]) ||
          i + 1 >= master.length) {
        continue;
      }
      // Jellyfin can add an SDR fallback to a P7 master. A muxed HDR
      // variant is independently playable. An external rendition group
      // (e.g. alternate audio) needs the master to keep its associations.
      final fps = double.tryParse(attributes['FRAME-RATE'] ?? '');
      final validFps = fps != null && fps.isFinite && fps > 0;
      if (!validFps) onDiagnostic?.call('HDR master missing valid FRAME-RATE');
      final useVariant = variants.length > 1 || !validFps;
      if (useVariant &&
          ['AUDIO', 'VIDEO', 'SUBTITLES'].any(attributes.containsKey)) {
        continue;
      }
      final variant = _playlistChild(plan.uri, master[i + 1].trim());
      if (variant == null) continue;
      final playlist = await readPlaylist(variant, 8 * 1024 * 1024);
      final map = playlist
          .where((line) => line.startsWith('#EXT-X-MAP:'))
          .firstOrNull;
      if (map == null ||
          _playlistChild(variant, _hlsAttributes(map)['URI']) == null) {
        continue;
      }
      scope.check();
      opened = true;
      return TvPlaybackPlan._(
        plan.source,
        plan.playSessionId,
        useVariant ? variant : plan.uri,
        plan.audioIndex,
        plan.stage,
        '${plan.diagnostic} manifest=$expectedRange/hvc1 initMap=true',
        plan.playMethod,
      );
    }
    onDiagnostic?.call(
      'HDR master rejected: no usable $expectedRange HEVC rendition with fMP4 initialization map',
    );
    return null;
  } on Cancelled {
    rethrow;
  } on ApiException catch (e) {
    if (e.status == 401 || e.status == 403) rethrow;
    return null;
  } on FormatException {
    onDiagnostic?.call('HDR master rejected: invalid playlist or redirect');
    return null;
  } finally {
    // Fetching a media playlist can start a server encoding. Transfer its
    // ownership to the returned plan only after validation. Cancellation may
    // already have closed the request scope; cleanup must use a new request.
    if (!opened) {
      try {
        await api.request(
          'DELETE',
          '/Videos/ActiveEncodings',
          params: {
            'DeviceId': api.server.deviceId,
            'PlaySessionId': plan.playSessionId,
          },
        );
      } catch (_) {}
    }
  }
}

Uri? _playlistChild(Uri base, String? line) {
  if (line == null || line.isEmpty || line.startsWith('#')) return null;
  final child = base.resolve(line);
  return child.scheme == base.scheme &&
          child.host == base.host &&
          child.port == base.port &&
          child.userInfo.isEmpty &&
          !child.hasFragment
      ? child
      : null;
}

Map<String, String> _hlsAttributes(String line) {
  final attributes = line.substring(line.indexOf(':') + 1);
  final matches = RegExp(r'(?:^|,)([A-Z0-9-]+)=(?:"([^"]*)"|([^,]+))')
      .allMatches(attributes);
  return {for (final match in matches) match[1]!: match[2] ?? match[3]!};
}
