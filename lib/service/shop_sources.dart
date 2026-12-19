import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/utils/get_path/get_temp_dir.dart';
import 'package:path/path.dart' as p;

import 'book_search.dart';
import 'book_sources.dart';
import 'shop_import.dart';
import 'source_accounts.dart';
import 'source_download.dart';
import 'source_plugins.dart';

part 'discovery_source.dart';

/// Only built-in, account-aware adapters receive a session. Third-party
/// catalogs use the bounded, cookie-free OPDS client.
typedef ShopAccountRead = Future<T> Function<T>(
    Future<T> Function(String? profile) operation);

abstract class ShopSource {
  final BookOrigin origin;
  final String label;
  const ShopSource(this.origin, this.label);
  bool get hasHome => false;
  bool owns(BookEdition item) => item.origin == origin;
  Future<List<BookEdition>> search(SourceRequest request, String term,
      {required bool refresh});
  Future<ShopBookDetails> details(WebBook book) async => ShopBookDetails(book);
  Future<File> acquire(BookEdition item, ShopTransfer task) async =>
      throw SourceTransferError.manual;
}

class AccountSource extends ShopSource {
  final AccountSite site;
  final SourceSession? session;
  final ShopAccountRead read;
  final bool Function() chinese;
  final _searches =
      SourceReadCache<List<WebBook>>(const Duration(minutes: 3), 6);
  final _details =
      SourceReadCache<ShopBookDetails>(const Duration(minutes: 15), 12);

  AccountSource(this.site, this.session, this.read, {required this.chinese})
      : super(
            site.publicFeed ? BookOrigin.discovery : BookOrigin.personal,
            site.publicFeed
                ? SourceExtensions.discoveryLabel
                : SourceExtensions.personalLabel);

  @override
  bool get hasHome => session != null;
  @override
  bool owns(BookEdition item) => super.owns(item) && site.isBook(item.book.url);

  @override
  Future<List<BookEdition>> search(SourceRequest request, String term,
      {required bool refresh}) async {
    final browser = session;
    final books = browser == null
        ? await request.search(site, term)
        : await _searches.get(
            term, () => read((profile) => browser.books(site, profile, term)),
            refresh: refresh);
    return [
      for (final book in books)
        if (site.isBook(book.url)) BookEdition(book, origin)
    ];
  }

  @override
  Future<ShopBookDetails> details(WebBook book) {
    final browser = session;
    if (browser == null || !site.isBook(book.url)) {
      return Future.error(const FormatException());
    }
    return _details.get(book.url.toString(),
        () => read((profile) => browser.details(site, profile, book)));
  }

  @override
  Future<File> acquire(BookEdition item, ShopTransfer task) async {
    final browser = session;
    if (browser == null || !owns(item)) throw SourceTransferError.manual;
    final book = item.book;
    return read((profile) async {
      task.stop = () => browser.stopDownload(site, profile, book);
      try {
        return await browser.download(site, profile, book, task.update,
            chinese: chinese());
      } on SourceTransferError catch (error) {
        if (error == SourceTransferError.stale) {
          _details.remove(book.url.toString());
        }
        rethrow;
      }
    });
  }
}

class WikiSource extends ShopSource {
  const WikiSource(String title) : super(BookOrigin.wiki, title);
  @override
  Future<List<BookEdition>> search(SourceRequest request, String term,
          {required bool refresh}) =>
      SearchCatalogs.searchWiki(request, term);
}

abstract class _EpubSource extends ShopSource {
  const _EpubSource(super.origin, super.label);

  Future<List<int>> bytes(
      SourceRequest request, BookEdition item, ShopTransfer task);

  @override
  Future<File> acquire(BookEdition item, ShopTransfer task) async {
    if (!owns(item)) throw SourceTransferError.manual;
    final request = SourceRequest();
    task.stop = () async => request.close();
    File? file;
    try {
      final data = await bytes(request, item, task);
      if (task.cancelled) throw SourceTransferError.cancelled;
      final folder = await (await getAnxTempDir()).createTemp('anx-source-');
      final name =
          item.book.title.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '_');
      final short = String.fromCharCodes(name.runes.take(48));
      file = File(p.join(folder.path, '$short.epub'));
      await file.writeAsBytes(data, flush: true);
      return file;
    } catch (_) {
      if (file != null) await SourceDownload.discard(file);
      rethrow;
    } finally {
      request.close();
    }
  }
}

class ClassicSource extends _EpubSource {
  const ClassicSource(String title) : super(BookOrigin.classic, title);
  @override
  bool owns(BookEdition item) =>
      super.owns(item) && item.classic?.details == item.book.url;
  @override
  Future<List<BookEdition>> search(SourceRequest request, String term,
          {required bool refresh}) async =>
      CatalogBook.search(term).map(BookEdition.local).toList();
  @override
  Future<List<int>> bytes(
          SourceRequest request, BookEdition item, ShopTransfer task) =>
      request.download(item.classic!, task.update);
}

class OpdsSource extends _EpubSource {
  final OpdsCatalog catalog;
  OpdsSource(this.catalog) : super(BookOrigin.opds, catalog.name);
  @override
  bool owns(BookEdition item) =>
      super.owns(item) &&
      item.catalogTemplate == catalog.template &&
      item.book.url.origin == catalog.endpoint('check').origin;
  @override
  Future<List<BookEdition>> search(SourceRequest request, String term,
          {required bool refresh}) =>
      catalog.search(request, term);
  @override
  Future<List<int>> bytes(
          SourceRequest request, BookEdition item, ShopTransfer task) =>
      request.openEpub(item.book, task.update);
}

class ShopSources {
  final List<ShopSource> enabled;
  ShopSources(Iterable<ShopSource> sources)
      : enabled = List.unmodifiable(sources);

  factory ShopSources.installed(SearchCatalogs catalogs, AccountSource? site,
      {required String classics,
      required String wiki,
      DiscoverySource? discovery}) {
    final plugins = SourcePlugins(catalogs);
    return ShopSources([
      if (site != null && plugins.enabled(BookOrigin.personal)) site,
      if (plugins.enabled(BookOrigin.discovery) &&
          (discovery != null || site != null))
        discovery ?? DiscoverySource(site!.session, chinese: site.chinese),
      if (plugins.enabled(BookOrigin.classic)) ClassicSource(classics),
      if (plugins.enabled(BookOrigin.wiki)) WikiSource(wiki),
      for (final catalog in catalogs.opds)
        if (catalog.enabled) OpdsSource(catalog),
    ]);
  }

  ShopSource? resolve(BookEdition edition) =>
      enabled.where((adapter) => adapter.owns(edition)).firstOrNull;

  Future<File> acquire(BookEdition edition, ShopTransfer task) async {
    final source = resolve(edition);
    if (source == null) throw SourceTransferError.stale;
    return source.acquire(edition, task);
  }

  /// Keep configured priority regardless of completion order. Stop dequeuing
  /// catalogs after cancellation or account changes.
  Future<void> search(
    SourceRequest request,
    String term, {
    required bool refresh,
    required bool Function() active,
    required void Function(List<BookEdition>) publish,
    required void Function(String, SourceReadFailure?) failed,
  }) async {
    final sources = enabled.where((s) => term.isNotEmpty || s.hasHome).toList();
    final batches = List<List<BookEdition>>.filled(sources.length, const []);
    var next = 0;
    Future<void> worker() async {
      while (active() && next < sources.length) {
        final index = next++;
        final source = sources[index];
        try {
          final batch = await source.search(request, term, refresh: refresh);
          if (!active()) return;
          batches[index] = batch.where(source.owns).toList();
        } catch (error) {
          if (active()) {
            failed(source.label, error is SourceReadFailure ? error : null);
          }
          continue;
        }
        if (active()) publish(batches.expand((b) => b).toList());
      }
    }

    await Future.wait(
        [for (var i = 0; i < sources.length && i < 3; i++) worker()]);
  }
}
