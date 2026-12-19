import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/shop_import.dart';
import 'package:anx_reader/service/source_download.dart';
import 'package:anx_reader/service/sync/shop_sync.dart';
import 'package:flutter/material.dart';

class ShopSyncLine extends StatelessWidget {
  const ShopSyncLine(this.receipt, {super.key});
  final SourceReceipt receipt;

  @override
  Widget build(BuildContext context) {
    final sync = receipt.sync;
    if (sync == null) return const SizedBox.shrink();
    final l = L10n.of(context);
    final theme = Theme.of(context);
    return ValueListenableBuilder<ShopSyncState>(
      valueListenable: sync,
      builder: (_, state, __) {
        final (icon, label) = switch (state) {
          ShopSyncState.disabled => (Icons.cloud_off_outlined, l.shopSyncOff),
          ShopSyncState.waiting => (Icons.schedule_rounded, l.shopSyncWait),
          ShopSyncState.syncing => (
              Icons.cloud_upload_outlined,
              l.shopSyncBusy
            ),
          ShopSyncState.complete => (Icons.cloud_done_outlined, l.shopSyncOK),
          ShopSyncState.failed => (Icons.sync_problem_rounded, l.shopSyncFail),
        };
        final color = state == ShopSyncState.failed
            ? theme.colorScheme.error
            : theme.colorScheme.onSurfaceVariant;
        return Semantics(
          liveRegion: true,
          child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: color),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(label,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: color))),
                  if (receipt.retry != null &&
                      (state == ShopSyncState.waiting ||
                          state == ShopSyncState.failed))
                    TextButton(
                        onPressed: receipt.retry,
                        child: Text(state == ShopSyncState.failed
                            ? l.shopSyncRetry
                            : l.shopSyncNow)),
                ],
              )),
        );
      },
    );
  }
}

Future<void> showShopActivity(BuildContext context, ShopImports imports,
    Future<List<SourceReceipt>> Function()? pending) {
  final l = L10n.of(context);
  final activity = imports.activity.toList();
  final restored = pending?.call();
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
        child: ConstrainedBox(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * .72),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.shopTransfers,
                  style: Theme.of(sheet).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(l.shopRecent, style: Theme.of(sheet).textTheme.bodySmall),
              const SizedBox(height: 12),
              Flexible(
                  child: FutureBuilder<List<SourceReceipt>>(
                      future: restored,
                      builder: (_, snapshot) {
                        final unique = {
                          for (final r in [...activity, ...?snapshot.data])
                            r.digest: r
                        };
                        final rows = unique.values.toList();
                        if (rows.isEmpty) {
                          return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: snapshot.connectionState ==
                                      ConnectionState.waiting
                                  ? const LinearProgressIndicator()
                                  : Text(snapshot.hasError
                                      ? l.shopReadFailed
                                      : l.shopNone));
                        }
                        return ListView.separated(
                          shrinkWrap: true,
                          itemCount: rows.length,
                          separatorBuilder: (_, __) =>
                              const Divider(height: 22),
                          itemBuilder: (_, index) {
                            final item = rows[index];
                            return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(children: [
                                    Expanded(
                                        child: Text(
                                            item.title.isEmpty
                                                ? l.shopAdded
                                                : item.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(sheet)
                                                .textTheme
                                                .titleMedium)),
                                    if (imports.read != null)
                                      IconButton(
                                          icon: const Icon(
                                              Icons.menu_book_outlined),
                                          tooltip: l.shopRead,
                                          onPressed: () async {
                                            Navigator.of(sheet).pop();
                                            try {
                                              if (await imports
                                                  .read!(item.digest)) {
                                                return;
                                              }
                                            } catch (_) {}
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(SnackBar(
                                                      content: Text(
                                                          l.shopReadFailed)));
                                            }
                                          }),
                                  ]),
                                  ShopSyncLine(item),
                                ]);
                          },
                        );
                      })),
            ]),
      ),
    )),
  );
}
