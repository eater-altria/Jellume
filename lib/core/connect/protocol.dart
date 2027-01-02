enum ConnectPermission {
  navigation,
  textInput,
  playbackControl,
  mediaLaunch,
  playbackInfo,
  queueManagement,
  configuration,
}

const connectPermissions = {
  ConnectPermission.navigation,
  ConnectPermission.textInput,
  ConnectPermission.playbackControl,
  ConnectPermission.mediaLaunch,
  ConnectPermission.playbackInfo,
  ConnectPermission.queueManagement,
};

const connectVersion = 1;

final class ConnectFailure implements Exception {
  const ConnectFailure(this.code);
  final String code;
  @override
  String toString() => 'ConnectFailure($code)';
}

/// Grants are intersected with client capabilities at the TV. Configuration
/// uses the separately paired RemoteHost and can never be delegated here.
const connectActions = <String, ConnectPermission>{
  'navigation.key': ConnectPermission.navigation,
  'input.request': ConnectPermission.textInput,
  'input.edit': ConnectPermission.textInput,
  'input.submit': ConnectPermission.textInput,
  'input.cancel': ConnectPermission.textInput,
  'playback.setPlaying': ConnectPermission.playbackControl,
  'playback.seek': ConnectPermission.playbackControl,
  'playback.rate': ConnectPermission.playbackControl,
  'playback.audio': ConnectPermission.playbackControl,
  'playback.subtitle': ConnectPermission.playbackControl,
  'playback.subtitleDelay': ConnectPermission.playbackControl,
  'playback.audioDelay': ConnectPermission.playbackControl,
  'playback.danmaku': ConnectPermission.playbackControl,
  'playback.volume': ConnectPermission.playbackControl,
  'playback.mute': ConnectPermission.playbackControl,
  'playback.setting': ConnectPermission.playbackControl,
  'playback.menu': ConnectPermission.playbackControl,
  'playback.previous': ConnectPermission.playbackControl,
  'playback.next': ConnectPermission.playbackControl,
  'playback.stop': ConnectPermission.playbackControl,
  'playback.skipIntro': ConnectPermission.playbackControl,
  'playback.skipOutro': ConnectPermission.playbackControl,
  'playback.nextChapter': ConnectPermission.playbackControl,
  'playback.handoff': ConnectPermission.playbackControl,
  'queue.thumbnail': ConnectPermission.playbackInfo,
  'queue.page': ConnectPermission.playbackInfo,
  'queue.match': ConnectPermission.mediaLaunch,
  'queue.remove': ConnectPermission.queueManagement,
  'queue.move': ConnectPermission.queueManagement,
  'queue.clear': ConnectPermission.queueManagement,
  'queue.play': ConnectPermission.queueManagement,
  'queue.mode': ConnectPermission.queueManagement,
  'media.play': ConnectPermission.mediaLaunch,
  'media.detail': ConnectPermission.mediaLaunch,
  'media.enqueue': ConnectPermission.mediaLaunch,
  'media.current': ConnectPermission.mediaLaunch,
  'info.subscribe': ConnectPermission.playbackInfo,
  // Opens the TV's physical-only configuration prompt. Does not grant access.
  'config.open': ConnectPermission.navigation,
};

/// Browser remotes may use the TV's focused controls. They never receive the
/// authority to submit a media reference or request the current locator.
bool connectCanActivateMedia(
  Set<ConnectPermission> permissions, {
  required bool browser,
}) =>
    permissions.contains(ConnectPermission.navigation) &&
    permissions.contains(
      browser
          ? ConnectPermission.playbackControl
          : ConnectPermission.mediaLaunch,
    );

/// A single-field QR is issued by the TV search page. Player searches can
/// contain a private title and may query a subtitle or danmaku provider.
bool connectCanEdit(
  Set<ConnectPermission> permissions,
  Object? field, {
  bool singleSearch = false,
}) {
  if (!permissions.contains(ConnectPermission.textInput)) return false;
  return switch (field) {
    'search' || 'files' => true,
    'text' => !singleSearch,
    'subtitle' || 'danmaku' =>
      !singleSearch &&
          permissions.contains(ConnectPermission.playbackInfo) &&
          permissions.contains(ConnectPermission.playbackControl),
    _ => false,
  };
}

bool connectAllows(Set<ConnectPermission> permissions, String action) {
  if (!permissions.contains(connectActions[action])) return false;
  return switch (action) {
    'media.enqueue' || 'queue.match' =>
      permissions.contains(ConnectPermission.queueManagement) &&
          permissions.contains(ConnectPermission.playbackInfo),
    'media.current' => permissions.contains(ConnectPermission.playbackInfo),
    'playback.menu' => permissions.contains(ConnectPermission.navigation),
    'playback.handoff' => permissions.contains(ConnectPermission.mediaLaunch),
    'queue.play' => permissions.contains(ConnectPermission.playbackControl),
    _ => true,
  };
}

Duration connectTimeout(String action) => switch (action) {
  'navigation.key' => const Duration(seconds: 2),
  'input.request' ||
  'input.edit' ||
  'input.submit' ||
  'input.cancel' => const Duration(seconds: 6),
  'media.play' ||
  'media.enqueue' ||
  'media.detail' ||
  'queue.play' ||
  'playback.next' ||
  'playback.previous' => const Duration(seconds: 120),
  _ => const Duration(seconds: 25),
};

const connectErrors = {
  'invalid': '连接请求无效，请重新扫码',
  'unsupported': '此设备不支持该操作',
  'busy': '请先在电视上完成当前操作',
  'stale': '电视画面已变化，请重试',
  'forbidden': '此设备没有该操作的权限',
  'unauthorized': '设备尚未获得授权，请重新扫码',
  'incompatible': '两台设备的 Connect 版本不兼容',
  'denied': '电视已拒绝本次连接',
  'expired': '二维码已失效，请重新扫码',
  'disconnected': '已与电视断开连接',
  'timeout': '连接超时，请稍后重试',
  'conflict': '电视上的内容已更改，请重试',
  'inputBusy': '另一台设备正在输入',
  'noInput': '请先在电视上选择输入框',
  'noPlayback': '电视上暂无正在播放的内容',
  'sourceMissing': '此电视尚未配置对应的媒体源。',
  'ambiguous': '找到多个匹配项，请在电视上选择',
  'notFound': '找不到对应的媒体文件',
  'unavailable': '此操作暂时不可用',
  'storage': '无法保存配对信息，请检查设备存储',
  'network': '无法连接电视，请检查局域网和设备权限',
  'failed': '操作失败，请重试',
  'cancelled': '操作已取消',
  'camera': '无法使用相机，请检查相机权限',
  'noNetwork': '无法连接局域网',
  'selectNetwork': '请选择手机能访问的局域网地址。',
  'rateLimited': '操作过于频繁，请稍后重试',
  'queueFull': '电视播放队列已满',
  'wrongAccount': '请在两台设备上选择同一媒体账号',
  'duplicate': '该操作已处理',
};

String connectErrorMessage(String code) =>
    connectErrors[code] ?? connectErrors['failed']!;

String connectErrorCode(Object error) => switch (error) {
  ConnectFailure(:final code) when connectErrors.containsKey(code) => code,
  FormatException() || TypeError() || ArgumentError() => 'invalid',
  _ => 'failed',
};

const connectCommandLimit = 24 * 1024;
const connectResponseLimit = 512 * 1024;
const connectPendingLimit = 12;
const connectHeartbeat = Duration(seconds: 15);
const connectDeviceLimit = 32;
const connectSocketPath = '/connect/ws';
