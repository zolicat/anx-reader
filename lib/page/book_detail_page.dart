import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/book_search.dart';
import 'package:anx_reader/service/book_sources.dart';
import 'package:anx_reader/service/source_accounts.dart';
import 'package:anx_reader/service/shop_import.dart';
import 'package:anx_reader/service/source_download.dart';
import 'package:anx_reader/widgets/bookshelf/source_discovery.dart';
import 'package:anx_reader/widgets/bookshelf/reader_reviews.dart';
import 'package:anx_reader/widgets/bookshelf/shop_activity.dart';
import 'package:flutter/material.dart';

enum _ReadFailure { missing, open }

extension ShopTransferMessage on SourceTransferError {
  String? message(L10n l) => switch (this) {
        SourceTransferError.stale => l.shopStale,
        SourceTransferError.tooLarge => l.shopSizeLimit,
        SourceTransferError.manual => l.shopOnSite,
        SourceTransferError.invalid => l.sourceInvalidDownload,
        SourceTransferError.unrecognized => l.shopUnrecognized,
        SourceTransferError.selectionExpired => l.shopSelectionExpired,
        SourceTransferError.pageChanged => l.shopPageChanged,
        SourceTransferError.editionMismatch => l.shopEditionMismatch,
        SourceTransferError.unsupportedLink => l.shopUnsupportedLink,
        SourceTransferError.windowUnavailable => l.shopWindowUnavailable,
        SourceTransferError.serviceUnavailable => l.shopServiceUnavailable,
        SourceTransferError.noFile => l.shopNoFile,
        SourceTransferError.cancelled => null,
      };
}

extension ShopReadMessage on SourceReadFailure {
  String message(L10n l) {
    final text = switch (issue) {
      SourceReadIssue.timeout => l.findErrorTimeout,
      SourceReadIssue.navigation => l.findErrorNavigation,
      SourceReadIssue.http => l.findErrorHttp,
      SourceReadIssue.content => l.findErrorContent,
      SourceReadIssue.transport => l.findErrorTransport,
      SourceReadIssue.interrupted => l.findErrorInterrupted,
      SourceReadIssue.layout => l.findErrorLayout,
    };
    final prefix = issue == SourceReadIssue.http ? 'HTTP ' : '';
    return code == null ? text : '$text ($prefix$code)';
  }
}

bool _tooLarge(String format) {
  final size = RegExp(r'(\d+(?:[.,]\d+)?)\s*(G|M)i?B\b', caseSensitive: false)
      .firstMatch(format);
  if (size == null) return false;
  final mb = double.tryParse(size[1]!.replaceFirst(',', '.'));
  return mb != null && mb * (size[2]!.toUpperCase() == 'G' ? 1024 : 1) > 32;
}

String _language(L10n l, String language) => switch (language.toLowerCase()) {
      'chinese' || 'zh' || 'zho' => l.shopLanguageChinese,
      'english' || 'en' || 'eng' => l.shopLanguageEnglish,
      'japanese' || 'ja' || 'jpn' => l.shopLanguageJapanese,
      'french' || 'fr' || 'fra' => l.shopLanguageFrench,
      'german' || 'de' || 'deu' => l.shopLanguageGerman,
      'spanish' || 'es' || 'spa' => l.shopLanguageSpanish,
      'russian' || 'ru' || 'rus' => l.shopLanguageRussian,
      'korean' || 'ko' || 'kor' => l.shopLanguageKorean,
      _ => language,
    };

class ShopBookDetailPage extends StatefulWidget {
  final BookMatch match;
  final bool Function()? accessPaused;
  final ShopImports? imports;
  final int initial;
  final String Function(BookEdition) label;
  final Future<ShopBookDetails> Function(WebBook)? load;
  final Future<ShopBookDetails> Function(WebBook)? loadDiscovery;
  const ShopBookDetailPage({
    super.key,
    required this.match,
    this.accessPaused,
    this.imports,
    this.initial = 0,
    required this.label,
    required this.load,
    this.loadDiscovery,
  });

  @override
  State<ShopBookDetailPage> createState() => _ShopBookDetailPageState();
}

class _ShopBookDetailPageState extends State<ShopBookDetailPage> {
  late int _index = widget.initial;
  BookEdition get _edition => widget.match.editions[_index];
  Future<ShopBookDetails>? _request;
  bool _allRelated = false;
  ShopTransfer? _task;
  Object? _transferError;
  bool _trashed = false;
  bool _reading = false;
  bool get _busy => _task != null || _reading;

  @override
  void dispose() {
    final active = _task;
    _task = null;
    active?.cancel();
    super.dispose();
  }

  Future<void> _download() async {
    if (_busy) return;
    final task = ShopTransfer();
    setState(() {
      _task = task;
      _transferError = null;
    });
    try {
      final outcome = await widget.imports!.acquire(_edition, task);
      _trashed = outcome == SourceOutcome.trashed;
    } catch (error) {
      if (!task.cancelled) {
        _transferError = task.importing ? SourceTransferError.invalid : error;
      }
    } finally {
      if (mounted) setState(() => _task = null);
      task.dispose();
    }
  }

  Future<void> _read(SourceReceipt receipt) async {
    if (_busy) return;
    setState(() {
      _reading = true;
      _transferError = null;
    });
    try {
      if (!await widget.imports!.read!(receipt.digest)) {
        widget.imports!.forget(_edition);
        _transferError = _ReadFailure.missing;
      }
    } catch (_) {
      _transferError = _ReadFailure.open;
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  void _visit() {
    if (!_busy) Navigator.pop(context, _edition);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _transferError = null;
    _trashed = false;
    _request = switch (_edition.origin) {
      BookOrigin.personal => widget.load?.call(_edition.book),
      BookOrigin.discovery => widget.loadDiscovery?.call(_edition.book),
      _ => null,
    };
    _allRelated = false;
  }

  Future<void> _switchEdition() async {
    final l = L10n.of(context);
    final chosen = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
        ListTile(
            title: Text(l.findVersions,
                style: Theme.of(context).textTheme.titleLarge)),
        for (final (i, e) in widget.match.editions.indexed)
          ListTile(
            title: Text(widget.label(e)),
            subtitle: Text([
              e.book.format,
              if (e.classic != null) '#${e.classic!.id}'
            ].join(' ')),
            selected: i == _index,
            trailing: i == _index ? const Icon(Icons.check_rounded) : null,
            onTap: () => Navigator.pop(sheet, i),
          ),
      ])),
    );
    if (!mounted || chosen == null || chosen == _index) return;
    setState(() {
      _index = chosen;
      _load();
    });
  }

  Future<void> _related(BookEdition other) async {
    if (_busy) return;
    final result = await Navigator.of(context).push<BookEdition>(
      MaterialPageRoute(
          builder: (_) => ShopBookDetailPage(
                match: BookMatch([other]),
                label: widget.label,
                load: widget.load,
                loadDiscovery: widget.loadDiscovery,
                accessPaused: widget.accessPaused,
                imports: widget.imports,
              )),
    );
    if (mounted && result != null) Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    return PopScope<BookEdition>(
        canPop: !_busy,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _task?.cancel();
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(l.readingPageBookDetails),
            centerTitle: false,
            actions: [
              if (widget.match.editions.length > 1)
                TextButton.icon(
                    onPressed: _busy ? null : _switchEdition,
                    icon: const Icon(Icons.swap_horiz_rounded),
                    label: Text(l.shopChangeEdition)),
              const SizedBox(width: 12),
            ],
          ),
          body: SafeArea(
              child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: FutureBuilder<ShopBookDetails>(
                key: ValueKey(_index),
                future: _request,
                builder: (context, snapshot) => _content(
                  snapshot.data ?? ShopBookDetails(_edition.book),
                  snapshot.connectionState == ConnectionState.waiting,
                  snapshot.error,
                ),
              ),
            ),
          )),
        ));
  }

  Widget _actions(ShopBookDetails details, bool loading, Object? error) {
    final l = L10n.of(context);
    final colors = Theme.of(context).colorScheme;
    final library = widget.imports;
    final receipt = library?.receipt(_edition);
    final task = _task;
    final source = _edition.origin;
    final site = (source == BookOrigin.personal && widget.load != null) ||
        (source == BookOrigin.discovery && widget.loadDiscovery != null);
    final local = source == BookOrigin.classic;
    final canGet = library != null &&
        (local ||
            (source == BookOrigin.opds && details.book.openEpub != null) ||
            (site && (details.canDownload || details.pageDownload)));
    final problem = _transferError ?? error;
    final oversized = canGet && _tooLarge(details.book.format);
    final manual = site && !loading && error == null && !canGet;
    final disabled = _busy || problem is SourceAccessPaused;
    final primary = switch (problem) {
      RecommendationLoginRequired() => source == BookOrigin.discovery
          ? l.discoveryOpen(SourceExtensions.discoveryLabel)
          : l.picksLoginAction,
      SourceMigrationRequired() => l.sourceRestoreTitle,
      SourceUnlockRequired() => l.sourceResume,
      _ => local && library == null
          ? l.sourceDownload
          : site
              ? l.findInApp
              : l.sourceWeb,
    };
    final note = switch (_transferError) {
      SourceReadFailure failure => failure.message(l),
      SourceAccessPaused(:final status) =>
        status == null ? l.sourcePaused : 'HTTP $status · ${l.sourcePaused}',
      SourceMigrationRequired() => l.sourceRestoreHint,
      SourceUnlockRequired() => l.sourceLocked,
      RecommendationLoginRequired() => source == BookOrigin.discovery
          ? l.discoveryVerify(SourceExtensions.discoveryLabel)
          : l.sourceExpired,
      _ReadFailure() => l.shopReadFailed,
      null || SourceTransferError.cancelled when _trashed => l.sourceTrashed,
      null when receipt?.outcome == SourceOutcome.duplicate =>
        l.sourceDuplicate,
      null when receipt != null => l.shopAdded,
      null when oversized => l.shopSizeLimit,
      null when manual => l.shopOnSite,
      null when details.pageDownload => l.shopPageDownload,
      SourceTransferError failure => failure.message(l),
      null => null,
      _ => l.sourceFailed,
    };
    final showGet = canGet &&
        !_trashed &&
        !oversized &&
        problem is! SourceAccessPaused &&
        problem is! RecommendationLoginRequired &&
        problem is! SourceUnlockRequired &&
        problem != SourceTransferError.tooLarge &&
        problem != SourceTransferError.manual;
    final hasRead = receipt != null && library?.read != null;
    final showVisit = !local &&
        (showGet ||
            receipt != null ||
            _trashed ||
            (loading && site && library != null));
    final buttons = <Widget>[];
    Widget mainButton(IconData icon, String text, VoidCallback? onTap) =>
        FilledButton.icon(
          onPressed: onTap,
          icon: Icon(icon, size: 20),
          label: Text(text, textAlign: TextAlign.center),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
        );
    if (task != null) {
      return ListenableBuilder(
          listenable: task,
          builder: (context, _) => Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                        child: Text(task.importing
                            ? l.shopChecking
                            : task.cancelled
                                ? l.commonCanceled
                                : details.pageDownload && task.progress == null
                                    ? l.shopPreparing
                                    : l.shopReceiving)),
                    if (!task.importing &&
                        !task.cancelled &&
                        task.progress != null)
                      Text('${(task.progress! * 100).round()}%',
                          style: Theme.of(context).textTheme.labelLarge),
                    if (!task.importing)
                      TextButton(
                          onPressed: task.cancelled ? null : task.cancel,
                          child: Text(l.commonCancel)),
                  ]),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                      value: task.importing ? null : task.progress),
                ],
              )));
    }
    if (receipt != null) {
      if (hasRead) {
        buttons.add(mainButton(
            Icons.menu_book_rounded,
            receipt.outcome == SourceOutcome.duplicate
                ? l.shopResume
                : l.shopRead,
            _reading ? null : () => _read(receipt)));
      }
    } else if (loading && site && library != null) {
      buttons.add(mainButton(Icons.download_rounded, l.shopAcquire, null));
    } else if (problem == SourceTransferError.stale) {
      buttons.add(mainButton(
          Icons.refresh_rounded, l.shopRefresh, () => setState(_load)));
    } else if (showGet) {
      buttons.add(mainButton(Icons.download_rounded, l.shopAcquire, _download));
    } else if (!_trashed) {
      buttons.add(mainButton(
          local ? Icons.download_rounded : Icons.open_in_new_rounded,
          primary,
          disabled ? null : _visit));
    }
    if (showVisit) {
      buttons.add(TextButton.icon(
        onPressed: disabled ? null : _visit,
        icon: const Icon(Icons.open_in_new_rounded, size: 17),
        label: Text(site ? l.findInApp : l.sourceWeb),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: buttons),
      if (receipt?.sync != null) ShopSyncLine(receipt!),
      if (note != null)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
                liveRegion: true,
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                          receipt != null && _transferError == null
                              ? Icons.check_circle_outline_rounded
                              : Icons.info_outline_rounded,
                          size: 17,
                          color: colors.primary),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(note,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                      color: colors.onSurfaceVariant,
                                      height: 1.45))),
                    ]))),
    ]);
  }

  Widget _content(ShopBookDetails details, bool loading, Object? error) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final book = details.book;
    final classic = _edition.classic;
    final local = classic != null;
    final reviews = details.reviews;
    final related = <BookEdition>[
      if (local &&
          book.author.isNotEmpty &&
          !const {'佚名', '不详', '未知'}.contains(book.author))
        ...CatalogBook.all
            .where((b) => b.author == book.author && b.title != book.title)
            .take(18)
            .map(BookEdition.local),
      if (_edition.origin == BookOrigin.personal ||
          _edition.origin == BookOrigin.discovery)
        for (final b in details.related) BookEdition(b, _edition.origin),
    ];
    final fields = {
      l.shopPublisher: details.publisher,
      l.shopYear: details.year,
      l.shopLanguage: _language(l, details.language),
      l.shopPages: details.pages,
      l.shopSeries: details.series,
      'ISBN': details.isbn,
    }..removeWhere((k, v) => v.isEmpty);
    final warning = switch (error) {
      SourceAccessPaused(:final status) =>
        status == null ? l.sourcePaused : 'HTTP $status · ${l.sourcePaused}',
      SourceMigrationRequired() => l.sourceRestoreHint,
      SourceUnlockRequired() => l.sourceLocked,
      RecommendationLoginRequired() => _edition.origin == BookOrigin.discovery
          ? l.discoveryVerify(SourceExtensions.discoveryLabel)
          : l.sourceExpired,
      _ => null,
    };
    final paused = _edition.origin == BookOrigin.personal &&
        (widget.accessPaused?.call() == true ||
            error is SourceAccessPaused ||
            _transferError is SourceAccessPaused);
    final cover = paused ? null : book.cover;
    final fallback = BookJacket(book.title);
    Widget heading(String text, {Widget? trailing}) => Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 14),
          child: Row(children: [
            Expanded(
                child: Text(text,
                    style: theme.textTheme.titleLarge
                        ?.copyWith(fontSize: 20, fontWeight: FontWeight.w700))),
            if (trailing != null) trailing,
          ]),
        );
    final button = Padding(
        padding: const EdgeInsets.only(top: 20),
        child: _actions(details, loading, error));
    final badge = Text(widget.label(_edition),
        style: theme.textTheme.labelLarge?.copyWith(color: colors.primary));
    final identity =
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      badge,
      const SizedBox(height: 7),
      SelectableText(book.title,
          style: theme.textTheme.headlineMedium
              ?.copyWith(fontWeight: FontWeight.w700, height: 1.25)),
      if (book.author.isNotEmpty)
        Padding(
            padding: const EdgeInsets.only(top: 9),
            child: SelectableText(book.author,
                style: theme.textTheme.titleMedium
                    ?.copyWith(color: colors.onSurfaceVariant))),
      if (book.format.isNotEmpty || details.rating.isNotEmpty)
        Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
                spacing: 16,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (details.rating.isNotEmpty)
                    Text.rich(TextSpan(children: [
                      WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Icon(Icons.star_rounded,
                              size: 19,
                              color: colors.primary,
                              semanticLabel: l.shopScore)),
                      TextSpan(
                          text: ' ${details.rating}',
                          style: theme.textTheme.titleSmall),
                    ])),
                  if (book.format.isNotEmpty)
                    Text(book.format,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: colors.onSurfaceVariant)),
                ])),
    ]);
    final metadata = Padding(
      padding: const EdgeInsets.only(top: 19),
      child: Wrap(spacing: 24, runSpacing: 11, children: [
        for (final field in fields.entries)
          SelectableText.rich(
              TextSpan(style: theme.textTheme.bodyMedium, children: [
            TextSpan(
                text: '${field.key}  ',
                style: TextStyle(color: colors.onSurfaceVariant)),
            TextSpan(
                text: field.value,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ])),
      ]),
    );
    final about =
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      heading(l.shopAbout),
      _Expandable(text: book.summary, lines: 6),
    ]);
    final muted =
        theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant);
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 720;
      final inset = wide ? 36.0 : 18.0;
      final room = box.maxWidth - inset * 2;
      final cols = ((room + 18) / 158).round().clamp(2, 6);
      final width = (room - (cols - 1) * 18) / cols;
      final scale = MediaQuery.textScalerOf(context);
      final coverWidth = wide
          ? (room * .25).clamp(188.0, 224.0)
          : (room * .31).clamp(84.0, 152.0);
      final showText = book.summary.isNotEmpty;
      return ListView(
          padding: EdgeInsets.fromLTRB(inset, 16, inset, 60),
          children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                  width: coverWidth,
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AspectRatio(
                            aspectRatio: 1 / 1.42,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(7),
                              child: cover == null
                                  ? fallback
                                  : Image.network(cover.toString(),
                                      cacheWidth: 560,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => fallback),
                            )),
                      ])),
              SizedBox(width: wide ? 36 : 18),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    identity,
                    if (wide && fields.isNotEmpty) metadata,
                    if (wide) button,
                    if (wide && showText) about,
                  ])),
            ]),
            if (!wide) ...[
              if (fields.isNotEmpty) metadata,
              button,
              if (showText) about,
            ],
            const SizedBox(height: 26),
            if (loading)
              LinearProgressIndicator(
                  minHeight: 2, semanticsLabel: l.sourceLoading)
            else if (warning != null)
              Text(warning, style: muted)
            else if (error != null)
              Row(children: [
                Expanded(
                    child: Text(
                        error is SourceReadFailure
                            ? error.message(l)
                            : l.shopPartial,
                        style: muted)),
                TextButton(
                    onPressed: () => setState(_load),
                    child: Text(l.commonRetry)),
              ])
            else ...[
              const Divider(height: 1),
              if (reviews.isEmpty) ...[
                heading(l.shopReviews),
                if (details.partialReviews)
                  Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                          onPressed: _busy ? null : _visit,
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: Text(l.reviewSeeSite)))
                else
                  Text(l.shopNoReviews, style: muted),
              ] else
                ReaderReviews(
                  key: ValueKey(book.url),
                  reviews: reviews,
                  openMore: details.partialReviews ? _visit : null,
                ),
              if (!local || related.isNotEmpty) ...[
                const SizedBox(height: 20),
                const Divider(height: 1),
                heading(local ? l.shopMoreAuthor : l.shopRelated,
                    trailing: related.length <= cols
                        ? null
                        : TextButton(
                            onPressed: () =>
                                setState(() => _allRelated = !_allRelated),
                            child: Text(_allRelated
                                ? l.shopCollapse
                                : l.sourceShowAll))),
                if (related.isEmpty)
                  Text(l.shopNoRelated, style: muted)
                else
                  GridView.builder(
                    shrinkWrap: true,
                    primary: false,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      crossAxisSpacing: 18,
                      mainAxisSpacing: 12,
                      mainAxisExtent: width * 1.42 +
                          scale.scale(15) * 2.64 +
                          scale.scale(13) * 1.34 +
                          17,
                    ),
                    itemCount: _allRelated
                        ? related.length
                        : related.take(cols).length,
                    itemBuilder: (_, i) {
                      final entry = related[i];
                      final b = entry.book;
                      return ShopBookTile(
                          title: b.title,
                          author: b.author,
                          format: b.format,
                          cover: paused ? null : b.cover,
                          added: widget.imports?.receipt(entry) != null,
                          onTap: () => _related(entry));
                    },
                  ),
              ],
            ],
          ]);
    });
  }
}

class _Expandable extends StatefulWidget {
  final String text;
  final int lines;
  const _Expandable({required this.text, required this.lines});
  @override
  State<_Expandable> createState() => _ExpandableState();
}

class _ExpandableState extends State<_Expandable> {
  bool open = false;
  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final style = Theme.of(context).textTheme.bodyLarge!.copyWith(height: 1.65);
    return LayoutBuilder(builder: (context, box) {
      final layout = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: widget.lines)
        ..layout(maxWidth: box.maxWidth);
      final more = layout.didExceedMaxLines;
      layout.dispose();
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!more || open)
          SelectableText(widget.text, style: style)
        else
          Text(widget.text,
              style: style,
              maxLines: widget.lines,
              overflow: TextOverflow.ellipsis),
        if (more)
          TextButton(
              onPressed: () => setState(() => open = !open),
              child: Text(open ? l.shopCollapse : l.shopExpand)),
      ]);
    });
  }
}
