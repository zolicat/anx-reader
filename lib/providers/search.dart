import 'package:anx_reader/dao/search_repository.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/models/search_result_data.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final searchRepositoryProvider = Provider<SearchRepository>((ref) {
  return SearchRepository();
});

final searchQueryProvider = StateProvider.autoDispose<String>((ref) => '');

final searchResultProvider =
    FutureProvider.autoDispose<SearchResultData>((ref) async {
  final query = ref.watch(searchQueryProvider);
  final repository = ref.watch(searchRepositoryProvider);
  final trimmed = query.trim();

  if (trimmed.isEmpty) {
    return SearchResultData.empty;
  }

  return repository.search(trimmed);
});

const searchNotePageSize = 32;

final searchNotePageProvider = FutureProvider.autoDispose
    .family<Map<int, BookNote>, int>((ref, page) async {
  final repository = ref.watch(searchRepositoryProvider);
  final result = await ref.watch(searchResultProvider.future);
  final start = page * searchNotePageSize;
  final ids = result.noteHits
      .skip(start)
      .take(searchNotePageSize)
      .map((hit) => hit.noteId)
      .toList();
  final notes = await repository.loadNotes(ids);
  return {for (final note in notes) note.id!: note};
});
