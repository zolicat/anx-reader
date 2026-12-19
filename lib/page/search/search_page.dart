import 'package:anx_reader/l10n/generated/L10n.dart';
import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/search_result_data.dart';
import 'package:anx_reader/providers/search.dart';
import 'package:anx_reader/service/book.dart';
import 'package:anx_reader/utils/error_handler.dart';
import 'package:anx_reader/widgets/book_notes/book_note_tile.dart';
import 'package:anx_reader/widgets/bookshelf/book_item.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, this.openBook = pushToReadingPage});
  final Future<void> Function(WidgetRef, BuildContext, Book, {String? cfi})
      openBook;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _focusNode = FocusNode();
    _controller.addListener(() {
      setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(searchQueryProvider.notifier).state = '';
      FocusScope.of(context).requestFocus(_focusNode);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      ref.read(searchQueryProvider.notifier).state = value;
    });
  }

  void _clearQuery() {
    _debounce?.cancel();
    _controller.clear();
    ref.read(searchQueryProvider.notifier).state = '';
  }

  @override
  Widget build(BuildContext context) {
    final query = ref.watch(searchQueryProvider);
    final asyncResult = ref.watch(searchResultProvider);

    var appBar = AppBar(
      forceMaterialTransparency: true,
      titleSpacing: 0,
      title: Padding(
        padding: const EdgeInsets.only(right: 8.0),
        child: TextField(
          controller: _controller,
          focusNode: _focusNode,
          decoration: InputDecoration(
            hintText: L10n.of(context).searchBooksOrNotes,
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _controller.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.clear),
                    onPressed: _clearQuery,
                  ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(32)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          ),
          textInputAction: TextInputAction.search,
          onChanged: _onQueryChanged,
          onSubmitted: (value) {
            _debounce?.cancel();
            ref.read(searchQueryProvider.notifier).state = value;
          },
        ),
      ),
    );

    return Scaffold(
      appBar: appBar,
      body: asyncResult.when(
        data: (result) {
          if (query.trim().isEmpty) {
            return Center(
              child: Text(
                L10n.of(context).startTypingToSearch,
              ),
            );
          }
          final hits = result.noteHits;
          return ListView.builder(
            key: ValueKey(query),
            padding: const EdgeInsets.all(16),
            itemCount: hits.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _SearchResult(
                      title: L10n.of(context).books,
                      empty: result.books.isEmpty,
                      child: _SearchBookResult(books: result.books),
                    ),
                    const SizedBox(height: 24),
                    Text(L10n.of(context).notes,
                        style: Theme.of(context).textTheme.titleLarge),
                    if (hits.isEmpty)
                      FilledContainer(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          child: Center(
                              child: Text(L10n.of(context).nothingHere))),
                  ],
                );
              }
              final i = index - 1;
              return _SearchNoteTile(
                key: ValueKey(hits[i].noteId),
                hit: hits[i],
                page: i ~/ searchNotePageSize,
                showTitle: i == 0 || hits[i - 1].book.id != hits[i].book.id,
                openAt: (cfi) =>
                    widget.openBook(ref, context, hits[i].book, cfi: cfi),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stack) {
          return errorHandler(error);
        },
      ),
    );
  }
}

class _SearchResult extends ConsumerWidget {
  const _SearchResult({
    required this.title,
    required this.child,
    required this.empty,
  });

  final String title;
  final Widget child;
  final bool empty;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context)
              .textTheme
              .titleLarge!
              .copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        FilledContainer(
          width: double.infinity,
          padding: const EdgeInsets.all(12.0),
          child: empty
              ? Center(
                  child: Text(
                    L10n.of(context).nothingHere,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                )
              : child,
        ),
      ],
    );
  }
}

class _SearchBookResult extends ConsumerWidget {
  const _SearchBookResult({required this.books});

  final List<Book> books;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMany = books.length > 6;
    final manyFactor = isMany ? 2 : 1;

    final coverWidth = Prefs().bookCoverWidth / 1.5;
    final tileHeight = coverWidth * 2.1 + 55;
    final booksSectionHeight = tileHeight * manyFactor + 32;

    return SizedBox(
      height: booksSectionHeight,
      child: GridView.builder(
        scrollDirection: Axis.horizontal,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: manyFactor,
          mainAxisSpacing: 16,
          crossAxisSpacing: 16,
          childAspectRatio: 2.1 / 1,
        ),
        itemBuilder: (context, index) {
          final book = books[index];
          return BookItem(book: book);
        },
        itemCount: books.length,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 8),
      ),
    );
  }
}

class _SearchNoteTile extends ConsumerWidget {
  const _SearchNoteTile(
      {super.key,
      required this.hit,
      required this.page,
      required this.showTitle,
      required this.openAt});
  final SearchNoteHit hit;
  final int page;
  final bool showTitle;
  final ValueChanged<String> openAt;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notes = ref.watch(searchNotePageProvider(page));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showTitle)
          Padding(
            padding: const EdgeInsets.only(top: 18, bottom: 4),
            child: Text(hit.book.title,
                style: Theme.of(context).textTheme.titleSmall),
          ),
        notes.when(
          loading: () => const SizedBox(height: 92),
          error: (error, stack) => errorHandler(error),
          data: (byId) {
            final note = byId[hit.noteId];
            if (note == null || note.bookId != hit.book.id) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: BookNoteTile(
                backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                note: note,
                margin: EdgeInsets.zero,
                onTap: () => openAt(note.cfi),
              ),
            );
          },
        ),
      ],
    );
  }
}
