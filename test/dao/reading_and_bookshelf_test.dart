import 'dart:io';

import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/service/book.dart';
import 'package:anx_reader/service/md5_service.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Books extends BookDao {
  _Books(this.db);
  final Database db;
  @override
  Future<Database> get database async => db;
}

void main() {
  test(
      'batch duplicates, same filenames, reimport and restore preserve originals and edits',
      () async {
    sqfliteFfiInit();
    final db =
        await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    final dao = _Books(db);
    await db.execute(createBookSQL);
    await db
        .execute('ALTER TABLE tb_books ADD COLUMN group_id INTEGER DEFAULT 0');
    await db.execute('ALTER TABLE tb_books ADD COLUMN file_md5 TEXT');
    await db.execute('ALTER TABLE tb_books ADD COLUMN rating REAL');
    final dir = await Directory.systemTemp.createTemp('anx-import-');
    final originalPath = documentPath;
    documentPath = dir.path;
    addTearDown(() async {
      documentPath = originalPath;
      await dir.delete(recursive: true);
    });
    await getFileDir().create();
    final files = <File>[];
    for (final text in ['one', 'two', 'one']) {
      final folder = await dir.createTemp();
      files.add(await File('${folder.path}/book.epub').writeAsString(text));
    }
    final check = await MD5Service.checkImportFiles(
        [...files.map((f) => f.path), '${dir.path}/missing'],
        books: dao);
    expect(check.map((c) => c.isDuplicate), [false, false, true, false]);
    final hash = check.first.md5!;
    await saveBook(files.first, 'Title', 'Author', 'Summary', hash, '',
        books: dao);
    final added = (await dao.getBookByMd5(hash))!;
    expect(added.description, 'Summary');
    expect(await File(added.fileFullPath).readAsString(), 'one');
    await dao.updateBook(added.copyWith(
        title: 'Edited',
        groupId: 8,
        isDeleted: true,
        lastReadPosition: 'anchor',
        readingPercentage: 0.4));
    final restore =
        await MD5Service.checkImportFiles([files.last.path], books: dao);
    expect(restore.single.isDuplicate, isFalse);
    await saveBook(files.last, 'New', 'Other', '', hash, '', books: dao);
    final restored = (await dao.selectBooks()).single;
    expect(restored.id, added.id);
    expect(restored.isDeleted, isFalse);
    expect(restored.title, 'Edited');
    expect(restored.description, 'Summary');
    expect(restored.groupId, 8);
    expect(restored.readingPercentage, 0.4);
    expect(restored.lastReadPosition, 'anchor');
    expect(await Future.wait(files.map((f) => f.readAsString())),
        ['one', 'two', 'one']);

    await dao.updateBook(restored.copyWith(isDeleted: true));
    final active = await dao.insertBook(restored.copyWith(id: -1));
    expect((await dao.getBookByMd5(hash))!.id, active);
    expect(
        (await MD5Service.checkImportFiles([files.first.path], books: dao))
            .single
            .isDuplicate,
        isTrue);
  });

  test('grouping preserves first occurrence and keeps ungrouped books separate',
      () {
    final input = [0, 3, 2, 0, 2, 3]
        .asMap()
        .entries
        .map((e) => Book.mock().copyWith(id: e.key, groupId: e.value))
        .toList();
    final groups = BookList().groupBooks(input);
    expect([
      for (final group in groups) [for (final b in group) b.id]
    ], [
      [0],
      [1, 5],
      [2, 4],
      [3]
    ]);
  });
  test(
      'position writes preserve edits and moving a group updates all its members',
      () async {
    sqfliteFfiInit();
    final db =
        await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    final books = _Books(db);
    await db.execute(createBookSQL);
    await db
        .execute('ALTER TABLE tb_books ADD COLUMN group_id INTEGER DEFAULT 0');
    await db.execute(createGroupSQL);
    expect(await books.hasActiveBooks(), isFalse);
    await db.insert('tb_groups', {'id': 7});
    for (var id = 1; id <= 3; id++) {
      await db
          .insert('tb_books', {'id': id, 'title': 'edited', 'is_deleted': 0});
    }
    expect(await books.hasActiveBooks(), isTrue);
    await db.update('tb_books', {'is_deleted': 1});
    expect(await books.hasActiveBooks(), isFalse);
    await db.update('tb_books', {'is_deleted': 0});
    await books.changeGroup([1, 2], 7);
    await books.updatePosition(1, 'chapter', 0.32, DateTime(2026));
    final rows = await db.query('tb_books', orderBy: 'id');
    expect(rows.map((e) => e['group_id']), [7, 7, 0]);
    expect(rows.first['title'], 'edited');
    expect(rows.first['last_read_position'], 'chapter');
    expect(rows.first['reading_percentage'], 0.32);
    await books.dissolveGroup(7);
    expect(await db.query('tb_groups'), isEmpty);
    expect((await db.query('tb_books')).map((e) => e['group_id']), [0, 0, 0]);
  });
  test('streaming digest matches byte digest for multi-chunk and empty files',
      () async {
    final dir = await Directory.systemTemp.createTemp('anx-hash-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/import.epub');
    for (final n in [0, 170003]) {
      final bytes = List<int>.generate(n, (i) => i % 256);
      await file.writeAsBytes(bytes);
      expect(await MD5Service.calculateFileMd5(file.path),
          md5.convert(bytes).toString());
    }
  });
}
