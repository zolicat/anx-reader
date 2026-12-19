import 'dart:async';
import 'dart:io';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  Future<Database> open() =>
      databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);

  test('concurrent startup opens once, close waits, then a new request reopens',
      () async {
    final ready = Completer<void>();
    var count = 0;
    final connection = DatabaseConnection(() async {
      count++;
      await ready.future;
      return open();
    });
    addTearDown(connection.close);
    final all = List.generate(12, (_) => connection.get());
    expect(all.toSet(), hasLength(1));
    final closing = connection.close();
    expect(connection.close(), same(closing));
    final next = connection.get();
    expect(count, 1);
    ready.complete();
    final first = await all.first;
    await closing;
    expect(first.isOpen, isFalse);
    expect((await next).isOpen, isTrue);
    expect(connection.get(), completion(same(await next)));
    expect(count, 2);
  });

  test('a failed open can be retried', () async {
    var count = 0;
    final db = DatabaseConnection(() {
      if (count++ == 0) throw StateError('fixture');
      return open();
    });
    addTearDown(db.close);
    await expectLater(db.get(), throwsStateError);
    expect((await db.get()).isOpen, isTrue);
    expect(count, 2);
  });

  test(
      'fresh v7 schema is complete before use and existing files are untouched',
      () async {
    final previous = documentPath;
    final dir = await Directory.systemTemp.createTemp('anx-new-db-');
    documentPath = dir.path;
    addTearDown(() async {
      documentPath = previous;
      await dir.delete(recursive: true);
    });
    final shelf = await getFileDir().create(recursive: true);
    final file = await File(p.join(shelf.path, 'sample with spaces.epub'))
        .writeAsString('fixture');
    final db = await databaseFactoryFfiNoIsolate.openDatabase(
        p.join(dir.path, 'fixture.db'),
        options: OpenDatabaseOptions(
            version: currentDbVersion,
            onCreate: (db, version) =>
                DBHelper().onUpgradeDatabase(db, 0, version)));
    addTearDown(db.close);
    expect(await db.getVersion(), currentDbVersion);
    expect(await db.rawQuery('PRAGMA quick_check'), [
      {'quick_check': 'ok'}
    ]);
    expect((await db.query('tb_groups')).single['id'], 0);
    expect(
        await db.query('tb_books', columns: ['group_id', 'rating', 'file_md5']),
        isEmpty);
    expect(await db.query('tb_notes', columns: ['reader_note']), isEmpty);
    expect(await file.readAsString(), 'fixture');
  });
}
