import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import 'chinese_catalog.dart';

class CatalogBook {
  final int id;
  final String title;
  final String original;
  final String author;
  final String _keywords;

  CatalogBook(this.id, this.title, this.original, this.author, String aliases)
      : _keywords = _normalize('$title $original $author $aliases');

  static String _normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'''[\s《》,，'·.-]+'''), '');

  static final all = List<CatalogBook>.unmodifiable(
    chineseCatalog.map((r) => CatalogBook(r.$1, r.$2, r.$3, r.$4, r.$5)),
  );

  static List<CatalogBook> search(String input) {
    final terms = input.trim().split(RegExp(r'\s+')).map(_normalize);
    return all.where((book) => terms.every(book._keywords.contains)).toList();
  }

  Uri get details => Uri.https('www.gutenberg.org', '/ebooks/$id');

  List<Uri> get mirrors => [
        Uri.https('gutenberg.pglaf.org', '/cache/epub/$id/pg$id-images.epub'),
        Uri.https('mirror.cs.odu.edu', '/gutenberg-epub/$id/pg$id-images.epub'),
      ];
}

class WebBook {
  final String title;
  final String author;
  final String format;
  final Uri url;
  final Uri? cover;
  final Uri? openEpub;
  final String summary;
  const WebBook(this.title, this.author, this.format, this.url,
      {this.cover, this.openEpub, this.summary = ''});
}

class ReaderReview {
  final String name, date, body, rating;
  const ReaderReview(this.name, this.date, this.body, {this.rating = ''});
}

class ShopBookDetails {
  final WebBook book;
  final String publisher, year, language, pages, isbn, series, rating;
  final List<ReaderReview> reviews;
  final bool partialReviews, canDownload, pageDownload;
  final List<WebBook> related;
  const ShopBookDetails(this.book,
      {this.publisher = '',
      this.year = '',
      this.language = '',
      this.pages = '',
      this.isbn = '',
      this.series = '',
      this.rating = '',
      this.reviews = const [],
      this.partialReviews = false,
      this.canDownload = false,
      this.pageDownload = false,
      this.related = const []});
}

/// Trusted, compiled source implementations own all site-specific URL and
/// parsing rules. Imported OPDS manifests cannot implement this interface.
abstract interface class AccountSite {
  String get host;
  bool get publicFeed;
  Uri searchUrl(String term);
  bool isBook(Uri url);
  String? bookId(Uri url);
  Uri identity(Uri url);
  Future<List<WebBook>> parseListing(Uri url, String body);
  List<WebBook> shelf(Object? data);
  ShopBookDetails parseDetails(WebBook book, Map<String, dynamic> data);

  // Persist only the public host. A pasted login link must never be saved.
  static String? parseHost(String input) {
    final s = input.trim().toLowerCase().replaceFirst(RegExp('^https://'), '');
    final domain = s.endsWith('/') ? s.substring(0, s.length - 1) : s;
    final labels = domain.split('.');
    final label = RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');
    if (domain.length > 253 ||
        labels.length < 2 ||
        !labels.every(label.hasMatch) ||
        !RegExp(r'^[a-z]{2,63}$').hasMatch(labels.last) ||
        const ['local', 'localhost', 'internal', 'lan'].contains(labels.last)) {
      return null;
    }
    return domain;
  }
}

class SourceProvider {
  final String id, label, host;
  final AccountSite Function(String) create;
  const SourceProvider(this.id, this.label, this.host, this.create);
}

typedef SourceTransport = Future<Map<String, dynamic>> Function(
    String host, String profile, Uri? url, bool chinese, String operation,
    {void Function(int, int)? progress, List<String>? trusted});

/// Set once by an optional application entrypoint before starting Flutter.
class SourceExtensions {
  static SourceProvider? _personal, _discovery;
  static SourceTransport? _transport;
  static SourceProvider? get personal => _personal;
  static SourceProvider? get discovery => _discovery;
  static SourceTransport? get transport => _transport;

  static void register(
      {SourceProvider? personal,
      SourceProvider? discovery,
      required SourceTransport transport}) {
    if (_transport != null) throw StateError('Sources already registered');
    final ids = <String>{'opds', 'classic', 'wiki'};
    final hosts = <String>{};
    for (final provider in [personal, discovery].whereType<SourceProvider>()) {
      if (!ids.add(provider.id) ||
          !hosts.add(provider.host) ||
          !RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]{0,63}$').hasMatch(provider.id) ||
          AccountSite.parseHost(provider.host) != provider.host ||
          provider.label.trim().isEmpty ||
          provider.create(provider.host).host != provider.host ||
          provider.create(provider.host).publicFeed !=
              (provider == discovery)) {
        throw const FormatException('Invalid source registration');
      }
    }
    _personal = personal;
    _discovery = discovery;
    _transport = transport;
  }

  static String get personalLabel => personal?.label ?? '';
  static String get discoveryLabel => discovery?.label ?? '';
  static String get addressKey => 'sources.${personal?.id}.host';
  static AccountSite forHost(String host) {
    if (host == discovery?.host) return discovery!.create(host);
    if (personal == null || AccountSite.parseHost(host) != host) {
      throw const FormatException('Unknown source');
    }
    final site = personal!.create(host);
    if (site.host != host || site.publicFeed) throw const FormatException();
    return site;
  }
}

class SourceRequest {
  static const maxEpub = 32 * 1024 * 1024;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 7)
    ..maxConnectionsPerHost = 2;
  bool _closed = false;

  void close() {
    _closed = true;
    _client.close(force: true);
  }

  Future<Uint8List> _read(
    Uri uri,
    int limit,
    void Function(int, int)? progress,
  ) async {
    if (_closed || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      throw const FormatException();
    }
    final request = await _client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != 200 || response.contentLength > limit) {
      throw const FormatException();
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 9))) {
      if (buffer.length + chunk.length > limit) throw const FormatException();
      buffer.add(chunk);
      progress?.call(buffer.length, response.contentLength);
    }
    return buffer.takeBytes();
  }

  Future<List<WebBook>> search(AccountSite site, String query) async {
    final url = site.searchUrl(query);
    final bytes = await _read(
      url,
      3 * 1024 * 1024,
      null,
    ).timeout(const Duration(seconds: 12));
    return site.parseListing(url, utf8.decode(bytes));
  }

  Future<String> catalog(Uri url) async {
    final bytes = await _read(url, 2 * 1024 * 1024, null)
        .timeout(const Duration(seconds: 10));
    return utf8.decode(bytes);
  }

  static bool isEpub(Uint8List data) {
    if (data.length < 32 ||
        data.length > maxEpub ||
        data[0] != 0x50 ||
        data[1] != 0x4b ||
        data[2] != 3 ||
        data[3] != 4) {
      return false;
    }
    try {
      final zip = ZipDecoder().decodeBytes(data);
      if (zip.length > 5000) return false;
      var total = 0;
      for (final file in zip) {
        if (file.name.startsWith('/') ||
            file.name.contains('\\') ||
            file.name.split('/').contains('..') ||
            file.isSymbolicLink ||
            file.size < 0 ||
            (total += file.size) > 160 * 1024 * 1024) {
          return false;
        }
      }
      final mime = zip.findFile('mimetype');
      return mime != null &&
          mime.size == 20 &&
          ascii.decode(mime.content as List<int>) == 'application/epub+zip' &&
          (zip.findFile('META-INF/container.xml')?.size ?? 0) > 0 &&
          zip.any(
            (file) => file.name.toLowerCase().endsWith('.opf') && file.size > 0,
          );
    } catch (_) {
      return false;
    }
  }

  Future<Uint8List> openEpub(WebBook book, void Function(int, int) progress) {
    final uri = book.openEpub;
    if (uri == null ||
        uri.origin != book.url.origin ||
        uri.port != 443 ||
        uri.hasFragment) {
      throw const FormatException();
    }
    return _read(uri, maxEpub, progress).timeout(const Duration(seconds: 45));
  }

  Future<Uint8List> download(
    CatalogBook book,
    void Function(int, int) progress, {
    Future<Uint8List> Function(Uri)? fetch,
  }) async {
    for (final url in book.mirrors) {
      if (_closed) break;
      try {
        final bytes = await (fetch?.call(url) ?? _read(url, maxEpub, progress))
            .timeout(const Duration(seconds: 45));
        if (!_closed && await compute(isEpub, bytes)) return bytes;
      } on Exception {
        if (_closed) break;
      }
    }
    throw const FormatException('EPUB');
  }
}
