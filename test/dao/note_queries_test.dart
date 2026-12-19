import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/dao/search_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Notes extends BookNoteDao {
  _Notes(this.db);
  final Database db;
  @override
  Future<Database> get database async => db;
}

class _Books extends BookDao {
  _Books(this.db);
  final Database db;
  @override
  Future<Database> get database async => db;
}

void main() {
  late Database db;
  late _Notes notes;
  late SearchRepository search;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    for (final sql in [
      createBookSQL,
      createNoteSQL,
      createReadingTimeSQL,
      'ALTER TABLE tb_notes ADD COLUMN reader_note TEXT'
    ]) {
      await db.execute(sql);
    }
    notes = _Notes(db);
    search = SearchRepository(books: _Books(db), notes: notes);
    for (final id in [1, 2, 3]) {
      await db.insert('tb_books', {
        'id': id,
        'title': '书$id',
        'is_deleted': id == 3 ? 1 : 0,
        'create_time': '2025-01-01',
        'update_time': '2025-01-01'
      });
    }
  });
  tearDown(() => db.close());

  Future<void> note(
      int id, int book, String type, String field, String date) async {
    await db.insert('tb_notes', {
      'id': id,
      'book_id': book,
      'type': type,
      'cfi': 'anchor-$id',
      'update_time': date,
      field: '中文词'
    });
  }

  test('search treats wildcards literally and limits only active notes',
      () async {
    await db.update('tb_books', {'title': '100%!_done'}, where: 'id = 1');
    await note(1, 1, 'highlight', 'content', '2025-03-01');
    await note(2, 2, 'bookmark', 'chapter', '2025-03-02');
    await note(3, 3, 'highlight', 'chapter', '2025-03-03');
    await db.update('tb_notes', {'reader_note': '100%!_done'}, where: 'id = 1');
    for (final query in ['%', '_', '!', '%!_']) {
      final result = await search.search(query);
      expect(result.books.single.id, 1);
      expect(result.noteHits.single.noteId, 1);
    }
    expect((await search.search('中文词', limit: 1)).noteHits.single.noteId, 2);
    expect(
        await notes.searchBookNotesAdvanced(types: ["reader's note"]), isEmpty);
  });

  test('summary keeps counts, zero durations, archived books, and ranking',
      () async {
    expect(await notes.selectBookNoteSummaries(), isEmpty);
    await note(1, 1, 'highlight', 'content', '2025-01-01');
    await note(2, 1, 'bookmark', 'content', '2025-01-01');
    await note(3, 2, 'underline', 'content', '2025-01-01');
    await note(4, 3, 'highlight', 'content', '2025-01-01');
    await note(5, 3, 'review', 'content', '2025-01-01');
    await note(6, 0, 'highlight', 'content', '2025-01-01');
    for (final value in [12, 18]) {
      await db.insert('tb_reading_time', {'book_id': 1, 'reading_time': value});
    }
    final rows = await notes.selectBookNoteSummaries();
    expect([for (final r in rows) (r.book.id, r.numberOfNotes, r.readingTime)],
        [(1, 2, 30), (3, 1, 0), (2, 1, 0)]);
    await note(7, 99, 'highlight', 'content', '2025-01-01');
    await expectLater(notes.selectBookNoteSummaries(), throwsStateError);
  });

  test('Chinese search groups by latest hit and loads original anchors by ID',
      () async {
    await note(1, 1, 'highlight', 'content', '2025-03-02');
    await note(2, 2, 'bookmark', 'reader_note', '2025-03-03');
    await note(3, 1, 'underline', 'chapter', '2025-03-03');
    await note(4, 3, 'highlight', 'chapter', '2025-03-04');
    await note(5, 2, 'review', 'chapter', '2025-03-05');
    final result = await search.search(' 中文词 ');
    expect([for (final hit in result.noteHits) (hit.book.id, hit.noteId)],
        [(2, 2), (1, 3), (1, 1)]);
    expect((await search.search('书')).books.map((b) => b.id),
        unorderedEquals([1, 2]));
    expect((await search.search('   ')).noteHits, isEmpty);
    expect(
        (await search.search('中文词', bookId: 1, limit: 1))
            .noteHits
            .single
            .noteId,
        3);
    await db.delete('tb_notes', where: 'id = ?', whereArgs: [2]);
    final page = await search.loadNotes([2, 3]);
    expect(page.single.cfi, 'anchor-3');
  });
}
