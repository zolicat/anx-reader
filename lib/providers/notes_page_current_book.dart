import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/current_notes_detail.dart';
import 'package:anx_reader/providers/notes_statistics.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'notes_page_current_book.g.dart';

@riverpod
class NotesPageCurrentBook extends _$NotesPageCurrentBook {
  @override
  Future<CurrentNotesDetail?> build() async {
    final books = await ref.watch(bookIdAndNotesProvider.future);
    if (books.isEmpty) return null;
    final first = books.first;
    return CurrentNotesDetail(
        book: first.book, numberOfNotes: first.numberOfNotes);
  }

  void setData(Book book, int number) {
    state =
        AsyncValue.data(CurrentNotesDetail(book: book, numberOfNotes: number));
  }
}
