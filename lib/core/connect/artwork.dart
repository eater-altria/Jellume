import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../api.dart';
import '../models.dart';

/// A TV may supply a cache hint for an authenticated native controller.
/// Neither URLs, image tags nor the TV's account credentials cross the wire.
/// The controller constructs its own request against its active local account.
abstract final class ConnectLibraryArt {
  static final _identities = Expando<String>();
  static final _id = RegExp(r'^[a-zA-Z0-9_-]{1,192}$');
  static const _roles = {'Backdrop', 'Thumb', 'Primary'};

  static String? _identity(Server server) {
    if (!const {'jellyfin', 'emby'}.contains(server.protocol) ||
        server.isFileSource ||
        server.needsHttpConsent ||
        server.userId.trim().isEmpty ||
        server.remoteServerId.trim().isEmpty ||
        server.token.isEmpty) {
      return null;
    }
    return _identities[server] ??= sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'connect.libraryArt.v1',
              server.protocol,
              server.remoteServerId,
              server.userId,
            ]),
          ),
        )
        .toString();
  }

  static bool _validItem(Server server, Object? item) =>
      item is String && _id.hasMatch(item) && !item.contains(server.token);

  static Json? describe(MediaApi api, MediaItem item) {
    final identity = _identity(api.server);
    if (identity == null) return null;
    // Use the same artwork selection as the existing cards, including
    // parent backdrops and episode stills. Do not forward raw image tags.
    final selected =
        MediaApi.artworkReference(item, 'Backdrop') ??
        MediaApi.artworkReference(item, 'Thumb');
    if (selected == null) return null;
    final id = selected.item, role = selected.role;
    if (!_validItem(api.server, id) || !_roles.contains(role)) return null;
    return {'identity': identity, 'item': id, 'role': role};
  }

  static String? resolve(MediaApi api, Object? hint, {required int width}) {
    if (hint is! Json || hint.length != 3) return null;
    final identity = _identity(api.server);
    if (identity == null || identity != hint['identity']) return null;
    final id = hint['item'], role = hint['role'];
    if (!_validItem(api.server, id) ||
        role is! String ||
        !_roles.contains(role)) {
      return null;
    }
    return api.image(
      id as String,
      role,
      index: role == 'Backdrop' ? 0 : null,
      width: width.clamp(120, 1280),
    );
  }
}
