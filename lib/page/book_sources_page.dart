import 'dart:async';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/book_detail_page.dart';
import 'package:anx_reader/service/book_sources.dart';
import 'package:anx_reader/service/book_search.dart';
import 'package:anx_reader/widgets/bookshelf/source_manager.dart';
import 'package:anx_reader/service/source_accounts.dart';
import 'package:anx_reader/service/source_download.dart';
import 'package:anx_reader/service/shop_import.dart';
import 'package:anx_reader/service/shop_sources.dart';
import 'package:anx_reader/service/source_plugins.dart';
import 'package:anx_reader/widgets/bookshelf/source_store.dart';
import 'package:anx_reader/widgets/bookshelf/shop_activity.dart';
import 'package:anx_reader/utils/get_path/get_temp_dir.dart';
import 'package:anx_reader/widgets/bookshelf/source_discovery.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

class BookSourcesPage extends StatefulWidget {
  final SourceSession session;
  final bool active;
  final VoidCallback? onShowShop;
  final ValueChanged<File?>? onImport;
  final Future<SourceReceipt> Function(File)? onDownload;
  final Future<List<SourceReceipt>> Function()? onPending;
  final Future<bool> Function(String)? onRead;
  const BookSourcesPage(
      {super.key,
      this.session = const SourceSession(),
      this.onDownload,
      this.onPending,
      this.onRead,
      this.active = true,
      this.onShowShop,
      this.onImport});
  @override
  State<BookSourcesPage> createState() => BookSourcesPageState();
}

class BookSourcesPageState extends State<BookSourcesPage> {
  late final _imports = ShopImports(
    save: (file) => widget.onDownload!(file),
    onTrustError: () {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(L10n.of(context).deliverySaveFailed)));
      }
    },
    read: widget.onRead == null ? null : (digest) => widget.onRead!(digest),
    fetch: (edition, task) => _sources.acquire(edition, task),
  );

  AccountSource? _adapter;
  AccountSource get _personal => _adapter ??= AccountSource(
      _site, _native ? widget.session : null, _readSite,
      chinese: () => Localizations.localeOf(context).languageCode == 'zh');

  late final _discovery = DiscoverySource(_native ? widget.session : null,
      chinese: () => Localizations.localeOf(context).languageCode == 'zh');
  bool get _discoveryEnabled =>
      SourcePlugins(_catalogs).enabled(BookOrigin.discovery);
  bool _showPopular = false;

  ShopSources get _sources {
    final l = L10n.of(context);
    return ShopSources.installed(
        _catalogs, SourceExtensions.personal == null ? null : _personal,
        classics: l.sourceChinese,
        wiki: l.sourceWiki,
        discovery: _discoveryEnabled ? _discovery : null);
  }

  static const _queryLimit = 180;
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Bookshop search');
  bool _pasting = false;
  final _scroll = ScrollController();
  late AccountSite _site;
  final _catalogs = SearchCatalogs();
  final _failed = <String>{};
  String? _filter;
  bool _preview = false;
  List<WebBook> _home = [];
  bool _needsLogin = false;
  bool _locked = false;
  bool _migration = false;
  bool _checkingRestore = false;
  bool _triedHome = false;
  int _generation = 0;
  SourceAccessPaused? _restriction;
  Timer? _pauseTimer;
  bool _resumeReady = false;
  bool _usingCache = false;

  SourceLocalState get _local => SourceLocalState(Prefs().prefs, _site.host);
  bool get _paused => _restriction != null;
  bool get _canVerify => _restriction?.canVerify == true;

  void _restorePage() {
    if (SourceExtensions.personal == null) return;
    final now = DateTime.now();
    _resumeReady = false;
    _restriction = _local.restriction(now);
    _scheduleReady();
    final active = _accounts.profiles.firstOrNull;
    if (active == null || !active.saved || !_catalogs.personal || !_native) {
      return;
    }
    final cache = _local.picks(active.id, now);
    if (cache == null) return;
    _home = cache.books;
    _usingCache = true;
    _triedHome = cache.fresh || _paused;
  }

  void _pause(SourceAccessPaused error) {
    final next = SourceAccessPaused(
      status: error.status,
      serverWait: error.serverWait,
      retryAt: error.retryAt ?? DateTime.now().add(const Duration(minutes: 15)),
    );
    if (_restriction case final current?) {
      if (!current.canVerify &&
          (next.canVerify || current.retryAt!.isAfter(next.retryAt!))) {
        return;
      }
    }
    setState(() {
      _restriction = next;
      _resumeReady = false;
      _triedHome = true;
    });
    unawaited(_local.saveRestriction(next));
    _scheduleReady();
  }

  void _clearPause() {
    _pauseTimer?.cancel();
    _restriction = null;
    unawaited(_local.saveRestriction(null));
  }

  void _scheduleReady() {
    _pauseTimer?.cancel();
    final end = _restriction?.retryAt;
    if (end == null) return;
    // Restore controls only. No automatic network activity at expiry.
    _pauseTimer = Timer(end.difference(DateTime.now()), () {
      if (!mounted) return;
      setState(() {
        _clearPause();
        _failed.remove(SourceExtensions.personalLabel);
        _resumeReady = true;
        _triedHome = true;
      });
    });
  }

  void _usePicks(List<WebBook> books) {
    _triedHome = true;
    _resumeReady = false;
    _usingCache = false;
    _home = books;
    _page = 0;
    final active = _accounts.profiles.firstOrNull;
    if (active != null && active.saved) {
      unawaited(_local.savePicks(active.id, books, DateTime.now()));
    }
  }

  void _invalidate() {
    _generation++;
    _adapter = null;
    _imports.clear();
    _triedHome = false;
    _usingCache = false;
    _home = [];
  }

  Future<T> _readSite<T>(Future<T> Function(String? profile) run) async {
    if (_paused) throw _restriction!;
    if (_migration) throw const SourceMigrationRequired();
    if (_locked) throw const SourceUnlockRequired();
    if (_needsLogin) throw const RecommendationLoginRequired();
    final generation = _generation;
    final accounts = _accounts;
    final active = accounts.profiles.firstOrNull;
    try {
      return await run(active?.saved == true ? active!.id : null);
    } on SourceAccessPaused catch (error) {
      if (mounted && _generation == generation) _pause(error);
      rethrow;
    } on SourceUnlockRequired catch (error) {
      if (mounted && _generation == generation) {
        setState(() {
          _locked = true;
          _migration = error is SourceMigrationRequired;
        });
      }
      rethrow;
    } on RecommendationLoginRequired {
      if (mounted && _generation == generation) {
        setState(() {
          _invalidate();
          _needsLogin = true;
        });
        if (active != null &&
            active.saved &&
            accounts.profiles.firstOrNull?.id == active.id) {
          try {
            await accounts.select(active, expired: true);
          } catch (_) {
            // Keep the in-memory block even if preferences cannot be updated.
          }
        }
      }
      rethrow;
    }
  }

  String? _query;

  int _page = 0;
  List<BookMatch> _matches = [];
  SourceRequest? _request;
  int? _downloading;
  double? _progress;
  String? _message;
  bool _busy = false;
  bool get _native => widget.session.supported && widget.onDownload != null;
  bool get _blocked => _busy || _downloading != null;
  bool get _tooLong => _search.text.trim().characters.length > _queryLimit;
  bool get _hasQuery {
    final term = _search.text.trim();
    return term.isNotEmpty && term != '.' && term != '..' && !_tooLong;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleFind);
    if (SourceExtensions.personal == null) return;
    final saved = Prefs().prefs.getString(SourceExtensions.addressKey);
    _site = SourceExtensions.forHost(
        _personalHost(saved ?? '') ?? SourceExtensions.personal!.host);
    _needsLogin = _accounts.profiles.firstOrNull?.expired == true;
    _restorePage();
    if (!_triedHome && _canLoadPicks) _loadShelf('');
  }

  @override
  void didUpdateWidget(BookSourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active &&
        widget.active &&
        _query == null &&
        _request == null &&
        !_triedHome &&
        _canLoadPicks) {
      _loadShelf('');
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleFind);
    _request?.close();
    _pauseTimer?.cancel();
    _scroll.dispose();
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  void _reset() {
    _showPopular = false;
    _request?.close();
    _request = null;
    _matches = [];
    _failed.clear();
    _filter = null;
    _preview = false;
    _query = null;
    _page = 0;
    _message = null;
    _downloading = null;
    _progress = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  String? _personalHost(String input) {
    final value = AccountSite.parseHost(input);
    final other = SourceExtensions.discovery?.host;
    return other != null &&
            (value == other || value?.endsWith('.$other') == true)
        ? null
        : value;
  }

  Future<void> _editSite() async {
    final l = L10n.of(context);
    final form = GlobalKey<FormState>();
    var address = _site.host;
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l.sourceSite(SourceExtensions.personalLabel)),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: address,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: l.sourceAddress,
              errorMaxLines: 3,
            ),
            onChanged: (value) => address = value,
            validator: (value) =>
                _personalHost(value ?? '') == null ? l.sourceInvalid : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.sourceStop),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialog, SourceExtensions.personal!.host),
            child: Text(l.sourceReset),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(dialog, _personalHost(address));
              }
            },
            child: Text(l.sourceSave),
          ),
        ],
      ),
    );
    if (!mounted || result == null || result == _site.host) return;
    setState(() {
      _reset();
      _site = SourceExtensions.forHost(result);
    });
    _refreshHome();
    await Prefs().prefs.setString(SourceExtensions.addressKey, result);
  }

  Future<void> _open(Uri url) async {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } on Exception {
      // Also handle platforms that signal a launch failure by returning false.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).sourceBrowserError)),
      );
    }
  }

  void _browse({bool wiki = false}) {
    final term = widget.active && _hasQuery ? _search.text.trim() : '';
    if (wiki) {
      _open(
        Uri.https('zh.wikisource.org', '/w/index.php', {
          'title': 'Special:Search',
          'search': term,
        }),
      );
      return;
    }
    _open(_site.searchUrl(term));
  }

  SourceAccounts get _accounts => SourceAccounts(Prefs().prefs, _site.host);
  bool get _canLoadPicks =>
      widget.active &&
      _native &&
      _catalogs.personal &&
      _accounts.profiles.firstOrNull?.saved == true &&
      !_needsLogin &&
      !_locked &&
      !_paused;

  Future<void> _manage({bool discovery = false}) async {
    final l = L10n.of(context);
    final accounts = discovery ? _discovery.accounts : _accounts;
    final profiles = accounts.profiles;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
                title: Text(l.sourceManage), subtitle: Text(accounts.host)),
            if (!discovery || _discoveryEnabled)
              ListTile(
                leading: const Icon(Icons.login_rounded),
                title: Text(l.sourceLogin),
                subtitle: Text(l.sourceInApp),
                onTap: () => Navigator.pop(sheet, 'login'),
              ),
            for (final profile in profiles)
              ListTile(
                leading: Icon(profile == profiles.first
                    ? Icons.check_circle
                    : Icons.person_outline),
                title: Text(profile.name),
                subtitle: Text(profile.expired
                    ? l.sourceSignedOut
                    : profile.saved
                        ? l.sourceSaved
                        : l.sourceNotSaved),
                onTap: () => Navigator.pop(sheet, profile.id),
                trailing: IconButton(
                  tooltip: l.sourceForget,
                  onPressed: () => Navigator.pop(sheet, '-${profile.id}'),
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
            if (widget.session.singleAccount && profiles.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(Localizations.localeOf(context).languageCode == 'zh'
                    ? 'Android 每个书源保留一个账号。更换账号前，请先在站内退出并移除旧账号。'
                    : 'Android keeps one account per site. Sign out on the site and remove it here before switching.'),
              )
            else
              ListTile(
                leading: const Icon(Icons.person_add_alt),
                title: Text(l.sourceNew),
                onTap: () => Navigator.pop(sheet, '+'),
              ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null || choice == profiles.firstOrNull?.id) {
      return;
    }
    try {
      if (choice == 'login') {
        if (discovery) {
          await _visitDiscovery();
        } else {
          await _visit(_site.searchUrl(''));
        }
        return;
      }
      if (choice == '+') {
        final form = GlobalKey<FormState>();
        var name = '';
        final result = await showDialog<String>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(l.sourceNew),
            content: Form(
              key: form,
              child: TextFormField(
                autofocus: true,
                maxLength: 24,
                decoration: InputDecoration(labelText: l.sourceAlias),
                onChanged: (v) => name = v.trim(),
                validator: (_) =>
                    name.isEmpty || profiles.any((p) => p.name == name)
                        ? l.sourceAccountError
                        : null,
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(l.sourceStop)),
              FilledButton(
                onPressed: () {
                  if (form.currentState!.validate()) {
                    Navigator.pop(dialog, name);
                  }
                },
                child: Text(l.sourceSave),
              ),
            ],
          ),
        );
        if (!mounted || result == null) return;
        await accounts.add(result);
      } else if (choice.startsWith('-')) {
        final profile = profiles.firstWhere((p) => p.id == choice.substring(1));
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(profile.name),
            content: Text(l.sourceForgetHint),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(l.sourceStop)),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(l.sourceForget),
              ),
            ],
          ),
        );
        if (!mounted || confirmed != true) return;
        await accounts.remove(profile, widget.session);
        if (profile.id != profiles.first.id) return;
      } else {
        await accounts.select(profiles.firstWhere((p) => p.id == choice));
      }
      if (discovery && mounted) {
        if (SourceExtensions.discovery != null) _discovery.reset();
        _imports.clear();
        setState(_reset);
        if (_hasQuery) _changed(_search.text);
        return;
      }
      if (mounted) _refreshHome();
    } catch (_) {
      if (mounted) setState(() => _message = l.sourceSessionError);
    }
  }

  Future<bool?> _chooseRestore(SourceProfile account) {
    final l = L10n.of(context);
    return showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: Text(l.sourceRestoreTitle),
                content: SingleChildScrollView(
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('${_site.host} · ${account.name}',
                          style: Theme.of(dialog).textTheme.titleSmall),
                      const SizedBox(height: 12),
                      Text(l.sourceRestoreInfo),
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: Text(l.sourceStop)),
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: Text(l.sourceFreshLogin)),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: Text(l.sourceRestoreAction)),
                ]));
  }

  Future<void> _visitDiscovery({String? term, BookEdition? edition}) async {
    if (_blocked || !_discoveryEnabled || !_native) return;
    final l = L10n.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final pause = _discovery.restriction;
    if (pause != null && !pause.canVerify) {
      setState(
          () => _message = l.discoveryPaused(SourceExtensions.discoveryLabel));
      return;
    }
    final url = edition?.book.url ?? _discovery.site.searchUrl(term ?? '');
    if (edition != null && !_discovery.owns(edition)) return;
    final accounts = _discovery.accounts;
    setState(() {
      _request?.close();
      _request = null;
      _message = null;
      _busy = true;
    });
    File? pending;
    try {
      final active = accounts.profiles.firstOrNull ??
          await accounts.add(l.sourceLocalName);
      if (!mounted) return;
      final result =
          await widget.session.invoke(accounts.host, active.id, url, zh);
      pending = result.file;
      if (!mounted || result.cancelled) return;
      if (result.restriction case final limit?) {
        await _discovery.saveWait(limit);
        _message = l.discoveryPaused(SourceExtensions.discoveryLabel);
        return;
      }
      if (result.storageError ||
          result.failed ||
          result.transferError != null) {
        _message = result.transferError?.message(l) ?? l.sourceSessionError;
        return;
      }
      await accounts.select(active,
          saved: result.saved, expired: result.needsLogin);
      if (SourceExtensions.discovery != null) _discovery.reset();
      if (!mounted) return;
      if (result.needsLogin) {
        _message = l.discoveryVerify(SourceExtensions.discoveryLabel);
        return;
      }
      final books = _showPopular ? result.homeBooks : result.searchBooks;
      if (result.saved || books != null) {
        if (pause?.canVerify == true) await _discovery.saveWait(null);
        _failed.remove(SourceExtensions.discoveryLabel);
      }
      if (pending == null &&
          term != null &&
          _query == term &&
          (books != null || result.saved)) {
        // Reuse the verified page. If the site sent us to its homepage,
        // resume just this source once, leaving other sources untouched.
        final List<BookEdition> items;
        if (books != null) {
          items = [
            for (final book in books) BookEdition(book, BookOrigin.discovery)
          ];
        } else {
          final request = SourceRequest();
          try {
            items = await _discovery.search(request, term, refresh: true);
          } catch (_) {
            _failed.add(SourceExtensions.discoveryLabel);
            return;
          } finally {
            request.close();
          }
        }
        if (!mounted || _query != term) return;
        _matches = BookMatch.group(term, [
          for (final item in _matches.expand((hit) => hit.editions))
            if (item.origin != BookOrigin.discovery) item,
          ...items,
        ]);
        _filter = null;
        _preview = false;
      }
      final file = pending;
      if (file == null || !mounted) return;
      final same = edition != null &&
          result.bookID != null &&
          result.bookID == _discovery.site.bookId(edition.book.url);
      final receipt =
          await _imports.importFile(file, edition: same ? edition : null);
      pending = null;
      _message = switch (receipt.outcome) {
        SourceOutcome.added => l.shopAdded,
        SourceOutcome.duplicate => l.sourceDuplicate,
        SourceOutcome.trashed => l.sourceTrashed,
      };
    } catch (_) {
      _message =
          pending == null ? l.sourceSessionError : l.sourceInvalidDownload;
    } finally {
      if (pending != null) await SourceDownload.discard(pending);
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _inApp(Uri url, {BookEdition? edition}) async {
    if (_busy || _checkingRestore) return;
    if (_paused && (!_canVerify || url.path != '/')) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).sourceWaitServer)));
      return;
    }
    final l = L10n.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final accounts = _accounts;
    final current = accounts.profiles.firstOrNull;
    // Entering account settings from the bookshelf can precede the first feed.
    if (current != null &&
        current.saved &&
        !_triedHome &&
        !_locked &&
        !_needsLogin) {
      _checkingRestore = true;
      try {
        final pending =
            await widget.session.needsRestore(accounts.host, current.id);
        if (!mounted ||
            accounts.host != _site.host ||
            accounts.profiles.firstOrNull?.id != current.id) {
          return;
        }
        if (pending) {
          setState(() {
            _migration = true;
            _locked = true;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _message = l.sourceSessionError);
        return;
      } finally {
        _checkingRestore = false;
      }
    }
    final restore =
        _migration && current != null ? await _chooseRestore(current) : false;
    if (!mounted ||
        restore == null ||
        _busy ||
        (_paused && !_canVerify) ||
        accounts.host != _site.host ||
        accounts.profiles.firstOrNull?.id != current?.id) {
      return;
    }
    setState(() {
      _request?.close();
      _request = null;
      _message = null;
      _busy = true;
    });
    File? pending;
    var refreshHome = false;
    try {
      final active = current ?? await accounts.add(l.sourceLocalName);
      if (!mounted) return;
      final result = restore
          ? await widget.session.restore(accounts.host, active.id)
          : await widget.session.invoke(accounts.host, active.id, url, zh);
      pending = result.file;
      if (!mounted) return;
      if (restore && result.storageError) {
        _message = l.sourceRestoreFailed;
        return;
      }
      if (result.cancelled) return;
      // Failure to present a sheet tells us nothing about the account.
      if (result.transferError == SourceTransferError.windowUnavailable) {
        _message = l.shopWindowUnavailable;
        return;
      }
      var storageError = result.storageError;
      if (result.restriction case final limit?) {
        _pause(limit);
      } else if (!storageError) {
        final expired = result.needsLogin || (!result.saved && active.saved);
        final resumed = result.saved &&
            !expired &&
            (_locked || _needsLogin || !active.saved);
        final home = url.path == '/';
        final snapshot = result.homeBooks;
        final verified = home && result.saved && !expired && snapshot != null;
        if (verified) {
          _clearPause();
          _resumeReady = false;
        }
        if (verified ||
            result.changed ||
            expired ||
            resumed ||
            result.saved != active.saved) {
          _invalidate();
          _locked = false;
          _migration = false;
          _needsLogin = expired;
          if (home) {
            _search.clear();
            _reset();
            refreshHome = !verified && !_paused;
          } else {
            _matches = [];
            _failed.clear();
          }
        }
        try {
          await accounts.select(active, saved: result.saved, expired: expired);
          if (verified && mounted) {
            if (snapshot.isEmpty && !result.changed) {
              _restorePage();
              _triedHome = true;
            } else {
              _usePicks(snapshot);
            }
          } else if (mounted &&
              !expired &&
              result.searchBooks != null &&
              _query?.isNotEmpty == true &&
              url == _site.searchUrl(_query!) &&
              _accounts.profiles.firstOrNull?.id == active.id) {
            _matches = BookMatch.group(_query!, [
              for (final book in result.searchBooks!)
                if (_site.isBook(book.url))
                  BookEdition(book, BookOrigin.personal),
              for (final item in _matches.expand((hit) => hit.editions))
                if (item.origin != BookOrigin.personal) item,
            ]);
            _preview = false;
            _page = 0;
            _filter = null;
            _failed.remove(SourceExtensions.personalLabel);
          }
        } catch (_) {
          storageError = true;
          refreshHome = false;
        }
      }
      if (!mounted) return;
      if (storageError) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l.sourceSaveFailed)));
      }
      final file = pending;
      if (file == null) {
        if (result.failed || result.transferError != null) {
          _message = result.transferError == null
              ? l.sourceFailed
              : result.transferError!.message(l);
        }
        return;
      }
      setState(() => _message = l.sourceWorking);
      final sameBook = edition != null &&
          _site.isBook(edition.book.url) &&
          result.bookID != null &&
          result.bookID == _site.bookId(edition.book.url);
      final receipt =
          await _imports.importFile(file, edition: sameBook ? edition : null);
      final outcome = receipt.outcome;
      pending = null;
      if (!mounted) return;
      switch (outcome) {
        case SourceOutcome.added:
          _message = receipt.sync == null ? null : l.shopAdded;
        case SourceOutcome.duplicate:
          _message = l.sourceDuplicate;
        case SourceOutcome.trashed:
          _message = l.sourceTrashed;
      }
    } catch (_) {
      if (mounted) {
        _message =
            pending == null ? l.sourceSessionError : l.sourceInvalidDownload;
      }
    } finally {
      if (pending != null) await SourceDownload.discard(pending);
      if (mounted) {
        setState(() => _busy = false);
        if (refreshHome && _message == null && _canLoadPicks) {
          _loadShelf('');
        }
      }
    }
  }

  Future<void> showSources() async {
    if (_downloading != null || _busy) return;
    final before = _catalogs.signature;
    final selected = await showModalBottomSheet<SourceAction>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * .8),
        child: SourceManager(
            catalogs: _catalogs,
            host: SourceExtensions.personal == null ? '' : _site.host,
            native: _native,
            account: SourceExtensions.personal == null
                ? null
                : _accounts.profiles.firstOrNull?.name,
            hasQuery: widget.active && _hasQuery),
      ),
    );
    if (!mounted) return;
    await _saveCatalogs(before);
    if (!mounted) return;
    switch (selected) {
      case SourceAction.feedAccount:
        await _manage(discovery: true);
      case SourceAction.feedTrusted:
        await showTrustedHosts(context, _discovery.accounts);
      case SourceAction.feedOpen:
        await _visitDiscovery();
      case SourceAction.account:
        await _manage();
      case SourceAction.trustedHosts:
        await showTrustedHosts(context, _accounts);
      case SourceAction.address:
        await _editSite();
      case SourceAction.browse:
        _showAll();
        if (!widget.active) widget.onShowShop?.call();
      case SourceAction.login:
        _visit(_site.searchUrl(''));
      case SourceAction.website:
        _browse();
      case SourceAction.searchWiki:
        _browse(wiki: true);
      case null:
        break;
    }
  }

  Future<void> _openStore() async {
    if (_busy || _downloading != null) return;
    final before = _catalogs.signature;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => SourceStore(
          catalogs: _catalogs,
          host: SourceExtensions.personal == null ? '' : _site.host),
    ));
    if (mounted) await _saveCatalogs(before);
  }

  Future<void> _saveCatalogs(String before) async {
    if (before == _catalogs.signature) return;
    if (SourceExtensions.discovery != null) _discovery.reset();
    try {
      await _catalogs.save();
    } catch (_) {
      if (mounted) setState(() => _message = L10n.of(context).sourceSaveFailed);
      return;
    }
    if (!mounted) return;
    _request?.close();
    _request = null;
    _home = [];
    _triedHome = false;
    _restorePage();
    if (_query == null || !widget.active || _search.text.trim().isEmpty) {
      _clearSearch();
    } else {
      // Newly enabled sources should not receive a previous query silently.
      _changed(_search.text);
    }
  }

  void _refreshHome() {
    _invalidate();
    _locked = false;
    _migration = false;
    _needsLogin = _accounts.profiles.firstOrNull?.expired == true;
    _restorePage();
    _clearSearch();
  }

  void _clearSearch() {
    _search.clear();
    setState(_reset);
    if (!_triedHome && _canLoadPicks) _loadShelf('');
  }

  void _showAll() {
    _search.clear();
    setState(() {
      _reset();
      _query = '';
      _matches = [
        for (final b in CatalogBook.all) BookMatch([BookEdition.local(b)])
      ];
    });
  }

  Future<void> _loadShelf(String term,
      {bool refresh = false, bool popular = false}) async {
    if (_busy ||
        (popular ? !_discoveryEnabled : term.isEmpty && !_canLoadPicks)) {
      return;
    }
    if (_request != null && term == (_query ?? '') && popular == _showPopular) {
      return;
    }
    final request = SourceRequest();
    final home = term.isEmpty && !popular;
    final sources = popular
        ? ShopSources([_discovery])
        : home
            ? ShopSources([_personal])
            : _sources;
    if (home) _triedHome = true;
    setState(() {
      _reset();
      _request = request;
      _showPopular = popular;
      _resumeReady = false;
      _query = home ? null : term;
    });
    bool active() => mounted && _request == request;
    try {
      await sources.search(request, term,
          refresh: refresh,
          active: active,
          failed: (name, error) => setState(() {
                _failed.add(name);
                if (error != null) {
                  final l = L10n.of(context);
                  _message = '$name · ${error.message(l)}';
                }
              }),
          publish: (batch) => setState(() {
                if (home) {
                  _usePicks(batch.map((item) => item.book).toList());
                } else {
                  _matches = BookMatch.group(term, batch);
                }
              }));
    } finally {
      request.close();
      if (active()) setState(() => _request = null);
    }
  }

  void _changed(String input) {
    if (_blocked) return;
    if (_tooLong) {
      setState(_reset);
      return;
    }
    final term = input.trim();
    if (term.isEmpty) {
      if (_query != null) {
        _clearSearch();
      } else {
        setState(() {});
      }
      return;
    }
    setState(() {
      _reset();
      _query = term;
      _preview = true;
      _matches = BookMatch.group(term, [
        if (_catalogs.classics)
          ...CatalogBook.search(term).map(BookEdition.local),
        for (final b in _home)
          if ('${b.title} ${b.author}'
              .toLowerCase()
              .contains(term.toLowerCase()))
            BookEdition(b, BookOrigin.personal),
      ]);
    });
  }

  // The navigation rail can own keyboard focus outside the shop's subtree.
  bool _handleFind(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.keyF ||
        keyboard.isMetaPressed == keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed ||
        !widget.active ||
        _blocked ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    _searchFocus.requestFocus();
    _search.selection =
        TextSelection(baseOffset: 0, extentOffset: _search.text.length);
    return true;
  }

  Future<void> _pasteQuery() async {
    if (_pasting || _blocked || !widget.active) return;
    final before = _search.text;
    setState(() => _pasting = true);
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    } on PlatformException {
      // Treat denied clipboard access like unavailable text.
    } on MissingPluginException {
      // Keep the existing query when the platform has no clipboard.
    } finally {
      if (mounted) setState(() => _pasting = false);
    }
    if (!mounted ||
        !widget.active ||
        _blocked ||
        _search.text != before ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final term = text?.replaceAll(RegExp(r'[\r\n\t]+'), ' ') ?? '';
    if (term.isEmpty || term.characters.length > _queryLimit) {
      final l = L10n.of(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(term.isEmpty ? l.findPasteUnavailable : l.findQueryLimit)));
      return;
    }
    _search.value = TextEditingValue(
        text: term, selection: TextSelection.collapsed(offset: term.length));
    _changed(term);
    _searchFocus.requestFocus();
  }

  void _lookup() {
    if (!widget.active ||
        _blocked ||
        _pasting ||
        !_hasQuery ||
        _sources.enabled.isEmpty) {
      return;
    }
    FocusScope.of(context).unfocus();
    _loadShelf(_search.text.trim());
  }

  Future<void> _visit(Uri url, {BookEdition? edition}) =>
      _native ? _inApp(url, edition: edition) : _open(url);

  String _label(BookEdition edition) => switch (edition.origin) {
        BookOrigin.discovery => SourceExtensions.discoveryLabel,
        BookOrigin.personal => SourceExtensions.personalLabel,
        BookOrigin.wiki => L10n.of(context).sourceWiki,
        BookOrigin.classic => L10n.of(context).sourceChinese,
        BookOrigin.opds => edition.catalog!,
      };

  Future<void> _choose(BookMatch hit) async {
    FocusScope.of(context).unfocus();
    final saved = hit.editions.indexWhere((entry) =>
        (_filter == null || _filter == _label(entry)) &&
        _imports.receipt(entry) != null);
    final initial = saved >= 0
        ? saved
        : _filter == null
            ? hit.editions.indexWhere((e) => e.origin == BookOrigin.personal)
            : hit.editions.indexWhere((e) => _label(e) == _filter);
    final choice = await Navigator.of(context).push<BookEdition>(
      MaterialPageRoute(
        builder: (_) => ShopBookDetailPage(
          match: hit,
          accessPaused: () => _paused,
          initial: initial < 0 ? 0 : initial,
          label: _label,
          imports: widget.onDownload == null ? null : _imports,
          load: _native && _catalogs.personal ? _personal.details : null,
          loadDiscovery:
              _native && _discoveryEnabled ? _discovery.details : null,
        ),
      ),
    );
    if (!mounted) return;
    setState(() {}); // Refresh badges after returning from any nested detail.
    if (choice == null) return;
    switch (choice.origin) {
      case BookOrigin.discovery:
        if (_native) {
          await _visitDiscovery(edition: choice);
        } else {
          _open(choice.book.url);
        }
      case BookOrigin.personal:
        _visit(_needsLogin || _locked ? _site.searchUrl('') : choice.book.url,
            edition: choice);
      case BookOrigin.classic:
        _request?.close();
        _request = null;
        await _download(choice.classic!);
      case BookOrigin.wiki:
      case BookOrigin.opds:
        await _open(choice.book.url);
    }
  }

  Future<void> _download(CatalogBook book) async {
    if (_request != null) return;
    final task = SourceRequest();
    setState(() {
      _request = task;
      _downloading = book.id;
      _progress = null;
    });
    File? temp;
    try {
      final bytes = await task.download(book, (received, size) {
        if (!mounted || task != _request || size <= 0) return;
        final value = (received / size).clamp(0.0, 1.0);
        if (_progress == null || (value - _progress!).abs() > 0.02) {
          setState(() => _progress = value);
        }
      });
      if (!mounted || task != _request) return;
      final dir = await getAnxTempDir();
      final name = book.title.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
      final id = book.id;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      temp = File(p.join(dir.path, '$name-$id-$stamp.epub'));
      await temp.writeAsBytes(bytes, flush: true);
      if (!mounted || task != _request) return;
      if (widget.onImport == null) throw const FormatException();
      widget.onImport!(temp);
      temp = null; // The duplicate checker and import dialog now own this file.
    } on Exception {
      if (!mounted || task != _request) return;
      final l = L10n.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l.sourceFailed),
          action: SnackBarAction(
            label: l.sourceWeb,
            onPressed: () => _open(book.details),
          ),
        ),
      );
    } finally {
      task.close();
      if (mounted && task == _request) {
        setState(() {
          _request = null;
          _downloading = null;
          _progress = null;
        });
      }
      if (temp != null) {
        try {
          await temp.delete();
        } on FileSystemException {
          // The system may have already removed the partial cache file.
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return const SizedBox.shrink();
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 650;
    final failed = _failed.join('、');
    final query = _query;
    final downloading = _downloading != null;
    final blocked = _blocked;
    final available = _sources.enabled.isNotEmpty;
    final matches = _filter == null
        ? _matches
        : _matches
            .where((m) => m.editions.any((d) => _label(d) == _filter))
            .toList();
    final filters = {
      for (final m in _matches)
        for (final edition in m.editions) _label(edition)
    };
    final home = query == null;
    final localCatalog =
        home && SourceExtensions.personal == null && _catalogs.classics;
    final canLogin = home && _catalogs.personal && !_canLoadPicks;
    String? status() {
      if (_discoveryEnabled &&
          _failed.contains(SourceExtensions.discoveryLabel)) {
        if (_discovery.verificationRequired) {
          return l.discoveryVerify(SourceExtensions.discoveryLabel);
        }
        if (_discovery.restriction != null) {
          return l.discoveryPaused(SourceExtensions.discoveryLabel);
        }
      }
      if (!_showPopular && _paused && _catalogs.personal) {
        return _canVerify ? l.sourceWaitLocal : l.sourceWaitServer;
      }
      if (_message != null) return _message;
      if (!available) return l.findDisabled;
      if (!_showPopular && _catalogs.personal) {
        if (_resumeReady && _canLoadPicks) return l.sourceTryAgain;
        if (_migration) return l.sourceRestoreHint;
        if (_locked) return l.sourceLocked;
        if (_needsLogin) return l.sourceExpired;
      }
      if (!home) return _failed.isEmpty ? null : '$failed · ${l.findFailed}';
      if (!_catalogs.personal) {
        return SourceExtensions.personal == null || _discoveryEnabled
            ? null
            : l.picksEnable(SourceExtensions.personalLabel);
      }
      if (canLogin) {
        return _native
            ? '${l.picksSignIn(SourceExtensions.personalLabel)} ${l.sourceSessionNote}'
            : l.picksSignIn(SourceExtensions.personalLabel);
      }
      if (_failed.isNotEmpty) return l.picksUnavailable;
      if (_home.isEmpty && _request == null) return l.picksEmpty;
      return null;
    }

    final manage =
        !available || (home && !_catalogs.personal && !_discoveryEnabled);
    final canSubmit = !blocked &&
        !_pasting &&
        available &&
        _hasQuery &&
        !(_request != null && _search.text.trim() == _query);
    Widget searchAction(String label, IconData icon, VoidCallback? onPressed,
        {double? size, bool filled = false}) {
      final glyph = Icon(icon, size: size, semanticLabel: label);
      return Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: filled
            ? IconButton.filled(onPressed: onPressed, icon: glyph)
            : IconButton(onPressed: onPressed, icon: glyph),
      );
    }

    // Keep the actions outside TextField so macOS exposes each as a button.
    final input = Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(18),
      child: Row(children: [
        Expanded(
          child: Semantics(
            label: l.findHint,
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              autofocus: const {
                TargetPlatform.macOS,
                TargetPlatform.linux,
                TargetPlatform.windows
              }.contains(theme.platform),
              enabled: !blocked,
              textInputAction: TextInputAction.search,
              onChanged: _changed,
              onSubmitted: (_) => _lookup(),
              style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: wide ? 19 : 16, fontWeight: FontWeight.w400),
              decoration: InputDecoration(
                hint: ExcludeSemantics(
                  child: Text(l.findHint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: wide ? 18 : 15)),
                ),
                prefixIcon: Padding(
                    padding: EdgeInsets.symmetric(horizontal: wide ? 18 : 10),
                    child: const Icon(Icons.search_rounded, size: 25)),
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: wide ? 16 : 14),
              ),
            ),
          ),
        ),
        if (_search.text.isNotEmpty || _query != null)
          searchAction(
              l.sourceClear, Icons.close_rounded, blocked ? null : _clearSearch,
              size: 19),
        searchAction(l.findPaste, Icons.content_paste_rounded,
            blocked || _pasting ? null : _pasteQuery,
            size: 20),
        if (wide)
          FilledButton(
              onPressed: canSubmit ? _lookup : null, child: Text(l.sourceGo))
        else
          searchAction(l.sourceGo, Icons.arrow_forward_rounded,
              canSubmit ? _lookup : null,
              filled: true),
        const SizedBox(width: 8),
      ]),
    );
    return PopScope(
        canPop: !_busy,
        child: Scaffold(
          appBar: AppBar(
              automaticallyImplyLeading: false,
              title: Text(l.navBarBookshop),
              centerTitle: false,
              actions: [
                if (wide)
                  TextButton.icon(
                      onPressed:
                          blocked ? null : () => widget.onImport?.call(null),
                      icon: const Icon(Icons.file_open_outlined, size: 19),
                      label: Text(l.sourceImport))
                else
                  IconButton(
                      tooltip: l.sourceImport,
                      icon: const Icon(Icons.file_open_outlined),
                      onPressed:
                          blocked ? null : () => widget.onImport?.call(null)),
                if (widget.onDownload != null)
                  IconButton(
                      tooltip: l.shopTransfers,
                      onPressed: blocked
                          ? null
                          : () => showShopActivity(
                              context, _imports, widget.onPending),
                      icon: const Icon(Icons.download_for_offline_outlined)),
                if (wide)
                  TextButton.icon(
                      onPressed: blocked ? null : _openStore,
                      icon: const Icon(Icons.storefront_outlined, size: 19),
                      label: Text(l.shopStore))
                else
                  IconButton(
                      tooltip: l.shopStore,
                      onPressed: blocked ? null : _openStore,
                      icon: const Icon(Icons.storefront_outlined)),
                IconButton(
                    tooltip: l.findManage,
                    onPressed: blocked ? null : showSources,
                    icon: const Icon(Icons.travel_explore_rounded)),
                const SizedBox(width: 10),
              ]),
          body: SafeArea(
              child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1360),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: wide ? 36 : 16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 10),
                      input,
                      if (_tooLong)
                        Text(l.findQueryLimit,
                            style: TextStyle(color: theme.colorScheme.error)),
                      const SizedBox(height: 8),
                      if (_busy) const LinearProgressIndicator(),
                      if (_discoveryEnabled &&
                          (home ||
                              _failed
                                  .contains(SourceExtensions.discoveryLabel)))
                        Wrap(spacing: 8, children: [
                          if (home)
                            TextButton.icon(
                              icon: const Icon(
                                  Icons.local_fire_department_outlined),
                              label: Text(l.discoveryPopular(
                                  SourceExtensions.discoveryLabel)),
                              onPressed: blocked
                                  ? null
                                  : () => _loadShelf('', popular: true),
                            ),
                          if (_native &&
                              _failed
                                  .contains(SourceExtensions.discoveryLabel) &&
                              _discovery.restriction?.canVerify != false)
                            TextButton.icon(
                              icon: const Icon(Icons.verified_user_outlined),
                              label: Text(l.discoveryOpen(
                                  SourceExtensions.discoveryLabel)),
                              onPressed: blocked
                                  ? null
                                  : () => _visitDiscovery(term: _query),
                            ),
                        ]),
                      if (downloading)
                        Row(children: [
                          Expanded(
                              child: LinearProgressIndicator(value: _progress)),
                          TextButton(
                              onPressed: () => setState(() {
                                    _request?.close();
                                    _request = null;
                                    _downloading = null;
                                  }),
                              child: Text(l.sourceStop))
                        ]),
                      if (query != null && filters.length > 1)
                        SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(children: [
                              for (final f in <String?>[null, ...filters])
                                Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: ChoiceChip(
                                      showCheckmark: false,
                                      shape: const StadiumBorder(),
                                      label: Text(f ?? l.findAll),
                                      selected: _filter == f,
                                      onSelected: (_) => setState(() {
                                        _filter = f;
                                        if (_scroll.hasClients) {
                                          _scroll.jumpTo(0);
                                        }
                                      }),
                                    )),
                            ])),
                      Expanded(
                          child: AbsorbPointer(
                              absorbing: blocked,
                              child: SourceDiscovery(
                                books: _home,
                                collection: localCatalog
                                    ? l.sourceChinese
                                    : _showPopular
                                        ? l.discoveryPopular(
                                            SourceExtensions.discoveryLabel)
                                        : null,
                                restriction: _catalogs.personal &&
                                        !_showPopular &&
                                        !_failed.contains(
                                            SourceExtensions.discoveryLabel)
                                    ? _restriction
                                    : null,
                                cached: _usingCache ||
                                    _paused ||
                                    _failed.contains(
                                        SourceExtensions.personalLabel),
                                onBrowse: home && _paused && _catalogs.classics
                                    ? _showAll
                                    : null,
                                query: localCatalog ? '' : query,
                                matches: localCatalog
                                    ? [
                                        for (final book in CatalogBook.all)
                                          BookMatch([BookEdition.local(book)])
                                      ]
                                    : matches,
                                preview: _preview,
                                canRefresh: _canLoadPicks,
                                actionLabel: _canVerify && !manage
                                    ? l.sourceVerifyHere
                                    : _resumeReady && _canLoadPicks
                                        ? l.sourceRefreshPicks
                                        : manage
                                            ? l.findManage
                                            : _migration
                                                ? l.sourceRestoreTitle
                                                : _locked
                                                    ? l.sourceResume
                                                    : _needsLogin || canLogin
                                                        ? l.picksLoginAction
                                                        : l.sourceOpenSite,
                                label: _label,
                                loading: _request != null && !downloading,
                                scroll: _scroll,
                                offset: _page,
                                notice: status(),
                                onBook: (b) => _choose(BookMatch(
                                    [BookEdition(b, BookOrigin.personal)])),
                                onMatch: _choose,
                                inLibrary: (e) => _imports.receipt(e) != null,
                                onNext: (count) => setState(() {
                                  _page = _page + count >= _home.length
                                      ? 0
                                      : _page + count;
                                  _scroll.jumpTo(0);
                                }),
                                onRefresh: () => _loadShelf(_query ?? '',
                                    refresh: true, popular: _showPopular),
                                onClear: _clearSearch,
                                onSite: _failed.contains(
                                        SourceExtensions.discoveryLabel)
                                    ? null
                                    : manage
                                        ? showSources
                                        : _paused
                                            ? _canVerify
                                                ? () =>
                                                    _visit(_site.searchUrl(''))
                                                : null
                                            : _resumeReady && _canLoadPicks
                                                ? () => _loadShelf(_query ?? '',
                                                    refresh: true)
                                                : _needsLogin || _locked
                                                    ? () => _visit(
                                                        _site.searchUrl(''))
                                                    : home ||
                                                            _failed.contains(
                                                                SourceExtensions
                                                                    .personalLabel)
                                                        ? () => _visit(
                                                            _site.searchUrl(
                                                                query ?? ''))
                                                        : null,
                              ))),
                    ]),
              ),
            ),
          )),
        ));
  }
}
