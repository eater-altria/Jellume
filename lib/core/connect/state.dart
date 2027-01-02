import 'connect.dart';

const _fields = {
  'navigation': {
    'page',
    'actions',
    'revision',
    'requiresLaunch',
    'requiresPlayback',
    'inPlayback',
  },
  'input': {
    'inputSessionId',
    'fieldType',
    'label',
    'currentText',
    'selection',
    'revision',
    'maxLength',
    'submitAction',
    'isSensitive',
    'owner',
  },
  'selection': {'base', 'extent'},
  'playback': {
    'playbackId',
    'libraryArt',
    'mediaId',
    'sourceId',
    'title',
    'subtitle',
    'year',
    'season',
    'episode',
    'series',
    'resolution',
    'playing',
    'buffering',
    'completed',
    'seekable',
    'positionMs',
    'durationMs',
    'bufferedMs',
    'rate',
    'rates',
    'audioTracks',
    'audioId',
    'subtitleTracks',
    'subtitleId',
    'subtitleDelayMs',
    'audioDelayMs',
    'danmaku',
    'volume',
    'volumeKind',
    'muted',
    'hasPrevious',
    'hasNext',
    'actions',
    'menus',
    'settings',
    'chapters',
  },
  'audioTracks': {'id', 'label', 'language', 'codec', 'channels'},
  'subtitleTracks': {'id', 'label', 'language', 'codec'},
  'settings': {'id', 'label', 'value', 'min', 'max', 'step', 'options'},
  'options': {'id', 'label'},
  'chapters': {'title', 'positionMs'},
  'queue': {
    'revision',
    'match',
    'currentId',
    'mode',
    'modes',
    'items',
    'queueArt',
    'offset',
    'total',
  },
  'items': {'id', 'title', 'subtitle'},
  'libraryArt': {'identity', 'item', 'role'},
  'queueArt': {'id', 'identity', 'item', 'role'},
  'artwork': {'playbackId', 'data', 'mime'},
  'technical': {'playbackId', 'source', 'decoder', 'output', 'network'},
  'source': {
    '分辨率',
    '视频编码',
    '音频编码',
    '动态范围',
    'Dolby Vision Profile',
    '帧率',
    '视频码率 (Mbps)',
    '音频码率 (kbps)',
    '声道',
    '容器',
  },
  'decoder': {
    '播放器',
    '播放链路',
    '兼容性处理',
    '分辨率',
    '视频编码',
    '音频编码',
    '帧率',
    '声道',
    '像素格式',
    '传输函数',
    '硬件解码',
    '解码丢帧',
  },
  'output': {'视频输出', '音频输出', '输出丢帧'},
  'network': {'读取速度 (KiB/s)', '缓冲 (ms)'},
};
final _private = RegExp(
  r'://|^(?:/|[A-Za-z]:[\\/]|\\\\)|(?:api[-_]?key|authorization|cookie|password|token)\s*[:=]',
  caseSensitive: false,
);

/// Even a new player backend cannot accidentally forward an extra field,
/// authorization header, URI, local path or raw platform diagnostic object.
Json _select(String kind, Json value) {
  final fields = _fields[kind]!;
  final result = <String, dynamic>{};
  for (final key in fields) {
    final v = value[key];
    if (kind == 'queue' && key == 'match') {
      if (v == true) result[key] = true;
    } else if (v is Json && _fields.containsKey(key)) {
      result[key] = _select(key, v);
    } else if (v is List) {
      if (_fields.containsKey(key)) {
        result[key] = [
          for (final item in v.whereType<Json>()) _select(key, item),
        ];
      } else if (key == 'rates') {
        result[key] = [
          for (final rate in v.whereType<num>().take(32))
            if (rate.isFinite && rate > 0) rate,
        ];
      } else if (const {'actions', 'menus', 'modes'}.contains(key)) {
        result[key] = [
          for (final item in v.whereType<String>())
            if (item.length <= 64 && !_private.hasMatch(item)) item,
        ];
      }
    } else if (v is bool || (v is num && v.isFinite)) {
      result[key] = v;
    } else if (v is String) {
      if (kind == 'artwork' && key == 'data') {
        if (v.length <= 131072 && v.startsWith('/9j/')) result[key] = v;
      } else if (v.length <= 4096 && !_private.hasMatch(v)) {
        result[key] = v;
      }
    }
  }
  return result;
}

Json? connectSection(String kind, Json value) {
  if (!const {
    'navigation',
    'input',
    'playback',
    'technical',
    'queue',
    'artwork',
  }.contains(kind)) {
    return null;
  }
  if (kind == 'input' && value['isSensitive'] != false) return null;
  final safe = _select(kind, value);
  if (kind == 'artwork' &&
      (safe['data'] == null || safe['mime'] != 'image/jpeg')) {
    return null;
  }
  if (kind == 'input' && safe['currentText'] == null) return null;
  return safe;
}

Json projectConnectArt(
  Json data,
  Set<ConnectPermission> permissions, {
  required bool browser,
}) {
  if (!browser &&
      permissions.contains(ConnectPermission.playbackInfo) &&
      permissions.contains(ConnectPermission.mediaLaunch)) {
    return data;
  }
  if (!data.containsKey('libraryArt') && !data.containsKey('queueArt')) {
    return data;
  }
  return {...data}
    ..remove('libraryArt')
    ..remove('queueArt');
}

Json projectConnectState(
  Json state,
  String deviceId,
  Set<ConnectPermission> permissions, {
  required bool technical,
  required bool blocked,
  bool browser = false,
  bool singleSearch = false,
}) {
  final info = permissions.contains(ConnectPermission.playbackInfo);
  final result = <String, dynamic>{};
  if (state['navigation'] case final Json navigation
      when permissions.contains(ConnectPermission.navigation)) {
    final selectable =
        (navigation['requiresLaunch'] != true ||
            connectCanActivateMedia(permissions, browser: browser)) &&
        (navigation['requiresPlayback'] != true ||
            permissions.contains(ConnectPermission.playbackControl));
    result['navigation'] = {
      'page': blocked ? 'dialog' : navigation['page'],
      'revision': navigation['revision'],
      'actions': [
        if (!blocked &&
            (navigation['inPlayback'] != true ||
                permissions.contains(ConnectPermission.playbackControl)))
          for (final action
              in (navigation['actions'] as List? ?? const [])
                  .whereType<String>())
            if (selectable ||
                !const {'select', 'longSelect', 'menu'}.contains(action))
              action,
      ],
    };
  }
  if (state['input'] case final Json input
      when !blocked &&
          connectCanEdit(
            permissions,
            input['fieldType'],
            singleSearch: singleSearch,
          )) {
    final owner = input['owner'];
    result['input'] = {
      ...input,
      'owner': owner == null
          ? null
          : owner == deviceId
          ? 'mine'
          : 'other',
    };
  }
  if (info) {
    if (state['playback'] case final Json playback) {
      result['playback'] = {
        ...projectConnectArt(playback, permissions, browser: browser),
        'actions': [
          if (!blocked)
            for (final action
                in (playback['actions'] as List? ?? const [])
                    .whereType<String>())
              if (connectAllows(permissions, action)) action,
        ],
      };
      for (final key in ['artwork', if (technical) 'technical']) {
        final value = state[key];
        if (value is Json && value['playbackId'] == playback['playbackId']) {
          result[key] = value;
        }
      }
    }
    if (state['queue'] case final Json queue) {
      final visible = projectConnectArt(queue, permissions, browser: browser);
      result['queue'] =
          visible.containsKey('match') &&
              (browser || !connectAllows(permissions, 'queue.match'))
          ? ({...visible}..remove('match'))
          : visible;
    }
  }
  return result;
}

bool _same(Object? a, Object? b) {
  if (a == b) return true;
  if (a is Map && b is Map) {
    return a.length == b.length && a.keys.every((key) => _same(a[key], b[key]));
  }
  if (a is List && b is List && a.length == b.length) {
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  return false;
}

/// Two-level patch: absent means unchanged, null deletes, arrays are atomic.
/// A progress correction typically carries just positionMs and bufferedMs.
Json connectDelta(Json before, Json after) {
  final changes = <String, dynamic>{};
  for (final key in {...before.keys, ...after.keys}) {
    final a = before[key], b = after[key];
    if (identical(a, b)) continue;
    if (a is Json && b is Json) {
      final fields = {
        for (final field in {...a.keys, ...b.keys})
          if (!_same(a[field], b[field])) field: b[field],
      };
      if (fields.isNotEmpty) changes[key] = fields;
    } else {
      changes[key] = b;
    }
  }
  return changes;
}

Json applyConnectDelta(Json current, Json changes) {
  final next = {...current};
  for (final entry in changes.entries) {
    if (entry.value == null) {
      next.remove(entry.key);
    } else {
      final value = {...object(current[entry.key]), ...entry.value as Json};
      value.removeWhere((_, v) => v == null);
      next[entry.key] = value;
    }
  }
  return next;
}
