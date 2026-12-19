import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/book_sources.dart';
import 'package:flutter/material.dart';

class ReaderReviews extends StatefulWidget {
  final List<ReaderReview> reviews;
  final VoidCallback? openMore;
  const ReaderReviews({super.key, required this.reviews, this.openMore});
  @override
  State<ReaderReviews> createState() => _ReaderReviewsState();
}

class _ReaderReviewsState extends State<ReaderReviews> {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _latest = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted =
        theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    final entries = widget.reviews;
    final order = List<int>.generate(entries.length, (i) => i);
    final dates = entries
        .map((r) => DateTime.tryParse(r.date)?.millisecondsSinceEpoch)
        .toList();
    if (_latest) {
      order.sort((a, b) {
        final left = dates[a], right = dates[b];
        if (left == right) return a.compareTo(b);
        if (left == null) return 1;
        if (right == null) return -1;
        return right.compareTo(left);
      });
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
                spacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(l.shopReviews,
                      style: theme.textTheme.titleLarge?.copyWith(
                          fontSize: 20, fontWeight: FontWeight.w700)),
                  Text(l.reviewsLoaded(entries.length), style: muted),
                ]),
            if (dates.whereType<int>().toSet().length > 1)
              TextButton.icon(
                icon: const Icon(Icons.sort_rounded, size: 18),
                label: Text(_latest ? l.reviewLatest : l.reviewOriginal),
                onPressed: () {
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                  setState(() => _latest = !_latest);
                },
              ),
          ],
        ),
      ),
      Container(
        constraints: BoxConstraints(
            maxHeight:
                (MediaQuery.sizeOf(context).height * .48).clamp(230.0, 500.0)),
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border:
              Border.all(color: colors.outlineVariant.withValues(alpha: .65)),
        ),
        clipBehavior: Clip.antiAlias,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            interactive: true,
            child: ListView.separated(
              key: const ValueKey('reader-reviews'),
              primary: false,
              controller: _scroll,
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 16, 22, 16),
              itemCount: entries.length,
              separatorBuilder: (_, __) =>
                  Divider(height: 32, color: colors.outlineVariant),
              itemBuilder: (context, index) {
                final r = entries[order[index]];
                return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(
                            child: Row(children: [
                          Icon(Icons.account_circle_outlined,
                              size: 20, color: colors.onSurfaceVariant),
                          const SizedBox(width: 8),
                          Flexible(
                              flex: 2,
                              child: Text(
                                  r.name.isEmpty ? l.shopAnonymous : r.name,
                                  style: theme.textTheme.titleSmall,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis)),
                          if (r.rating.isNotEmpty) ...[
                            const SizedBox(width: 12),
                            Icon(Icons.star_rounded,
                                size: 17,
                                color: colors.primary,
                                semanticLabel: l.shopScore),
                            const SizedBox(width: 3),
                            Flexible(
                                child: Text(r.rating,
                                    style: theme.textTheme.labelLarge,
                                    overflow: TextOverflow.ellipsis)),
                          ]
                        ])),
                        if (r.date.isNotEmpty) ...[
                          const SizedBox(width: 10),
                          ConstrainedBox(
                              constraints: BoxConstraints(
                                  maxWidth:
                                      (MediaQuery.sizeOf(context).width * .31)
                                          .clamp(86.0, 186.0)),
                              child: Text(r.date,
                                  style: muted,
                                  maxLines: 2,
                                  textAlign: TextAlign.end,
                                  overflow: TextOverflow.ellipsis)),
                        ],
                      ]),
                      const SizedBox(height: 8),
                      SelectableText(r.body,
                          style:
                              theme.textTheme.bodyLarge?.copyWith(height: 1.6)),
                    ]);
              },
            ),
          ),
        ),
      ),
      if (widget.openMore != null)
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                onPressed: widget.openMore,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text(l.reviewSeeSite))),
    ]);
  }
}
