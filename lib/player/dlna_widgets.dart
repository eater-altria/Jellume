import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;

import '../l10n/strings.dart';
import '../ui/components.dart';
import 'dlna.dart';
import 'dlna_relay.dart';
import 'session.dart';

class DlnaPicker extends StatefulWidget {
  final DlnaDiscovery Function() discovery;
  const DlnaPicker({super.key, required this.discovery});

  @override
  State<DlnaPicker> createState() => _DlnaPickerState();
}

class _DlnaPickerState extends State<DlnaPicker> with WidgetsBindingObserver {
  final _devices = <DlnaRenderer>[];
  DlnaDiscovery? _search;
  bool _busy = true, _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scan();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _search?.close();
      _search = null;
    } else if (state == AppLifecycleState.resumed && _search == null) {
      _scan();
    }
  }

  Future<void> _scan() async {
    _search?.close();
    final search = _search = widget.discovery();
    setState(() {
      _devices.clear();
      _busy = true;
      _failed = false;
    });
    try {
      await search.search((device) {
        if (mounted && _search == search) setState(() => _devices.add(device));
      });
    } catch (_) {
      if (mounted && _search == search) _failed = true;
    } finally {
      search.close();
      if (mounted && _search == search) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SheetHeader(context.tr('DLNA 投屏')),
      Flexible(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final tv in _devices)
              ListTile(
                leading: const Icon(Icons.tv),
                title: Text(tv.name),
                subtitle: Text(tv.control.host),
                onTap: () => Navigator.pop(context, tv),
              ),
            if (_busy)
              ListTile(
                leading: const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                title: Text(context.tr('正在搜索局域网内的电视…')),
              ),
            if (!_busy && _devices.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  context.tr(
                    _failed
                        ? '搜索失败，请检查 Wi-Fi 和本地网络权限。'
                        : '未找到电视。请连接同一 Wi-Fi，并在电视上开启 DLNA。',
                  ),
                ),
              ),
            if (!_busy)
              TextButton(onPressed: _scan, child: Text(context.tr('重新搜索'))),
          ],
        ),
      ),
    ],
  );
}

class DlnaPlayback extends StatefulWidget {
  final PlaybackSession session;
  final DlnaRenderer renderer;
  final VoidCallback onEnd;
  const DlnaPlayback({
    super.key,
    required this.session,
    required this.renderer,
    required this.onEnd,
  });
  @override
  State<DlnaPlayback> createState() => _DlnaPlaybackState();
}

class _DlnaPlaybackState extends State<DlnaPlayback> {
  final _client = http.Client();
  late final _relay = DlnaRelay(
    widget.session.app.api(widget.session.server),
    widget.renderer,
    widget.session.item.id,
    widget.session.source!,
  );
  bool _playing = false, _failed = false, _issuedPlay = false, _ended = false;
  late final _initialActive = widget.session.app.activeId;
  bool get _current => mounted && !_ended && !widget.session.closed;

  @override
  void initState() {
    super.initState();
    _checkAccount();
    widget.session.app.addListener(_checkAccount);
    if (!_ended) _start();
  }

  void _checkAccount() {
    final session = widget.session, server = session.server;
    if (_ended ||
        (session.app.activeId == _initialActive &&
            session.app.servers.any(
              (s) =>
                  s.id == server.id &&
                  s.token == server.token &&
                  s.userId == server.userId &&
                  s.address == server.address,
            ))) {
      return;
    }
    _close();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onEnd();
    });
  }

  Future<void> _start() async {
    final tv = widget.renderer, session = widget.session;
    try {
      final url = await _relay.open();
      if (!_current) return;
      await tv.action(_client, 'SetAVTransportURI', {
        'CurrentURI': url.toString(),
        'CurrentURIMetaData': dlnaMetadata(
          session.item.localizedDisplayTitle(session.strings),
          url,
          _relay.mime,
        ),
      });
      if (!_current) return;
      _issuedPlay = true;
      await tv.action(_client, 'Play', {'Speed': '1'});
      if (!_current) return;
      await _relay.firstRead.future.timeout(const Duration(seconds: 15));
      if (!_current) return;
      final position = session.player.state.position;
      await session.player.pause();
      if (!_current) return;
      setState(() => _playing = true);
      if (position.inSeconds > 0) {
        String two(int value) => value.toString().padLeft(2, '0');
        final time =
            '${two(position.inHours)}:${two(position.inMinutes % 60)}:${two(position.inSeconds % 60)}';
        // REL_TIME seeking is optional on renderers. Playback can still continue.
        try {
          await tv.action(_client, 'Seek', {
            'Unit': 'REL_TIME',
            'Target': time,
          });
        } catch (_) {}
      }
    } catch (_) {
      if (_current) {
        _close();
        setState(() => _failed = true);
      }
    }
  }

  void _close() {
    if (_ended) return;
    _ended = true;
    _client.close();
    _relay.close();
    if (_issuedPlay) unawaited(_stop(widget.renderer));
  }

  static Future<void> _stop(DlnaRenderer tv) async {
    final client = http.Client();
    try {
      await tv.action(client, 'Stop');
    } catch (_) {
    } finally {
      client.close();
    }
  }

  @override
  void dispose() {
    widget.session.app.removeListener(_checkAccount);
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black87,
    child: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_playing || _failed)
                Icon(
                  _failed ? Icons.error_outline : Icons.cast_connected,
                  size: 40,
                  color: Colors.white,
                )
              else
                const CircularProgressIndicator(color: Colors.white),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _failed
                      ? context.tr('投屏失败，请检查电视连接及影片格式。')
                      : context.tr(_playing ? '正在投屏到 {0}' : '正在连接 {0}…', [
                          widget.renderer.name,
                        ]),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              TextButton(
                onPressed: widget.onEnd,
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                child: Text(
                  context.tr(
                    _failed
                        ? '返回播放器'
                        : _playing
                        ? '结束投屏'
                        : '取消',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
