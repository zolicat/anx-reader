import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'book_sources.dart';
import 'source_download.dart';

class SourceProfile {
  final String id;
  final String name;
  final bool saved;
  final bool expired;
  const SourceProfile(this.id, this.name, this.saved, {this.expired = false});

  Map<String, Object> toJson() =>
      {'id': id, 'name': name, 'saved': saved, if (expired) 'expired': true};
}

// The first item per site is active. Never store login form data or web cookies here.
class SourceAccounts {
  final SharedPreferences prefs;
  final String host;
  SourceAccounts(this.prefs, this.host);

  Map<String, dynamic> _read() {
    final raw = prefs.getString(sourceAccountsKey);
    if (raw == null) return {};
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  List<SourceProfile> get profiles {
    final entries = _read()[host] as List? ?? [];
    return [
      for (final entry in entries)
        if (entry is Map &&
            entry['id'] is String &&
            RegExp(r'^[a-f0-9]{32}$').hasMatch(entry['id']) &&
            entry['name'] is String)
          SourceProfile(entry['id'], entry['name'], entry['saved'] == true,
              expired: entry['expired'] == true),
    ];
  }

  Future<void> _write(List<SourceProfile> rows) async {
    final data = _read();
    if (rows.isEmpty) {
      data.remove(host);
    } else {
      data[host] = rows;
    }
    if (!await prefs.setString(sourceAccountsKey, jsonEncode(data))) {
      throw const FileSystemException();
    }
  }

  Future<SourceProfile> add(String label) async {
    final name = label.trim();
    final rows = profiles;
    if (name.isEmpty || name.length > 64 || rows.any((p) => p.name == name)) {
      throw const FormatException();
    }
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final profile = SourceProfile(id, name, false);
    await _write([profile, ...rows]);
    return profile;
  }

  Future<void> select(SourceProfile profile,
      {bool? saved, bool? expired}) async {
    final rows = profiles;
    final item = rows.firstWhere((p) => p.id == profile.id);
    final needsLogin = expired ?? (saved == true ? false : item.expired);
    final available = !needsLogin && (saved ?? item.saved);
    if (rows.first.id == item.id &&
        available == item.saved &&
        needsLogin == item.expired) {
      return;
    }
    if (!available) {
      await TrustedFileHosts(prefs, host, item.id).clear();
      await SourceLocalState(prefs, host).forget(item.id);
    }
    await _write([
      SourceProfile(item.id, item.name, available, expired: needsLogin),
      ...rows.where((p) => p.id != item.id),
    ]);
  }

  Future<void> remove(SourceProfile profile, SourceSession session) async {
    final rows = profiles;
    if (!rows.any((p) => p.id == profile.id)) throw const FormatException();
    // Do not orphan an inaccessible Keychain record when deletion fails.
    await session.invoke(host, profile.id, null, false);
    await TrustedFileHosts(prefs, host, profile.id).clear();
    await SourceLocalState(prefs, host).forget(profile.id);
    await _write(rows.where((p) => p.id != profile.id).toList());
  }
}

/// A grant applies to one exact delivery host in a local source profile.
class TrustedFileHosts {
  final SharedPreferences prefs;
  final String source;
  final String profile;
  const TrustedFileHosts(this.prefs, this.source, this.profile);

  String get _key => '${sourceLocalPrefix}delivery.$source.$profile';

  bool get _active {
    final account = SourceAccounts(prefs, source).profiles.firstOrNull;
    return account != null &&
        account.id == profile &&
        account.saved &&
        !account.expired &&
        profile != '0' * 32;
  }

  bool _valid(String host) =>
      AccountSite.parseHost(host) == host &&
      host != source &&
      !host.endsWith('.$source');

  List<String> get hosts {
    final value = prefs.get(_key);
    if (value is! List || !_active) return const [];
    return value.whereType<String>().where(_valid).toSet().toList()..sort();
  }

  // Only the exact file returned by WebKit can commit a pending choice.
  // Abandoned files never create a persistent grant.
  static final _pending = Expando<(TrustedFileHosts, String)>();
  void stage(File file, Object? host) {
    if (host is String && _valid(host) && _active) {
      _pending[file] = (this, host);
    }
  }

  static Future<void> finishImport(File file, SourceOutcome outcome) async {
    final grant = _pending[file];
    if (grant == null) return;
    _pending[file] = null;
    if (outcome == SourceOutcome.trashed) return;
    final (scope, host) = grant;
    if (scope._active) await scope._write({...scope.hosts, host});
  }

  Future<void> revoke(String host) async {
    if (!_active || !_valid(host)) throw const FormatException();
    await _write(hosts.toSet()..remove(host));
  }

  Future<void> clear() async {
    if (prefs.containsKey(_key)) await _write({});
  }

  Future<void> _write(Set<String> values) async {
    try {
      final ok = values.isEmpty
          ? await prefs.remove(_key)
          : await prefs.setStringList(_key, values.toList()..sort());
      if (!ok) throw const FileSystemException();
    } catch (_) {
      // SharedPreferences changes its memory cache before writing to disk.
      await prefs.reload();
      rethrow;
    }
  }
}

class SessionResult {
  final String? bookID;
  final SourceTransferError? transferError;
  final bool failed;
  final bool saved;
  final bool storageError;
  final SourceAccessPaused? restriction;
  final List<WebBook>? homeBooks;
  final List<WebBook>? searchBooks;
  final bool cancelled;
  final bool needsLogin;
  final bool changed;
  final File? file;
  const SessionResult(
      {this.bookID,
      this.transferError,
      this.failed = false,
      this.saved = false,
      this.storageError = false,
      this.restriction,
      this.homeBooks,
      this.searchBooks,
      this.cancelled = false,
      this.needsLogin = false,
      this.changed = false,
      this.file});
}

class RecommendationLoginRequired implements Exception {
  const RecommendationLoginRequired();
}

enum SourceReadIssue {
  timeout,
  navigation,
  http,
  content,
  transport,
  interrupted,
  layout
}

class SourceReadFailure implements Exception {
  final SourceReadIssue issue;
  final int? code;
  const SourceReadFailure(this.issue, [this.code]);
}

class SourceAccessPaused implements Exception {
  final int? status;
  final DateTime? retryAt;
  final bool serverWait;
  const SourceAccessPaused(
      {this.status, this.retryAt, this.serverWait = false});

  bool get canVerify => !serverWait && const {403, 513, 517}.contains(status);

  factory SourceAccessPaused.decode(Map value) {
    final code = value['httpStatus'];
    final ms = value['retryAt'];
    return SourceAccessPaused(
      status: code is int ? code : null,
      serverWait: code == 429 || value['serverWait'] == true,
      retryAt: ms is int && ms > 0 && ms < 8640000000000000
          ? DateTime.fromMillisecondsSinceEpoch(ms)
          : null,
    );
  }

  Map<String, Object?> toJson() => {
        'httpStatus': status,
        'serverWait': serverWait,
        'retryAt': retryAt?.millisecondsSinceEpoch,
      };
}

// Site limits apply to all profiles. Reading suggestions never cross profiles.
class SourceLocalState {
  final SharedPreferences prefs;
  final String host;
  const SourceLocalState(this.prefs, this.host);
  String get _waitKey => '${sourceLocalPrefix}wait.$host';
  String _picksKey(String id) => '${sourceLocalPrefix}picks.$host.$id';

  Map? _read(String key) {
    final raw = prefs.get(key);
    if (raw is! String || raw.length > 192000) return null;
    try {
      final value = jsonDecode(raw);
      return value is Map ? value : null;
    } on FormatException {
      return null;
    }
  }

  // Persistence is best effort. A storage failure must not discard an active
  // in-memory pause or turn a successful read into a failed website request.
  Future<void> _save(String key, Object? value) async {
    try {
      if (value == null) {
        if (prefs.containsKey(key)) await prefs.remove(key);
      } else {
        await prefs.setString(key, jsonEncode(value));
      }
    } catch (_) {
      // The current page still has its in-memory state.
    }
  }

  SourceAccessPaused? restriction(DateTime now) {
    final map = _read(_waitKey);
    if (map == null) return null;
    final pause = SourceAccessPaused.decode(map);
    final until = pause.retryAt;
    if (until == null ||
        !until.isAfter(now) ||
        until.difference(now) > const Duration(days: 366)) {
      unawaited(saveRestriction(null));
      return null;
    }
    return pause;
  }

  Future<void> saveRestriction(SourceAccessPaused? value) =>
      _save(_waitKey, value);

  Future<void> forget(String id) => _save(_picksKey(id), null);

  Future<void> savePicks(String id, List<WebBook> books, DateTime now) {
    final site = SourceExtensions.forHost(host);
    final rows = [
      for (final book in books.take(50))
        if (site.isBook(book.url) && book.url.path.length <= 1600)
          {
            'title': book.title,
            'author': book.author,
            'format': book.format,
            'href': book.url.path,
            if (book.cover != null &&
                book.cover!.userInfo.isEmpty &&
                !book.cover!.hasQuery &&
                !book.cover!.hasFragment)
              'cover': book.cover.toString()
          },
    ];
    if (rows.isEmpty) return forget(id);
    return _save(
        _picksKey(id), {'at': now.millisecondsSinceEpoch, 'books': rows});
  }

  ({List<WebBook> books, bool fresh})? picks(String id, DateTime now) {
    final value = _read(_picksKey(id));
    if (value == null) return null;
    final at = value['at'];
    final age = at is int ? now.millisecondsSinceEpoch - at : -1;
    if (age < 0 ||
        age >= const Duration(days: 1).inMilliseconds ||
        value['books'] is! List) {
      unawaited(forget(id));
      return null;
    }
    final rows = SourceExtensions.forHost(host).shelf(value['books']);
    if (rows.isEmpty) return null;
    return (
      books: rows,
      fresh: age < const Duration(minutes: 15).inMilliseconds
    );
  }
}

class SourceUnlockRequired implements Exception {
  const SourceUnlockRequired();
}

// Only the active account's search and detail data is kept in memory. An
// unfinished request is shared even if a manual refresh arrives in the meantime.
class SourceReadCache<T> {
  final Duration ttl;
  final int capacity;
  final DateTime Function() now;
  final _entries = <String, ({Future<T> result, DateTime? until})>{};

  SourceReadCache(this.ttl, this.capacity, {this.now = DateTime.now});

  void clear() => _entries.clear();
  void remove(String key) => _entries.remove(key);

  Future<T> get(String key, Future<T> Function() load, {bool refresh = false}) {
    final cached = _entries[key];
    if (cached != null &&
        (cached.until == null || (!refresh && now().isBefore(cached.until!)))) {
      return cached.result;
    }
    _entries.remove(key);
    while (_entries.length >= capacity) {
      _entries.remove(_entries.keys.first);
    }
    final result = Future<T>.sync(load);
    _entries[key] = (result: result, until: null);
    result.then<void>((_) {
      if (_entries[key]?.result == result) {
        _entries[key] = (result: result, until: now().add(ttl));
      }
    }, onError: (Object error) {
      if (_entries[key]?.result == result) _entries.remove(key);
    });
    return result;
  }
}

class SourceMigrationRequired extends SourceUnlockRequired {
  const SourceMigrationRequired();
}

enum SourceTransferError implements Exception {
  stale,
  tooLarge,
  manual,
  unrecognized,
  selectionExpired,
  pageChanged,
  editionMismatch,
  unsupportedLink,
  windowUnavailable,
  serviceUnavailable,
  noFile,
  cancelled,
  invalid
}

class SourceSession {
  static void checkStatus(Map<String, dynamic> value) {
    if (value['paused'] == true) throw SourceAccessPaused.decode(value);
    if (value['migration'] == true) throw const SourceMigrationRequired();
    if (value['locked'] == true) throw const SourceUnlockRequired();
    if (value['needsLogin'] == true) throw const RecommendationLoginRequired();
    if (value.containsKey('readError')) {
      final issue = SourceReadIssue.values
          .where((i) => i.name == value['readError'])
          .firstOrNull;
      if (issue == null) throw const FormatException();
      final code = value['code'];
      final valid = code is int &&
          ((issue == SourceReadIssue.http && code >= 400 && code <= 599) ||
              (issue == SourceReadIssue.transport &&
                  code < 0 &&
                  code >= -9999));
      throw SourceReadFailure(issue, valid ? code : null);
    }
  }

  final SourceTransport? transport;
  const SourceSession({this.transport});
  bool get supported =>
      transport != null ||
      (SourceExtensions.transport != null &&
          (Platform.isIOS ||
              Platform.isMacOS ||
              Platform.isAndroid ||
              Platform.isWindows));
  bool get singleAccount => Platform.isAndroid;

  Future<SessionResult> invoke(
      String host, String id, Uri? url, bool chinese) async {
    final value =
        await _call(host, id, url, chinese, url == null ? 'forget' : 'open');
    final result = _result(value, host);
    final file = result.file;
    if (file != null && result.saved && !result.needsLogin) {
      TrustedFileHosts(Prefs().prefs, host, id)
          .stage(file, value['rememberHost']);
    }
    return result;
  }

  Future<bool> needsRestore(String host, String id) async {
    final status = await _call(host, id, null, false, 'restoreStatus');
    return status['migration'] == true;
  }

  Future<SessionResult> restore(String host, String id) async {
    return _result(await _call(host, id, null, false, 'restore'), host);
  }

  SessionResult _result(Map<String, dynamic> value, String host) {
    final site = SourceExtensions.forHost(host);
    final path = value['path'] as String?;
    if (path != null &&
        (!p.isAbsolute(path) ||
            !p.basename(p.dirname(path)).startsWith('anx-source-'))) {
      throw const FileSystemException();
    }
    return SessionResult(
      bookID: value['bookID'] as String?,
      failed: value['failed'] == true,
      transferError: SourceTransferError.values
          .where((e) => value[e.name] == true)
          .firstOrNull,
      saved: value['saved'] == true,
      storageError: value['storageError'] == true,
      needsLogin: value['needsLogin'] == true,
      cancelled: value['cancelled'] == true,
      restriction:
          value['paused'] == true ? SourceAccessPaused.decode(value) : null,
      homeBooks:
          value['homeBooks'] is List ? site.shelf(value['homeBooks']) : null,
      searchBooks: value['searchBooks'] is List
          ? site.shelf(value['searchBooks'])
          : null,
      changed: value['changed'] == true,
      file: path == null ? null : File(path),
    );
  }

  Future<List<WebBook>> books(
      AccountSite site, String? profile, String query) async {
    final home = query.trim().isEmpty;
    if (home && profile == null && !site.publicFeed) {
      throw const RecommendationLoginRequired();
    }
    final value = await _call(
        site.host,
        profile ?? '0' * 32,
        site.searchUrl(query),
        false,
        home && !site.publicFeed
            ? 'recommendations'
            : profile == null
                ? 'publicShelf'
                : 'shelf');
    checkStatus(value);
    return site.shelf(value['books']);
  }

  Future<ShopBookDetails> details(
      AccountSite site, String? profile, WebBook book) async {
    if (!site.isBook(book.url)) throw const FormatException();
    final data = await _call(site.host, profile ?? '0' * 32, book.url, false,
        profile == null ? 'publicDetail' : 'detail');
    checkStatus(data);
    return site.parseDetails(book, data);
  }

  Future<File> download(AccountSite site, String? profile, WebBook book,
      void Function(int, int) progress,
      {bool chinese = false}) async {
    if (!site.isBook(book.url)) throw const FormatException();
    final value = await _call(site.host, profile ?? '0' * 32, book.url, chinese,
        profile == null ? 'publicDownload' : 'download',
        progress: progress);
    checkStatus(value);
    for (final error in SourceTransferError.values) {
      if (value[error.name] == true) throw error;
    }
    final path = value['path'];
    if (value['ready'] != true ||
        path is! String ||
        !p.isAbsolute(path) ||
        !p.basename(p.dirname(path)).startsWith('anx-source-')) {
      throw const FileSystemException();
    }
    final file = File(path);
    if (profile != null) {
      TrustedFileHosts(Prefs().prefs, site.host, profile)
          .stage(file, value['rememberHost']);
    }
    return file;
  }

  Future<void> stopDownload(
      AccountSite site, String? profile, WebBook book) async {
    if (!site.isBook(book.url)) throw const FormatException();
    await _call(
        site.host, profile ?? '0' * 32, book.url, false, 'stopDownload');
  }

  Future<Map<String, dynamic>> _call(
      String host, String id, Uri? url, bool chinese, String operation,
      {void Function(int, int)? progress}) async {
    if (!supported ||
        AccountSite.parseHost(host) != host ||
        (url != null &&
            (url.origin != 'https://$host' || url.userInfo.isNotEmpty))) {
      throw const FormatException();
    }
    final trust = TrustedFileHosts(Prefs().prefs, host, id);
    if (singleAccount && operation != 'stopDownload') {
      final accounts = SourceAccounts(Prefs().prefs, host).profiles;
      if (accounts.length > 1 ||
          (id == '0' * 32
              ? accounts.any((a) => a.saved || a.expired)
              : accounts.firstOrNull?.id != id)) {
        throw const RecommendationLoginRequired();
      }
    }
    final send = transport ?? SourceExtensions.transport!;
    return send(host, id, url, chinese, operation,
        progress: progress,
        trusted:
            (operation == 'download' || operation == 'open') && trust._active
                ? trust.hosts
                : null);
  }
}
