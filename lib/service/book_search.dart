import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import 'book_sources.dart';

enum BookOrigin { personal, classic, wiki, opds, discovery }

class BookEdition {
  final WebBook book;
  final BookOrigin origin;
  final CatalogBook? classic;
  final String? catalog;
  final String? catalogTemplate;

  const BookEdition(this.book, this.origin,
      {this.classic, this.catalog, this.catalogTemplate});

  factory BookEdition.local(CatalogBook book) => BookEdition(
        WebBook(book.title, book.author, 'EPUB', book.details),
        BookOrigin.classic,
        classic: book,
      );
}

class BookMatch {
  final List<BookEdition> editions;
  BookMatch(this.editions);
  WebBook get book => editions.first.book;
  Uri? get cover =>
      editions.map((v) => v.book.cover).whereType<Uri>().firstOrNull;

  static List<BookMatch> group(String query, Iterable<BookEdition> results) {
    String key(String s) =>
        s.toLowerCase().replaceAll(RegExp(r'[\s《》·，,:：]'), '');
    final q = key(query);
    final works = <(String, String), BookMatch>{};
    final seen = <Uri>{};
    for (final item in results) {
      final b = item.book;
      if (!seen.add(b.url)) continue;
      final id = (key(b.title), key(b.author));
      (works[id] ??= BookMatch([])).editions.add(item);
    }
    int rank(WebBook b) {
      final title = key(b.title);
      if (title == q) return 0;
      if (title.startsWith(q)) return 1;
      if (title.contains(q)) return 2;
      if (key(b.author).contains(q)) return 3;
      return 4;
    }

    // Preserve the source ranking within each relevance band.
    return [
      for (var i = 0; i < 5; i++)
        ...works.values.where((m) => rank(m.book) == i)
    ];
  }
}

class OpdsCatalog {
  static const marker = '{searchTerms}';
  final String name;
  final String template;
  final bool enabled;
  const OpdsCatalog(this.name, this.template, {this.enabled = true});

  static bool valid(String value) {
    final raw = value.trim();
    if (raw.length > 1024 ||
        raw.split(marker).length != 2 ||
        !raw.startsWith('https://') ||
        RegExp(r'[\s\\]').hasMatch(raw)) {
      return false;
    }
    final url = Uri.tryParse(raw.replaceFirst(marker, 'term'));
    if (url == null ||
        !raw.startsWith('https://${url.host}/') ||
        AccountSite.parseHost(url.host) != url.host ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        url.port != 443) {
      return false;
    }
    return !url.queryParameters.keys.any((key) => RegExp(
            r'pass|secret|auth|token|key|session|cookie|signature',
            caseSensitive: false)
        .hasMatch(key));
  }

  Uri endpoint(String term) {
    if (!valid(template)) throw const FormatException();
    return Uri.parse(template.replaceFirst(marker, Uri.encodeComponent(term)));
  }

  Future<List<BookEdition>> search(SourceRequest task, String term) async {
    final url = endpoint(term);
    final xml = await task.catalog(url);
    final rows = await compute(parse, (url, xml));
    return [
      for (final book in rows)
        BookEdition(book, BookOrigin.opds,
            catalog: name, catalogTemplate: template)
    ];
  }

  static List<WebBook> parse((Uri, String) source) {
    final (url, xml) = source;
    if (xml.contains('<!DOCTYPE') || xml.contains('<!ENTITY')) {
      throw const FormatException();
    }
    final feed = XmlDocument.parse(xml).rootElement;
    if (feed.name.local != 'feed') throw const FormatException();
    final books = <WebBook>[];
    String content(XmlElement el, String name) =>
        el.childElements
            .where((child) => child.name.local == name)
            .firstOrNull
            ?.innerText
            .trim() ??
        '';
    for (final entry in feed.childElements
        .where((el) => el.name.local == 'entry')
        .take(50)) {
      final title = content(entry, 'title');
      if (title.isEmpty || title.length > 220) continue;
      final author = entry.childElements
          .where((el) => el.name.local == 'author')
          .map((el) => content(el, 'name'))
          .take(3)
          .join(', ');
      Uri? page, download, cover, openEpub;
      for (final link
          in entry.childElements.where((el) => el.name.local == 'link')) {
        final raw = link.getAttribute('href') ?? '';
        if (raw.isEmpty || raw.length > 1800) continue;
        final ref = Uri.tryParse(raw);
        if (ref == null) continue;
        final target = url.resolveUri(ref);
        if (target.scheme != 'https' ||
            target.userInfo.isNotEmpty ||
            target.origin != url.origin) {
          continue;
        }
        final rel = link.getAttribute('rel') ?? 'alternate';
        if (rel == 'alternate' &&
            (link.getAttribute('type') ?? 'text/html') == 'text/html') {
          page ??= target;
        }
        if (rel.startsWith('http://opds-spec.org/acquisition')) {
          download ??= target;
          if (rel == 'http://opds-spec.org/acquisition/open-access' &&
              link.getAttribute('type') == 'application/epub+zip' &&
              !target.hasFragment) {
            openEpub ??= target;
          }
        }
        if (rel.endsWith('/thumbnail') && !target.hasQuery) cover ??= target;
      }
      final target = page ?? download;
      if (target != null) {
        var summary = content(entry, 'summary');
        if (summary.isEmpty) summary = content(entry, 'content');
        if (summary.length > 8000) summary = summary.substring(0, 8000);
        if (summary.contains('<')) {
          final fragment = html.parseFragment(summary);
          for (final el in fragment.querySelectorAll('script,style')) {
            el.remove();
          }
          summary = fragment.text?.trim() ?? '';
        }
        books.add(WebBook(title, author, openEpub == null ? '' : 'EPUB', target,
            cover: cover, openEpub: openEpub, summary: summary));
      }
    }
    return books;
  }
}

class SearchCatalogs {
  bool personal = SourceExtensions.personal != null;
  bool discovery = false;
  bool classics = true;
  bool wiki = false;
  final opds = <OpdsCatalog>[];
  Map<String, dynamic> plugins = {};

  SearchCatalogs() {
    final raw = Prefs().prefs.getString(sourceCatalogsKey);
    if (raw == null) return;
    try {
      final json = jsonDecode(raw) as Map;
      final personalId = SourceExtensions.personal?.id;
      final discoveryId = SourceExtensions.discovery?.id;
      personal = personalId != null && json[personalId] != false;
      discovery = discoveryId != null && json[discoveryId] == true;
      classics = json['classics'] != false;
      wiki = json['wiki'] == true;
      if (json['plugins'] is Map) {
        plugins = Map<String, dynamic>.from(json['plugins']);
      }
      for (final item in (json['opds'] as List).take(8)) {
        if (item is Map &&
            item['url'] is String &&
            item['name'] is String &&
            OpdsCatalog.valid(item['url'])) {
          opds.add(OpdsCatalog(item['name'], item['url'],
              enabled: item['enabled'] == true));
        }
      }
    } catch (_) {
      opds.clear();
    }
  }

  String get signature => jsonEncode({
        if (SourceExtensions.personal != null)
          SourceExtensions.personal!.id: personal,
        if (discovery && SourceExtensions.discovery != null)
          SourceExtensions.discovery!.id: true,
        'classics': classics,
        'wiki': wiki,
        if (plugins.isNotEmpty) 'plugins': plugins,
        'opds': [
          for (final c in opds)
            {'name': c.name, 'url': c.template, 'enabled': c.enabled}
        ]
      });
  Future<void> save() async {
    if (!await Prefs().prefs.setString(sourceCatalogsKey, signature)) {
      throw const FormatException();
    }
  }

  static Future<List<BookEdition>> searchWiki(
      SourceRequest task, String term) async {
    final url = Uri.https('zh.wikisource.org', '/w/api.php', {
      'action': 'query',
      'list': 'search',
      'format': 'json',
      'srsearch': term,
      'srlimit': '20',
      'srprop': '',
    });
    final json = jsonDecode(await task.catalog(url)) as Map;
    final rows = json['query']['search'] as List;
    return [
      for (final entry in rows)
        if (entry['title'] is String && entry['pageid'] is int)
          BookEdition(
              WebBook(
                  entry['title'],
                  '',
                  '',
                  Uri.https('zh.wikisource.org', '/w/index.php',
                      {'curid': entry['pageid'].toString()})),
              BookOrigin.wiki),
    ];
  }
}
