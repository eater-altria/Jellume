part of 'media.dart';

enum _Action { local, play, restart, resume, append, next, detail, other }

bool _canSend(ConnectController client) =>
    client.connected &&
    client.device != null &&
    connectAllows(client.permissions, 'media.play');

bool _preferred(ConnectBus bus) =>
    _canSend(bus.client) &&
    bus.client.device!.remembered &&
    bus.app.preferences.getString('connect.preferredTarget') ==
        bus.client.device!.id;

bool hasPreferredTv(BuildContext context) {
  final bus = ConnectScope.read(context);
  return bus != null && !bus.television && _preferred(bus);
}

class MediaTargetButton extends StatelessWidget {
  const MediaTargetButton({super.key, required this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final bus = ConnectScope.maybeOf(context);
    if (bus == null || bus.television) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: bus.client,
      builder: (context, _) {
        final tv = _preferred(bus);
        return TextButton.icon(
          onPressed: onPressed,
          icon: Icon(tv ? Icons.tv : Icons.devices_outlined, size: 20),
          label: Text(
            context.tr('播放设备 · {0}', [
              tv ? bus.client.device!.name : context.tr('此设备'),
            ]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        );
      },
    );
  }
}

Future<void> _showFailure(
  BuildContext context,
  ConnectController client,
  String? id,
  Object error, {
  bool fromTv = false,
}) async {
  final code = _code(error);
  if (code != 'sourceMissing' ||
      fromTv ||
      !connectAllows(client.permissions, 'config.open')) {
    toast(
      context,
      context.tr(
        fromTv && code == 'sourceMissing'
            ? '此设备尚未配置对应的媒体源。'
            : connectErrorMessage(code),
      ),
    );
    return;
  }
  final open = await GlassConfirmation.ask(
    context,
    title: connectErrorMessage(code),
    message: '请在电视上授权配置媒体源，完成后再试。',
    confirmLabel: '在电视上打开配置',
  );
  if (!open || !context.mounted) return;
  try {
    _checkClient(client, id);
    await client.send('config.open');
    if (context.mounted) {
      toast(context, context.tr('如要用遥控手机扫码，请先用电视遥控器选择“用这部手机扫码”。'));
    }
  } catch (e) {
    if (context.mounted) {
      toast(context, context.tr(connectErrorMessage(_code(e))));
    }
  }
}

Future<String?> _pickLocalVersion(
  BuildContext context,
  MediaItem item, {
  required bool file,
}) {
  final ids = item.sources.map((s) => s['Id']).toSet();
  if (ids.length != item.sources.length ||
      ids.any((id) => id is! String || id.trim().isEmpty)) {
    _fail('notFound');
  }
  return sheet<String>(
    context,
    Builder(
      builder: (dialog) => ListView.builder(
        shrinkWrap: true,
        padding: EdgeInsets.only(
          bottom: 12 + MediaQuery.paddingOf(dialog).bottom,
        ),
        itemCount: item.sources.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) return SheetHeader(dialog.tr('选择播放版本'));
          final source = item.sources[index - 1];
          final info = SourceSummary(source);
          final label = string(source['Name']).trim();
          final specs = [
            info.quality,
            info.range,
            info.audio,
            info.container,
            info.size,
            if (file && source['Path'] != label) string(source['Path']),
          ].where((s) => s.isNotEmpty).join(' · ');
          return ListTile(
            leading: Text('#$index'),
            title: Text(label.isEmpty ? dialog.tr('原始版本') : label),
            subtitle: specs.isEmpty ? null : Text(specs),
            onTap: () => Navigator.pop(dialog, source['Id'] as String),
          );
        },
      ),
    ),
  );
}

/// True only when the caller should continue down its normal local play path.
Future<bool> chooseMediaTarget(
  BuildContext context,
  Server server,
  MediaItem item,
  String? sourceId, {
  bool showMenu = false,
  bool restart = false,
  bool fileRow = false,
  bool resumeOnTv = false,
  RequestScope? owner,
}) async {
  final bus = ConnectScope.read(context);
  if (bus == null || bus.television) return true;
  final client = bus.client;
  if (resumeOnTv && !_canSend(client)) return false;
  if (!resumeOnTv && !showMenu && !_preferred(bus)) return true;
  // A file row lacks the detail page's persistent target label.
  if (fileRow) showMenu = true;
  final device = client.device;
  final playback = object(client.state['playback']);
  final revision =
      object(client.state['queue'])['revision'] ??
      (playback.isEmpty ? 0 : null);
  final position = bus.app.current(server, item).positionTicks ~/ 10000;
  final connected = _canSend(client);
  final queue =
      connected &&
      revision is int &&
      client.permissions.contains(ConnectPermission.playbackInfo) &&
      connectAllows(client.permissions, 'media.enqueue');
  _Action? action = resumeOnTv
      ? _Action.resume
      : restart
      ? _Action.restart
      : _Action.play;
  if (showMenu) {
    final options = <_Action, (IconData, String)>{
      _Action.local: (Icons.phone_iphone, context.tr('在此设备播放')),
      if (connected) ...{
        _Action.play: (Icons.tv, context.tr('在 {0} 播放', [device!.name])),
        if (position > 0)
          _Action.resume: (
            Icons.play_circle_outline,
            context.tr('在电视继续播放 · {0}', [
              clockTime(Duration(milliseconds: position)),
            ]),
          ),
        _Action.restart: (Icons.replay, context.tr('从头在电视播放')),
        if (queue) ...{
          _Action.append: (Icons.playlist_add, context.tr('添加到电视播放队列')),
          _Action.next: (Icons.playlist_play, context.tr('在电视下一部播放')),
        },
        if (playback.isEmpty)
          _Action.detail: (Icons.info_outline, context.tr('在电视打开详情页')),
      },
      _Action.other: (Icons.devices, context.tr('选择其他电视')),
    };
    action = await sheet<_Action>(
      context,
      Builder(
        builder: (dialog) => ListView(
          shrinkWrap: true,
          padding: EdgeInsets.only(
            bottom: 12 + MediaQuery.paddingOf(dialog).bottom,
          ),
          children: [
            SheetHeader(dialog.tr('选择播放设备')),
            for (final entry in options.entries)
              ListTile(
                leading: Icon(entry.value.$1),
                title: Text(entry.value.$2),
                selected:
                    entry.key ==
                    (_preferred(bus) ? _Action.play : _Action.local),
                onTap: () => Navigator.pop(dialog, entry.key),
              ),
          ],
        ),
      ),
    );
  }
  if (!context.mounted ||
      action == null ||
      owner?.cancelled == true ||
      !server.sameLogin(bus.app.active) ||
      ModalRoute.isCurrentOf(context) == false) {
    return false;
  }
  if (action == _Action.local) return true;
  if (action == _Action.other) {
    final saved = client.devices
        .where((tv) => tv.remembered && tv.id != device?.id)
        .toList();
    if (saved.isNotEmpty) {
      final choice = await sheet<String>(
        context,
        Builder(
          builder: (dialog) => ListView(
            shrinkWrap: true,
            children: [
              SheetHeader(dialog.tr('选择其他电视')),
              for (final tv in saved)
                ListTile(
                  leading: const Icon(Icons.tv),
                  title: Text(tv.name),
                  onTap: () => Navigator.pop(dialog, tv.id),
                ),
              ListTile(
                leading: const Icon(Icons.devices),
                title: const Text('Jellume Connect'),
                onTap: () => Navigator.pop(dialog, ''),
              ),
            ],
          ),
        ),
      );
      if (!context.mounted || choice == null || owner?.cancelled == true) {
        return false;
      }
      if (choice.isNotEmpty) {
        try {
          await client.reconnect(choice);
          _checkClient(client, choice);
        } catch (e) {
          if (context.mounted) {
            toast(context, context.tr(connectErrorMessage(_code(e))));
          }
          return false;
        }
        if (!context.mounted ||
            owner?.cancelled == true ||
            !server.sameLogin(bus.app.active) ||
            ModalRoute.isCurrentOf(context) != true) {
          return false;
        }
        return chooseMediaTarget(
          context,
          server,
          item,
          sourceId,
          showMenu: true,
          owner: owner,
        );
      }
    }
    await openConnect(context);
    return false;
  }
  final scope = RequestScope.linked([?owner]);
  try {
    _checkClient(client, device?.id);
    // Series pages can supply a lightweight episode without a selected cut.
    // Resolve the phone's file ID locally before constructing a relative locator.
    if (server.isFileSource && item.sources.isEmpty) {
      final full = await bus.app.files.catalog.item(server.id, item.id);
      if (full.id != item.id ||
          item.isEpisode &&
              (!full.isEpisode ||
                  item.seasonNumber != null &&
                      item.seasonNumber != full.seasonNumber ||
                  item.episodeNumber != null &&
                      item.episodeNumber != full.episodeNumber)) {
        _fail('stale');
      }
      item = full;
      if (item.sources.isEmpty) _fail('notFound');
    }
    if (sourceId == null && item.sources.length > 1) {
      if (!context.mounted ||
          scope.cancelled ||
          !server.sameLogin(bus.app.active) ||
          ModalRoute.isCurrentOf(context) == false) {
        return false;
      }
      _checkClient(client, device?.id);
      sourceId = await _pickLocalVersion(
        context,
        item,
        file: server.isFileSource,
      );
      if (sourceId == null ||
          !context.mounted ||
          scope.cancelled ||
          ModalRoute.isCurrentOf(context) == false) {
        return false;
      }
      _checkClient(client, device?.id);
    }
    final ref = await describeMedia(bus.app, server, item, sourceId, scope);
    if (!context.mounted || ModalRoute.isCurrentOf(context) == false) {
      return false;
    }
    _checkClient(client, device?.id);
    final command = switch (action) {
      _Action.detail => 'media.detail',
      _Action.next || _Action.append => 'media.enqueue',
      _ => 'media.play',
    };
    if (!connectAllows(client.permissions, command) ||
        command == 'media.enqueue' &&
            !client.permissions.contains(ConnectPermission.playbackInfo)) {
      _fail('forbidden');
    }
    final wait = ConnectWait(context, scope);
    final result = await wait.run(
      client.sendScoped(command, {
        'reference': ref.data,
        if (command == 'media.play') 'restart': action == _Action.restart,
        if (action == _Action.resume ||
            (!showMenu &&
                action == _Action.play &&
                position > 0 &&
                bus.app.flag('resumeFromLastPosition')))
          'positionMs': position,
        if (command == 'media.enqueue') ...{
          'revision': revision,
          'next': action == _Action.next,
        },
      }, scope),
    );
    if (command == 'media.play' && !scope.cancelled) {
      await _applyTvTracks(client, device?.id, result, ref);
    }
    if (context.mounted && !scope.cancelled) {
      toast(context, context.tr('已发送至 {0}', [device!.name]));
    }
  } catch (e) {
    if (context.mounted && !scope.cancelled) {
      await _showFailure(context, client, device?.id, e);
    }
  } finally {
    scope.cancel();
  }
  return false;
}

/// Match only an unambiguous language on the acknowledged TV playback.
/// Track handles are ephemeral and are never embedded in media references.
Future<void> _applyTvTracks(
  ConnectController client,
  String? device,
  Json result,
  ConnectMediaReference ref,
) async {
  final id = result['playbackId'];
  if (id is! String) return;
  for (final key in ['audio', 'subtitle']) {
    final preference = ref.data[key];
    final command = 'playback.$key';
    final playback = object(client.state['playback']);
    if (preference is! String ||
        client.device?.id != device ||
        !client.connected ||
        !connectAllows(client.permissions, command) ||
        playback['playbackId'] != id ||
        !(playback['actions'] is List &&
            (playback['actions'] as List).contains(command))) {
      continue;
    }
    final target = objects(playback['${key}Tracks']).where((track) {
      if (preference == 'off') return track['id'] == 'off';
      final language = string(track['language']);
      if (preference.startsWith('zh-')) {
        return matchesSubtitleLanguage(
          '$language ${string(track['label'])}',
          preference,
        );
      }
      return tvAudioLanguage(language) == preference;
    }).singleOrNull?['id'];
    if (target is! String || playback['${key}Id'] == target) continue;
    try {
      await client.send(command, {'playbackId': id, 'id': target});
    } catch (_) {
      // The TV may have changed tracks or moved to another episode.
      return;
    }
  }
}
