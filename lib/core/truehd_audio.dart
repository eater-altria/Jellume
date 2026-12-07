import 'models.dart';
import 'tvos_media_compatibility.dart' show tvAudioLanguage;

/// mpv numbers embedded audio tracks from 1. PlaybackInfo uses container-wide
/// stream indices, which can include video, subtitles and attachments.
class TrueHdRecovery {
  final int serverIndex;
  final String videoCodec;
  final String? alternateTrack;

  const TrueHdRecovery(this.serverIndex, this.videoCodec, this.alternateTrack);

  static TrueHdRecovery? forTrack(
    Json source,
    String trackId, {
    required bool explicit,
  }) {
    final streams = objects(source['MediaStreams']);
    final audio = streams
        .where((s) => s['Type'] == 'Audio' && s['IsExternal'] != true)
        .toList();
    final ordinal = int.tryParse(trackId);
    final selected = ordinal != null && ordinal > 0
        ? audio.elementAtOrNull(ordinal - 1)
        : trackId == 'auto'
        ? audio.where((s) => s['IsDefault'] == true).firstOrNull ??
              audio.firstOrNull
        : null;
    if (selected == null ||
        string(selected['Codec']).toLowerCase() != 'truehd' ||
        selected['Index'] is! int) {
      return null;
    }

    final language = tvAudioLanguage(string(selected['Language']));
    final alternate = explicit || language.isEmpty
        ? -1
        : audio.indexWhere((s) {
            final title = '${s['Title'] ?? ''} ${s['DisplayTitle'] ?? ''}';
            return tvAudioLanguage(string(s['Language'])) == language &&
                const {
                  'ac3',
                  'eac3',
                  'aac',
                }.contains(string(s['Codec']).toLowerCase()) &&
                s['IsCommentary'] != true &&
                s['IsHearingImpaired'] != true &&
                !RegExp(
                  r'commentary|audio description|descriptive audio|评论|評論|解说|解説',
                  caseSensitive: false,
                ).hasMatch(title);
          });
    final video = streams
        .where((s) => s['Type'] == 'Video' && s['IsAttachedPic'] != true)
        .firstOrNull;
    return TrueHdRecovery(
      selected['Index'] as int,
      string(video?['Codec']).toLowerCase(),
      alternate < 0 ? null : '${alternate + 1}',
    );
  }

  // FFmpeg 6 can seek to EOF in fMP4 HLS when reopening at a nonzero
  // position. Use MPEG-TS for AVC/HEVC, both of which can be copied into it.
  String get segmentContainer =>
      const {'h264', 'hevc'}.contains(videoCodec) ? 'ts' : 'mp4';

  bool accepts(Uri uri) {
    if (!uri.path.toLowerCase().endsWith('.m3u8') || videoCodec.isEmpty) {
      return false;
    }
    final q = {
      for (final pair in uri.queryParameters.entries)
        pair.key.toLowerCase(): pair.value.toLowerCase(),
    };
    final video = q['videocodec'];
    final reasons = (q['transcodereasons'] ?? '')
        .split(',')
        .where((s) => s.isNotEmpty);
    return q['audiostreamindex'] == '$serverIndex' &&
        q['audiocodec'] == 'aac' &&
        (video == videoCodec || video == 'copy') &&
        q['allowvideostreamcopy'] != 'false' &&
        q['enableautostreamcopy'] != 'false' &&
        !(q['subtitlemethod'] == 'encode' &&
            (int.tryParse(q['subtitlestreamindex'] ?? '') ?? -1) >= 0) &&
        reasons.every(
          (s) =>
              s.startsWith('audio') ||
              s == 'containernotsupported' ||
              (s == 'directplayerror' && q['allowaudiostreamcopy'] == 'false'),
        );
  }
}
