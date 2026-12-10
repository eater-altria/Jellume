import 'api.dart';
import 'playback_quality.dart';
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

  bool get requiresEncodingCleanup => stage == TvPlaybackStage.transcode;
  TvPlaybackStage? get nextStage =>
      stage == TvPlaybackStage.direct ? TvPlaybackStage.local : null;
}

Future<TvPlaybackPlan> negotiateTvPlayback({
  required MediaApi api,
  required String itemId,
  required RequestScope scope,
  String? sourceId,
  int? maxBitrate,
  TvPlaybackStage minimumStage = TvPlaybackStage.direct,
  int? preferredAudioIndex,
  String? preferredAudioLanguage,
  Json? knownSource,
  Json? capabilities,
}) async {
  final caps = TvDecoderCapabilities(capabilities);
  TvMediaCompatibility inspect(Json raw) => TvMediaCompatibility(
    raw,
    caps,
    preferredAudioIndex,
    preferredAudioLanguage,
  );
  final known = knownSource == null ? null : inspect(knownSource);
  final id = sourceId ?? string(knownSource?['Id']);
  final options = {
    ...playbackQualityOptions(maxBitrate),
    'UserId': api.server.userId,
    if (id.isNotEmpty) 'MediaSourceId': id,
    'AudioStreamIndex': ?(preferredAudioIndex ?? known?.audioIndex),
    'SubtitleStreamIndex': -1,
  };
  final profile = maxBitrate == null
      ? {
          'Name': 'Jellume Apple TV Original',
          'DirectPlayProfiles': originalPlayProfiles,
          'TranscodingProfiles': [],
        }
      : tvDeviceProfile(caps, maxBitrate, known);
  final result = object(
    await api.post(
      '/Items/${Uri.encodeComponent(itemId)}/PlaybackInfo',
      params: api.server.protocol == 'emby' ? options : const {},
      body: {...options, 'DeviceProfile': profile},
      scope: scope,
    ),
  );
  scope.check();
  final source = objects(result['MediaSources'])
      .where((s) => id.isEmpty || s['Id'] == id)
      .firstOrNull;
  if (source == null) throw const FormatException('服务器没有返回可用的媒体版本');
  final media = inspect(source);
  final sessionId = string(result['PlaySessionId']);
  if (maxBitrate == null) {
    final stage = minimumStage == TvPlaybackStage.local
        ? TvPlaybackStage.local
        : media.minimumStage;
    return TvPlaybackPlan._(
      source,
      sessionId,
      originalPlaybackUri(api, itemId, source, sessionId),
      media.audioIndex,
      stage,
      '${stage.name} ${media.description}',
      'DirectPlay',
    );
  }
  final address = string(source['TranscodingUrl']);
  if (source['SupportsTranscoding'] == true &&
      address.isNotEmpty &&
      sessionId.isNotEmpty) {
    final plan = _fixedBitratePlan(api.resolveMedia(address), media, sessionId);
    if (plan != null) return plan;
  }
  throw const FormatException('服务器无法提供所选码率，请检查转码权限');
}

TvPlaybackPlan? _fixedBitratePlan(
  Uri uri,
  TvMediaCompatibility media,
  String sessionId,
) {
  if (!uri.path.toLowerCase().endsWith('.m3u8')) return null;
  final source = media.raw;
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
  final codecs = (query['videocodec'] ?? '').split(',');
  final segment =
      query['segmentcontainer'] ??
      string(source['TranscodingContainer']).toLowerCase();
  final allowedCodecs = {'h264', if (media.caps.hevc) 'hevc'};
  if (!codecs.every(allowedCodecs.contains)) return null;
  final mpegTsAvc =
      segment == 'ts' && codecs.length == 1 && codecs.single == 'h264';
  if (segment != 'mp4' && segment != 'fmp4' && !mpegTsAvc) return null;

  final copyOff =
      query['allowvideostreamcopy'] == 'false' ||
      query['enableautostreamcopy'] == 'false';
  if (!copyOff && codecs.contains(media.videoCodec)) return null;
  return TvPlaybackPlan._(
    source,
    sessionId,
    uri,
    media.audioIndex,
    TvPlaybackStage.transcode,
    'fixed bitrate ${media.description}',
    'Transcode',
  );
}
