import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as io;

class Server {
  static final Server _singleton = Server._internal();

  factory Server() {
    return _singleton;
  }

  Server._internal();

  HttpServer? _server;

  Future<void>? _starting;

  Future<void> start() =>
      _starting ??= _start().whenComplete(() => _starting = null);

  // iOS may discard a listening socket while suspended. Reuse a healthy
  // listener so foregrounding never interrupts an in-flight book request.
  Future<bool> _responsive(int port) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client
          .getUrl(Uri.http('127.0.0.1:$port', '/reader-ready'))
          .timeout(const Duration(seconds: 1));
      request.followRedirects = false;
      final response =
          await request.close().timeout(const Duration(seconds: 1));
      return response.statusCode == HttpStatus.noContent;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _start() async {
    final current = _server;
    if (current != null) {
      if (await _responsive(current.port)) return;
      await _close();
    }

    final handler = handleRequest;
    int port = Prefs().lastServerPort;

    try {
      _server = await io.serve(handler, '127.0.0.1', port);
    } catch (e, s) {
      AnxLog.warning(
          'Server: Failed to bind to port $port, trying random port $e', s);
      _server = await io.serve(handler, '127.0.0.1', 0);
    }

    if (port != _server!.port) Prefs().lastServerPort = _server!.port;
    AnxLog.info(
        'Server: Serving at http://${_server?.address.host}:${_server?.port}');
  }

  int get port {
    return _server!.port;
  }

  Future<void> stop() async {
    await _starting;
    await _close();
  }

  Future<void> _close() async {
    if (_server == null) {
      return;
    }
    final stoppedPort = _server!.port;
    await _server?.close(force: true);
    _server = null;
    AnxLog.info('Server: Server stopped (port $stoppedPort)');
  }

  Future<String> _loadAsset(String path) async {
    return await rootBundle.loadString(path);
  }

  final _tempFiles = <String, File>{};
  final _random = Random.secure();

  Future<T> withTempFile<T>(File file, Future<T> Function(String) read) async {
    final nonce =
        base64Url.encode(List.generate(18, (_) => _random.nextInt(256)));
    final uriPath = '/import-$nonce${path.extension(file.path).toLowerCase()}';
    _tempFiles[uriPath] = file;
    try {
      return await read(uriPath);
    } finally {
      _tempFiles.remove(uriPath);
    }
  }

  shelf.Response _serveTempFile(String uriPath) {
    final file = _tempFiles[uriPath];
    if (file == null) return shelf.Response.notFound('Import expired');
    return shelf.Response.ok(file.openRead(), headers: {
      'Content-Type': 'application/epub+zip',
      'Cache-Control': 'no-store',
    });
  }

  @visibleForTesting
  Future<shelf.Response> handleRequest(shelf.Request request) async {
    final String uriPath;
    try {
      uriPath = Uri.decodeComponent(request.requestedUri.path);
    } on ArgumentError {
      return shelf.Response(400);
    } on FormatException {
      return shelf.Response(400);
    }
    if (uriPath.contains('\x00') ||
        uriPath.split(RegExp(r'[/\\]')).contains('..')) {
      return shelf.Response.notFound('Invalid path');
    }
    if (uriPath == '/reader-ready') return shelf.Response(204);

    if (uriPath.startsWith('/import-')) return _serveTempFile(uriPath);

    if (uriPath.startsWith('/book/')) {
      final bookPath = uriPath.substring('/book/'.length);
      return _localFile(getFileDir(), bookPath, 'application/epub+zip');
    } else if (uriPath.startsWith('/js/')) {
      String content = await _loadAsset('assets/js/${path.basename(uriPath)}');
      return shelf.Response.ok(
        content,
        headers: {'Content-Type': 'application/javascript'},
      );
    } else if (uriPath.startsWith('/fonts/')) {
      final directory = getFontDir();
      final name = uriPath.substring('/fonts/'.length);
      return _localFile(
          directory, path.join(directory.path, name), 'font/opentype',
          cache: true);
    } else if (uriPath.startsWith('/foliate-js/')) {
      if (uriPath.endsWith('.epub')) {
        final file =
            await rootBundle.load('assets/foliate-js/${uriPath.substring(12)}');
        return shelf.Response.ok(
          file.buffer.asUint8List(),
          headers: {
            'Content-Type': 'application/epub+zip',
            'Access-Control-Allow-Origin': '*', // Add this line
          },
        );
      }
      String content =
          await _loadAsset('assets/foliate-js/${uriPath.substring(12)}');

      // Determine content type based on file extension
      String contentType;
      if (uriPath.endsWith('.html')) {
        contentType = 'text/html';
      } else if (uriPath.endsWith('.css')) {
        contentType = 'text/css';
      } else if (uriPath.endsWith('.js')) {
        contentType = 'application/javascript';
      } else if (uriPath.endsWith('.json')) {
        contentType = 'application/json';
      } else {
        contentType = 'application/octet-stream';
      }

      return shelf.Response.ok(
        content,
        headers: {
          'Content-Type': contentType,
        },
      );
    } else if (uriPath.startsWith('/bgimg/local/')) {
      final directory = getBgimgDir();
      final name = uriPath.substring('/bgimg/local/'.length);
      return _localFile(
          directory, path.join(directory.path, name), 'image/png');
    } else if (uriPath.startsWith('/bgimg/assets/assets/images/bgimg/')) {
      final data =
          await rootBundle.load(uriPath.substring('/bgimg/assets/'.length));
      return shelf.Response.ok(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          headers: {'Content-Type': 'image/png'});
    }
    return shelf.Response.notFound('Unknown resource');
  }

  Future<shelf.Response> _localFile(
      Directory directory, String requested, String contentType,
      {bool cache = false}) async {
    final missing = shelf.Response.notFound('File not found');
    if (documentPath.isEmpty ||
        !path.isAbsolute(requested) ||
        !path.isWithin(directory.path, requested)) {
      return missing;
    }
    try {
      // Check the resolved target too, since a symlink may leave the library.
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return missing;
      }
      final root = await directory.resolveSymbolicLinks();
      final target = await File(requested).resolveSymbolicLinks();
      if (!path.isWithin(root, target) || !await File(target).exists()) {
        return missing;
      }
      return shelf.Response.ok(File(target).openRead(), headers: {
        'Content-Type': contentType,
        'Cache-Control': cache ? 'public, max-age=31536000' : 'no-store',
      });
    } on FileSystemException {
      return missing;
    }
  }
}
