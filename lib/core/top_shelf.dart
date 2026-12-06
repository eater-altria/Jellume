import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/strings.dart';
import 'api.dart';
import 'artwork_cache.dart';
import 'models.dart';
import 'state.dart';

typedef _ShelfEntry = ({String id, String title, String url});

String? homeHeroArtwork(MediaApi api, MediaItem item) =>
    api.artwork(item, 'Backdrop', 1920) ?? api.artwork(item);

/// Publishes the same artwork used by the active server's home carousel.
class TopShelfPublisher {
  static const channel = MethodChannel('app.altriayu.jellume/top_shelf');

  TopShelfPublisher(this.app) {
    app.addListener(_syncAccount);
    _syncAccount();
  }

  final AppState app;
  String? _account;
  List<_ShelfEntry>? _entries;
  Future<void> _nativeAccount = Future.value();
  int _generation = 0;
  bool _enabled = false, _initialized = false;

  void _syncAccount() {
    final active = app.active;
    final account = active == null ? null : app.api(active).artworkAccount;
    final enabled = app.flag('showPreviewImage');
    if (_initialized && account == _account && enabled == _enabled) return;
    _initialized = true;
    _account = account;
    _enabled = enabled;
    _entries = null;
    _generation++;
    _nativeAccount = _send('selectAccount', enabled ? account : null);
  }

  void publish(MediaApi api, List<MediaItem> heroes, AppStrings strings) {
    if (!_enabled || api.artworkAccount != _account) return;
    final entries = [
      for (final item in heroes)
        if (homeHeroArtwork(api, item) case final url?)
          (id: item.id, title: item.localizedDisplayTitle(strings), url: url),
    ].take(8).toList(growable: false);
    if (listEquals(entries, _entries)) return;
    _entries = entries;
    unawaited(_write(api, entries, ++_generation));
  }

  Future<void> _write(
    MediaApi api,
    List<_ShelfEntry> entries,
    int generation,
  ) async {
    await _nativeAccount;
    if (generation != _generation) return;
    final images = <Map<String, Object>>[];
    final cache = ArtworkCache.instance;
    final cacheGeneration = cache.generation;
    for (final entry in entries) {
      try {
        final image = await cache.load(
          entry.url,
          await cache.keyFor(entry.url, api.artworkAccount),
          generation: cacheGeneration,
          headers: api.resourceHeaders(Uri.parse(entry.url)),
        );
        if (generation != _generation) return;
        images.add({'id': entry.id, 'title': entry.title, 'image': image});
      } catch (_) {
        if (generation != _generation) return;
      }
    }
    if (images.isEmpty && entries.isNotEmpty) {
      // Keep a valid snapshot for this account while artwork is unavailable.
      _entries = null;
      return;
    }
    await _send('publish', {'account': api.artworkAccount, 'items': images});
  }

  Future<void> _send(String method, Object? arguments) async {
    try {
      await channel.invokeMethod<void>(method, arguments);
    } on PlatformException {
      _entries = null;
    } on MissingPluginException {
      // A widget test or a build without the native extension.
    }
  }

  void dispose() {
    _generation++;
    app.removeListener(_syncAccount);
  }
}
