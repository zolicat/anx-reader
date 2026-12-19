import 'package:anx_reader/service/book_sources.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/book_search.dart';
import 'package:anx_reader/service/source_accounts.dart';
import 'package:anx_reader/service/source_plugins.dart';
import 'package:flutter/material.dart';

import 'source_store.dart';

enum SourceAction {
  account,
  trustedHosts,
  login,
  website,
  address,
  browse,
  searchWiki,
  feedAccount,
  feedTrusted,
  feedOpen
}

Future<void> showTrustedHosts(BuildContext context, SourceAccounts accounts) {
  final l = L10n.of(context);
  final account = accounts.profiles.firstOrNull;
  final scope = account != null && account.saved && !account.expired
      ? TrustedFileHosts(accounts.prefs, accounts.host, account.id)
      : null;
  var busy = false;
  var failed = false;
  return showDialog<void>(
    context: context,
    builder: (dialog) => StatefulBuilder(builder: (context, refresh) {
      final hosts = scope?.hosts ?? const <String>[];
      Future<void> revoke(String host) async {
        if (busy || scope == null) return;
        refresh(() {
          busy = true;
          failed = false;
        });
        try {
          await scope.revoke(host);
        } catch (_) {
          failed = true;
        } finally {
          if (context.mounted) refresh(() => busy = false);
        }
      }

      return AlertDialog(
        scrollable: true,
        title: Text(l.deliveryHosts),
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                  [accounts.host, if (account != null) account.name]
                      .join(' · '),
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 12),
              Text(scope == null ? l.deliveryLogin : l.deliveryHint),
              if (scope != null && hosts.isEmpty)
                Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(l.deliveryEmpty)),
              for (final host in hosts) ...[
                const Divider(),
                Row(children: [
                  Expanded(child: Text(host, textDirection: TextDirection.ltr)),
                  TextButton(
                    onPressed: busy ? null : () => revoke(host),
                    child: Text(l.deliveryRevoke),
                  ),
                ]),
              ],
              if (failed)
                Text(l.deliverySaveFailed,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog), child: Text(l.commonOk)),
        ],
      );
    }),
  );
}

class SourceManager extends StatefulWidget {
  final SearchCatalogs catalogs;
  final String host;
  final String? account;
  final bool native;
  final bool hasQuery;
  const SourceManager(
      {super.key,
      required this.catalogs,
      required this.host,
      required this.native,
      required this.account,
      required this.hasQuery});
  @override
  State<SourceManager> createState() => _SourceManagerState();
}

class _SourceManagerState extends State<SourceManager> {
  SearchCatalogs get prefs => widget.catalogs;
  void _select(SourceAction which) => Navigator.pop(context, which);

  Future<void> _add() async {
    final entry = await showCatalogForm(context, prefs);
    if (mounted && entry != null) setState(() => prefs.opds.add(entry));
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final plugins = SourcePlugins(prefs);
    return SafeArea(
        child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 20),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                      title: Text(l.findManage,
                          style: Theme.of(context).textTheme.titleLarge),
                      subtitle: Text(l.findRemote),
                      trailing: IconButton(
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close))),
                  Wrap(spacing: 8, children: [
                    FilledButton.tonalIcon(
                        onPressed: () async {
                          await Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                  builder: (_) => SourceStore(
                                      catalogs: prefs, host: widget.host)));
                          if (mounted) setState(() {});
                        },
                        icon: const Icon(Icons.storefront_outlined),
                        label: Text(sourceStoreTitle(context))),
                    OutlinedButton.icon(
                        onPressed: prefs.opds.length < SourcePlugins.maxCatalogs
                            ? _add
                            : null,
                        icon: const Icon(Icons.add),
                        label: Text(l.findAdd)),
                  ]),
                  if (plugins.installed(BookOrigin.personal))
                    SwitchListTile(
                        value: prefs.personal,
                        onChanged: (v) => setState(() => prefs.personal = v),
                        title: Text(SourceExtensions.personalLabel),
                        subtitle: Text(widget.host)),
                  Wrap(children: [
                    if (widget.native && SourceExtensions.personal != null)
                      TextButton.icon(
                          onPressed: () => _select(SourceAction.account),
                          icon: const Icon(Icons.person_outline),
                          label: Text(widget.account ?? l.sourceManage)),
                    if (widget.native && SourceExtensions.personal != null)
                      TextButton.icon(
                          onPressed: () => _select(SourceAction.trustedHosts),
                          icon: const Icon(Icons.verified_user_outlined),
                          label: Text(l.deliveryHosts)),
                    if (plugins.installed(BookOrigin.personal)) ...[
                      if (widget.native)
                        TextButton(
                            onPressed: () => _select(SourceAction.login),
                            child: Text(l.sourceLogin)),
                      TextButton(
                          onPressed: () => _select(SourceAction.website),
                          child: Text(widget.hasQuery
                              ? l.sourceWebSearch
                              : l.sourceWeb)),
                      TextButton(
                          onPressed: () => _select(SourceAction.address),
                          child: Text(
                              l.sourceSite(SourceExtensions.personalLabel))),
                    ],
                  ]),
                  const Divider(),
                  if (plugins.installed(BookOrigin.discovery)) ...[
                    SwitchListTile(
                      value: prefs.discovery,
                      onChanged: (v) => setState(() => prefs.discovery = v),
                      title: Text(SourceExtensions.discoveryLabel),
                      subtitle: Text(SourceExtensions.discovery!.host),
                    ),
                    if (widget.native)
                      Wrap(children: [
                        TextButton.icon(
                            onPressed: () => _select(SourceAction.feedAccount),
                            icon: const Icon(Icons.person_outline),
                            label: Text(l.sourceManage)),
                        TextButton.icon(
                            onPressed: () => _select(SourceAction.feedTrusted),
                            icon: const Icon(Icons.verified_user_outlined),
                            label: Text(l.deliveryHosts)),
                        if (prefs.discovery)
                          TextButton(
                              onPressed: () => _select(SourceAction.feedOpen),
                              child: Text(l.discoveryOpen(
                                  SourceExtensions.discoveryLabel))),
                      ]),
                  ],
                  if (plugins.installed(BookOrigin.classic)) ...[
                    SwitchListTile(
                        value: prefs.classics,
                        onChanged: (v) => setState(() => prefs.classics = v),
                        title: Text(l.sourceChinese),
                        subtitle: Text(l.sourceOffline)),
                    Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                            onPressed: () => _select(SourceAction.browse),
                            child: Text(l.findLibrary))),
                  ],
                  if (plugins.installed(BookOrigin.wiki)) ...[
                    SwitchListTile(
                        value: prefs.wiki,
                        onChanged: (v) => setState(() => prefs.wiki = v),
                        title: Text(l.sourceWiki),
                        subtitle: const Text('zh.wikisource.org')),
                    Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                            onPressed: () => _select(SourceAction.searchWiki),
                            child: Text(l.sourceWebSearch))),
                  ],
                  for (final entry in prefs.opds)
                    SwitchListTile(
                      value: entry.enabled,
                      onChanged: (v) =>
                          setState(() => plugins.toggleCatalog(entry, v)),
                      title: Text(entry.name),
                      subtitle: Text(entry.endpoint('test').host),
                      secondary: IconButton(
                          tooltip: l.findRemove,
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            final remove =
                                await confirmSourceRemoval(context, entry.name);
                            if (mounted && remove) {
                              setState(() => plugins.remove(entry));
                            }
                          }),
                    ),
                ])));
  }
}
