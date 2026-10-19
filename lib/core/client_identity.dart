/// Fixed wire identity shared by Jellyfin and Emby. Device IDs remain local,
/// independent identities; legacy settings must not override these values.
abstract final class ClientIdentity {
  static const name = 'SenPlayer';
  static const version = '6.2.2';
  static const device = 'SenPlayer';
  static const userAgent = '$name/$version';
}
