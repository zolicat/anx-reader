import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/tag.dart';
import 'package:anx_reader/enums/sort_field.dart';
import 'package:anx_reader/enums/sort_order.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/providers/book_filters.dart';
import 'package:anx_reader/providers/tags.dart'
    show kNoTagFilterId, tagSelectionProvider;
import 'package:lpinyin/lpinyin.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'book_list.g.dart';

@riverpod
class BookList extends _$BookList {
  List<List<Book>> groupBooks(List<Book> books) {
    final groupedBooks = <List<Book>>[];
    final groups = <int, List<Book>>{};
    for (final book in books) {
      if (book.groupId == 0) {
        groupedBooks.add([book]);
      } else {
        groups.putIfAbsent(book.groupId, () {
          final group = <Book>[];
          groupedBooks.add(group);
          return group;
        }).add(book);
      }
    }
    return groupedBooks;
  }

  List<Book> sortBooks(List<Book> books) {
    final keys = <String, String>{};
    String key(String value) => keys.putIfAbsent(value, () {
          try {
            return PinyinHelper.getPinyin(value,
                format: PinyinFormat.WITHOUT_TONE);
          } catch (_) {
            return value;
          }
        });
    final field = Prefs().sortField;
    final ascending = Prefs().sortOrder == SortOrderEnum.ascending;
    books.sort((a, b) {
      int compareResult;
      switch (field) {
        case SortFieldEnum.title:
          compareResult = key(a.title).compareTo(key(b.title));
          break;
        case SortFieldEnum.author:
          compareResult = key(a.author).compareTo(key(b.author));
          break;
        case SortFieldEnum.lastReadTime:
          compareResult = a.updateTime.compareTo(b.updateTime);
          break;
        case SortFieldEnum.progress:
          compareResult = a.readingPercentage.compareTo(b.readingPercentage);
          break;
        case SortFieldEnum.importTime:
          compareResult = a.createTime.compareTo(b.createTime);
          break;
      }
      return ascending ? compareResult : -compareResult;
    });
    return books;
  }

  bool _matchesStatus(Book book, ReadingStatusFilter status) {
    const notStartThreshold = 0.02;
    const finishedThreshold = 0.98;
    switch (status) {
      case ReadingStatusFilter.none:
        return true;
      case ReadingStatusFilter.finished:
        return book.readingPercentage >= finishedThreshold;
      case ReadingStatusFilter.reading:
        return book.readingPercentage > notStartThreshold &&
            book.readingPercentage < finishedThreshold;
      case ReadingStatusFilter.notStarted:
        return book.readingPercentage <= notStartThreshold;
    }
  }

  Future<List<List<Book>>> _buildWithFilters({String? query}) async {
    final status = ref.watch(readingStatusFilterNotifierProvider);
    final selectedTags = ref.watch(tagSelectionProvider);

    final books = await bookDao.selectNotDeleteBooks();
    final filteredByQuery = query == null || query.isEmpty
        ? books
        : books
            .where(
              (book) =>
                  book.title.contains(query) || book.author.contains(query),
            )
            .toList();

    final filteredByStatus =
        filteredByQuery.where((book) => _matchesStatus(book, status)).toList();

    List<Book> filteredByTags = filteredByStatus;
    if (selectedTags.isNotEmpty) {
      final tagMap = await bookTagDao.bookIdToTagIds(
          bookIds: filteredByStatus.map((b) => b.id).toList());
      if (selectedTags.contains(kNoTagFilterId)) {
        // Filter books without any tags
        filteredByTags = filteredByStatus.where((book) {
          final tags = tagMap[book.id];
          return tags == null || tags.isEmpty;
        }).toList();
      } else {
        // Filter books that contain all selected tags
        filteredByTags = filteredByStatus.where((book) {
          final tags = tagMap[book.id];
          if (tags == null || tags.isEmpty) return false;
          return selectedTags.every((id) => tags.contains(id));
        }).toList();
      }
    }

    final sortedBooks = sortBooks(filteredByTags);
    return groupBooks(sortedBooks);
  }

  @override
  Future<List<List<Book>>> build() async {
    return _buildWithFilters();
  }

  Future<void> refresh() async {
    state = AsyncData(await _buildWithFilters());
  }

  Future<void> moveBook(Book data, int groupId, {Book? target}) async {
    await ref.read(groupDaoProvider.notifier).insertGroup(groupId);
    await bookDao
        .changeGroup([data.id, if (target != null) target.id], groupId);
    await refresh();
  }

  Future<void> dissolveGroup(List<Book> books) async {
    if (books.isEmpty || books.first.groupId == 0) return;
    await bookDao.dissolveGroup(books.first.groupId);
    ref.invalidate(groupDaoProvider);
    await refresh();
  }

  Future<void> removeFromGroup(Book book) async {
    await bookDao.changeGroup([book.id], 0);
    await refresh();
  }

  void reorder(List<List<Book>> books) {
    state = AsyncData(books);
  }

  void moveBookToTop(int bookId) {
    var groups = state.value!.map((group) {
      if (group.any((book) => book.id == bookId)) {
        return [
          group.firstWhere((book) => book.id == bookId),
          ...group.where((b) => b.id != bookId)
        ];
      }
      return group;
    }).toList();

    state = AsyncData([
      groups.firstWhere((group) => group.any((book) => book.id == bookId)),
      ...groups.where((group) => group.every((book) => book.id != bookId))
    ]);
  }

  Future<void> search(String? value) async {
    state = AsyncData(await _buildWithFilters(query: value));
  }
}
