import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/search_repository.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/models/search_result_data.dart';
import 'package:anx_reader/page/search/search_page.dart';
import 'package:anx_reader/providers/search.dart';
import 'package:anx_reader/widgets/book_notes/book_note_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Results extends SearchRepository {
  final book = Book.mock();
  final pages = <List<int>>[];
  @override
  Future<SearchResultData> search(String keyword,
      {int? bookId, DateTime? from, DateTime? to, int? limit}) async {
    final first = keyword == '中文' ? 1 : 10001;
    return SearchResultData(books: const [], noteHits: [
      for (var i = first; i < first + 1000; i++) (book: book, noteId: i),
    ]);
  }

  @override
  Future<List<BookNote>> loadNotes(List<int> ids) async {
    pages.add(ids);
    return [
      for (final id in ids)
        BookNote(
            id: id,
            bookId: book.id,
            content: '结果 $id',
            cfi: 'anchor-$id',
            chapter: '章',
            type: 'highlight',
            color: '66CCFF',
            updateTime: DateTime(2025))
    ];
  }
}

void main() {
  testWidgets(
      'only loads visible pages, preserves anchors, and resets when the query changes',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    final results = _Results();
    (int, String?)? opened;
    await tester.pumpWidget(ProviderScope(
      overrides: [searchRepositoryProvider.overrideWithValue(results)],
      child: MaterialApp(
        navigatorKey: navigatorKey,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: SearchPage(openBook: (_, __, book, {cfi}) async {
          opened = (book.id, cfi);
        }),
      ),
    ));
    await tester.pumpAndSettle();
    final input = find.byType(TextField);
    await tester.enterText(input, '中文');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(results.pages.length, 1);
    expect(results.pages.single.length, searchNotePageSize);
    expect(find.byType(BookNoteTile).evaluate().length,
        lessThan(searchNotePageSize));
    await tester.scrollUntilVisible(find.text('结果 40'), 540,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('结果 40'));
    await tester.tap(find.text('结果 40'));
    expect(opened, (results.book.id, 'anchor-40'));
    expect(results.pages.length, lessThan(5));
    await tester.enterText(input, '换词');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('结果 10001'), findsOneWidget);
    expect(find.text('结果 40'), findsNothing);
    await tester.enterText(input, '待取消');
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byType(BookNoteTile), findsNothing);
  });
}
