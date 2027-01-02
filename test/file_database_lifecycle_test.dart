import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:sqflite/sqflite.dart';

class _Factory extends Fake implements DatabaseFactory {
  final opened = Completer<Database>();
  @override
  Future<Database> openDatabase(String path, {OpenDatabaseOptions? options}) =>
      opened.future;
}

class _Database extends Fake implements Database {
  final released = Completer<void>();
  int calls = 0;
  @override
  Future<void> close() {
    calls++;
    return released.future;
  }
}

void main() {
  test(
    'concurrent shutdown waits for a pending open and the same SQLite close',
    () async {
      final factory = _Factory();
      final database = _Database();
      final files = FileDatabase(path: 'test-db', factory: factory);
      final opening = files.open();
      final disposal = files.close();
      var cleanup = false;
      final other = files.close().then((_) => cleanup = true);
      expect(files.open, throwsA(isA<FileFailure>()));
      factory.opened.complete(database);
      expect(await opening, same(database));
      await Future<void>.delayed(Duration.zero);
      expect(database.calls, 1);
      expect(cleanup, isFalse);
      database.released.complete();
      await disposal;
      await other;
      expect(cleanup, isTrue);
      await files.close();
      expect(database.calls, 1);
    },
  );
}
