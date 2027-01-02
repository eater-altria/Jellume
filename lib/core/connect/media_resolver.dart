import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../files/file_source.dart';
import '../models.dart';
import '../playback_quality.dart';
import '../state.dart';
import '../series_preferences.dart';
import 'connect.dart';
import 'media.dart';
import 'queue_membership.dart';

typedef ResolvedMedia = ({Server server, MediaItem item, String? sourceId});
typedef ChooseMedia = Future<int> Function(String title, List<String> options);

// A catalog source ID identifies a path, which can be reused by another cut.
// This local annotation survives item.withUserData, but is never a wire field.
const connectFileStamp = '_jellumeConnectFileStamp';

String _stamp(RemoteFile file) => sha256
    .convert(utf8.encode(jsonEncode([file.path, file.fingerprint])))
    .toString();

void checkConnectFile(Json source, RemoteFile file) {
  final expected = source[connectFileStamp];
  if (expected != null && expected != _stamp(file)) {
    throw const FileFailure(FileError.changed);
  }
}

bool sameConnectAccount(Server server, Server? active) =>
    active != null &&
    server.sameLogin(active) &&
    server.remoteServerId == active.remoteServerId &&
    server.isFileSource == active.isFileSource &&
    (!server.isFileSource ||
        server.fileSource!.sameLocation(active.fileSource!));

/// Older logins may not have persisted the upstream ID. Use the configured
/// API and its transport policy, never an address supplied by a controller.
Future<String> resolveConnectServerId(
  AppState app,
  Server server,
  RequestScope scope,
) async {
  scope.check();
  if (server.isFileSource || server.remoteServerId.isNotEmpty) {
    return server.remoteServerId;
  }
  final info = await app.api(server).get('/System/Info/Public', scope: scope);
  scope.check();
  return string(object(info)['Id']);
}

/// A detail refresh can omit versions even when PlaybackInfo lists them.
Future<MediaItem> completeConnectSources(
  AppState app,
  Server server,
  MediaItem item,
  RequestScope scope,
) async {
  scope.check();
  if (server.isFileSource || item.sources.isNotEmpty) return item;
  final api = app.api(server);
  // Ask for versions without starting a play session or opening a stream.
  final options = {
    ...playbackQualityOptions(null),
    'IsPlayback': false,
    'AutoOpenLiveStream': false,
    'UserId': server.userId,
  };
  final response = object(
    await api.post(
      '/Items/${Uri.encodeComponent(item.id)}/PlaybackInfo',
      scope: scope,
      params: server.protocol == 'emby' ? options : const {},
      body: {
        ...options,
        'DeviceProfile': {
          'Name': 'Jellume Connect',
          'DirectPlayProfiles': originalPlayProfiles,
          'TranscodingProfiles': [],
        },
      },
    ),
  );
  scope.check();
  return MediaItem({
    ...item.data,
    'MediaSources': objects(response['MediaSources']),
  });
}

Future<ConnectMediaReference> describeMedia(
  AppState app,
  Server server,
  MediaItem item,
  String? sourceId,
  RequestScope scope,
) async {
  scope.check();
  if (!sameConnectAccount(server, app.active)) {
    throw const ConnectFailure('stale');
  }
  final id = await resolveConnectServerId(app, server, scope);
  RemoteFile? snapshot;
  if (server.isFileSource) {
    final source = sourceId ?? item.sources.singleOrNull?['Id'];
    if (source is! String) throw const ConnectFailure('ambiguous');
    snapshot = await app.files.catalog.fileForSource(server.id, source);
    final selected = item.sources.where((s) => s['Id'] == source).singleOrNull;
    if (selected != null) checkConnectFile(selected, snapshot);
  }
  scope.check();
  if (!sameConnectAccount(server, app.active)) {
    throw const ConnectFailure('stale');
  }
  final series = SeriesPreferences.forItem(app.preferences, server, item);
  final audio = app.flag('rememberAudioTrack')
      ? series?.audio?.fields['language']
      : null;
  final remembered = app.flag('rememberSubtitle') ? series : null;
  final subtitle = remembered?.subtitlesOff == true
      ? 'off'
      : switch (remembered?.subtitle?.fields['script']) {
          'hans' => 'zh-Hans',
          'hant' => 'zh-Hant',
          _ => remembered?.subtitle?.fields['language'],
        };
  final audioLanguage = audio ?? app.text('preferredAudioLanguage');
  final subtitleLanguage = subtitle ?? app.text('preferredSubtitleLanguage');
  return ConnectMediaReference.create(
    server,
    item,
    sourceId,
    snapshot: snapshot,
    stableId: id,
    audio: const {'eng', 'chi', 'jpn'}.contains(audioLanguage)
        ? audioLanguage
        : null,
    subtitle:
        const {'eng', 'zh-Hans', 'zh-Hant', 'off'}.contains(subtitleLanguage)
        ? subtitleLanguage
        : null,
  );
}

/// Mapping decisions are per request. In particular, selecting one file
/// never grants a remote device access to the rest of its parent directory.
class ConnectMediaResolver {
  ConnectMediaResolver(this.app, this.choose, this.scope);
  final AppState app;
  final ChooseMedia choose;
  final RequestScope scope;

  Future<ResolvedMedia> resolve(
    ConnectMediaReference ref, {
    bool allowSwitch = true,
    void Function()? beforeSwitch,
  }) async {
    scope.check();
    final candidates = app.servers
        .where((s) => s.protocol == ref.kind && !s.needsHttpConsent)
        .toList();
    final exact = candidates
        .where(
          (s) =>
              (s.isFileSource || s.remoteServerId.isNotEmpty) && ref.matches(s),
        )
        .toList();
    final active = app.active;
    final matches = exact.isNotEmpty
        ? exact
        : ref.file
        ? candidates
        : candidates
              .where((s) => s.remoteServerId.isEmpty && ref.sameAccount(s))
              .toList();
    if (matches.isEmpty) {
      if (!ref.file &&
          candidates.any(
            (s) =>
                s.remoteServerId.isNotEmpty &&
                ConnectMediaReference.origin(s) == ref.data['origin'],
          )) {
        throw const ConnectFailure('wrongAccount');
      }
      throw const ConnectFailure('sourceMissing');
    }
    final options = allowSwitch
        ? matches
        : matches.where((s) => sameConnectAccount(s, active)).toList();
    if (options.isEmpty) throw const ConnectFailure('wrongAccount');
    final manual = exact.isEmpty;
    final server =
        !manual &&
            options.length == 1 &&
            sameConnectAccount(options.first, active)
        ? options.first
        : options[await choose('选择本机媒体源', [
            for (final s in options)
              '${s.name} · ${s.userName} · ${s.protocol}',
          ])];
    void check() {
      scope.check();
      if (!app.servers.contains(server) || !identical(active, app.active)) {
        throw const ConnectFailure('stale');
      }
    }

    check();
    if (!ref.file &&
        !ref.matches(
          server,
          stableId: await resolveConnectServerId(app, server, scope),
        )) {
      throw const ConnectFailure('sourceMissing');
    }
    check();
    final result = ref.file
        ? await _file(ref, server, manual)
        : await _library(ref, server);
    check();
    if (!sameConnectAccount(server, active)) {
      beforeSwitch?.call();
      await app.select(server);
      scope.check();
      if (!sameConnectAccount(server, app.active)) {
        throw const ConnectFailure('stale');
      }
    }
    return result;
  }

  Future<ResolvedMedia> _library(
    ConnectMediaReference ref,
    Server server,
  ) async {
    final api = app.api(server);
    var item = await api.item(ref.itemId, scope);
    scope.check();
    ref.verifyItem(item);
    item = await completeConnectSources(app, server, item, scope);
    final versions = ref.versions(item);
    if (versions.isEmpty) throw const ConnectFailure('notFound');
    if (versions.any((v) => string(v['Id']).trim().isEmpty) ||
        versions.map((v) => v['Id']).toSet().length != versions.length ||
        ref.version == null && versions.length != item.sources.length) {
      throw const ConnectFailure('ambiguous');
    }
    final version = versions.length < 2
        ? versions.single
        : versions[await choose('选择播放版本', [
            for (final (i, v) in versions.indexed)
              '${i + 1} · ${string(v['Name'])} · ${string(v['Container'])} ${v['Size'] ?? ''}',
          ])];
    return (server: server, item: item, sourceId: version['Id'] as String);
  }

  Future<ResolvedMedia> _file(
    ConnectMediaReference ref,
    Server server,
    bool manual,
  ) async {
    final provider = app.files.provider(server);
    final catalog = app.files.catalog;
    final indexed = manual
        ? null
        : await catalog.linkedVideos(server.id, ref.path);
    scope.check();
    RemoteFile? exact;
    if (indexed != null && ref.sameFile(indexed.file)) {
      try {
        final current = await provider.stat(indexed.file.path, scope);
        scope.check();
        if (current.fingerprint != indexed.file.fingerprint ||
            !ref.sameFile(current)) {
          throw const ConnectFailure('stale');
        }
        exact = current;
      } on FileFailure catch (e) {
        if (e.code != FileError.notFound) rethrow;
      }
    }
    final file = exact ?? await _pickFile(provider, ref);
    scope.check();
    final existing = await catalog.linkedVideos(server.id, file.path);
    scope.check();
    if (existing == null && exact != null ||
        existing != null && existing.file.fingerprint != file.fingerprint) {
      throw const ConnectFailure('stale');
    }
    final episode = ref.data['episode'];
    final season = ref.data['season'];
    final fromDirect = ref.data['direct'] == true;
    final toDirect =
        existing == null ||
        existing.items.singleOrNull?.data['FileDirect'] == true;
    final candidates =
        existing?.items.where((item) {
          if (toDirect || fromDirect) return true;
          if (episode == null && season == null) return !item.isEpisode;
          return item.isAvailableEpisode &&
              (episode == null || episode == item.episodeNumber) &&
              (season == null || season == item.seasonNumber);
        }).toList() ??
        <MediaItem>[];
    if (existing != null && candidates.isEmpty) {
      throw const ConnectFailure('notFound');
    }
    final confirm = fromDirect != toDirect || candidates.length > 1;
    final index = confirm
        ? await choose('确认本机播放条目', [
            if (candidates.isEmpty) file.name,
            for (final item in candidates)
              [
                item.seriesName,
                item.episodeCode,
                item.name,
              ].where((v) => v.isNotEmpty).join(' · '),
          ])
        : 0;
    scope.check();
    if (confirm) {
      final current = await provider.stat(file.path, scope);
      scope.check();
      if (!current.isVideo ||
          current.path != file.path ||
          current.fingerprint != file.fingerprint) {
        throw const ConnectFailure('stale');
      }
    }
    final item = existing == null
        ? await app.files.registerVideo(server, file, scope)
        : candidates[index];
    scope.check();
    if (existing == null && item.data['FileDirect'] != true) {
      throw const ConnectFailure('stale');
    }
    if (!toDirect) ref.verifyItem(item);
    final version = item.sources
        .where((s) => s['Path'] == file.path)
        .singleOrNull;
    if (version == null || version['Id'] is! String) {
      throw const ConnectFailure('notFound');
    }
    final checked = await catalog.linkedVideos(server.id, file.path);
    if (checked == null ||
        checked.file.fingerprint != file.fingerprint ||
        !checked.items.any((i) => i.id == item.id)) {
      throw const ConnectFailure('stale');
    }
    final pinned = MediaItem({
      ...item.data,
      'MediaSources': [
        for (final source in item.sources)
          if (identical(source, version))
            {...source, connectFileStamp: _stamp(file)}
          else
            source,
      ],
    }, latestWatchedEpisode: item.latestWatchedEpisode);
    rememberConnectQueueAlias(server, pinned, ref);
    return (server: server, item: pinned, sourceId: version['Id'] as String);
  }

  Future<RemoteFile> _pickFile(
    FileSystemProvider provider,
    ConnectMediaReference ref,
  ) async {
    var parent = '';
    while (true) {
      scope.check();
      final listing = await provider.listDirectory(parent, scope);
      scope.check();
      final choices = listing
          .where(
            (f) =>
                f.parent == parent &&
                (f.isDirectory ||
                    ConnectMediaReference.validVideo(f.path) &&
                        f.isVideo &&
                        (ref.data['size'] == null ||
                            f.size == ref.data['size'])),
          )
          .toList();
      final up = parent.isNotEmpty;
      if (!up && choices.isEmpty) throw const ConnectFailure('notFound');
      final index = await choose('选择本机对应文件', [
        if (up) '..',
        for (final f in choices) f.isDirectory ? '${f.name}/' : f.path,
      ]);
      scope.check();
      if (up && index == 0) {
        parent = RemotePath.parent(parent);
        continue;
      }
      final choice = choices[index - (up ? 1 : 0)];
      if (choice.isDirectory) {
        parent = choice.path;
        continue;
      }
      final verified = await provider.stat(choice.path, scope);
      scope.check();
      if (!verified.isVideo ||
          verified.path != choice.path ||
          verified.size != choice.size ||
          choice.etag != null && choice.etag != verified.etag ||
          choice.modified != null && choice.modified != verified.modified) {
        throw const ConnectFailure('stale');
      }
      return verified;
    }
  }
}
