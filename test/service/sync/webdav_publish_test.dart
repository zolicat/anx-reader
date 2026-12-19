import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anx_reader/service/sync/remote_revision.dart';
import 'package:anx_reader/service/sync/webdav_client.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late WebdavClient client;
  late File snapshot;
  const path = 'anx/database1.db';
  const original = '/dav/$path';
  late Map<String, List<int>> files;
  late List<String> log;
  late String tag;
  late String mode;
  String? condition;
  String? overwrite;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    mode = '';
    tag = '"v1"';
    log = [];
    files = {
      original: [1, 2, 3]
    };
    final dir = await Directory.systemTemp.createTemp('anx-dav-');
    snapshot = await File('${dir.path}/test.db').writeAsBytes([4, 5, 6, 7]);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    client = WebdavClient(
        url: 'http://127.0.0.1:${server.port}/dav/',
        username: '',
        password: '');
    server.listen((req) async {
      final key = req.uri.path;
      final res = req.response;
      log.add('${req.method} $key');
      final body =
          await req.fold<List<int>>([], (all, bytes) => all..addAll(bytes));
      switch (req.method) {
        case 'OPTIONS':
          res.statusCode = 200;
        case 'MKCOL':
          res.statusCode = 405;
        case 'PUT':
          if (mode.startsWith('conflict')) {
            final match = req.headers.value('if-match');
            if (key == original && mode == 'conflict-race') tag = 'newer';
            if (mode != 'conflict-ignored' && match != null && match != tag) {
              res.statusCode = 412;
              break;
            }
            if (key == original) {
              if (match == null) {
                res.statusCode = 400;
                break;
              }
              tag = '${tag}x';
              files[key] = body;
              res.statusCode = 204;
              break;
            }
          }
          files[key] = mode == 'short' ? [0] : body;
          if (mode == 'race') tag = '"v2"';
          res.statusCode = mode == 'failure' ? 507 : 201;
        case 'PROPFIND':
          if (mode == 'forbidden' || !files.containsKey(key)) {
            res.statusCode = mode == 'forbidden' ? 403 : 404;
            break;
          }
          res.statusCode = 207;
          res.headers.contentType = ContentType('application', 'xml');
          res.write('''<D:multistatus xmlns:D="DAV:"><D:response>
<D:href>$key</D:href><D:propstat><D:prop>
<D:getcontentlength>${files[key]!.length}</D:getcontentlength>
<D:getlastmodified>Sat, 12 Dec 2026 01:00:00 GMT</D:getlastmodified>
<D:getetag>$tag</D:getetag></D:prop>
<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>''');
        case 'MOVE':
          condition = req.headers.value('if');
          overwrite = req.headers.value('overwrite');
          final dest = Uri.parse(req.headers.value('destination')!).path;
          if (mode.startsWith('conflict')) {
            res.statusCode = 409;
          } else if (mode == 'denied') {
            res.statusCode = 412;
          } else {
            files[dest] = files.remove(key)!;
            tag = '"v3"';
            res.statusCode = 204;
          }
        case 'DELETE':
          files.remove(key);
          res.statusCode = 204;
        default:
          res.statusCode = 405;
      }
      await res.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await snapshot.parent.delete(recursive: true);
  });

  test('publish verifies length and uses a conditional MOVE without DELETE',
      () async {
    final old = await client.readProps(path);
    final result = await client.publishDatabase(snapshot.path, path, old);
    expect(result.eTag, '"v3"');
    expect(remoteChanged(result, old!.mTime, old.eTag), isTrue);
    expect(condition, endsWith('/dav/$path> (["v1"])'));
    expect(overwrite, 'T');
    expect(log.where((r) => r.startsWith('OPTIONS') || r.startsWith('MKCOL')),
        isEmpty);
    expect(files, {
      original: [4, 5, 6, 7]
    });
    expect(log.where((r) => r.startsWith('DELETE')), isEmpty);
  });
  test('conditional publish reports the rejected stage and status', () async {
    final old = await client.readProps(path);
    mode = 'denied';
    await expectLater(
        client.publishDatabase(snapshot.path, path, old),
        throwsA(isA<SyncPublishFailure>()
            .having((e) => e.status, 'status', 412)
            .having((e) => e.stage, 'stage', contains('MOVE'))));
    expect(files[original], [1, 2, 3]);
  });
  test(
      '409 with bare tag verifies conditional writes then avoids staging on later syncs',
      () async {
    mode = 'conflict';
    tag = 'bare';
    final before = await client.readProps(path);
    final after = await client.publishDatabase(snapshot.path, path, before);
    expect(after.eTag, 'barex');
    expect(files, {
      original: [4, 5, 6, 7]
    });
    expect(log, isNot(contains('DELETE $original')));
    log.clear();
    await client.publishDatabase(snapshot.path, path, after);
    expect(log, ['PROPFIND $original', 'PUT $original', 'PROPFIND $original']);
  });
  for (final failure in [
    'conflict-ignored',
    'conflict-race',
    'conflict-no-tag'
  ]) {
    test('409 must not overwrite a database on $failure', () async {
      mode = failure;
      tag = failure == 'conflict-no-tag' ? '' : 'bare';
      final old = await client.readProps(path);
      await expectLater(client.publishDatabase(snapshot.path, path, old),
          throwsA(isA<SyncPublishFailure>()));
      expect(files, {
        original: [1, 2, 3]
      });
      expect(log, isNot(contains('DELETE $original')));
      if (failure != 'conflict-race') {
        expect(log, isNot(contains('PUT $original')));
      }
    });
  }
  test('missing database uses create-only MOVE', () async {
    files.clear();
    expect(await client.readProps(path), isNull);
    await client.publishDatabase(snapshot.path, path, null);
    expect(overwrite, 'F');
    expect(files[original], [4, 5, 6, 7]);
  });
  for (final error in ['failure', 'short', 'race', 'denied']) {
    test('preserve old database and clean temporary file on $error', () async {
      final originalFile = await client.readProps(path);
      mode = error;
      await expectLater(
          client.publishDatabase(snapshot.path, path, originalFile),
          throwsA(anything));
      expect(files, {
        original: [1, 2, 3]
      });
      expect(log, isNot(contains('DELETE $original')));
      expect(log.any((r) => r.startsWith('MOVE')), error == 'denied');
    });
  }
  test('access denied is not a missing database', () async {
    mode = 'forbidden';
    await expectLater(client.readProps(path), throwsA(isA<DioException>()));
  });
}
