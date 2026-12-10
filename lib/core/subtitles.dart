/// Bitmap subtitle formats that libmpv renders natively when playing the
/// source container directly.
const embeddedBitmapSubtitleFormats = <String>[
  'pgssub',
  'pgs',
  'dvdsub',
  'dvbsub',
  'vobsub',
  'xsub',
];

const _bitmapSubtitleCodecs = <String>{
  'hdmv_pgs_subtitle',
  'pgssub',
  'pgs',
  'dvd_subtitle',
  'dvdsub',
  'vobsub',
  'dvb_subtitle',
  'dvbsub',
  'xsub',
  'dvb_teletext',
};

/// Returns true when [codec] is a bitmap/image subtitle format that produces no
/// mpv `sub-text` and must be rendered natively by mpv (`sub-visibility=yes`).
bool isBitmapSubtitleCodec(String? codec) {
  if (codec == null) return false;
  return _bitmapSubtitleCodecs.contains(codec.trim().toLowerCase());
}

/// DeviceProfile subtitle rules for mobile/Android TV libmpv playback.
///
/// Embedded bitmap subtitles are advertised only when direct play is allowed,
/// so the server avoids unnecessary burn-in transcoding while HLS transcode /
/// remux routes do not assume PGS/VobSub can be carried inside HLS segments.
List<Map<String, String>> mobileSubtitleProfiles({required bool directPlay}) =>
    [
      for (final format in const ['srt', 'ass', 'ssa', 'vtt'])
        {'Format': format, 'Method': 'External'},
      if (directPlay)
        for (final format in embeddedBitmapSubtitleFormats)
          {'Format': format, 'Method': 'Embed'},
    ];

bool matchesSubtitleLanguage(String label, String preference) {
  final text = label.toLowerCase();
  return switch (preference) {
    'zh-Hans' => RegExp(
      r'简|简体|简中|chs|hans|simplified|(?<![a-z])sc\b',
    ).hasMatch(text),
    'zh-Hant' => RegExp(
      r'繁|繁体|繁中|cht|hant|traditional|(?<![a-z])tc\b',
    ).hasMatch(text),
    _ => text.contains(preference.toLowerCase()),
  };
}

/// A server subtitle keeps its stream index separate from mpv's track IDs.
class ServerSubtitle {
  final int? index;
  final bool? isExternal;
  final String title, language;
  final Uri uri;
  const ServerSubtitle({
    required this.index,
    required this.isExternal,
    required this.title,
    required this.language,
    required this.uri,
  });
  String? get preference => index == null ? null : 'server:$index';
}

bool matchesExternalSubtitleRule(
  String videoPath,
  String subtitlePath,
  String rule,
) {
  if (rule == 'none') return false;
  if (videoPath.isEmpty || subtitlePath.isEmpty) return true;
  String normalize(String path) => path.replaceAll('\\', '/').toLowerCase();
  final video = normalize(videoPath), subtitle = normalize(subtitlePath);
  String folder(String path) => path.substring(0, path.lastIndexOf('/') + 1);
  if (folder(video) != folder(subtitle)) return false;
  if (rule == 'sameFolder') return true;
  String stem(String path) => path
      .substring(path.lastIndexOf('/') + 1)
      .replaceFirst(RegExp(r'\.[^.]+$'), '');
  final name = stem(video), subName = stem(subtitle);
  return subName == name || subName.startsWith('$name.');
}
