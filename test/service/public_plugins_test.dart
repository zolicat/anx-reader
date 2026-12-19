import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/book_sources_page.dart';
import 'package:anx_reader/service/book_sources.dart';
import 'package:flutter/material.dart';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/book_search.dart';
import 'package:anx_reader/service/source_plugins.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _manifest = {
  'type': 'opds',
  'id': 'library.books',
  'name': '公开书目',
  'version': 1,
  'url': 'https://books.example.org/catalog?q={searchTerms}',
};

SourceManifest manifest([Map<String, Object> changes = const {}]) =>
    SourceManifest.parse(jsonEncode({..._manifest, ...changes}));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  test('an absent account provider cannot be enabled by old preferences',
      () async {
    await Prefs().prefs.setString(
        sourceCatalogsKey,
        jsonEncode({
          'personal': true,
          'discovery': true,
          'plugins': {'discovery': true}
        }));
    final plugins = SourcePlugins(SearchCatalogs());
    expect(SourceExtensions.transport, isNull);
    expect(() => SourceExtensions.forHost('books.example.org'),
        throwsFormatException);
    for (final origin in [BookOrigin.personal, BookOrigin.discovery]) {
      expect(plugins.installed(origin), isFalse);
      expect(() => plugins.setEnabled(origin, true), throwsStateError);
    }
    await Prefs().prefs.setString('sources.sample.host', 'books.example.org');
    expect(
        (await Prefs().buildPrefsBackupMap())
            .keys
            .where((s) => s.startsWith('sources.')),
        isEmpty);
  });

  testWidgets('bookshop works offline with only the local catalog',
      (tester) async {
    await Prefs().prefs.setString(
        sourceCatalogsKey, jsonEncode({'wiki': false, 'classics': true}));
    await tester.pumpWidget(const MaterialApp(
      locale: Locale('zh', 'CN'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BookSourcesPage(),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('红楼梦'), findsWidgets);
    await tester.enterText(find.byType(TextField).first, '西游记');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.textContaining('西游记'), findsWidgets);
    expect(find.textContaining('红楼梦'), findsNothing);
    await tester.tap(find.byTooltip('管理书源'));
    await tester.pumpAndSettle();
    expect(find.text('登录 / 打开书源'), findsNothing);
    expect(find.text('添加书源'), findsOneWidget);
  });

  test('legacy catalogs stay installed and disabled settings survive migration',
      () async {
    await Prefs().prefs.setString(
        sourceCatalogsKey,
        jsonEncode({
          'unavailable': true,
          'classics': true,
          'wiki': false,
          'opds': [
            {'name': '旧目录', 'url': _manifest['url'], 'enabled': false}
          ],
        }));
    final plugins = SourcePlugins(SearchCatalogs());
    expect(plugins.installed(BookOrigin.personal), isFalse);
    expect(plugins.enabled(BookOrigin.personal), isFalse);
    expect(plugins.enabled(BookOrigin.classic), isTrue);
    expect(plugins.enabled(BookOrigin.opds), isFalse);
    expect(plugins.catalogs.opds.single.name, '旧目录');
    plugins.setInstalled(BookOrigin.classic, false);
    await plugins.catalogs.save();
    final saved = SourcePlugins(SearchCatalogs());
    expect(saved.installed(BookOrigin.classic), isFalse);
    expect(saved.catalogs.classics, isFalse);
    expect(saved.enabled(BookOrigin.personal), isFalse);
    expect(saved.installed(BookOrigin.opds), isTrue);
    saved.setInstalled(BookOrigin.classic, true);
    expect(saved.enabled(BookOrigin.classic), isTrue);
    expect((await Prefs().buildPrefsBackupMap()).containsKey(sourceCatalogsKey),
        isFalse);
  });

  test('only OPDS data is accepted, with no account, code or privileged name',
      () {
    for (final changes in <Map<String, Object>>[
      {'type': 'script'},
      {'id': 'wikisource'},
      {'name': 'Wiki-Source'},
      {'name': 'wi\u200bki'},
      {'script': 'ignored'},
      {'headers': {}},
      {'version': 0},
      {'version': '1'},
      {'url': 'https://localhost/catalog?q={searchTerms}'},
      {'url': 'https://books.example.org/?token={searchTerms}'},
      {'url': 'http://books.example.org/?q={searchTerms}'},
    ]) {
      expect(() => manifest(changes), throwsA(PluginIssue.invalid));
    }
    expect(() => SourceManifest.parse('[]'), throwsA(PluginIssue.invalid));
    expect(() => SourceManifest.parse('{'), throwsA(PluginIssue.invalid));
  });

  test(
      'update requires the same host and newer version, preserves opt-out, and uninstalls cleanly',
      () async {
    final plugins = SourcePlugins(SearchCatalogs());
    final initial = manifest();
    expect(plugins.preview(initial), isNull);
    expect(plugins.catalogs.opds, isEmpty);
    plugins.install(initial);
    expect(plugins.enabled(BookOrigin.opds), isTrue);
    plugins.toggleCatalog(plugins.catalogs.opds.single, false);
    await plugins.catalogs.save();
    final restored = SourcePlugins(SearchCatalogs());
    expect(() => restored.install(initial), throwsA(PluginIssue.version));
    expect(() => restored.install(manifest({'id': 'other'})),
        throwsA(PluginIssue.duplicate));
    expect(
        () => restored.install(manifest({
              'version': 2,
              'url': 'https://other.example.org/catalog?q={searchTerms}',
            })),
        throwsA(PluginIssue.domain));
    final update = manifest(
        {'version': 2, 'url': 'https://books.example.org/new?q={searchTerms}'});
    expect(restored.preview(update)!.version, 1);
    restored.install(update);
    final catalog = restored.catalogs.opds.single;
    expect(catalog.endpoint('春').path, '/new');
    expect(catalog.enabled, isFalse);
    expect(restored.manifestFor(catalog)!.version, 2);
    restored.remove(catalog);
    expect(restored.catalogs.plugins, isEmpty);
    expect(restored.catalogs.opds, isEmpty);
  });

  test('the catalog limit applies to additions, not updates', () {
    final plugins = SourcePlugins(SearchCatalogs());
    plugins.install(manifest());
    for (var i = 1; i < SourcePlugins.maxCatalogs; i++) {
      plugins.catalogs.opds.add(
          OpdsCatalog('目录$i', 'https://books.example.org/$i?q={searchTerms}'));
    }
    expect(() => plugins.install(manifest({'id': 'extra'})),
        throwsA(PluginIssue.full));
    plugins.install(manifest({'version': 2}));
    expect(plugins.catalogs.opds.length, SourcePlugins.maxCatalogs);
  });

  test(
      'file import reads bounded UTF-8 data without changing the selected file',
      () async {
    final dir = await Directory.systemTemp.createTemp('anx-plugin-');
    addTearDown(() => dir.delete(recursive: true));
    final json = jsonEncode(_manifest);
    final file = await File('${dir.path}/catalog.json').writeAsString(json);
    expect(SourceManifest.parse(await SourceManifest.read(file)).id,
        'library.books');
    expect(await file.readAsString(), json);
    await file.writeAsBytes([255]);
    await expectLater(SourceManifest.read(file), throwsA(PluginIssue.invalid));
    await file.writeAsString('x' * (SourceManifest.maxBytes + 1));
    await expectLater(SourceManifest.read(file), throwsA(PluginIssue.file));
  });
}
