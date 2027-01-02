import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../models.dart';
import 'file_source.dart';
import 'metadata_models.dart';

typedef LinkedVideos = ({RemoteFile file, List<MediaItem> items});

typedef _DirectTransfer = ({String source, String first, Set<String> episodes});

/// Writes accepting an executor participate in the caller's task transaction.
/// A plain database is also supported for standalone operations.
class FileCatalog {
  FileCatalog(this._open);
  final Future<Database> Function() _open;

  static Future<void> create(DatabaseExecutor db) async {
    final batch = db.batch();
    for (final sql in const [
      '''CREATE TABLE fc_file(
        server TEXT NOT NULL, path TEXT NOT NULL, parent TEXT NOT NULL,
        source TEXT NOT NULL, payload TEXT NOT NULL, fingerprint TEXT NOT NULL,
        seen TEXT, available INTEGER NOT NULL DEFAULT 1,
        matched TEXT, matched_fingerprint TEXT, locked INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(server,path), UNIQUE(server,source))''',
      'CREATE INDEX fc_parent ON fc_file(server,parent)',
      '''CREATE TABLE fc_item(
        server TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL,
        series TEXT, season TEXT, sn INTEGER, ep INTEGER,
        direct INTEGER NOT NULL, metadata TEXT NOT NULL, title TEXT NOT NULL,
        search TEXT NOT NULL, year INTEGER, premiere TEXT, rating REAL,
        critic REAL, runtime INTEGER, created INTEGER NOT NULL,
        userdata TEXT, favorite INTEGER DEFAULT 0, played INTEGER DEFAULT 0,
        position INTEGER DEFAULT 0, last_played INTEGER DEFAULT 0,
        plays INTEGER DEFAULT 0, PRIMARY KEY(server,id))''',
      'CREATE INDEX fc_title ON fc_item(server,kind,title,id)',
      'CREATE INDEX fc_episode ON fc_item(server,series,sn,ep)',
      'CREATE INDEX fc_season ON fc_item(server,season,ep)',
      'CREATE INDEX fc_activity ON fc_item(server,last_played)',
      'CREATE INDEX fc_favorite ON fc_item(server,favorite,kind)',
      '''CREATE TABLE fc_link(
        server TEXT NOT NULL, source TEXT NOT NULL, item TEXT NOT NULL,
        PRIMARY KEY(server,source,item))''',
      'CREATE INDEX fc_versions ON fc_link(server,item,source)',
      '''CREATE TABLE fc_facet(
        server TEXT NOT NULL, item TEXT NOT NULL, category TEXT NOT NULL,
        value TEXT NOT NULL, PRIMARY KEY(server,item,category,value))''',
      'CREATE INDEX fc_lookup ON fc_facet(server,category,value,item)',
    ]) {
      batch.execute(sql);
    }
    await batch.commit(noResult: true);
    await upgradePlayback(db);
  }

  /// Existing pre-playback catalogs may also run this from onUpgrade.
  static Future<void> upgradePlayback(DatabaseExecutor db) async {
    final batch = db.batch();
    batch.execute(
      'ALTER TABLE fc_file ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
    );
    batch.execute('ALTER TABLE fc_file ADD COLUMN direct_fingerprint TEXT');
    batch.execute(
      'UPDATE fc_file SET direct_fingerprint=fingerprint WHERE matched IS NULL',
    );
    batch.execute('ALTER TABLE fc_item ADD COLUMN measured INTEGER');
    batch.execute('''CREATE TABLE fc_playback(
      seq INTEGER PRIMARY KEY, server TEXT NOT NULL, playback TEXT NOT NULL,
      source TEXT NOT NULL, item TEXT NOT NULL, fingerprint TEXT NOT NULL,
      completed INTEGER NOT NULL DEFAULT 0, UNIQUE(server,playback))''');
    batch.execute(
      'CREATE INDEX fc_play_source ON fc_playback(server,source,seq)',
    );
    batch.execute('CREATE INDEX fc_play_item ON fc_playback(server,item,seq)');
    await batch.commit(noResult: true);
    // Older Android SQLite builds may not have JSON functions.
    var after = 0;
    while (true) {
      final rows = await db.rawQuery(
        'SELECT rowid,userdata FROM fc_item WHERE rowid>? AND userdata IS NOT NULL ORDER BY rowid LIMIT 200',
        [after],
      );
      if (rows.isEmpty) break;
      final migrate = db.batch();
      for (final row in rows) {
        after = row['rowid'] as int;
        final duration = _userData(row)['RunTimeTicks'];
        if (duration is int && duration > 0) {
          migrate.rawUpdate('UPDATE fc_item SET measured=? WHERE rowid=?', [
            duration,
            after,
          ]);
        }
      }
      await migrate.commit(noResult: true);
    }
  }

  static Future<T> _atomic<T>(
    DatabaseExecutor db,
    Future<T> Function(DatabaseExecutor) action,
  ) => db is Database ? db.transaction(action) : action(db);

  Future<void> removeServer(DatabaseExecutor db, String serverId) async {
    final batch = db.batch();
    for (final table in [
      'fc_playback',
      'fc_facet',
      'fc_link',
      'fc_item',
      'fc_file',
    ]) {
      batch.delete(table, where: 'server=?', whereArgs: [serverId]);
    }
    await batch.commit(noResult: true);
  }

  static String _id(String server, String type, Object key) =>
      sha256.convert(utf8.encode(jsonEncode([server, type, key]))).toString();

  static String _marks(int count) => List.filled(count, '?').join(',');

  static Json _file(String server, RemoteFile file) {
    if (!file.isVideo || file.path.isEmpty) {
      throw const FileFailure(FileError.unsafePath);
    }
    return {
      'server': server,
      'path': RemotePath.validate(file.path),
      'parent': file.parent,
      'source': _id(server, 'source', file.path),
      'payload': jsonEncode(file.toJson()),
      'fingerprint': file.fingerprint,
      'available': 1,
    };
  }

  Future<List<bool>> observe(
    DatabaseExecutor db,
    String serverId,
    String scanId,
    List<RemoteFile> videos,
    ScrapeMode mode,
  ) => _atomic(db, (tx) async {
    final needs = <bool>[];
    // Keep both SQLite bind counts and platform messages bounded.
    for (var offset = 0; offset < videos.length; offset += 200) {
      final chunk = videos.skip(offset).take(200).toList();
      final rows = await tx.rawQuery(
        '''
          SELECT path,matched,matched_fingerprint,locked FROM fc_file
          WHERE server=? AND path IN (${_marks(chunk.length)})''',
        [serverId, ...chunk.map((f) => f.path)],
      );
      final known = {for (final row in rows) row['path']: row};
      final batch = tx.batch();
      for (final file in chunk) {
        final values = _file(serverId, file)..['seen'] = scanId;
        final old = known[file.path];
        needs.add(
          old?['locked'] != 1 &&
              (old?['matched'] == null ||
                  mode == ScrapeMode.all ||
                  (mode == ScrapeMode.incremental &&
                      old?['matched_fingerprint'] != values['fingerprint'])),
        );
        if (old == null) {
          batch.insert('fc_file', values);
          known[file.path] = values;
        } else {
          batch.update(
            'fc_file',
            values,
            where: 'server=? AND path=?',
            whereArgs: [serverId, file.path],
          );
        }
      }
      await batch.commit(noResult: true);
    }
    return needs;
  });

  Future<void> finishScan(
    DatabaseExecutor db,
    String serverId,
    String scanId,
    String root, {
    required bool recursive,
  }) async {
    RemotePath.validate(root);
    // Binary half-open range: '/' immediately precedes '0'. LIKE would also
    // match siblings differing only in ASCII case.
    await db.rawUpdate(
      '''UPDATE fc_file SET available=0
      WHERE server=? AND available=1 AND (seen IS NULL OR seen<>?)
      ${!recursive
          ? 'AND parent=?'
          : root.isEmpty
          ? ''
          : 'AND path>=? AND path<?'}''',
      [
        serverId,
        scanId,
        if (!recursive)
          root
        else if (root.isNotEmpty) ...[
          '$root/',
          '${root}0',
        ],
      ],
    );
  }

  Future<Map<String, int>> folderCounts(
    String serverId,
    String parent, {
    bool includeParent = false,
  }) async {
    RemotePath.validate(parent);
    final prefix = parent.isEmpty ? '' : '$parent/';
    final rows = await (await _open()).rawQuery(
      '''
      SELECT CASE WHEN instr(rest,'/')>0 THEN substr(rest,1,instr(rest,'/')-1)
        END child,count(*) n FROM (
        SELECT substr(path,length(?)+1) rest FROM fc_file
        WHERE server=? AND available=1 AND matched IS NOT NULL
        ${parent.isEmpty ? '' : 'AND path>=? AND path<?'}
      ) GROUP BY child''',
      [
        prefix,
        serverId,
        if (parent.isNotEmpty) ...[prefix, '${parent}0'],
      ],
    );
    return {
      for (final r in rows)
        if (r['child'] != null) '$prefix${r['child']}': r['n'] as int,
      if (includeParent)
        parent: rows.fold<int>(0, (n, r) => n + (r['n'] as int)),
    };
  }

  static Future<Json?> _lookup(
    DatabaseExecutor db,
    String server,
    String path,
  ) async => (await db.query(
    'fc_file',
    where: 'server=? AND path=?',
    whereArgs: [server, RemotePath.validate(path)],
  )).firstOrNull;

  Future<bool> isLocked(String serverId, String path) async =>
      (await _lookup(await _open(), serverId, path))?['locked'] == 1;

  Future<void> unlock(DatabaseExecutor db, String serverId, String path) async {
    await db.rawUpdate(
      'UPDATE fc_file SET locked=0, revision=revision+1 WHERE server=? AND path=?',
      [serverId, RemotePath.validate(path)],
    );
  }

  /// The correction dialog needs a match, not a direct-play placeholder.
  Future<String?> itemForPath(String serverId, String path) async {
    final row = await _lookup(await _open(), serverId, path);
    if (row == null || row['available'] != 1) return null;
    return row['matched'] as String?;
  }

  /// Read a single snapshot of the file and all its playable links. The
  /// matched column alone omits direct plays and all but the first episode.
  Future<LinkedVideos?> linkedVideos(String serverId, String path) async =>
      (await _open()).transaction((tx) async {
        final row = await _lookup(tx, serverId, path);
        if (row == null || row['available'] != 1) return null;
        final file = RemoteFile.fromJson(
          object(jsonDecode(row['payload'] as String)),
        );
        final fingerprint = row['matched'] == null
            ? row['direct_fingerprint']
            : row['matched_fingerprint'];
        if (!file.isVideo ||
            file.path != path ||
            file.fingerprint != row['fingerprint'] ||
            fingerprint != null && fingerprint != file.fingerprint) {
          throw const FileFailure(FileError.changed);
        }
        final rows = await tx.rawQuery(
          '''
        SELECT i.* FROM fc_link l JOIN fc_item i
          ON i.server=l.server AND i.id=l.item
        WHERE l.server=? AND l.source=? AND i.kind IN ('Movie','Episode')
        ORDER BY i.sn,i.ep,i.id''',
          [serverId, row['source']],
        );
        if (rows.isEmpty) return null;
        if (fingerprint == null ||
            rows.any((r) => (r['direct'] == 1) != (row['matched'] == null))) {
          throw const FileFailure(FileError.changed);
        }
        return (file: file, items: await _project(tx, serverId, rows));
      });

  Future<RemoteFile> fileForSource(String serverId, String sourceId) async {
    final row = (await (await _open()).query(
      'fc_file',
      columns: ['payload'],
      where: 'server=? AND source=? AND available=1',
      whereArgs: [serverId, sourceId],
    )).firstOrNull;
    if (row == null) throw const FileFailure(FileError.notFound);
    return RemoteFile.fromJson(object(jsonDecode(row['payload'] as String)));
  }

  static void _link(Batch b, String server, String source, String id) {
    b.insert('fc_link', {
      'server': server,
      'source': source,
      'item': id,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  static void _put(
    Batch b,
    String server,
    String id,
    Json data, {
    bool direct = false,
  }) {
    final name = string(data['Name']);
    final row = <String, Object?>{
      'kind': data['Type'],
      'series': data['SeriesId'],
      'season': data['SeasonId'],
      'sn': data['Type'] == 'Season'
          ? data['IndexNumber']
          : data['ParentIndexNumber'],
      'ep': data['Type'] == 'Episode' ? data['IndexNumber'] : null,
      'direct': direct ? 1 : 0,
      'metadata': jsonEncode(data),
      'title': name.toLowerCase(),
      'search': [
        name,
        data['OriginalTitle'],
        data['SeriesName'],
      ].whereType<String>().join(' ').toLowerCase(),
      'year': data['ProductionYear'],
      'premiere': data['PremiereDate'],
      'rating': data['CommunityRating'],
      'critic': data['CriticRating'],
      'runtime': data['RunTimeTicks'],
    };
    // Metadata refreshes must never replace user state or creation times.
    b.insert('fc_item', {
      'server': server,
      'id': id,
      'created': DateTime.now().millisecondsSinceEpoch,
      ...row,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    b.update(
      'fc_item',
      row,
      where: 'server=? AND id=?',
      whereArgs: [server, id],
    );
    if (direct) return;
    b.delete('fc_facet', where: 'server=? AND item=?', whereArgs: [server, id]);
    for (final category in ['Genres', 'Tags', 'People', 'Years']) {
      final values = category == 'Years'
          ? [data['ProductionYear']]
          : data[category];
      if (values is! List) continue;
      final unique = <String>{};
      for (final entry in values) {
        final value = entry is Map
            ? entry[category == 'People' ? 'Id' : 'Name']
            : entry;
        if (value != null && '$value'.isNotEmpty) unique.add('$value');
      }
      for (final value in unique) {
        b.insert('fc_facet', {
          'server': server,
          'item': id,
          'category': category,
          'value': value,
        });
      }
    }
  }

  static void _direct(
    Batch batch,
    String server,
    String source,
    RemoteFile file,
  ) {
    _put(batch, server, source, {
      'Name': file.name,
      'Type': 'Movie',
      'FileDirect': true,
    }, direct: true);
    _link(batch, server, source, source);
  }

  Future<String> registerVideo(String serverId, RemoteFile file) async =>
      (await _open()).transaction((tx) async {
        final values = _file(serverId, file);
        final row = await _lookup(tx, serverId, file.path);
        if (row?['matched'] == null) {
          values['direct_fingerprint'] = file.fingerprint;
        }
        final batch = tx.batch();
        if (row == null) {
          batch.insert('fc_file', values);
        } else {
          batch.update(
            'fc_file',
            values,
            where: 'server=? AND path=?',
            whereArgs: [serverId, file.path],
          );
        }
        final source = values['source'] as String;
        final matched = row?['matched'] as String?;
        if (matched == null) _direct(batch, serverId, source, file);
        await batch.commit(noResult: true);
        return matched ?? source;
      });

  Future<void> unmatch(DatabaseExecutor db, String serverId, String path) =>
      _atomic(db, (tx) async {
        final row = await _lookup(tx, serverId, path);
        if (row == null) return;
        final source = row['source'] as String;
        final batch = tx.batch();
        batch.update(
          'fc_file',
          {
            'locked': 0,
            'matched': null,
            'matched_fingerprint': null,
            'revision': (row['revision'] as int) + 1,
            'direct_fingerprint': row['fingerprint'],
          },
          where: 'server=? AND source=?',
          whereArgs: [serverId, source],
        );
        batch.delete(
          'fc_link',
          where: 'server=? AND source=?',
          whereArgs: [serverId, source],
        );
        _direct(
          batch,
          serverId,
          source,
          RemoteFile.fromJson(object(jsonDecode(row['payload'] as String))),
        );
        await batch.commit(noResult: true);
      });

  Future<String?> match(
    DatabaseExecutor db,
    String serverId,
    RemoteFile file,
    MediaMatch match, {
    bool manual = false,
    bool locked = false,
  }) => _atomic(db, (tx) async {
    final row = await _lookup(tx, serverId, file.path);
    if (row == null) return null;
    final batch = tx.batch();
    final transfers = <_DirectTransfer>[];
    final playable = _stageMatch(
      transfers,
      batch,
      serverId,
      file,
      match,
      row,
      manual: manual,
      locked: locked,
    );
    if (playable != null) {
      await _mergeDirect(tx, batch, serverId, transfers);
      await batch.commit(noResult: true);
    }
    return playable;
  });

  static String? _stageMatch(
    List<_DirectTransfer> transfers,
    Batch batch,
    String serverId,
    RemoteFile file,
    MediaMatch match,
    Json row, {
    bool manual = false,
    bool locked = false,
    Map<String, Json>? parents,
  }) {
    if (row['server'] != serverId ||
        row['path'] != file.path ||
        row['available'] != 1 ||
        row['fingerprint'] != file.fingerprint ||
        (!manual && row['locked'] == 1)) {
      return null;
    }
    final source = row['source'] as String;
    final work = match.work;
    final tv = match.kind == MediaKind.tv;
    final workId = _id(serverId, tv ? 'series' : 'movie', match.tmdbId);
    batch.delete(
      'fc_link',
      where: 'server=? AND source=?',
      whereArgs: [serverId, source],
    );
    void add(String id, Json data, {bool parent = false}) {
      if (parent && parents != null) {
        parents[id] = data;
      } else {
        _put(batch, serverId, id, data);
      }
      _link(batch, serverId, source, id);
    }

    add(workId, {...work, 'ParentId': tv ? 'tvshows' : 'movies'}, parent: tv);
    String? playable = tv ? null : workId;
    final episodeIds = <String>{};
    if (tv) {
      final common = {
        'SeriesId': workId,
        'SeriesName': work['Name'],
        'SeriesPrimaryImageTag': object(work['ImageTags'])['Primary'],
        'ParentBackdropItemId': workId,
        'ParentBackdropImageTags': work['BackdropImageTags'],
      };
      final seasons = <int>{};
      for (final episode in match.episodes) {
        final sn = episode['ParentIndexNumber'] ?? match.season?['IndexNumber'];
        final ep = episode['IndexNumber'];
        if (sn is! int || ep is! int || sn < 0 || ep < 0) {
          throw const FileFailure(FileError.malformed);
        }
        final seasonId = _id(serverId, 'season', [match.tmdbId, sn]);
        if (seasons.add(sn)) {
          add(seasonId, {
            'Name': 'S$sn',
            if (match.season?['IndexNumber'] == sn) ...?match.season,
            ...common,
            'Type': 'Season',
            'IndexNumber': sn,
            'ParentId': workId,
          }, parent: true);
        }
        final id = _id(serverId, 'episode', [match.tmdbId, sn, ep]);
        playable ??= id;
        episodeIds.add(id);
        add(id, {
          ...episode,
          ...common,
          'Type': 'Episode',
          'ParentIndexNumber': sn,
          'ParentId': seasonId,
          'SeasonId': seasonId,
        });
      }
    }
    if (playable == null) throw const FileFailure(FileError.malformed);
    batch.update(
      'fc_file',
      {
        'matched': playable,
        'matched_fingerprint': file.fingerprint,
        'locked': locked ? 1 : 0,
        'revision': (row['revision'] as int) + 1,
      },
      where: 'server=? AND source=?',
      whereArgs: [serverId, source],
    );
    // Preserve an earlier direct play on first identification. An existing
    // work's progress wins when another version is discovered.
    if (row['matched'] == null &&
        row['direct_fingerprint'] == file.fingerprint) {
      batch.rawUpdate(
        'UPDATE fc_playback SET item=? WHERE server=? AND source=? AND item=? AND fingerprint=?',
        [playable, serverId, source, source, file.fingerprint],
      );
      transfers.add((source: source, first: playable, episodes: episodeIds));
    }
    return playable;
  }

  static const _historyFields = {
    'Played',
    'PlayCount',
    'PlaybackPositionTicks',
    'PlayedPercentage',
    'LastPlayedDate',
  };

  // Read both ends together before the staged writes. Only files with a
  // previous direct registration need this lookup, regardless of episode count.
  static Future<void> _mergeDirect(
    DatabaseExecutor tx,
    Batch batch,
    String server,
    List<_DirectTransfer> transfers,
  ) async {
    if (transfers.isEmpty) return;
    final ids = <String>{
      for (final t in transfers) ...[t.source, t.first, ...t.episodes],
    }.toList();
    final stored = <String, Json>{};
    for (var offset = 0; offset < ids.length; offset += 200) {
      final chunk = ids.skip(offset).take(200).toList();
      final rows = await tx.rawQuery(
        '''SELECT id,userdata FROM fc_item WHERE server=? AND userdata IS NOT NULL
           AND id IN (${_marks(chunk.length)})''',
        [server, ...chunk],
      );
      for (final row in rows) {
        stored[row['id'] as String] = _userData(row);
      }
    }

    // Existing playback (including an explicit unplayed mark) takes priority.
    // A favorite alone does not claim playback. If several direct versions
    // converge in one commit, take a single checkpoint, never sum their counts.
    final pending = <String, Json>{};
    int watched(Json data) =>
        DateTime.tryParse(string(data['LastPlayedDate']))
            ?.microsecondsSinceEpoch ??
        0;
    void offer(String id, Json data) {
      final existing = stored[id] ?? const <String, dynamic>{};
      if (_historyFields.any(existing.containsKey)) return;
      final prior = pending[id];
      if (prior != null &&
          _historyFields.any(prior.containsKey) &&
          (!_historyFields.any(data.containsKey) ||
              watched(prior) >= watched(data))) {
        return;
      }
      pending[id] = {...data, ...existing};
    }

    for (final t in transfers) {
      final data = stored[t.source];
      if (data == null) continue;
      offer(t.first, data);
      if (data['Played'] != true || number(data['PlayCount']) <= 0) continue;
      // No favorite, measured duration or other version-specific fields
      // should propagate from the first episode to its siblings.
      final history = {
        for (final key in _historyFields)
          if (data.containsKey(key)) key: data[key],
      };
      for (final id in t.episodes) {
        if (id != t.first) offer(id, history);
      }
    }
    for (final entry in pending.entries) {
      _saveUser(batch, server, entry.key, entry.value);
    }
  }

  /// A manual mark applies to one item. A completed playback applies to the
  /// playable entries backed by the actual selected file, not other versions.
  Future<void> patchUserData(
    String serverId,
    String itemId,
    Json patch, {
    String? sourceId,
    String? playbackId,
  }) async => (await _open()).transaction((tx) async {
    var target = itemId;
    final item = (await tx.query(
      'fc_item',
      columns: ['direct'],
      where: 'server=? AND id=?',
      whereArgs: [serverId, itemId],
    )).firstOrNull;
    if (item == null) throw const FileFailure(FileError.notFound);
    final direct = item['direct'] == 1;
    final source = sourceId ?? (direct ? itemId : null);
    final session = playbackId != null && playbackId.isNotEmpty;
    if (session && source == null) throw const FileFailure(FileError.notFound);
    final completed = session && patch['Played'] == true;
    if (source != null) {
      final file = (await tx.query(
        'fc_file',
        columns: ['matched', 'fingerprint', 'direct_fingerprint'],
        where: 'server=? AND source=? AND available=1',
        whereArgs: [serverId, source],
      )).firstOrNull;
      if (file == null) throw const FileFailure(FileError.notFound);
      if (direct) {
        if (source != itemId ||
            file['fingerprint'] != file['direct_fingerprint']) {
          return;
        }
        target = (file['matched'] as String?) ?? itemId;
      }
      final linked = await tx.rawQuery(
        'SELECT 1 FROM fc_link WHERE server=? AND source=? AND item=?',
        [serverId, source, target],
      );
      if (linked.isEmpty) return;
      if (session) {
        // First checkpoint establishes ordering. Repeated timer/stop writes
        // and callbacks from superseded sessions cannot count twice.
        await tx.insert('fc_playback', {
          'server': serverId,
          'playback': playbackId,
          'source': source,
          'item': target,
          'fingerprint': file['fingerprint'],
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        final current = await tx.rawQuery(
          '''
          SELECT seq FROM fc_playback p WHERE server=? AND playback=? AND
          source=? AND item=? AND fingerprint=? AND completed=0
          AND NOT EXISTS (SELECT 1 FROM fc_playback q WHERE q.server=p.server
            AND q.source=p.source AND q.seq>p.seq)
          AND NOT EXISTS (SELECT 1 FROM fc_playback q WHERE q.server=p.server
            AND q.item=p.item AND q.seq>p.seq)''',
          [serverId, playbackId, source, target, file['fingerprint']],
        );
        if (current.isEmpty) return;
        if (completed) {
          await tx.rawUpdate('UPDATE fc_playback SET completed=1 WHERE seq=?', [
            current.single['seq'],
          ]);
        }
      }
    }
    final rows = completed
        ? await tx.rawQuery(
            '''
          SELECT i.id,i.userdata FROM fc_item i JOIN fc_link l
          ON i.server=l.server AND i.id=l.item
          WHERE l.server=? AND l.source=? AND i.kind IN ('Movie','Episode')
          AND NOT EXISTS (SELECT 1 FROM fc_playback q WHERE q.server=i.server
            AND q.item=i.id AND q.seq>(SELECT seq FROM fc_playback WHERE server=? AND playback=?))''',
            [serverId, source, serverId, playbackId],
          )
        : await tx.query(
            'fc_item',
            columns: ['id', 'userdata'],
            where: 'server=? AND id=?',
            whereArgs: [serverId, target],
          );
    final batch = tx.batch();
    for (final row in rows) {
      final data = _userData(row);
      final plays = number(data['PlayCount']).toInt();
      if (row['id'] == target) {
        data.addAll(patch);
      } else if (patch.containsKey('LastPlayedDate')) {
        data['LastPlayedDate'] = patch['LastPlayedDate'];
      }
      if (completed) {
        data.addAll({
          'Played': true,
          'PlayCount': plays + 1,
          'PlaybackPositionTicks': 0,
          'PlayedPercentage': 100.0,
        });
      }
      _saveUser(batch, serverId, row['id'] as String, data);
    }
    await batch.commit(noResult: true);
  });

  static void _saveUser(Batch batch, String serverId, String id, Json data) {
    final date = DateTime.tryParse(string(data['LastPlayedDate']));
    final duration = data['RunTimeTicks'];
    batch.update(
      'fc_item',
      {
        'userdata': jsonEncode(data),
        'favorite': data['IsFavorite'] == true ? 1 : 0,
        'played': data['Played'] == true ? 1 : 0,
        'position': number(data['PlaybackPositionTicks']).toInt(),
        'plays': number(data['PlayCount']).toInt(),
        'last_played': date?.millisecondsSinceEpoch ?? 0,
        if (duration is int && duration > 0) 'measured': duration,
      },
      where: 'server=? AND id=?',
      whereArgs: [serverId, id],
    );
  }

  static Json _userData(Json row) => row['userdata'] == null
      ? {}
      : object(jsonDecode(row['userdata'] as String));

  static Future<List<MediaItem>> _project(
    DatabaseExecutor tx,
    String server,
    List<Json> rows,
  ) async {
    final ids = [
      for (final r in rows)
        if (r['kind'] == 'Episode' || r['kind'] == 'Movie') r['id'],
    ];
    final sources = <String, List<Json>>{};
    for (var offset = 0; offset < ids.length; offset += 200) {
      final chunk = ids.skip(offset).take(200).toList();
      final files = await tx.rawQuery(
        '''
        SELECT l.item,f.source,f.payload FROM fc_link l JOIN fc_file f
        ON f.server=l.server AND f.source=l.source
        WHERE l.server=? AND l.item IN (${_marks(chunk.length)}) AND f.available=1
        ORDER BY f.path''',
        [server, ...chunk],
      );
      for (final row in files) {
        final file = RemoteFile.fromJson(
          object(jsonDecode(row['payload'] as String)),
        );
        (sources[row['item'] as String] ??= []).add({
          'Id': row['source'],
          'Path': file.path,
          'Name': file.name,
          'Size': ?file.size,
          'Container': file.extension,
          'SupportsDirectPlay': true,
          'SupportsTranscoding': false,
          'Type': 'Default',
        });
      }
    }
    return rows.map((row) {
      final data = object(jsonDecode(row['metadata'] as String));
      final versions = sources[row['id']];
      final user = _userData(row);
      final runtime = row['measured'] ?? row['runtime'];
      return MediaItem({
        ...data,
        'Id': row['id'],
        'UserData': user,
        'DateCreated': DateTime.fromMillisecondsSinceEpoch(
          row['created'] as int,
          isUtc: true,
        ).toIso8601String(),
        'RunTimeTicks': ?runtime,
        if (versions != null) ...{
          'MediaType': 'Video',
          'Path': versions.first['Path'],
          'MediaSources': [
            for (final version in versions)
              {...version, 'RunTimeTicks': ?runtime},
          ],
        },
      });
    }).toList();
  }

  Future<MediaItem> item(String serverId, String itemId) async {
    if (itemId.isEmpty) throw const FileFailure(FileError.notFound);
    final result = await query(serverId, {
      'Ids': [itemId],
      'Limit': 1,
    });
    if (result.items.isEmpty) throw const FileFailure(FileError.notFound);
    return result.items.single;
  }

  Future<MediaPage> query(String serverId, Json params) async =>
      (await _open()).transaction((tx) async {
        final q = _Selection(serverId, params);
        final start = _integer(params['StartIndex'], 0);
        final limit = _integer(params['Limit'], -1);
        final count =
            (await tx.rawQuery(
                  'SELECT count(*) n FROM ${q.from}',
                  q.args,
                )).single['n']
                as int;
        if (count <= start || limit == 0) {
          return MediaPage([], count, hasMore: start < count);
        }
        final rows = await tx.rawQuery(
          'SELECT i.* FROM ${q.from} ORDER BY ${q.order} LIMIT ? OFFSET ?',
          [...q.args, limit, start],
        );
        return MediaPage(
          await _project(tx, serverId, rows),
          count,
          hasMore: start + rows.length < count,
        );
      });

  static int _integer(Object? value, int fallback) {
    final n = int.tryParse('$value');
    return n == null || n < 0 ? fallback : n;
  }

  Future<Json> filters(String serverId, String parent, String types) async {
    final q = _Selection(serverId, {
      'ParentId': parent,
      'IncludeItemTypes': types,
    });
    final facets = await (await _open()).rawQuery('''
      SELECT DISTINCT a.category,a.value FROM fc_facet a JOIN
      (SELECT i.server,i.id FROM ${q.from}) visible
      ON a.server=visible.server AND a.item=visible.id
      WHERE a.category IN ('Genres','Tags','Years')
      ORDER BY a.value COLLATE NOCASE''', q.args);
    return {
      for (final key in ['Genres', 'Tags', 'Years'])
        key: [
          for (final row in facets)
            if (row['category'] == key) row['value'],
        ],
    };
  }
}

/// Only called with revision-checked rows read in the current transaction.
/// Keep the last accepted metadata for each series and season, just as
/// sequential matches would. Links and playable state remain per source.
extension ScrapeCatalogWrites on FileCatalog {
  Future<Map<String, String>> writeScannedMatches(
    Transaction tx,
    String serverId,
    Iterable<(RemoteFile, MediaMatch, Json)> matches,
    void Function() check,
  ) async {
    final batch = tx.batch();
    final transfers = <_DirectTransfer>[];
    final parents = <String, Json>{};
    final items = <String, String>{};
    for (final (file, match, row) in matches) {
      check();
      final path = RemotePath.validate(file.path);
      final id = FileCatalog._stageMatch(
        transfers,
        batch,
        serverId,
        file,
        match,
        row,
        parents: parents,
      );
      if (id != null) items[path] = id;
    }
    if (items.isNotEmpty) {
      check();
      for (final entry in parents.entries) {
        FileCatalog._put(batch, serverId, entry.key, entry.value);
      }
      await FileCatalog._mergeDirect(tx, batch, serverId, transfers);
      check();
      await batch.commit(noResult: true);
    }
    return items;
  }
}

class _Selection {
  final args = <Object?>[];
  final _where = <String>[];
  String _tables = 'fc_item i';
  late final String order;
  String get from => "$_tables WHERE ${_where.join(' AND ')}";

  static String _visible(String alias) => '''EXISTS(
    SELECT 1 FROM fc_link l JOIN fc_file f ON f.server=l.server AND f.source=l.source
    WHERE l.server=$alias.server AND l.item=$alias.id AND f.available=1)''';

  _Selection(String server, Json params) {
    List<String> parts(String key, [String separator = ',']) {
      final value = params[key];
      final items = value is List ? value : string(value).split(separator);
      return items.map((e) => '$e').where((s) => s.isNotEmpty).toSet().toList();
    }

    void where(String sql, [List<Object?> values = const []]) {
      _where.add(sql);
      args.addAll(values);
    }

    final next = params['FileNextUp'] == true;
    final history = params['FileHistory'] == true;
    final resume = params['FileResume'] == true;
    final ids = parts('Ids');
    final types = parts('IncludeItemTypes');
    final parent = string(params['ParentId']);
    if (next) {
      // Select one successor per series, excluding series whose next
      // episode is already in Resume. No window functions on old Android.
      _tables =
          '''
        (SELECT e.server,e.series,max(e.last_played) recent FROM fc_item e
          WHERE e.server=? AND e.kind='Episode' AND e.played=1 AND ${_visible('e')}
          GROUP BY e.server,e.series) w
        JOIN fc_item prev ON prev.server=w.server AND prev.id=(
          SELECT p.id FROM fc_item p WHERE p.server=w.server AND p.series=w.series
            AND p.kind='Episode' AND p.played=1 AND p.last_played=w.recent AND ${_visible('p')}
          ORDER BY p.sn DESC,p.ep DESC LIMIT 1)
        JOIN fc_item i ON i.server=w.server AND i.id=(
          SELECT n.id FROM fc_item n WHERE n.server=w.server AND n.series=w.series
            AND n.kind='Episode' AND n.played=0
            AND (n.sn>prev.sn OR (n.sn=prev.sn AND n.ep>prev.ep))
            AND ${_visible('n')} ORDER BY n.sn,n.ep LIMIT 1)
      ''';
      args.add(server);
      where('i.position=0');
    }
    where('i.server=?', [server]);
    if (ids.isNotEmpty) {
      where('i.id IN (${FileCatalog._marks(ids.length)})', ids);
    } else if (params.containsKey('Ids') && params['Ids'] != null) {
      where('0');
    } else if (!history && !resume) {
      where('i.direct=0');
    }
    if (types.isNotEmpty) {
      where('i.kind IN (${FileCatalog._marks(types.length)})', types);
    }
    if (params['FileSeasons'] == true) where("i.kind='Season'");
    if (parent == 'tvshows' &&
        types.isEmpty &&
        !history &&
        !resume &&
        !next &&
        ids.isEmpty) {
      where("i.kind='Series'");
    }
    if (parent == 'movies') {
      where("i.kind='Movie'");
    } else if (parent == 'tvshows') {
      where("i.kind IN ('Series','Season','Episode')");
    } else if (parent.isNotEmpty) {
      where('(i.series=? OR i.season=?)', [parent, parent]);
    }
    if (history) {
      where("i.kind IN ('Movie','Episode') AND (i.played=1 OR i.position>0)");
    }
    if (resume) {
      where("i.kind IN ('Movie','Episode') AND i.position>0 AND i.played=0");
    }
    for (final filter in parts('Filters')) {
      switch (filter) {
        case 'IsFavorite':
          where('i.favorite=1');
        case 'IsPlayed':
          where('i.played=1');
        case 'IsUnplayed':
          where('i.played=0');
        case 'IsResumable':
          where('i.position>0 AND i.played=0');
      }
    }
    final search = string(params['SearchTerm']).trim().toLowerCase();
    if (search.isNotEmpty) {
      final escaped = search
          .replaceAll('!', '!!')
          .replaceAll('%', '!%')
          .replaceAll('_', '!_');
      where("i.search LIKE ? ESCAPE '!'", ['%$escaped%']);
    }
    for (final key in ['Genres', 'Tags', 'Years', 'PersonIds']) {
      final values = parts(key, key == 'Genres' || key == 'Tags' ? '|' : ',');
      if (values.isEmpty) continue;
      where(
        '''EXISTS(SELECT 1 FROM fc_facet a WHERE a.server=i.server AND a.item=i.id
        AND a.category=? AND a.value IN (${FileCatalog._marks(values.length)}))''',
        [key == 'PersonIds' ? 'People' : key, ...values],
      );
    }
    where(_visible('i'));
    final sorts = parts('SortBy');
    final directions = string(params['SortOrder']).split(',');
    final terms = <String>[];
    if (next) terms.add('w.recent DESC');
    for (var i = 0; i < sorts.length; i++) {
      final field = _columns[sorts[i]];
      if (field == null) continue;
      final direction = directions.elementAtOrNull(i) ?? directions.first;
      terms.add(
        "$field ${direction.toLowerCase() == 'descending' ? 'DESC' : 'ASC'}",
      );
    }
    if (terms.isEmpty && (history || resume)) terms.add('i.last_played DESC');
    order = [...terms, 'i.title', 'i.id'].join(',');
  }

  static const _columns = {
    'IsFolder': "i.kind IN ('Series','Season')",
    'SortName': 'i.title',
    'Name': 'i.title',
    'DateCreated': 'i.created',
    'ProductionYear': 'i.year',
    'PremiereDate': 'i.premiere',
    'CommunityRating': 'i.rating',
    'CriticRating': 'i.critic',
    'DatePlayed': 'i.last_played',
    'PlayCount': 'i.plays',
    'Runtime': 'coalesce(i.measured,i.runtime)',
    'RunTimeTicks': 'coalesce(i.measured,i.runtime)',
    'ParentIndexNumber': 'i.sn',
    'IndexNumber': 'coalesce(i.ep,i.sn)',
  };
}
