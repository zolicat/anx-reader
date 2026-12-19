import 'dart:math' as math;

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/book_sources.dart';
import 'package:anx_reader/service/book_search.dart';
import 'package:anx_reader/service/source_accounts.dart';
import 'package:flutter/material.dart';

class SourceDiscovery extends StatelessWidget {
  final List<WebBook> books;
  final String? query;
  final String? collection;
  final bool loading;
  final String? notice;
  final int offset;
  final ScrollController scroll;
  final ValueChanged<WebBook> onBook;
  final ValueChanged<int> onNext;
  final VoidCallback onRefresh, onClear;
  final VoidCallback? onSite, onBrowse;
  final SourceAccessPaused? restriction;
  final bool cached;
  final List<BookMatch> matches;
  final bool preview, canRefresh;
  final String actionLabel;
  final String Function(BookEdition) label;
  final ValueChanged<BookMatch> onMatch;
  final bool Function(BookEdition)? inLibrary;

  const SourceDiscovery({
    super.key,
    required this.books,
    required this.preview,
    required this.canRefresh,
    required this.actionLabel,
    required this.matches,
    required this.label,
    required this.onMatch,
    this.inLibrary,
    required this.query,
    this.collection,
    required this.loading,
    required this.notice,
    required this.offset,
    required this.scroll,
    required this.onBook,
    required this.onNext,
    required this.onRefresh,
    required this.onClear,
    required this.onSite,
    this.onBrowse,
    this.restriction,
    this.cached = false,
  });

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final searching = query != null;
    return LayoutBuilder(builder: (context, box) {
      final narrow = box.maxWidth < 600;
      final gap = narrow ? 14.0 : 24.0;
      final scale = MediaQuery.textScalerOf(context);
      final cols =
          ((box.maxWidth + gap) / (narrow ? 118 : 173)).round().clamp(2, 8);
      final width = (box.maxWidth - gap * (cols - 1)) / cols;
      final lines = 2 * scale.scale(15) * 1.32 + scale.scale(13) * 1.34;
      final extent = width * 1.42 + lines + 16;
      final batch = cols * 2;
      final page = offset < books.length ? offset : 0;
      final count = math.min(batch, books.length - page);

      Widget heading(String text, List<Widget> actions) => SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 14, bottom: 10),
              child: Row(children: [
                Expanded(
                    child: Text(text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontSize: narrow ? 19 : 23,
                          fontWeight: FontWeight.w700,
                        ))),
                ...actions,
              ]),
            ),
          );
      Widget grid(int length, IndexedWidgetBuilder builder) =>
          SliverGrid.builder(
            itemCount: length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisExtent: extent,
              crossAxisSpacing: gap,
              mainAxisSpacing: 22,
            ),
            itemBuilder: builder,
          );

      return CustomScrollView(
        controller: scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          if (loading)
            SliverToBoxAdapter(
                child: LinearProgressIndicator(
              minHeight: 2,
              semanticsLabel: l.sourceLoading,
            )),
          if (restriction != null && notice != null)
            SliverToBoxAdapter(
                child: _SourceWaitPanel(
                    restriction!, notice!, actionLabel, onSite, onBrowse))
          else if (notice != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(children: [
                  Expanded(
                      child: Text(notice ?? l.sourceNoMatches,
                          style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant))),
                  if (onSite != null)
                    TextButton(onPressed: onSite, child: Text(actionLabel)),
                ]),
              ),
            ),
          if (searching) ...[
            heading(
                query!.isEmpty
                    ? collection ?? l.sourceChinese
                    : preview
                        ? l.findCached
                        : l.sourceMatches,
                [
                  TextButton.icon(
                      onPressed: onClear,
                      icon: const Icon(Icons.arrow_back_rounded, size: 17),
                      label: Text(l.sourceBackHome)),
                ]),
            if (matches.isEmpty && !loading && notice == null)
              SliverToBoxAdapter(
                  child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(preview ? l.findSubmit : l.findNoMatch,
                          style: theme.textTheme.bodyLarge))),
            SliverGrid.builder(
              itemCount: matches.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: box.maxWidth >= 870 ? 2 : 1,
                crossAxisSpacing: 32,
                mainAxisExtent: math.max(152, 64 + scale.scale(17) * 5.3),
              ),
              itemBuilder: (_, index) {
                final hit = matches[index];
                final b = hit.book;
                final cover = restriction != null &&
                        hit.editions.any((e) => e.origin == BookOrigin.personal)
                    ? null
                    : hit.cover;
                final tag = hit.editions.length > 1
                    ? '${hit.editions.length} ${l.findVersionsUnit}'
                    : label(hit.editions.first);
                final fallback = BookJacket(b.title);
                return InkWell(
                    onTap: () => onMatch(hit),
                    borderRadius: BorderRadius.circular(10),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                          border: Border(
                              bottom: BorderSide(
                                  color: theme.colorScheme.outlineVariant
                                      .withValues(alpha: .45)))),
                      child: Row(children: [
                        SizedBox(
                            width: narrow ? 72 : 84,
                            child: AspectRatio(
                                aspectRatio: 1 / 1.42,
                                child: ClipRRect(
                                    borderRadius: BorderRadius.circular(5),
                                    child: cover == null
                                        ? fallback
                                        : Image.network(cover.toString(),
                                            cacheWidth: 224,
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) =>
                                                fallback)))),
                        SizedBox(width: narrow ? 14 : 20),
                        Expanded(
                            child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(b.title,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis),
                              if (b.author.isNotEmpty)
                                Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(b.author,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                                color: theme.colorScheme
                                                    .onSurfaceVariant),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis)),
                              const SizedBox(height: 10),
                              Text(
                                  [
                                    if (inLibrary != null &&
                                        hit.editions.any(inLibrary!))
                                      l.shopAdded,
                                    tag,
                                    if (b.format.isNotEmpty) b.format
                                  ].join(' · '),
                                  style: theme.textTheme.labelMedium?.copyWith(
                                      color: theme.colorScheme.primary),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ])),
                        Icon(Icons.chevron_right_rounded,
                            size: 20, color: theme.colorScheme.outline),
                      ]),
                    ));
              },
            ),
          ] else if (canRefresh || books.isNotEmpty) ...[
            heading(
                cached && books.isNotEmpty
                    ? l.sourceCachedFeed
                    : l.accountPicks,
                [
                  if (books.length > batch)
                    TextButton.icon(
                        onPressed: () => onNext(batch),
                        icon: const Icon(Icons.navigate_next_rounded, size: 18),
                        label: Text(l.sourceNext)),
                  if (!loading && canRefresh)
                    IconButton(
                        onPressed: onRefresh,
                        tooltip: l.sourceRetry,
                        icon: const Icon(Icons.refresh_rounded)),
                ]),
            grid(count, (_, i) {
              final book = books[i + page];
              return ShopBookTile(
                  title: book.title,
                  author: book.author,
                  format: book.format,
                  cover: restriction == null && !cached ? book.cover : null,
                  added:
                      inLibrary?.call(BookEdition(book, BookOrigin.personal)) ??
                          false,
                  onTap: () => onBook(book));
            }),
          ],
          SliverToBoxAdapter(
            child: SizedBox(
              height: MediaQuery.sizeOf(context).width <= 600 ? 104 : 40,
            ),
          ),
        ],
      );
    });
  }
}

class _SourceWaitPanel extends StatelessWidget {
  const _SourceWaitPanel(
      this.limit, this.message, this.action, this.onSite, this.onBrowse);
  final SourceAccessPaused limit;
  final String message, action;
  final VoidCallback? onSite, onBrowse;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l = L10n.of(context);
    final end = limit.retryAt!;
    String remaining() {
      final seconds = math.max(
          0, (end.difference(DateTime.now()).inMilliseconds / 1000).ceil());
      String two(int n) => n.toString().padLeft(2, '0');
      final hours = seconds ~/ 3600;
      return [
        if (hours > 0) two(hours),
        two(seconds ~/ 60 % 60),
        two(seconds % 60)
      ].join(':');
    }

    return Container(
      margin: const EdgeInsets.only(top: 12, bottom: 4),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.schedule_rounded, size: 19, color: colors.primary),
                const SizedBox(width: 8),
                Text(SourceExtensions.personalLabel,
                    style: theme.textTheme.titleMedium),
              ]),
              if (limit.status != null)
                Text('HTTP ${limit.status}',
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: colors.onSurfaceVariant)),
              StreamBuilder<int>(
                stream: Stream.periodic(const Duration(seconds: 1), (n) => n),
                builder: (context, _) => Text(
                    '${l.sourceWaitLeft}  ${remaining()}',
                    style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.primary,
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ]),
        const SizedBox(height: 10),
        Text(message,
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.55)),
        if (onSite != null || onBrowse != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 8, runSpacing: 4, children: [
              if (onSite != null)
                FilledButton.tonalIcon(
                    onPressed: onSite,
                    icon: const Icon(Icons.language_rounded, size: 18),
                    label: Text(action)),
              if (onBrowse != null)
                TextButton(onPressed: onBrowse, child: Text(l.sourceViewLocal)),
            ]),
          ),
      ]),
    );
  }
}

class ShopBookTile extends StatefulWidget {
  final String title, author, format;
  final Uri? cover;
  final VoidCallback onTap;
  final bool added;
  const ShopBookTile(
      {super.key,
      required this.title,
      required this.author,
      required this.format,
      required this.onTap,
      this.added = false,
      this.cover});

  @override
  State<ShopBookTile> createState() => _ShopBookTileState();
}

class _ShopBookTileState extends State<ShopBookTile> {
  bool hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final book = widget;
    final url = book.cover;
    final format = book.format.split(' · ').first;
    final fallback = BookJacket(book.title);
    return Semantics(
      button: true,
      label: [
        book.title,
        book.author,
        book.format,
        if (book.added) L10n.of(context).shopAdded
      ].where((e) => e.isNotEmpty).join(', '),
      excludeSemantics: true,
      onTap: book.onTap,
      child: Tooltip(
        waitDuration: const Duration(milliseconds: 650),
        message: [
          book.title,
          book.author,
          book.format,
          if (book.added) L10n.of(context).shopAdded
        ].where((s) => s.isNotEmpty).join('\n'),
        child: InkWell(
          onTap: book.onTap,
          onHover: (value) => setState(() => hovered = value),
          borderRadius: BorderRadius.circular(8),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AnimatedSlide(
              offset: hovered ? const Offset(0, -0.018) : Offset.zero,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 150),
              child: AspectRatio(
                aspectRatio: 1 / 1.42,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      boxShadow: [
                        BoxShadow(
                            color: Colors.black
                                .withValues(alpha: hovered ? .24 : .13),
                            blurRadius: hovered ? 14 : 8,
                            offset: const Offset(0, 4)),
                      ]),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(7),
                    child: Stack(fit: StackFit.expand, children: [
                      if (url == null)
                        fallback
                      else
                        Image.network(
                          url.toString(),
                          fit: BoxFit.cover,
                          cacheWidth: 440,
                          filterQuality: FilterQuality.medium,
                          frameBuilder: (_, child, frame, synchronous) =>
                              frame == null ? fallback : child,
                          errorBuilder: (_, __, ___) => fallback,
                        ),
                      if (book.added)
                        Positioned(
                            right: 6,
                            top: 6,
                            child: DecoratedBox(
                                decoration: BoxDecoration(
                                    color: theme.colorScheme.primary,
                                    shape: BoxShape.circle),
                                child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(Icons.check_rounded,
                                        color: theme.colorScheme.onPrimary,
                                        size: 17)))),
                      if (const ['EPUB', 'PDF', 'MOBI', 'FB2', 'AZW3', 'TXT']
                          .contains(format))
                        Positioned(
                            left: 7,
                            bottom: 7,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                  color: const Color(0xCA16171B),
                                  borderRadius: BorderRadius.circular(4)),
                              child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 3),
                                  child: Text(format,
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600))),
                            )),
                    ]),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    height: 1.32,
                    color: hovered
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurface)),
            const SizedBox(height: 3),
            Text(book.author.isEmpty ? book.format : book.author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13,
                    height: 1.34,
                    color: theme.colorScheme.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }
}

// A typeset jacket is also available if a remote edition lacks an image.
class BookJacket extends StatelessWidget {
  final String title;
  const BookJacket(this.title, {super.key});
  static const _inks = [
    (0xff883442, 0xfff8e0bf),
    (0xffe4ba6e, 0xff482b20),
    (0xff213b4b, 0xffecd3a9),
    (0xff457368, 0xfff7edc9),
    (0xffe4dcc2, 0xff9c3523),
    (0xff403949, 0xffefc6a0),
    (0xff223d65, 0xffffe9b4),
    (0xffab643b, 0xfff4eac8),
  ];
  @override
  Widget build(BuildContext context) {
    final index = title.runes.fold<int>(0, (a, b) => a + b);
    final (paper, ink) = _inks[index % _inks.length];
    return ColoredBox(
        color: Color(paper),
        child: CustomPaint(
          painter: _Landscape(index, Color(ink)),
          child: Align(
              alignment: const Alignment(0, -.61),
              child: FractionallySizedBox(
                widthFactor: .8,
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SizedBox(
                      width: 158,
                      child: RichText(
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          text: TextSpan(
                              text: title,
                              style: TextStyle(
                                  color: Color(ink),
                                  fontFamily: 'Songti SC',
                                  fontWeight: FontWeight.w600,
                                  fontSize: title.length <= 5 ? 28 : 19,
                                  height: 1.3,
                                  letterSpacing: 1))),
                    )),
              )),
        ));
  }
}

class _Landscape extends CustomPainter {
  final int seed;
  final Color ink;
  const _Landscape(this.seed, this.ink);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 160, size.height / 227);
    final paint = Paint()..color = ink;
    if (seed % 5 == 0) {
      // A flowering branch.
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;
      canvas.drawPath(
          Path()
            ..moveTo(-5, 216)
            ..quadraticBezierTo(83, 178, 117, 91)
            ..moveTo(54, 171)
            ..quadraticBezierTo(72, 128, 45, 104)
            ..moveTo(77, 146)
            ..quadraticBezierTo(124, 145, 160, 118),
          paint);
      paint.style = PaintingStyle.fill;
      for (final point in const [
        Offset(44, 108),
        Offset(58, 133),
        Offset(80, 146),
        Offset(111, 99),
        Offset(99, 125),
        Offset(131, 130),
        Offset(27, 187)
      ]) {
        canvas.save();
        canvas.translate(point.dx, point.dy);
        for (var i = 0; i < 5; i++) {
          paint.color = ink.withValues(alpha: .52 + .08 * i);
          canvas.drawOval(const Rect.fromLTWH(-4, -13, 8, 11), paint);
          canvas.rotate(2 * math.pi / 5);
        }
        canvas.restore();
      }
    } else if (seed % 5 == 2) {
      canvas.drawCircle(const Offset(103, 115), 24, paint);
      for (var i = 0; i < 13; i++) {
        final line = Path()..moveTo(0, 140 + i * 7);
        for (var x = 0; x <= 160; x += 2) {
          line.lineTo(x.toDouble(), 143 + i * 7 + 4 * math.sin(x / 23 + i / 4));
        }
        paint
          ..color = ink.withValues(alpha: .34)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3;
        canvas.drawPath(line, paint);
      }
      paint
        ..style = PaintingStyle.fill
        ..color = ink;
      canvas.drawPath(
          Path()
            ..moveTo(31, 157)
            ..lineTo(72, 157)
            ..lineTo(66, 163)
            ..lineTo(39, 163)
            ..close()
            ..moveTo(52, 115)
            ..lineTo(52, 154)
            ..lineTo(34, 154)
            ..close()
            ..moveTo(55, 122)
            ..lineTo(69, 151)
            ..lineTo(55, 151)
            ..close(),
          paint);
    } else if (seed % 5 == 4) {
      canvas.drawCircle(const Offset(80, 151), 42, paint);
      for (var i = 0; i < 36; i++) {
        final angle = i * math.pi / 18;
        final v = Offset(math.cos(angle), math.sin(angle));
        paint
          ..strokeWidth = 1.6
          ..color = ink.withValues(alpha: .75);
        canvas.drawLine(const Offset(80, 151) + v * 46,
            const Offset(80, 151) + v * (i.isEven ? 62 : 53), paint);
      }
    } else {
      canvas.drawCircle(
          Offset(38.0 + seed % 4 * 26, 116.0 + seed % 3 * 6), 17, paint);
      for (var i = 0; i < 5; i++) {
        final path = Path()..moveTo(0, 227);
        for (var x = 0; x <= 160; x += 2) {
          final y = 148 +
              14 * i +
              17 * math.sin(x / 34 + i * 2 + seed) +
              5 * math.cos(x / 12 - i + seed / 3);
          path.lineTo(x.toDouble(), y);
        }
        path
          ..lineTo(160, 227)
          ..close();
        paint.color = ink.withValues(alpha: .12 + .045 * i);
        canvas.drawPath(path, paint);
      }
    }
    paint.color = ink.withValues(alpha: .45);
    canvas.drawRect(const Rect.fromLTWH(18, 18, 124, 1), paint);
    paint.color = const Color(0x1f000000);
    canvas.drawRect(const Rect.fromLTWH(4, 0, 2, 227), paint);
  }

  @override
  bool shouldRepaint(_Landscape old) => old.seed != seed || old.ink != ink;
}
