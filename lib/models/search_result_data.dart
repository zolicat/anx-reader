import 'package:anx_reader/models/book.dart';

typedef SearchNoteHit = ({Book book, int noteId});

class SearchResultData {
  const SearchResultData({required this.books, required this.noteHits});
  final List<Book> books;
  final List<SearchNoteHit> noteHits;
  static const empty = SearchResultData(books: [], noteHits: []);
}
