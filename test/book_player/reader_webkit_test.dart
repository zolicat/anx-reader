import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<File> _sample(String ext) async {
  final path = getBasePath('file/测试 1.$ext');
  if (ext == 'pdf') {
    return File('assets/foliate-js/test/reader-pages.pdf').copy(path);
  }
  final body = List.generate(
      160, (i) => '<p>第 $i 段。离线翻页测试。每一页都包含不同的段落编号。用于核对前进和返回时的阅读位置。</p>').join();
  if (ext == 'fb2') {
    return File(path).writeAsString('''<?xml version="1.0" encoding="UTF-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"><description>
<title-info><genre>prose</genre><author><nickname>QA</nickname></author>
<book-title>样本</book-title><lang>zh</lang></title-info></description>
<body><section><title><p>测试</p></title>$body</section></body></FictionBook>''');
  }
  final zip = Archive();
  void add(String name, String content) {
    final bytes = utf8.encode(content);
    zip.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add('META-INF/container.xml',
      '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
  <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''');
  add('book.opf',
      '''<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="uid" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>样本</dc:title><dc:language>zh</dc:language>
  <dc:identifier id="uid">QA1</dc:identifier></metadata>
  <manifest><item id="ch" href="c.xhtml" media-type="application/xhtml+xml"/>
  <item id="sep" href="sep.xhtml" media-type="application/xhtml+xml"/>
  <item id="links" href="links.xhtml" media-type="application/xhtml+xml"/>
  <item id="end" href="end.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="ch"/><itemref idref="sep"/><itemref idref="links"/><itemref idref="end"/></spine></package>''');
  for (final item in {
    'sep': '<hr/>',
    'links': '<a href="#next">next</a>',
    'end': '<p>新章首句。新章末句。</p>'
  }.entries) {
    add('${item.key}.xhtml',
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>QA</title></head><body>${item.value}</body></html>');
  }
  add('c.xhtml',
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>测试</title></head><body>$body</body></html>');
  return File(path).writeAsBytes(ZipEncoder().encode(zip)!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('ANX_WEBKIT_QA');
  test(
      'WKWebView opens, turns, returns and extracts EPUB, PDF and FB2 metadata',
      () async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    Prefs().lastServerPort = 0;
    final dir = await Directory.systemTemp.createTemp('anx-render-');
    final previous = documentPath;
    documentPath = dir.path;
    final server = Server();
    addTearDown(() async {
      await server.stop();
      documentPath = previous;
      await dir.delete(recursive: true);
    });
    await getFileDir().create();
    final probe = '${dir.path}/probe';
    final build = await Process.run('xcrun', [
      'swiftc',
      '-swift-version',
      '5',
      'apple/tests/reader/main.swift',
      '-o',
      probe
    ]);
    expect(build.exitCode, 0, reason: build.stderr.toString());
    await server.start();

    final base = 'http://127.0.0.1:${server.port}';
    String reader(String route, bool importing) {
      final data = {
        'url': base + route,
        'initialCfi': '',
        'importing': importing,
        'style': {
          'pageTurnStyle': 'noAnimation',
          'writingMode': 'auto',
          'useBookStyles': true,
          'maxColumnCount': 1,
          'fontPath': '',
          'fontName': 'system',
          'fontSize': 1.0,
          'fontWeight': 400,
          'spacing': 1.5,
          'textIndent': 0,
          'paragraphSpacing': 1,
          'fontColor': '#111111',
          'backgroundColor': '#FFFFFF',
          'topMargin': 4,
          'bottomMargin': 4,
          'sideMargin': 4,
          'backgroundImage': '',
          'letterSpacing': 0,
          'columnThreshold': 540,
          'textAlign': 'left'
        },
        'readingRules': {'convertChineseMode': 'none'}
      };
      final query = data.entries
          .map((e) => '${e.key}=${Uri.encodeComponent(jsonEncode(e.value))}')
          .join('&');
      return '$base/foliate-js/index.html?$query';
    }

    for (final ext in ['epub', 'pdf', 'fb2']) {
      final file = await _sample(ext);
      await server.withTempFile(file, (path) async {
        final read = reader('/book/${Uri.encodeComponent(file.path)}', false);
        final metadata = reader(path, true);
        for (final visible in [false, true]) {
          final result = await Process.run(
              probe, [if (visible) '--visible', read, metadata]);
          expect(result.exitCode, 0,
              reason:
                  '$ext visible=$visible ${result.stdout} ${result.stderr}');
          expect(result.stdout, contains('PASS forward/back'));
          expect(result.stdout, contains('PASS metadata'));
        }
      });
    }
  },
      skip: !enabled || !Platform.isMacOS,
      timeout: const Timeout(Duration(minutes: 4)));
}
