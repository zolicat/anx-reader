import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/shelf.dart' as shelf;

void main() {
  final server = Server();
  Future<shelf.Response> request(String route) => server
      .handleRequest(shelf.Request('GET', Uri.parse('http://127.0.0.1$route')));
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    Prefs().lastServerPort = 0;
    addTearDown(server.stop);
  });

  test('reader serves only files inside the designated directory', () async {
    final dir = await Directory.systemTemp.createTemp('anx-reader-routes-');
    final previous = documentPath;
    documentPath = dir.path;
    addTearDown(() async {
      documentPath = previous;
      await dir.delete(recursive: true);
    });
    await getFileDir().create();
    await getBgimgDir().create();
    await getFontDir().create();
    final book =
        await File(getBasePath('file/书 #1%.epub')).writeAsString('Book');
    final outside =
        await File(getBasePath('other.epub')).writeAsString('Other');
    await File(getBasePath('bgimg/image.png')).writeAsString('Image');
    await File(getBasePath('font/font.otf')).writeAsString('Font');
    String url(String path) => '/book/${Uri.encodeComponent(path)}';
    expect(await (await request(url(book.path))).readAsString(), 'Book');
    expect(await (await request('/bgimg/local/image.png')).readAsString(),
        'Image');
    expect(await (await request('/fonts/font.otf')).readAsString(), 'Font');
    expect((await request(url(outside.path))).statusCode, 404);
    expect((await request('/bgimg/local/..%2Fother.epub')).statusCode, 404);
    expect(
        (await request('/bgimg/assets/assets/fonts/font.otf')).statusCode, 404);
    if (!Platform.isWindows) {
      final link =
          await Link(getBasePath('file/link.epub')).create(outside.path);
      expect((await request(url(link.path))).statusCode, 404);
    }
  });

  test('overlapping imports expire independently on success and failure',
      () async {
    final dir = await Directory.systemTemp.createTemp('anx-import-route-');
    addTearDown(() => dir.delete(recursive: true));
    final first = await File('${dir.path}/first.epub').writeAsString('first');
    final second =
        await File('${dir.path}/second.epub').writeAsString('second');
    late String outer;
    late String inner;
    await server.withTempFile(first, (a) async {
      outer = a;
      await expectLater(
          server.withTempFile<void>(second, (b) async {
            inner = b;
            expect(a, isNot(b));
            expect(await (await request(a)).readAsString(), 'first');
            expect(await (await request(b)).readAsString(), 'second');
            throw StateError('metadata failed');
          }),
          throwsStateError);
      expect((await request(inner)).statusCode, 404);
      expect(await (await request(a)).readAsString(), 'first');
    });
    expect((await request(outer)).statusCode, 404);
    expect(await first.exists(), isTrue);
    expect(await second.exists(), isTrue);
  });

  test('concurrent startup and resume preserve an active connection', () async {
    final starting = server.start();
    expect(identical(starting, server.start()), isTrue);
    await starting;
    final port = server.port;
    final socket = await Socket.connect('127.0.0.1', port);
    addTearDown(socket.destroy);
    socket.write('GET /reader-ready HTTP/1.1\r\nHost: localhost\r\n');
    await socket.flush();
    await server.start();
    expect(server.port, port);
    socket.write('Connection: close\r\n\r\n');
    await socket.flush();
    final line = await socket
        .cast<List<int>>()
        .transform(ascii.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 4));
    expect(line, startsWith('HTTP/1.1 204'));
  });

  test('occupied saved port falls back and persists the new port', () async {
    final other = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(other.close);
    Prefs().lastServerPort = other.port;
    await server.start();
    expect(server.port, isNot(other.port));
    expect(Prefs().lastServerPort, server.port);
  });
}
