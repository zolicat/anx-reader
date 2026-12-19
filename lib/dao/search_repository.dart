import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/models/search_result_data.dart';

class SearchRepository {
  SearchRepository({BookDao? books, BookNoteDao? notes})
      : _books = books ?? bookDao,
        _notes = notes ?? bookNoteDao;
  final BookDao _books;
  final BookNoteDao _notes;

  Future<SearchResultData> search(
    String keyword, {
    int? bookId,
    DateTime? from,
    DateTime? to,
    int? limit,
  }) async {
    final query = keyword.trim();
    if (query.isEmpty) {
      return SearchResultData.empty;
    }

    final books = await _books.searchBooks(query);
    final notes = await _notes.searchNoteIds(
      query,
      bookId: bookId,
      from: from,
      to: to,
      limit: limit,
    );

    final notesByBookId = <int, List<int>>{};
    for (final note in notes) {
      notesByBookId.putIfAbsent(note.bookId, () => []).add(note.id);
    }

    final relatedBookIds = notesByBookId.keys.toList(growable: false);
    final relatedBooks = await _books.selectBooksByIds(relatedBookIds);
    final relatedBookMap = {
      for (final book in relatedBooks) book.id: book,
    };

    final hits = <SearchNoteHit>[];
    for (final group in notesByBookId.entries) {
      final book = relatedBookMap[group.key];
      if (book == null) continue;
      for (final id in group.value) {
        hits.add((book: book, noteId: id));
      }
    }
    return SearchResultData(books: books, noteHits: hits);
  }

  Future<List<BookNote>> loadNotes(List<int> ids) =>
      _notes.selectNotesByIds(ids);
}
