import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../http_transport.dart';
import '../models.dart';
import 'file_catalog.dart';
import 'file_database.dart';
import 'file_source.dart';
import 'metadata_models.dart';
import 'scrape_models.dart';

DateTime? _date(Object? value) => value is int
    ? DateTime.fromMicrosecondsSinceEpoch(value, isUtc: true)
    : null;
int get _now => DateTime.now().microsecondsSinceEpoch;

ScrapeTask _task(Json row) => ScrapeTask(
  id: row['id'],
  serverId: row['server'],
  root: row['root'],
  options: ScrapeOptions.fromJson(object(jsonDecode(row['options']))),
  status: ScrapeStatus.values.byName(row['state']),
  created: _date(row['created'])!,
  started: _date(row['started']),
  finished: _date(row['finished']),
  scanned: row['scanned'],
  total: row['total'],
  success: row['success'],
  failed: row['failed'],
  skipped: row['skipped'],
  pending: row['pending'],
  directoryErrors: row['directory_errors'],
  enumerated: row['enumerated'] == 1,
  current: row['current'],
  error: row['error'],
);

typedef ScrapeOutcome = ({
  RemoteFile file,
  MediaMatch? match,
  ResultKind result,
  String? error,
});

/// SQLite is the queue, not just a snapshot of a queue owned by a widget.
/// A directory stays pending until every batch has committed. If the process
/// dies, replay is idempotent by (task,path). No network await holds a lock.
class ScrapeStore {
  ScrapeStore(this.database, this.catalog);
  final FileDatabase database;
  final FileCatalog catalog;

  Future<void> restore(Set<String> validServers) async {
    final db = await database.open();
    await db.transaction((tx) async {
      final owners = await tx.rawQuery(
        '''SELECT server FROM file_roots
        UNION SELECT server FROM scrape_task UNION SELECT server FROM fc_file''',
      );
      for (final row in owners) {
        if (!validServers.contains(row['server'])) {
          await _delete(tx, row['server'] as String);
        }
      }
      await tx.rawUpdate(
        """UPDATE scrape_task SET state='interrupted',current=NULL
        WHERE state IN ('scanning','scraping')""",
      );
    });
  }

  Future<void> _delete(DatabaseExecutor db, String serverId) async {
    await db.delete('scrape_task', where: 'server=?', whereArgs: [serverId]);
    await db.delete('file_roots', where: 'server=?', whereArgs: [serverId]);
    await catalog.removeServer(db, serverId);
  }

  Future<void> delete(String serverId) async =>
      (await database.open()).transaction((tx) => _delete(tx, serverId));

  Future<List<String>> roots(String serverId) async => [
    for (final row in await (await database.open()).query(
      'file_roots',
      columns: ['path'],
      where: 'server=?',
      whereArgs: [serverId],
      orderBy: 'path',
    ))
      row['path'] as String,
  ];

  Future<void> setRoot(String serverId, String root, bool enabled) async {
    RemotePath.validate(root);
    final db = await database.open();
    if (enabled) {
      await db.insert('file_roots', {
        'server': serverId,
        'path': root,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    } else {
      await db.delete(
        'file_roots',
        where: 'server=? AND path=?',
        whereArgs: [serverId, root],
      );
    }
  }

  Future<List<ScrapeTask>> tasks() async =>
      (await (await database.open()).query(
        'scrape_task',
        orderBy: 'created DESC,rowid DESC',
      )).map(_task).toList();

  Future<ScrapeTask> task(String id, [DatabaseExecutor? executor]) async {
    final db = executor ?? await database.open();
    final row = (await db.query(
      'scrape_task',
      where: 'id=?',
      whereArgs: [id],
    )).firstOrNull;
    if (row == null) throw const Cancelled();
    return _task(row);
  }

  Future<ScrapeTask> enqueue(
    String serverId,
    String root,
    ScrapeOptions options, {
    ScrapeTask? retry,
  }) async {
    RemotePath.validate(root);
    return (await database.open()).transaction((tx) async {
      final active = await tx.rawQuery(
        """SELECT * FROM scrape_task WHERE server=?
        AND state IN ('queued','scanning','scraping','interrupted','paused')""",
        [serverId],
      );
      for (final row in active) {
        final t = _task(row);
        if (root == t.root &&
            row['options'] == jsonEncode(options.toJson()) &&
            row['retry_of'] == retry?.id) {
          return t;
        }
        if (root == t.root ||
            (options.recursive && RemotePath.contains(root, t.root)) ||
            (t.options.recursive && RemotePath.contains(t.root, root))) {
          throw const FormatException('此目录已有刮削任务，请先完成或取消该任务');
        }
      }
      final id = const Uuid().v4();
      await tx.insert('scrape_task', {
        'id': id,
        'server': serverId,
        'root': root,
        'options': jsonEncode(options.toJson()),
        'created': _now,
        'state': ScrapeStatus.queued.name,
        'retry_of': ?retry?.id,
      });
      await tx.insert('file_roots', {
        'server': serverId,
        'path': root,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      if (retry == null) {
        await tx.insert('scrape_directory', {'task': id, 'path': root});
      } else {
        if (retry.serverId != serverId ||
            !retry.terminal ||
            retry.root != root) {
          throw const Cancelled();
        }
        await tx.rawInsert(
          """INSERT INTO scrape_directory(task,path)
          SELECT ?,path FROM scrape_directory WHERE task=? AND error IS NOT NULL""",
          [id, retry.id],
        );
        await tx.rawInsert(
          """INSERT INTO scrape_video(task,path,payload,revision,result)
          SELECT ?,v.path,v.payload,v.revision,CASE
            WHEN f.available=1 AND f.revision=v.revision AND f.locked=0
              AND f.payload=v.payload
              AND (f.matched IS NULL OR ?='all' OR
                (?='incremental' AND f.matched_fingerprint IS NOT f.fingerprint))
            THEN NULL ELSE 'skipped' END
          FROM scrape_video v LEFT JOIN fc_file f ON f.server=? AND f.path=v.path
          WHERE v.task=? AND v.result='failed'""",
          [id, options.mode.name, options.mode.name, serverId, retry.id],
        );
        final failedDirs = await tx.rawQuery(
          'SELECT 1 FROM scrape_directory WHERE task=? LIMIT 1',
          [id],
        );
        final count = (await task(id, tx)).total;
        if (count == 0 && failedDirs.isEmpty) {
          if (retry.status != ScrapeStatus.failed) throw const Cancelled();
          await tx.insert('scrape_directory', {'task': id, 'path': root});
        } else {
          await tx.update(
            'scrape_task',
            {'scanned': count},
            where: 'id=?',
            whereArgs: [id],
          );
        }
      }
      return task(id, tx);
    });
  }

  Future<ScrapeTask> start(String id) async {
    final db = await database.open();
    return db.transaction((tx) async {
      final count = await tx.rawUpdate(
        """UPDATE scrape_task SET
        state=CASE enumerated WHEN 0 THEN 'scanning' ELSE 'scraping' END,
        started=COALESCE(started,?), current=NULL, error=NULL
        WHERE id=? AND state IN ('queued','interrupted')""",
        [_now, id],
      );
      if (count != 1) throw const Cancelled();
      return task(id, tx);
    });
  }

  /// Recover a durable checkpoint after a storage error prevented the
  /// worker from recording its final state. Called only with no live owner.
  Future<ScrapeTask> recover(String id) async {
    final db = await database.open();
    await db.rawUpdate(
      """UPDATE scrape_task SET state='interrupted',current=NULL
      WHERE id=? AND state IN ('scanning','scraping')""",
      [id],
    );
    return task(id);
  }

  /// Bound snapshots per server without evicting resumable tasks. A single
  /// very large scan always retains its most recent complete result set.
  Future<List<String>> prune(String serverId) async {
    return (await database.open()).transaction((tx) async {
      final rows = await tx.rawQuery(
        """SELECT id,total FROM scrape_task
        WHERE server=? AND state IN ('completed','partiallyCompleted','failed','cancelled')
        ORDER BY finished DESC,created DESC,rowid DESC""",
        [serverId],
      );
      var kept = 0;
      final discard = <String>[];
      for (final (index, row) in rows.indexed) {
        kept += row['total'] as int;
        if (index >= 50 || (index > 0 && kept > 100000)) {
          discard.add(row['id'] as String);
        }
      }
      if (discard.isNotEmpty) {
        final batch = tx.batch();
        for (final id in discard) {
          batch.delete('scrape_task', where: 'id=?', whereArgs: [id]);
        }
        await batch.commit(noResult: true);
      }
      return discard;
    });
  }

  /// Derive the final status in the same transaction as the state change.
  /// A manual edit can have committed since the last worker published.
  Future<ScrapeTask> complete(String id, RequestScope scope) =>
      _transition(id, null, scope: scope);

  /// Only the current execution can finish a task. A late worker must never
  /// overwrite a user's pause/cancel, including during the final transaction.
  Future<ScrapeTask> transition(
    String id,
    ScrapeStatus next, {
    String? error,
    RequestScope? scope,
  }) async {
    return _transition(id, next, error: error, scope: scope);
  }

  Future<ScrapeTask> _transition(
    String id,
    ScrapeStatus? requested, {
    String? error,
    RequestScope? scope,
  }) async {
    final valid = switch (requested) {
      null => "'scraping'",
      ScrapeStatus.queued => "'paused','interrupted'",
      ScrapeStatus.paused => "'queued','scanning','scraping','interrupted'",
      ScrapeStatus.interrupted => "'scanning','scraping'",
      ScrapeStatus.cancelled =>
        "'queued','scanning','scraping','interrupted','paused'",
      ScrapeStatus.failed => "'scanning','scraping'",
      ScrapeStatus.completed || ScrapeStatus.partiallyCompleted => "'scraping'",
      _ => throw StateError('Invalid task transition'),
    };
    return (await database.open()).transaction((tx) async {
      scope?.check();
      final checkpoint = requested == null ? await task(id, tx) : null;
      final next = requested ?? checkpoint!.outcome;
      if (checkpoint != null && checkpoint.processed != checkpoint.total) {
        throw const FileFailure(FileError.storage);
      }
      final affected = await tx.update(
        'scrape_task',
        {
          'state': next.name,
          'current': null,
          'error': error ?? checkpoint?.error,
          if (next.terminal) 'finished': _now,
        },
        where: 'id=? AND state IN ($valid)',
        whereArgs: [id],
      );
      scope?.check();
      final result = await task(id, tx);
      if (affected == 0 && result.status != next) throw const Cancelled();
      if ((next == ScrapeStatus.completed ||
              next == ScrapeStatus.partiallyCompleted) &&
          result.processed != result.total) {
        throw const FileFailure(FileError.storage);
      }
      return result;
    });
  }

  Future<List<String>> directories(String id, int limit) async => [
    for (final row in await (await database.open()).rawQuery(
      '''SELECT d.path FROM scrape_directory d
         WHERE d.task=? AND d.done=0 AND (d.parent IS NULL OR EXISTS (
           SELECT 1 FROM scrape_directory p WHERE p.task=d.task
             AND p.path=d.parent AND p.done=1))
         ORDER BY d.rowid LIMIT ?''',
      [id, limit],
    ))
      row['path'] as String,
  ];

  Future<int> directoryCount(String id) async =>
      Sqflite.firstIntValue(
        await (await database.open()).rawQuery(
          'SELECT count(*) FROM scrape_directory WHERE task=?',
          [id],
        ),
      ) ??
      0;

  /// A folder alias is a cycle only if its target is in the current path.
  /// Distinct sibling folders sharing the same file ID remain independent.
  Future<Set<String>> ancestorIds(String id, String path) async {
    if (path.isEmpty) return const {};
    final ancestors = <String>[];
    var ancestor = '';
    for (final name in RemotePath.segments(path)) {
      ancestor = ancestor.isEmpty ? name : '$ancestor/$name';
      ancestors.add(ancestor);
    }
    final marks = List.filled(ancestors.length, '?').join(',');
    final rows = await (await database.open()).rawQuery(
      'SELECT remote_id FROM scrape_directory WHERE task=? '
      'AND remote_id IS NOT NULL AND path IN ($marks)',
      [id, ...ancestors],
    );
    return {for (final row in rows) row['remote_id'] as String};
  }

  Future<void> _guard(
    DatabaseExecutor db,
    String id,
    ScrapeStatus phase,
    RequestScope scope,
  ) async {
    scope.check();
    if ((await db.rawQuery('SELECT 1 FROM scrape_task WHERE id=? AND state=?', [
      id,
      phase.name,
    ])).isEmpty) {
      throw const Cancelled();
    }
    scope.check();
  }

  Future<void> scanBatch(
    ScrapeTask t,
    List<RemoteFile> entries,
    RequestScope scope,
  ) async {
    final videos = entries.where((file) => file.isVideo).toList();
    final directories = entries.where(
      (file) => file.isDirectory && t.options.recursive,
    );
    if (videos.isEmpty && directories.isEmpty) return;
    await (await database.open()).transaction((tx) async {
      await _guard(tx, t.id, ScrapeStatus.scanning, scope);
      if (videos.isNotEmpty) {
        final marks = List.filled(videos.length, '?').join(',');
        final rows = await tx.rawQuery(
          'SELECT path FROM scrape_video WHERE task=? AND path IN ($marks)',
          [t.id, ...videos.map((f) => f.path)],
        );
        final existing = rows.map((r) => r['path']).toSet();
        videos.removeWhere((f) => !existing.add(f.path));
      }
      final needs = await catalog.observe(
        tx,
        t.serverId,
        t.id,
        videos,
        t.options.mode,
      );
      final batch = tx.batch();
      for (final dir in directories) {
        batch.insert('scrape_directory', {
          'task': t.id,
          'path': dir.path,
          'parent': dir.parent,
          'remote_id': ?dir.remoteId,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      for (final (index, file) in videos.indexed) {
        batch.rawInsert(
          '''INSERT INTO scrape_video(task,path,parent,payload,revision,result)
           SELECT ?,path,parent,payload,revision,? FROM fc_file WHERE server=? AND path=?''',
          [
            t.id,
            needs[index] ? null : ResultKind.skipped.name,
            t.serverId,
            file.path,
          ],
        );
      }
      await batch.commit(noResult: true);
      scope.check();
    });
  }

  /// Re-enumeration may see a different directory after a process restart.
  /// Only reset the uncommitted directory, keeping completed siblings intact.
  Future<int> beginDirectory(
    ScrapeTask t,
    String path,
    RequestScope scope,
  ) async {
    return (await database.open()).transaction((tx) async {
      await _guard(tx, t.id, ScrapeStatus.scanning, scope);
      final prior = await tx.rawQuery(
        'SELECT 1 FROM scrape_directory WHERE task=? AND path=? AND done=0',
        [t.id, path],
      );
      if (prior.isEmpty) throw const Cancelled();
      final removed = await tx.delete(
        'scrape_directory',
        where: 'task=? AND parent=? AND done=0',
        whereArgs: [t.id, path],
      );
      final discarded = await tx.delete(
        'scrape_video',
        where: 'task=? AND parent=?',
        whereArgs: [t.id, path],
      );
      if (discarded > 0) {
        await tx.rawUpdate(
          'UPDATE fc_file SET seen=NULL WHERE server=? AND parent=? AND seen=?',
          [t.serverId, path, t.id],
        );
      }
      scope.check();
      return removed;
    });
  }

  Future<ScrapeTask> finishDirectory(
    ScrapeTask t,
    String path,
    int files,
    RequestScope scope, {
    String? error,
  }) async {
    return (await database.open()).transaction((tx) async {
      await _guard(tx, t.id, ScrapeStatus.scanning, scope);
      final changed = await tx.update(
        'scrape_directory',
        {'done': 1, 'error': error},
        where: 'task=? AND path=? AND done=0',
        whereArgs: [t.id, path],
      );
      if (changed != 1) throw const Cancelled();
      await tx.rawUpdate(
        '''UPDATE scrape_task SET scanned=scanned+?,
        directory_errors=directory_errors+?,error=COALESCE(error,?),current=? WHERE id=?''',
        [files, error == null ? 0 : 1, error, path, t.id],
      );
      scope.check();
      return task(t.id, tx);
    });
  }

  Future<ScrapeTask> finishScan(ScrapeTask t, RequestScope scope) async {
    return (await database.open()).transaction((tx) async {
      await _guard(tx, t.id, ScrapeStatus.scanning, scope);
      final rows = await tx.rawQuery(
        'SELECT retry_of,directory_errors FROM scrape_task WHERE id=?',
        [t.id],
      );
      if (rows.single['directory_errors'] == 0) {
        // A retry may have enumerated just the failed subtrees. Never
        // sweep siblings or a root for a retry of individual videos.
        final roots = rows.single['retry_of'] == null
            ? [t.root]
            : (await tx.rawQuery(
                'SELECT path FROM scrape_directory WHERE task=? AND parent IS NULL AND done=1',
                [t.id],
              )).map((r) => r['path'] as String);
        for (final root in roots) {
          await catalog.finishScan(
            tx,
            t.serverId,
            t.id,
            root,
            recursive: t.options.recursive,
          );
        }
      }
      await tx.update(
        'scrape_task',
        {'state': ScrapeStatus.scraping.name, 'enumerated': 1, 'current': null},
        where: 'id=?',
        whereArgs: [t.id],
      );
      scope.check();
      return task(t.id, tx);
    });
  }

  Future<List<RemoteFile>> videos(String id, int limit) async => [
    for (final row in await (await database.open()).query(
      'scrape_video',
      columns: ['payload'],
      where: 'task=? AND result IS NULL',
      whereArgs: [id],
      orderBy: 'rowid',
      limit: limit,
    ))
      RemoteFile.fromJson(object(jsonDecode(row['payload'] as String))),
  ];

  Future<ScrapeTask> current(String id, String path, RequestScope scope) async {
    scope.check();
    final db = await database.open();
    await db.rawUpdate(
      """UPDATE scrape_task SET current=? WHERE id=?
      AND state IN ('scanning','scraping')""",
      [path, id],
    );
    scope.check();
    return task(id);
  }

  Future<ScrapeTask> commit(
    ScrapeTask t,
    List<ScrapeOutcome> outcomes,
    RequestScope scope,
  ) async {
    return (await database.open()).transaction((tx) async {
      await _guard(tx, t.id, ScrapeStatus.scraping, scope);
      final marks = List.filled(outcomes.length, '?').join(',');
      final rows = await tx.rawQuery(
        '''SELECT f.server,f.path,f.source,f.revision,f.available,f.locked,
                  f.fingerprint,f.matched,f.direct_fingerprint
        FROM fc_file f
        JOIN scrape_video v ON f.path=v.path AND f.revision=v.revision
        WHERE v.task=? AND f.server=? AND f.locked=0 AND f.available=1
        AND f.path IN ($marks)''',
        [t.id, t.serverId, ...outcomes.map((o) => o.file.path)],
      );
      final current = {for (final row in rows) row['path']: row};
      final matched = await catalog.writeScannedMatches(tx, t.serverId, [
        for (final outcome in outcomes)
          if (outcome.match case final match?)
            if (current[outcome.file.path] case final row?)
              (outcome.file, match, row),
      ], scope.check);
      for (final outcome in outcomes) {
        scope.check();
        final path = outcome.file.path;
        String? item;
        var result = outcome.result;
        if (!current.containsKey(path)) {
          result = ResultKind.skipped;
        } else if (outcome.match != null) {
          item = matched[path];
          if (item == null) result = ResultKind.skipped;
        }
        final changed = await tx.update(
          'scrape_video',
          {
            'result': result.name,
            'item': item,
            'error': result == ResultKind.skipped ? null : outcome.error,
          },
          where: 'task=? AND path=? AND result IS NULL',
          whereArgs: [t.id, path],
        );
        if (changed != 1) throw const Cancelled();
      }
      scope.check();
      return task(t.id, tx);
    });
  }

  Future<List<ScrapeResult>> results(
    String id,
    ResultKind kind, {
    int offset = 0,
    int limit = 50,
  }) async {
    final rows = await (await database.open()).rawQuery(
      '''
      SELECT v.path,v.error,0 AS directory,COALESCE(f.matched,v.item) AS item,
        COALESCE(f.locked,0) AS locked
      FROM scrape_video v INNER JOIN scrape_task t ON t.id=v.task
      LEFT JOIN fc_file f ON f.server=t.server AND f.path=v.path
      WHERE v.task=? AND v.result=?
      ${kind == ResultKind.failed ? '''UNION ALL SELECT path,error,1,NULL,0
        FROM scrape_directory WHERE task=? AND error IS NOT NULL''' : ''}
      ORDER BY directory DESC,1 LIMIT ? OFFSET ?''',
      [
        id,
        kind.name,
        if (kind == ResultKind.failed) id,
        limit.clamp(1, 200),
        offset.clamp(0, 1 << 31),
      ],
    );
    return [
      for (final row in rows)
        ScrapeResult(
          taskId: id,
          path: row['path'] as String,
          kind: kind,
          itemId: row['item'] as String?,
          error: row['error'] as String?,
          locked: row['locked'] == 1,
          directory: row['directory'] == 1,
        ),
    ];
  }

  Future<(ScrapeTask, String?)> edit(
    ScrapeResult result,
    RequestScope scope, {
    MediaMatch? match,
    bool locked = false,
    bool unlock = false,
  }) async {
    return (await database.open()).transaction((tx) async {
      scope.check();
      final t = await task(result.taskId, tx);
      final args = [result.taskId, result.path];
      final row = (await tx.rawQuery(
        '''SELECT v.payload,f.fingerprint FROM scrape_video v
        LEFT JOIN fc_file f ON f.server=? AND f.path=v.path AND f.available=1
        WHERE v.task=? AND v.path=? AND v.result IS NOT NULL''',
        [t.serverId, ...args],
      )).firstOrNull;
      if (row == null || result.directory) {
        throw const FileFailure(FileError.notFound);
      }
      final file = RemoteFile.fromJson(
        object(jsonDecode(row['payload'] as String)),
      );
      if (row['fingerprint'] != file.fingerprint) {
        throw const FileFailure(FileError.changed);
      }
      String? item;
      if (unlock) {
        await catalog.unlock(tx, t.serverId, file.path);
      } else {
        if (match == null) {
          await catalog.unmatch(tx, t.serverId, file.path);
        } else {
          item = await catalog.match(
            tx,
            t.serverId,
            file,
            match,
            manual: true,
            locked: locked,
          );
          if (item == null) throw const FileFailure(FileError.changed);
        }
        await tx.update(
          'scrape_video',
          {
            'result': item == null
                ? ResultKind.pending.name
                : ResultKind.success.name,
            'item': item,
            'error': item == null ? '已解除匹配' : null,
          },
          where: 'task=? AND path=?',
          whereArgs: args,
        );
      }
      scope.check();
      var updated = await task(t.id, tx);
      if (updated.terminal &&
          updated.status != ScrapeStatus.cancelled &&
          updated.processed == updated.total) {
        final clean =
            updated.failed + updated.pending + updated.directoryErrors == 0;
        await tx.update(
          'scrape_task',
          {
            'state':
                (clean
                        ? ScrapeStatus.completed
                        : ScrapeStatus.partiallyCompleted)
                    .name,
            if (clean) 'error': null,
          },
          where: 'id=?',
          whereArgs: [t.id],
        );
        updated = await task(t.id, tx);
      }
      return (updated, item);
    });
  }
}
