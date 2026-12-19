import 'dart:convert';
import 'dart:io';

import 'book_search.dart';
import 'book_sources.dart';

enum PluginIssue implements Exception {
  invalid,
  duplicate,
  full,
  version,
  domain,
  file
}

/// An imported plugin can only describe an OPDS search endpoint.
class SourceManifest {
  final String id, name, url;
  final int version;
  const SourceManifest._(this.id, this.name, this.url, this.version);

  String get host => Uri.parse(url).host;
  static const maxBytes = 16384;
  static const _fields = {'type', 'id', 'name', 'url', 'version'};

  static Future<String> read(File file) async {
    try {
      final input = await file.open();
      try {
        final bytes = await input.read(maxBytes + 1);
        if (bytes.length > maxBytes) throw PluginIssue.file;
        return utf8.decode(bytes);
      } finally {
        await input.close();
      }
    } on FileSystemException {
      throw PluginIssue.file;
    } on FormatException {
      throw PluginIssue.invalid;
    }
  }

  static SourceManifest parse(String text) {
    if (text.length > maxBytes || utf8.encode(text).length > maxBytes) {
      throw PluginIssue.file;
    }
    try {
      final map = jsonDecode(text);
      if (map is! Map<String, dynamic> ||
          map.length != _fields.length ||
          !map.keys.every(_fields.contains) ||
          map['type'] != 'opds') {
        throw PluginIssue.invalid;
      }
      final id = map['id'],
          name = map['name'],
          url = map['url'],
          version = map['version'];
      if (id is! String ||
          id.length > 64 ||
          !RegExp(r'^[a-z0-9]+([.-][a-z0-9]+)*$').hasMatch(id) ||
          SourcePlugins.reserved(id) ||
          name is! String ||
          !SourcePlugins.validName(name) ||
          url is! String ||
          url != url.trim() ||
          !OpdsCatalog.valid(url) ||
          version is! int ||
          version < 1 ||
          version > 2147483647) {
        throw PluginIssue.invalid;
      }
      return SourceManifest._(id, name, url, version);
    } on FormatException {
      throw PluginIssue.invalid;
    }
  }
}

/// The existing switches and catalogs remain the runtime source of truth.
/// New built-ins require explicit installation. Existing sources keep their defaults.
class SourcePlugins {
  final SearchCatalogs catalogs;
  const SourcePlugins(this.catalogs);
  static const maxCatalogs = 8;
  static List<BookOrigin> get bundled => [
        if (SourceExtensions.personal != null) BookOrigin.personal,
        if (SourceExtensions.discovery != null) BookOrigin.discovery,
        BookOrigin.classic,
        BookOrigin.wiki
      ];

  static bool reserved(String name) {
    String normalize(String s) =>
        s.toLowerCase().replaceAll(RegExp(r'[\s._-]'), '');
    return {
      for (final site in [SourceExtensions.personal, SourceExtensions.discovery]
          .whereType<SourceProvider>()) ...[
        normalize(site.id),
        normalize(site.label)
      ],
      'classic',
      'classics',
      'wiki',
      'wikisource',
      'opds',
      'projectgutenberg',
      'gutenberg',
      '中文书库',
      '中文書庫',
      '古登堡中文书库',
      'chineseclassics',
      '维基文库',
      '維基文庫',
    }.contains(normalize(name));
  }

  String _key(BookOrigin origin) => switch (origin) {
        BookOrigin.personal => SourceExtensions.personal!.id,
        BookOrigin.discovery => SourceExtensions.discovery!.id,
        _ => origin.name,
      };

  static bool validName(String name) =>
      name.isNotEmpty &&
      name.length <= 36 &&
      name.trim() == name &&
      !reserved(name) &&
      !RegExp(r'[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]')
          .hasMatch(name);

  bool installed(BookOrigin origin) => switch (origin) {
        BookOrigin.opds => catalogs.opds.isNotEmpty,
        _ when !bundled.contains(origin) => false,
        BookOrigin.discovery => catalogs.plugins[_key(origin)] == true,
        _ => catalogs.plugins[_key(origin)] != false,
      };

  bool enabled(BookOrigin origin) {
    if (!installed(origin)) return false;
    return switch (origin) {
      BookOrigin.personal => catalogs.personal,
      BookOrigin.discovery => catalogs.discovery,
      BookOrigin.classic => catalogs.classics,
      BookOrigin.wiki => catalogs.wiki,
      BookOrigin.opds => catalogs.opds.any((item) => item.enabled),
    };
  }

  void setEnabled(BookOrigin origin, bool value) {
    if (!installed(origin)) throw StateError('Source is not installed');
    switch (origin) {
      case BookOrigin.discovery:
        catalogs.discovery = value;
      case BookOrigin.personal:
        catalogs.personal = value;
      case BookOrigin.classic:
        catalogs.classics = value;
      case BookOrigin.wiki:
        catalogs.wiki = value;
      case BookOrigin.opds:
        throw ArgumentError('Select an OPDS catalog');
    }
  }

  void setInstalled(BookOrigin origin, bool value) {
    if (!bundled.contains(origin)) {
      throw ArgumentError('Select an OPDS catalog');
    }
    if (installed(origin) == value) return;
    if (value) {
      if (origin == BookOrigin.discovery) {
        catalogs.plugins[_key(origin)] = true;
      } else {
        catalogs.plugins.remove(_key(origin));
      }
      setEnabled(origin, true);
    } else {
      setEnabled(origin, false);
      catalogs.plugins[_key(origin)] = false;
    }
  }

  void toggleCatalog(OpdsCatalog entry, bool enabled) {
    final index = catalogs.opds.indexOf(entry);
    if (index < 0) return;
    catalogs.opds[index] =
        OpdsCatalog(entry.name, entry.template, enabled: enabled);
  }

  SourceManifest? manifestFor(OpdsCatalog entry) {
    for (final pair in catalogs.plugins.entries) {
      final value = pair.value;
      if (pair.key.startsWith('opds:') &&
          value is Map &&
          value['url'] == entry.template &&
          value['version'] is int) {
        return SourceManifest._(pair.key.substring(5), entry.name,
            entry.template, value['version'] as int);
      }
    }
    return null;
  }

  void remove(OpdsCatalog entry) {
    if (!catalogs.opds.remove(entry)) return;
    final manifest = manifestFor(entry);
    if (manifest != null) catalogs.plugins.remove('opds:${manifest.id}');
  }

  bool conflicts(String name, String url, {OpdsCatalog? except}) =>
      catalogs.opds.any((entry) =>
          entry != except &&
          (entry.name.toLowerCase() == name.toLowerCase() ||
              entry.template == url));

  /// Check the update against the installed version before showing its permissions.
  SourceManifest? preview(SourceManifest next) {
    final entry =
        catalogs.opds.where((c) => manifestFor(c)?.id == next.id).firstOrNull;
    final previous = entry == null ? null : manifestFor(entry);
    if (previous != null) {
      if (previous.host != next.host) throw PluginIssue.domain;
      if (previous.version >= next.version) throw PluginIssue.version;
    } else if (catalogs.opds.length >= maxCatalogs) {
      throw PluginIssue.full;
    }
    if (conflicts(next.name, next.url, except: entry)) {
      throw PluginIssue.duplicate;
    }
    return previous;
  }

  void install(SourceManifest next) {
    final previous = preview(next);
    if (previous == null) {
      catalogs.opds.add(OpdsCatalog(next.name, next.url));
    } else {
      final index = catalogs.opds.indexWhere((c) => c.template == previous.url);
      catalogs.opds[index] = OpdsCatalog(next.name, next.url,
          enabled: catalogs.opds[index].enabled);
    }
    catalogs.plugins['opds:${next.id}'] = {
      'url': next.url,
      'version': next.version
    };
  }
}
