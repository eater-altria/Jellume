part of 'webdav_provider.dart';

List<String> _segments(String raw) {
  if (raw.isEmpty || raw == '/') return [];
  final parts = raw.split('/');
  if (parts.first.isEmpty) parts.removeAt(0);
  if (parts.last.isEmpty) parts.removeLast();
  return parts.map(RemotePath.decodeSegment).toList();
}

Uri _resolve(Uri base, String raw, {bool allowQuery = false}) {
  if (raw.isEmpty ||
      raw.length > 16384 ||
      raw.startsWith('//') ||
      raw.contains(RegExp(r'[\x00-\x1f\x7f\\#]'))) {
    _fail(FileError.unsafePath);
  }
  // Uri.resolve normalizes dot segments, so inspect the original path first.
  final original = raw.split('?').first;
  final authority = RegExp(
    r'^https?://([^/]*)',
    caseSensitive: false,
  ).firstMatch(original);
  if (authority != null &&
      (authority[1]!.isEmpty || authority[1]!.contains(RegExp(r'[%@]')))) {
    _fail(FileError.unsafePath);
  }
  _segments(original.substring(authority?.end ?? 0));
  final target = base.resolve(raw);
  if (!{'http', 'https'}.contains(target.scheme) ||
      target.host.isEmpty ||
      target.userInfo.isNotEmpty ||
      target.port < 1 ||
      target.port > 65535 ||
      (!allowQuery && target.hasQuery)) {
    _fail(FileError.unsafePath);
  }
  return target;
}

String? _tag(String? raw) {
  if (raw == null ||
      raw.length > 1024 ||
      !RegExp(r'^(?:W/)?"[\x21\x23-\x7e]*"$').hasMatch(raw)) {
    return null;
  }
  return raw;
}

DateTime? _modified(String? raw) {
  if (raw == null) return null;
  try {
    return HttpDate.parse(raw);
  } catch (_) {
    return null;
  }
}

int _code(String? raw) {
  final status = RegExp(r'^HTTP/\d+(?:\.\d+)?\s+(\d{3})(?:\s|$)')
      .firstMatch(raw ?? '');
  if (status == null) _fail(FileError.malformed);
  return int.parse(status[1]!);
}

// Reserve capacity before buffering a large body. Waiting requests keep their
// HTTP subscription paused, rather than queueing complete XML documents.
abstract final class _LargeListings {
  static final slots = <Completer<void>>{};
  static int waiting = 0, parsing = 0;

  static Future<Completer<void>> acquire(RequestScope scope) async {
    waiting++;
    try {
      while (slots.length >= 2) {
        await Future.any([
          for (final slot in slots) slot.future,
          scope.whenCancelled,
        ]);
        scope.check();
      }
      final slot = Completer<void>();
      slots.add(slot);
      return slot;
    } finally {
      waiting--;
    }
  }

  static void release(Completer<void> slot) {
    slots.remove(slot);
    slot.complete();
  }

  static void _worker((_Listing, SendPort, TransferableTypedData) job) {
    try {
      Isolate.exit(job.$2, job.$1.parse(job.$3.materialize().asUint8List()));
    } on FileFailure catch (failure) {
      Isolate.exit(job.$2, failure.code);
    } catch (_) {
      Isolate.exit(job.$2, FileError.malformed);
    }
  }

  static Future<List<RemoteFile>> parse(
    _Listing input,
    TransferableTypedData body,
    RequestScope scope,
  ) async {
    final port = ReceivePort();
    try {
      final worker = await Isolate.spawn(
        _worker,
        (input, port.sendPort, body),
        onExit: port.sendPort,
        onError: port.sendPort,
      );
      parsing++;
      try {
        scope.whenCancelled.then(
          (_) => worker.kill(priority: Isolate.immediate),
        );
        // A killed worker reports exit via null. Keep its slot until exit.
        final result = await port.first;
        scope.check();
        if (result is FileError) _fail(result);
        if (result is List<RemoteFile>) return result;
        _fail(FileError.malformed);
      } finally {
        parsing--;
      }
    } finally {
      port.close();
    }
  }
}

// This object crosses the isolate boundary. Never capture credentials, active
// requests or the provider in the parsing closure.
class _Listing {
  _Listing(this.uri, this.path, this.list);
  final Uri uri;
  final String path;
  final bool list;

  List<RemoteFile> parse(Uint8List bytes) {
    final xml = utf8.decode(bytes);
    if (xml.contains('<!DOCTYPE') || xml.contains('<!ENTITY')) {
      _fail(FileError.malformed);
    }
    final root = _segments(uri.path);
    final items = <String, RemoteFile>{};
    final stack = <String>[];
    final properties = <String, String>{};
    final pending = <String, String>{};
    final text = StringBuffer();
    String? href, status, propStatus;
    var events = 0, responses = 0;
    void finishResponse() {
      if (++responses > 50000) _fail(FileError.tooLarge);
      final raw = href;
      if (raw == null ||
          !raw.startsWith('/') &&
              !RegExp(r'^https?://', caseSensitive: false).hasMatch(raw)) {
        _fail(FileError.malformed);
      }
      final target = _resolve(uri, raw);
      final parts = _segments(target.path);
      if (target.origin != uri.origin ||
          parts.length < root.length ||
          parts.length > root.length + (list ? 1 : 0)) {
        _fail(FileError.unsafePath);
      }
      for (var i = 0; i < root.length; i++) {
        if (root[i] != parts[i]) _fail(FileError.unsafePath);
      }
      final self = parts.length == root.length;
      if (status != null && _code(status) != 200) _status(_code(status));
      if (!properties.containsKey('resourcetype')) _fail(FileError.malformed);
      final directory = properties.containsKey('collection');
      if (list && self && !directory) _fail(FileError.malformed);
      final relative = self ? path : RemotePath.join(path, parts.last);
      final length = int.tryParse(properties['getcontentlength'] ?? '');
      final file = RemoteFile(
        path: relative,
        isDirectory: directory,
        size: directory || length == null || length < 0 ? null : length,
        modified: _modified(properties['getlastmodified']),
        etag: _tag(properties['getetag']),
        remoteId: directory ? properties['resource-id'] : null,
      );
      if (items[relative] != null &&
          items[relative]!.isDirectory != directory) {
        _fail(FileError.malformed);
      }
      items[relative] = file;
      properties.clear();
      href = status = null;
    }

    void finishElement() {
      final value = text.toString().trim();
      switch (stack.join('/')) {
        case 'multistatus/response/href':
          if (href != null) _fail(FileError.malformed);
          href = value;
        case 'multistatus/response/status':
          status = value;
        case 'multistatus/response/propstat/status':
          propStatus = value;
        case 'multistatus/response/propstat/prop/resourcetype/collection':
          pending['collection'] = '';
        case 'multistatus/response/propstat/prop/resource-id/href':
          // DAV:resource-id is opaque and may be a URI. Persist only its
          // fingerprint, never an embedded access token or server details.
          if (value.isNotEmpty) {
            pending['resource-id'] = sha256
                .convert(utf8.encode(value))
                .toString();
          }
        case 'multistatus/response/propstat/prop/resourcetype':
        case 'multistatus/response/propstat/prop/getetag':
        case 'multistatus/response/propstat/prop/getlastmodified':
        case 'multistatus/response/propstat/prop/getcontentlength':
          pending[stack.last] = value;
        case 'multistatus/response/propstat':
          if (_code(propStatus) == 200) properties.addAll(pending);
          pending.clear();
          propStatus = null;
        case 'multistatus/response':
          finishResponse();
      }
      stack.removeLast();
      text.clear();
    }

    for (final event in parseEvents(
      xml,
      validateDocument: true,
      validateNesting: true,
      withParent: true,
    )) {
      if (++events > 1500000) _fail(FileError.tooLarge);
      if (event is XmlStartElementEvent) {
        if (const {
          'href',
          'status',
          'getcontentlength',
          'getetag',
          'getlastmodified',
        }.contains(stack.lastOrNull)) {
          _fail(FileError.malformed);
        }
        if (stack.length >= 32 ||
            event.attributes.length > 64 ||
            event.name.length > 256) {
          _fail(FileError.tooLarge);
        }
        final name = event.namespaceUri == 'DAV:' ? event.localName : '';
        if (stack.isEmpty && name != 'multistatus') _fail(FileError.malformed);
        stack.add(name);
        text.clear();
        if (event.isSelfClosing) finishElement();
      } else if (event is XmlEndElementEvent) {
        finishElement();
      } else if (event is XmlTextEvent) {
        text.write(event.value);
      } else if (event is XmlCDATAEvent) {
        text.write(event.value);
      }
      if (text.length > 16384) _fail(FileError.tooLarge);
    }
    if (!items.containsKey(path)) _fail(FileError.malformed);
    if (list) items.remove(path);
    return items.values.toList();
  }
}
