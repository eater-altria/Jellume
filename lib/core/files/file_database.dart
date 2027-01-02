import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../apple_tv.dart';
import 'file_catalog.dart';
import 'file_source.dart';

/// The media index is not part of the existing encrypted server backup.
/// On tvOS the only writable location for a database is the cache directory.
class FileDatabase {
  FileDatabase({this.path, this.factory});
  final String? path;
  final DatabaseFactory? factory;
  Future<Database>? _opening;
  Future<void>? _closing;

  Future<Database> open() {
    if (_closing != null) throw const FileFailure(FileError.storage);
    return _opening ??= _connect().onError((Object error, StackTrace stack) {
      _opening = null;
      throw const FileFailure(FileError.storage);
    });
  }

  static const _storage = MethodChannel('app.altriayu.jellume/storage');

  Future<String> _path({bool create = false}) async {
    var destination = path;
    if (destination == null) {
      final folder = isAppleTv
          ? (await getApplicationCacheDirectory()).path
          : Platform.isIOS
          ? await _storage.invokeMethod<String>('fileLibraryDirectory', create)
          : await (factory ?? databaseFactory).getDatabasesPath();
      if (folder == null || folder.isEmpty) {
        throw const FileFailure(FileError.storage);
      }
      destination = '$folder/jellume-files.db';
    }
    return destination;
  }

  Future<bool> exists() async =>
      (factory ?? databaseFactory).databaseExists(await _path());

  Future<Database> _connect() async {
    return (factory ?? databaseFactory).openDatabase(
      await _path(create: true),
      options: OpenDatabaseOptions(
        version: 2,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys=ON');
          // SQLite returns the new value. tvOS rejects result rows on execute.
          await db.rawQuery('PRAGMA secure_delete=ON');
        },
        onCreate: (db, version) => _migrate(db, 0, version),
        onUpgrade: _migrate,
        onDowngrade: (db, old, next) =>
            throw const FileFailure(FileError.storage),
      ),
    );
  }

  /// sqflite runs each migration and user_version update in one transaction.
  /// A future schema adds a step here, never deleting an older library.
  static Future<void> _migrate(Database db, int old, int next) async {
    if (old < 1 && next >= 1) {
      await FileCatalog.create(db);
      final batch = db.batch();
      for (final sql in const [
        '''CREATE TABLE file_roots (
             server TEXT NOT NULL, path TEXT NOT NULL, PRIMARY KEY(server,path))''',
        '''CREATE TABLE scrape_task (
             id TEXT PRIMARY KEY, server TEXT NOT NULL, root TEXT NOT NULL,
             options TEXT NOT NULL, state TEXT NOT NULL, created INTEGER NOT NULL,
             started INTEGER, finished INTEGER, current TEXT, error TEXT,
             enumerated INTEGER NOT NULL DEFAULT 0, retry_of TEXT,
             scanned INTEGER NOT NULL DEFAULT 0, total INTEGER NOT NULL DEFAULT 0,
             success INTEGER NOT NULL DEFAULT 0, failed INTEGER NOT NULL DEFAULT 0,
             skipped INTEGER NOT NULL DEFAULT 0, pending INTEGER NOT NULL DEFAULT 0,
             directory_errors INTEGER NOT NULL DEFAULT 0)''',
        'CREATE INDEX scrape_order ON scrape_task(state,created)',
        'CREATE INDEX scrape_server ON scrape_task(server,created)',
        '''CREATE TABLE scrape_directory (
             task TEXT NOT NULL REFERENCES scrape_task(id) ON DELETE CASCADE,
             path TEXT NOT NULL, parent TEXT, done INTEGER NOT NULL DEFAULT 0,
             error TEXT, PRIMARY KEY(task,path))''',
        'CREATE INDEX scrape_queue ON scrape_directory(task,done)',
        'CREATE INDEX scrape_children ON scrape_directory(task,parent)',
        '''CREATE TABLE scrape_video (
             task TEXT NOT NULL REFERENCES scrape_task(id) ON DELETE CASCADE,
             path TEXT NOT NULL, parent TEXT, payload TEXT NOT NULL, result TEXT, item TEXT,
             revision INTEGER NOT NULL DEFAULT 0,
             error TEXT, PRIMARY KEY(task,path))''',
        'CREATE INDEX scrape_result ON scrape_video(task,result)',
        'CREATE INDEX scrape_result_page ON scrape_video(task,result,path)',
        'CREATE INDEX scrape_parent ON scrape_video(task,parent)',
      ]) {
        batch.execute(sql);
      }
      // A result belongs to one physical video. Keep the aggregate correct
      // even if an interrupted batch is replayed or a user corrects a match.
      for (final insert in [true, false]) {
        final op = insert ? 'INSERT' : 'UPDATE OF result';
        final updates = <String>[
          if (insert) 'total=total+1',
          for (final column in ['success', 'failed', 'pending', 'skipped'])
            "$column=$column+(NEW.result IS '$column')"
                "${insert ? '' : "-(OLD.result IS '$column')"}",
        ];
        batch.execute('''CREATE TRIGGER count_${insert ? 'new' : 'changed'}
          AFTER $op ON scrape_video BEGIN
          UPDATE scrape_task SET ${updates.join(',')} WHERE id=NEW.task;
          END''');
      }
      batch.execute(
        '''CREATE TRIGGER count_discard AFTER DELETE ON scrape_video BEGIN
        UPDATE scrape_task SET total=total-1, success=success-(OLD.result IS 'success'),
          failed=failed-(OLD.result IS 'failed'), skipped=skipped-(OLD.result IS 'skipped'),
          pending=pending-(OLD.result IS 'pending') WHERE id=OLD.task;
        END''',
      );
      await batch.commit(noResult: true);
    }
    if (old < 2 && next >= 2) {
      if (old == 1) {
        // Development builds of v1 existed both before and after the
        // playback schema landed. Fresh installs already have these fields.
        final files = await db.rawQuery('PRAGMA table_info(fc_file)');
        if (files.isNotEmpty && !files.any((c) => c['name'] == 'revision')) {
          await FileCatalog.upgradePlayback(db);
        }
        final videos = await db.rawQuery('PRAGMA table_info(scrape_video)');
        if (videos.isNotEmpty) {
          if (!videos.any((c) => c['name'] == 'revision')) {
            await db.execute(
              'ALTER TABLE scrape_video ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
            );
          }
          await db.execute(
            'CREATE INDEX IF NOT EXISTS scrape_result_page ON scrape_video(task,result,path)',
          );
        }
      }
      // Null is valid for older checkpoints and servers without stable IDs.
      await db.execute(
        'ALTER TABLE scrape_directory ADD COLUMN remote_id TEXT',
      );
    }
  }

  // Service disposal and account or fixture cleanup can race. Every caller
  // must wait for SQLite to release the handle before deleting its directory.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final db = await _opening;
    if (db != null) await db.close();
  }
}
