part of 'state.dart';

extension FileAccounts on AppState {
  /// The v1 media-server backup and the paired TV editor never own NAS
  /// credentials or file indexes. Preserve the local file-source slots.
  Iterable<Server> get mediaServers =>
      servers.where((s) => s.supports(SourceCapability.serverCatalog));

  List<Server> preserveFileSources(Iterable<Server> media) {
    final local = servers.where((s) => s.isFileSource);
    final reserved = local.map((s) => s.id).toSet();
    final items = media.toList();
    if (items.any((s) => s.isFileSource || reserved.contains(s.id))) {
      throw const FormatException('同步配置身份冲突');
    }
    int index = 0;
    final result = <Server>[];
    for (final entry in servers) {
      if (entry.isFileSource) {
        result.add(entry);
      } else if (index < items.length) {
        result.add(items[index++]);
      }
    }
    result.addAll(items.skip(index));
    return result;
  }

  Future<T> _probe<T>(
    FileConnection connection,
    RequestScope scope,
    Future<T> Function(FileSystemProvider) action, {
    Future<bool> Function(String origin)? confirmHttp,
  }) async {
    scope.check();
    final revisionAtStart = revision, epoch = _selectionEpoch;
    void check() {
      scope.check();
      if (_disposed ||
          revisionAtStart != revision ||
          epoch != _selectionEpoch) {
        throw const Cancelled();
      }
    }

    if (connection.isHttp) {
      if (confirmHttp == null ||
          !await confirmHttp(connection.endpoint.origin)) {
        throw const Cancelled();
      }
    }
    check();
    final client = files.createProvider(connection);
    try {
      final result = await action(client);
      check();
      return result;
    } finally {
      await client.disconnect();
    }
  }

  Future<List<String>> listFileShares(
    FileConnection connection,
    RequestScope scope,
  ) {
    if (connection.protocol != FileProtocol.smb) {
      throw const FileFailure(FileError.invalidAddress);
    }
    return _probe(connection, scope, (provider) => provider.listShares(scope));
  }

  Future<void> testFileServer(
    FileConnection connection,
    RequestScope scope, {
    required Future<bool> Function(String origin) confirmHttp,
  }) => _probe(
    connection,
    scope,
    (provider) => provider.testConnection(scope),
    confirmHttp: confirmHttp,
  );

  Future<Server> saveFileServer({
    required String name,
    required FileConnection connection,
    required RequestScope scope,
    Server? existing,
    required Future<bool> Function(String origin) confirmHttp,
    Future<bool> Function()? confirmReplace,
  }) async {
    scope.check();
    final before = revision;
    final epoch = _selectionEpoch;
    final selected = selectedServer?.id;
    if (existing != null &&
        (!existing.isFileSource || !servers.contains(existing))) {
      throw const Cancelled();
    }
    if (connection.protocol == FileProtocol.smb && connection.share.isEmpty) {
      throw const FileFailure(FileError.missingShare);
    }
    final replace =
        existing != null && !existing.fileSource!.sameLocation(connection);
    if (replace && (confirmReplace == null || !await confirmReplace())) {
      throw const Cancelled();
    }
    if (before != revision || epoch != _selectionEpoch) throw const Cancelled();
    await testFileServer(connection, scope, confirmHttp: confirmHttp);
    scope.check();
    if (before != revision || epoch != _selectionEpoch || _disposed) {
      throw const Cancelled();
    }
    final id = replace || existing == null ? const Uuid().v4() : existing.id;
    final draft = Server(
      id: id,
      name: name.trim().isEmpty ? connection.host : name.trim(),
      address: connection.address,
      protocol: connection.protocol.name,
      userId: id,
      userName: connection.username,
      deviceId: const Uuid().v4(),
      token: '',
      fileSource: connection,
    );
    final next = connection.isHttp ? draft.approveHttp() : draft;
    await restoreBackup(
      [
        for (final item in servers)
          if (item == existing) next else item,
        if (existing == null) next,
      ],
      expectedRevision: before,
      selection: (previous: selected, next: id),
      scope: scope,
    );
    return next;
  }
}
