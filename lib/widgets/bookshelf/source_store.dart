import 'dart:io';

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/book_search.dart';
import 'package:anx_reader/service/book_sources.dart';
import 'package:anx_reader/service/source_plugins.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

String _text(BuildContext context, String zh, String en) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

String sourceStoreTitle(BuildContext context) =>
    _text(context, '书源插件商店', 'Source plugins');

Future<bool> confirmSourceRemoval(BuildContext context, String name,
    {bool builtIn = false}) async {
  final l = L10n.of(context);
  final label = builtIn ? _text(context, '卸载', 'Uninstall') : l.findRemove;
  return await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(label),
          content: Text(builtIn
              ? _text(context, '卸载 $name 后可以随时重新安装。书架和本机账号都会保留。',
                  'You can reinstall $name at any time. Books and local accounts will be kept.')
              : name),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d), child: Text(l.sourceStop)),
            FilledButton(
                onPressed: () => Navigator.pop(d, true), child: Text(label)),
          ],
        ),
      ) ??
      false;
}

Future<OpdsCatalog?> showCatalogForm(
    BuildContext context, SearchCatalogs prefs) {
  final l = L10n.of(context);
  final form = GlobalKey<FormState>();
  String name = '', url = '';
  return showDialog<OpdsCatalog>(
      context: context,
      builder: (d) => AlertDialog(
            title: Text(l.findAdd),
            content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                    child: Form(
                        key: form,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(l.findExample),
                            const SizedBox(height: 12),
                            TextFormField(
                                maxLength: 36,
                                autofocus: true,
                                decoration:
                                    InputDecoration(labelText: l.findName),
                                onChanged: (v) => name = v.trim(),
                                validator: (_) =>
                                    !SourcePlugins.validName(name) ||
                                            prefs.opds.any((c) =>
                                                c.name.toLowerCase() ==
                                                name.toLowerCase()) ||
                                            [
                                              SourceExtensions.personalLabel,
                                              l.sourceChinese,
                                              l.sourceWiki
                                            ].contains(name)
                                        ? l.findInvalid
                                        : null),
                            TextFormField(
                                autocorrect: false,
                                enableSuggestions: false,
                                keyboardType: TextInputType.url,
                                decoration: InputDecoration(
                                    labelText: l.findTemplate,
                                    errorMaxLines: 3),
                                onChanged: (v) => url = v.trim(),
                                validator: (_) => !OpdsCatalog.valid(url) ||
                                        prefs.opds.any((c) => c.template == url)
                                    ? l.findInvalid
                                    : null),
                            const SizedBox(height: 8),
                            const SelectableText('…?q={searchTerms}',
                                style: TextStyle(fontSize: 12)),
                          ],
                        )))),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(d), child: Text(l.sourceStop)),
              FilledButton(
                  onPressed: () {
                    if (form.currentState!.validate()) {
                      Navigator.pop(d, OpdsCatalog(name, url));
                    }
                  },
                  child: Text(l.sourceSave)),
            ],
          ));
}

enum _Filter { all, enabled, available, opds }

class SourceStore extends StatefulWidget {
  final SearchCatalogs catalogs;
  final String? host;
  const SourceStore({super.key, required this.catalogs, this.host});

  @override
  State<SourceStore> createState() => _SourceStoreState();
}

class _SourceStoreState extends State<SourceStore> {
  SourcePlugins get plugins => SourcePlugins(widget.catalogs);
  _Filter filter = _Filter.all;
  String t(String zh, String en) => _text(context, zh, en);

  Future<void> _add() async {
    final entry = await showCatalogForm(context, widget.catalogs);
    if (!mounted || entry == null) return;
    setState(() {
      widget.catalogs.opds.add(entry);
      filter = _Filter.opds;
    });
  }

  Future<void> _import([SourceManifest? update]) async {
    final next = await showDialog<SourceManifest>(
        context: context, builder: (_) => _ImportDialog(plugins, update));
    if (next == null || !mounted) return;
    final old = plugins.preview(next);
    final action = old == null ? t('安装', 'Install') : t('升级', 'Update');
    final version =
        old == null ? 'v${next.version}' : 'v${old.version} → v${next.version}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('$action ${next.name}'),
        content: SingleChildScrollView(
            child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('OPDS · $version'),
            SelectableText(next.id),
            const SizedBox(height: 12),
            Text(next.host, style: Theme.of(d).textTheme.titleMedium),
            SelectableText(next.url),
            const SizedBox(height: 12),
            Text(t('启用后，搜索词会发送到此域名。仅支持公开目录和同站开放下载，不会读取书源账号。',
                'While enabled, searches go to this host. Only public listings and same-site open downloads are supported. No account access.')),
            if (old == null) Text(t('安装后自动启用。', 'Enabled on installation.')),
          ],
        )),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d),
              child: Text(L10n.of(d).sourceStop)),
          FilledButton(
              onPressed: () => Navigator.pop(d, true), child: Text(action)),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      plugins.install(next);
      filter = _Filter.opds;
    });
  }

  Widget _row(
      {required IconData icon,
      required String name,
      required String label,
      required String rights,
      required bool enabled,
      required ValueChanged<bool> toggle,
      required VoidCallback remove,
      VoidCallback? install,
      VoidCallback? update}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(
                backgroundColor: colors.secondaryContainer,
                foregroundColor: colors.onSecondaryContainer,
                child: Icon(icon)),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(name, style: theme.textTheme.titleMedium),
                  Text(label, style: theme.textTheme.bodySmall),
                ])),
            const SizedBox(width: 8),
            if (install == null)
              Switch(value: enabled, onChanged: toggle)
            else
              FilledButton.tonal(
                  onPressed: install, child: Text(t('安装', 'Install'))),
          ]),
          const SizedBox(height: 10),
          Text(rights, style: theme.textTheme.bodyMedium),
          if (install == null)
            Row(children: [
              Expanded(
                  child: Text(
                      enabled ? t('已启用', 'Enabled') : t('已停用', 'Disabled'),
                      style: theme.textTheme.labelMedium?.copyWith(
                          color: enabled
                              ? colors.primary
                              : colors.onSurfaceVariant))),
              if (update != null)
                TextButton(onPressed: update, child: Text(t('升级', 'Update'))),
              TextButton(onPressed: remove, child: Text(t('卸载', 'Uninstall'))),
            ])
          else
            const SizedBox(height: 10),
        ]),
      ),
    );
  }

  Widget _builtIn(BookOrigin origin) {
    final l = L10n.of(context);
    final (icon, name, label, rights) = switch (origin) {
      BookOrigin.personal => (
          Icons.local_library_outlined,
          SourceExtensions.personalLabel,
          widget.host ?? t('专用书源', 'Dedicated source'),
          t('使用此书源的独立账号搜索、查看推荐和下载。可在管理书源中切换账号。',
              'Search, recommendations and downloads use a dedicated site account. Switch accounts in Manage sources.')
        ),
      BookOrigin.discovery => (
          Icons.local_library_outlined,
          SourceExtensions.discoveryLabel,
          SourceExtensions.discovery!.host,
          t('安装后向此书源发送搜索词。支持热门书目、图书详情及站点提供的文件。登录与验证使用独立会话。',
              'Sends searches to this source after installation. Browse popular titles, details and available files. Uses a separate session for verification.')
        ),
      BookOrigin.classic => (
          Icons.menu_book_outlined,
          l.sourceChinese,
          l.sourceOffline,
          t('在本机检索 ${CatalogBook.all.length} 本中文书。下载 EPUB 时才连接镜像站。',
              'Search ${CatalogBook.all.length} Chinese books locally. EPUB downloads use a mirror.')
        ),
      BookOrigin.wiki => (
          Icons.language,
          l.sourceWiki,
          'zh.wikisource.org',
          t('在线检索中文条目，使用浏览器阅读原文。无需登录。',
              'Search Chinese works online and read them in your browser. No sign-in.')
        ),
      BookOrigin.opds => throw ArgumentError('Select a catalog'),
    };
    return _row(
      icon: icon,
      name: name,
      label: label,
      rights: rights,
      enabled: plugins.enabled(origin),
      toggle: (value) => setState(() => plugins.setEnabled(origin, value)),
      install: plugins.installed(origin)
          ? null
          : () => setState(() {
                plugins.setInstalled(origin, true);
                filter = _Filter.all;
              }),
      remove: () async {
        final confirmed =
            await confirmSourceRemoval(context, name, builtIn: true);
        if (mounted && confirmed) {
          setState(() => plugins.setInstalled(origin, false));
        }
      },
    );
  }

  Widget _catalog(OpdsCatalog entry) {
    final manifest = plugins.manifestFor(entry);
    final host = entry.endpoint('').host;
    return _row(
      icon: Icons.rss_feed,
      name: entry.name,
      label: manifest == null
          ? 'OPDS · $host'
          : 'OPDS v${manifest.version} · $host',
      rights: t('向此站点发送搜索词，访问公开目录和同站开放 EPUB。无需账号。',
          'Search this public catalog and download open EPUBs from the same site. No account access.'),
      enabled: entry.enabled,
      toggle: (value) => setState(() => plugins.toggleCatalog(entry, value)),
      update: manifest == null ? null : () => _import(manifest),
      remove: () async {
        final confirmed = await confirmSourceRemoval(context, entry.name);
        if (mounted && confirmed) setState(() => plugins.remove(entry));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final builtIns = SourcePlugins.bundled.where((origin) => switch (filter) {
          _Filter.all => true,
          _Filter.enabled => plugins.enabled(origin),
          _Filter.available => !plugins.installed(origin),
          _Filter.opds => false,
        });
    final catalogs = widget.catalogs.opds.where((entry) =>
        filter != _Filter.available &&
        (filter != _Filter.enabled || entry.enabled));
    final labels = {
      _Filter.all: t('全部', 'All'),
      _Filter.enabled: t('已启用', 'Enabled'),
      _Filter.available: t('可安装', 'Available'),
      _Filter.opds: 'OPDS',
    };
    return Scaffold(
      appBar: AppBar(title: Text(sourceStoreTitle(context))),
      body: SafeArea(
          child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 740),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
            children: [
              Text(l.findRemote),
              const SizedBox(height: 12),
              Wrap(spacing: 10, runSpacing: 6, children: [
                FilledButton.icon(
                    onPressed: () => _import(),
                    icon: const Icon(Icons.file_open_outlined),
                    label: Text(t('导入插件', 'Import plugin'))),
                OutlinedButton.icon(
                    onPressed:
                        widget.catalogs.opds.length < SourcePlugins.maxCatalogs
                            ? _add
                            : null,
                    icon: const Icon(Icons.add),
                    label: Text(l.findAdd)),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                for (final pair in labels.entries)
                  ChoiceChip(
                      label: Text(pair.value),
                      selected: filter == pair.key,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => filter = pair.key)),
              ]),
              const SizedBox(height: 12),
              for (final origin in builtIns) _builtIn(origin),
              for (final entry in catalogs) _catalog(entry),
              if (builtIns.isEmpty && catalogs.isEmpty)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 22),
                    child: Text(switch (filter) {
                      _Filter.available => t('已安装全部内置插件，可导入其他 OPDS 插件。',
                          'All bundled plugins are installed. You can import OPDS plugins.'),
                      _Filter.enabled => t('尚未启用书源', 'No enabled sources'),
                      _ => t('可手动添加 OPDS 目录，或导入 JSON 插件。',
                          'Add an OPDS catalog or import a JSON plugin.'),
                    })),
              Text(
                  t('内置插件随应用更新。OPDS 插件可导入同一站点的新版本升级。',
                      'Bundled plugins update with the app. Import a newer version from the same site to update an OPDS plugin.'),
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      )),
    );
  }
}

class _ImportDialog extends StatefulWidget {
  final SourcePlugins plugins;
  final SourceManifest? update;
  const _ImportDialog(this.plugins, this.update);

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final input = TextEditingController();
  PluginIssue? issue;
  bool loading = false;
  String t(String zh, String en) => _text(context, zh, en);

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() => loading = true);
    try {
      final result = await FilePicker.platform
          .pickFiles(type: FileType.custom, allowedExtensions: ['json']);
      if (result == null || !mounted) return;
      final path = result.files.single.path;
      if (path == null) throw PluginIssue.file;
      final text = await SourceManifest.read(File(path));
      if (!mounted) return;
      input.text = text;
      issue = null;
    } on PluginIssue catch (error) {
      issue = error;
    } on Exception {
      issue = PluginIssue.file;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _check() {
    try {
      final manifest = SourceManifest.parse(input.text);
      if (widget.update != null && widget.update!.id != manifest.id) {
        throw PluginIssue.version;
      }
      widget.plugins.preview(manifest);
      Navigator.pop(context, manifest);
    } on PluginIssue catch (error) {
      setState(() => issue = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final update = widget.update;
    final error = switch (issue) {
      PluginIssue.invalid => t('请检查 OPDS 清单格式和 HTTPS 搜索地址。仅支持下方五个字段。',
          'Check the OPDS manifest and HTTPS search URL. Only the five fields below are supported.'),
      PluginIssue.duplicate =>
        t('书源名称或地址已存在。', 'The name or URL is already used.'),
      PluginIssue.full =>
        t('最多可添加 8 个 OPDS 目录。', 'Up to 8 OPDS catalogs are supported.'),
      PluginIssue.version => t('升级需要相同的 ID 和更高的整数版本号。',
          'Updates require the same ID and a higher integer version.'),
      PluginIssue.domain => t('升级不能更换域名。', 'An update cannot change the host.'),
      PluginIssue.file => t('请选择不超过 16 KB 的 UTF-8 JSON 文件。',
          'Select a UTF-8 JSON file of up to 16 KB.'),
      null => null,
    };
    return AlertDialog(
      title: Text(update == null
          ? t('导入 OPDS 插件', 'Import OPDS plugin')
          : t('升级 ${update.name}', 'Update ${update.name}')),
      content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (update != null) Text('${update.id} · v${update.version}'),
                  Text(L10n.of(context).findExample),
                  Text(t('在检索地址中用 {searchTerms} 表示搜索词。插件不执行脚本。',
                      'Use {searchTerms} for the query in the search URL. Plugins cannot run scripts.')),
                  TextButton.icon(
                      onPressed: loading ? null : _pick,
                      icon: const Icon(Icons.folder_open),
                      label: Text(t('选择 JSON 文件', 'Choose JSON file'))),
                  TextField(
                    controller: input,
                    minLines: 4,
                    maxLines: 8,
                    autocorrect: false,
                    enableSuggestions: false,
                    readOnly: loading,
                    decoration: InputDecoration(
                        border: const OutlineInputBorder(),
                        labelText: t('粘贴 JSON', 'Paste JSON'),
                        errorText: error,
                        errorMaxLines: 5),
                  ),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(t('格式示例', 'Manifest format')),
                    children: [
                      Text(t('请填入目录提供的唯一 ID、名称和搜索地址。',
                          'Fill in the catalog’s unique ID, name and search URL.')),
                      const SelectableText(
                          '{\n  "type": "opds",\n  "id": "",\n  "version": 1,\n  "name": "",\n  "url": ""\n}'),
                    ],
                  ),
                ]),
          )),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(L10n.of(context).sourceStop)),
        FilledButton(
            onPressed: loading ? null : _check,
            child: Text(t('预览', 'Preview'))),
      ],
    );
  }
}
