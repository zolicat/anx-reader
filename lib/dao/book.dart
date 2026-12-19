import 'dart:math' as math;

import 'package:anx_reader/dao/base_dao.dart';
import 'package:anx_reader/models/book.dart';

class BookDao extends BaseDao {
  BookDao();

  static const String table = 'tb_books';

  Future<int> save(Book book) async {
    if (book.id != -1) {
      await updateBook(book);
      return book.id;
    }
    return insert(table, book.toMap());
  }

  Future<int> insertBook(Book book) => save(book);

  Future<void> changeGroup(List<int> ids, int groupId) async {
    if (ids.isEmpty) return;
    final placeholders = List.filled(ids.length, '?').join(',');
    await update(
        table,
        {
          'group_id': groupId,
          'update_time': DateTime.now().toIso8601String(),
        },
        where: 'id IN ($placeholders)',
        whereArgs: ids);
  }

  Future<void> dissolveGroup(int groupId) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
          table,
          {
            'group_id': 0,
            'update_time': DateTime.now().toIso8601String(),
          },
          where: 'group_id = ?',
          whereArgs: [groupId]);
      await txn.delete('tb_groups', where: 'id = ?', whereArgs: [groupId]);
    });
  }

  Future<void> updatePosition(
      int id, String cfi, double percentage, DateTime time) async {
    await update(
        table,
        {
          'last_read_position': cfi,
          'reading_percentage': percentage,
          'update_time': time.toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [id]);
  }

  Future<void> updateBook(Book book) async {
    book.updateTime = DateTime.now();
    await update(
      table,
      book.toMap(),
      where: 'id = ?',
      whereArgs: [book.id],
    );
  }

  Future<List<Book>> selectBooks({bool includeDeleted = true}) {
    return queryList(
      table,
      mapper: Book.fromDb,
      where: includeDeleted ? null : 'is_deleted = 0',
      orderBy: 'update_time DESC',
    );
  }

  Future<List<Book>> selectNotDeleteBooks() {
    return selectBooks(includeDeleted: false);
  }

  Future<Book> selectBookById(int id) async {
    final book = await querySingle(
      table,
      mapper: Book.fromDb,
      where: 'id = ?',
      whereArgs: [id],
    );

    if (book == null) {
      throw StateError('Book with id $id not found');
    }
    return book;
  }

  Future<bool> hasActiveBooks() async {
    final db = await database;
    return (await db.query(table,
            columns: ['id'], where: 'is_deleted = 0', limit: 1))
        .isNotEmpty;
  }

  Future<List<String>> getCurrentBooks() async {
    final books = await selectNotDeleteBooks();
    return books.map((book) => book.filePath).toList(growable: false);
  }

  Future<List<String>> getCurrentCover() async {
    final books = await selectNotDeleteBooks();
    return books.map((book) => book.coverPath).toList(growable: false);
  }

  Future<List<Book>> selectAllBooks() {
    return selectBooks();
  }

  Future<Book?> getBookByMd5(String md5) {
    return querySingle(
      table,
      mapper: Book.fromDb,
      where: 'file_md5 = ?',
      whereArgs: [md5],
      orderBy: 'is_deleted ASC, update_time DESC, id DESC',
    );
  }

  /// Reimport changes the stored files without overwriting edits or progress.
  Future<void> replaceBookFiles(
      int id, String filePath, String? coverPath) async {
    await update(
        table,
        {
          'file_path': filePath,
          if (coverPath != null) 'cover_path': coverPath,
          'is_deleted': 0,
          'update_time': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [id]);
  }

  Future<List<Book>> searchBooks(String keyword) async {
    final query = keyword.trim();
    if (query.isEmpty) {
      return const [];
    }

    final pattern = containsPattern(query);
    return queryList(
      table,
      mapper: Book.fromDb,
      where:
          "is_deleted = 0 AND (title LIKE ? ESCAPE '!' OR author LIKE ? ESCAPE '!')",
      whereArgs: [pattern, pattern],
      orderBy: 'update_time DESC',
    );
  }

  Future<List<Book>> selectBooksByIds(List<int> ids) async {
    final books = <Book>[];
    final unique = ids.toSet().toList();
    const batchSize = 500;
    for (var i = 0; i < unique.length; i += batchSize) {
      final batch = unique.sublist(i, math.min(i + batchSize, unique.length));
      final placeholders = List.filled(batch.length, '?').join(',');
      books.addAll(await rawQueryList(
        'SELECT * FROM $table WHERE is_deleted = 0 AND id IN ($placeholders)',
        arguments: batch,
        mapper: Book.fromDb,
      ));
    }
    return books;
  }

  Future<void> updateBookMd5(int bookId, String md5) {
    return update(
      table,
      {
        'file_md5': md5,
        'update_time': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [bookId],
    );
  }

  Future<List<Book>> getBooksWithoutMd5() {
    return queryList(
      table,
      mapper: Book.fromDb,
      where: "is_deleted = 0 AND (file_md5 IS NULL OR file_md5 = '')",
      orderBy: 'update_time DESC',
    );
  }
}

final bookDao = BookDao();
