import 'dart:io' as io;
import 'dart:math';
import 'package:anx_reader/service/sync/remote_revision.dart';

import 'package:anx_reader/models/remote_file.dart';
import 'package:anx_reader/service/sync/sync_client_base.dart';
import 'package:anx_reader/utils/get_path/get_temp_dir.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/utils/platform_utils.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:webdav_client/webdav_client.dart';

// Only fixed stage descriptions and numeric HTTP status codes may reach logs.
class SyncPublishFailure implements Exception {
  const SyncPublishFailure(this.stage, [this.status]);
  final String stage;
  final int? status;
  @override
  String toString() => status == null ? stage : '$stage (HTTP $status)';
}

class WebdavClient extends SyncClientBase {
  late Client _client;
  late Map<String, dynamic> _config;

  WebdavClient({
    required String url,
    required String username,
    required String password,
  }) {
    _config = {
      'url': url,
      'username': username,
      'password': password,
    };
    _initClient();
  }

  bool _conditionalPut = false;

  void _initClient() {
    _conditionalPut = false;
    _client = newClient(
      _config['url'],
      user: _config['username'],
      password: _config['password'],
      debug: false,
    )
      ..setHeaders({
        'accept-charset': 'utf-8',
        'Content-Type': 'application/octet-stream'
      })
      ..setConnectTimeout(8000)
      ..setSendTimeout(60000)
      ..setReceiveTimeout(60000);

    // Apply opt-in custom CA / self-signed trust to the WebDAV Dio client.
    // HttpOverrides covers most HttpClient usage; set adapter explicitly too.
    if (Prefs().trustUserCertificates) {
      _client.c.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final client = io.HttpClient();
          client.badCertificateCallback =
              (io.X509Certificate cert, String host, int port) => true;
          return client;
        },
      );
    }
  }

  @override
  Future<void> ping() async {
    int count = 0;
    while (count < 3) {
      try {
        await _client.ping();
        return;
      } catch (e) {
        AnxLog.warning('WebDAV ping failed, retrying... ($count)');
        count++;
        if (count >= 3) {
          AnxLog.severe('WebDAV ping failed after 3 attempts: $e');
          rethrow;
        }
      }
    }
  }

  @override
  Future<void> testFullCapabilities() async {
    // Some servers ignore hidden paths. A random name makes this a separate
    // visible probe even when multiple clients test at the same time.
    final testDir = 'anx/connection-test-${const Uuid().v4()}';
    final testFile = '$testDir/test.txt';
    io.Directory? localProbe;
    var ownsRemoteProbe = false;
    var uploadAttempted = false;

    try {
      AnxLog.info('WebDAV full test: Starting comprehensive test');
      localProbe = await (await getAnxTempDir()).createTemp('webdav-test-');
      final localTestFile = io.File('${localProbe.path}/upload.txt');
      final downloadTestFile = io.File('${localProbe.path}/download.txt');
      final testContent = 'Anx Reader WebDAV Test\n'
          'Test Time: ${DateTime.now()}\n'
          'Platform: ${AnxPlatform.type.name}\n'
          'Probe: $testDir\n';
      await localTestFile.writeAsString(testContent);

      try {
        await mkdirAll('anx');
        // The library's mkdirAll also treats 405 (already exists) as success.
        // Only a 201 response proves this call created the probe collection.
        final response = await _client.c.wdMkcol(_client, '/$testDir');
        if (response.statusCode != io.HttpStatus.created) {
          throw StateError('MKCOL returned ${response.statusCode}');
        }
        ownsRemoteProbe = true;
      } catch (e) {
        AnxLog.severe('WebDAV full test: Failed to create directory: $e');
        throw Exception('Failed to create test directory');
      }

      try {
        uploadAttempted = true;
        await uploadFile(localTestFile.path, testFile, replace: false);
      } catch (e) {
        AnxLog.severe('WebDAV full test: Failed to upload file: $e');
        throw Exception('Failed to upload test file');
      }

      final String downloadedContent;
      try {
        await downloadFile(testFile, downloadTestFile.path);
        downloadedContent = await downloadTestFile.readAsString();
      } catch (e) {
        AnxLog.severe('WebDAV full test: Failed to download file: $e');
        throw Exception('Failed to download test file');
      }
      if (downloadedContent != testContent) {
        AnxLog.severe(
            'WebDAV full test: Downloaded test content did not match');
        throw Exception('Test file content mismatch, data integrity issue');
      }

      AnxLog.info('WebDAV full test: All tests passed successfully');
    } finally {
      if (ownsRemoteProbe) {
        if (uploadAttempted) {
          try {
            await remove(testFile);
          } catch (e) {
            AnxLog.warning(
                'WebDAV full test: Could not clean up test file: $e');
          }
        }
        try {
          // WebDAV DELETE can be recursive. Never delete an unverified or
          // non-empty collection, even though this probe has a random name.
          if ((await readDir(testDir)).isEmpty) await remove(testDir);
        } catch (e) {
          AnxLog.warning(
              'WebDAV full test: Could not clean up test directory: $e');
        }
      }
      try {
        if (localProbe != null) await localProbe.delete(recursive: true);
      } catch (e) {
        AnxLog.warning('WebDAV full test: Could not clean up local files: $e');
      }
    }
  }

  @override
  Future<void> mkdirAll(String path) async {
    await _client.mkdirAll(path);
  }

  @override
  Future<bool> isExist(String path) async {
    return (await readProps(path)) != null;
  }

  @override
  Future<List<RemoteFile>> readDir(String path) async {
    return (await _client.readDir(path))
        .map((file) => file.toRemoteFile())
        .toList();
  }

  @override
  Future<RemoteFile?> readProps(String path) async {
    try {
      return (await _client.readProps(_safeEncodePath(path))).toRemoteFile();
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return null;
      rethrow;
    }
  }

  // Some DAV servers refuse MOVE over an existing file, but enforce
  // If-Match using the exact unquoted ETag returned by PROPFIND.
  static final _bareTag = RegExp(r'^[A-Za-z0-9._-]+$');

  Future<int?> _putIfMatch(String path, String tag, Stream<List<int>> bytes,
      int length, void Function(int, int)? onProgress) async {
    final response = await _client.c.req<void>(
        _client, 'PUT', _safeEncodePath(path),
        data: bytes, onSendProgress: onProgress, optionsHandler: (options) {
      options.headers!['content-length'] = length;
      options.headers!['if-match'] = tag;
    });
    return response.statusCode;
  }

  Future<RemoteFile> _replaceMatching(
      String snapshot,
      String path,
      RemoteFile expected,
      int length,
      void Function(int, int)? progress) async {
    if (!sameRemote(expected, await readProps(path))) {
      throw const SyncPublishFailure('云端数据库已经变化，请重新同步');
    }
    final status = await _putIfMatch(
        path, expected.eTag!, io.File(snapshot).openRead(), length, progress);
    if (status == 412) {
      throw const SyncPublishFailure('云端版本不匹配，已停止覆盖', 412);
    }
    if (status != 200 && status != 204) {
      throw SyncPublishFailure('WebDAV 条件更新失败', status);
    }
    final result = await readProps(path);
    if (result == null ||
        result.size != length ||
        result.mTime == null ||
        !_bareTag.hasMatch(result.eTag ?? '')) {
      throw const SyncPublishFailure('云端数据库更新后校验失败');
    }
    // The database and file directories may have different DAV policies.
    if (!path.startsWith('anx/data/')) _conditionalPut = true;
    return result;
  }

  @override
  Future<RemoteFile> publishFile(
      String snapshot, String path, RemoteFile? expected,
      {void Function(int, int)? onProgress}) async {
    final length = await io.File(snapshot).length();
    if (length == 0) throw const SyncPublishFailure('本地文件为空');
    if (_conditionalPut &&
        !path.startsWith('anx/data/') &&
        expected != null &&
        _bareTag.hasMatch(expected.eTag ?? '')) {
      return _replaceMatching(snapshot, path, expected, length, onProgress);
    }
    final temp =
        '$path.pending-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 31)}';
    var moved = false;
    var staged = false;
    try {
      if (expected == null) {
        await uploadFile(snapshot, temp,
            replace: false, onProgress: onProgress);
      } else {
        // Existing database metadata already proved the directory exists
        // and authenticated the session. Avoid OPTIONS + MKCOL per update.
        final result = await _client.c.req<void>(
            _client, 'PUT', _safeEncodePath(temp),
            data: io.File(snapshot).openRead(),
            onSendProgress: onProgress, optionsHandler: (options) {
          options.headers!['content-length'] = length;
          options.headers!['if-none-match'] = '*';
        });
        if (![200, 201, 204].contains(result.statusCode)) {
          // A full server can leave a partial temporary object. Never
          // delete a pre-existing destination after a failed precondition.
          staged = result.statusCode == 507;
          throw SyncPublishFailure('上传临时文件失败', result.statusCode);
        }
      }
      staged = true;
      if ((await readProps(temp))?.size != length) {
        throw const SyncPublishFailure('临时文件大小校验失败');
      }
      if (!sameRemote(expected, await readProps(path))) {
        throw const SyncPublishFailure('上传期间云端数据库发生变化，请重新同步');
      }
      // Use a tagged If condition on the destination, not the MOVE source.
      final root = _client.uri.replaceFirst(RegExp(r'/+$'), '');
      final target = Uri.parse('$root/${_safeEncodePath(path)}')
          .replace(userInfo: '')
          .toString();
      final tag = expected?.eTag;
      final response = await _client.c.req<void>(
        _client,
        'MOVE',
        _safeEncodePath(temp),
        optionsHandler: (options) {
          options.headers!['destination'] = target;
          options.headers!['overwrite'] = expected == null ? 'F' : 'T';
          if (tag != null && RegExp(r'^(W/)?"[^"\r\n]*"$').hasMatch(tag)) {
            options.headers!['if'] = '<$target> ([$tag])';
          }
        },
      );
      if (response.statusCode == 409 &&
          expected != null &&
          _bareTag.hasMatch(tag ?? '')) {
        // Prove that a stale condition fails on our disposable object.
        // Never fall back to an unconditional write or delete the database.
        final stale = 'anx-stale-${Random.secure().nextInt(1 << 31)}';
        final status =
            await _putIfMatch(temp, stale, Stream.value([0]), 1, null);
        if (status != 412) {
          throw SyncPublishFailure('服务器未确认版本保护，已停止同步', status);
        }
        return await _replaceMatching(
            snapshot, path, expected, length, onProgress);
      }
      if (response.statusCode != 201 && response.statusCode != 204) {
        throw SyncPublishFailure('WebDAV MOVE 失败', response.statusCode);
      }
      moved = true;
      final result = await readProps(path);
      if (result == null || result.size != length || result.mTime == null) {
        throw const SyncPublishFailure('云端数据库发布后校验失败');
      }
      return result;
    } finally {
      if (staged && !moved) {
        try {
          await remove(_safeEncodePath(temp));
        } catch (_) {
          AnxLog.warning('Could not remove staged database');
        }
      }
    }
  }

  @override
  Future<void> remove(String path) async {
    await _client.remove(path);
  }

  @override
  Future<void> uploadFile(
    String localPath,
    String remotePath, {
    bool replace = true,
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    // PUT replaces files directly. Never delete the last copy before upload.
    await _client.writeFromFile(
      localPath,
      _safeEncodePath(remotePath),
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    void Function(int received, int total)? onProgress,
  }) async {
    await _client.read2File(
      _safeEncodePath(remotePath),
      localPath,
      onProgress: onProgress,
    );
  }

  @override
  Future<List<RemoteFile>> safeReadDir(String path) async {
    try {
      return await readDir(path);
    } catch (e) {
      if (e is DioException && e.response?.statusCode == 404) {
        await mkdirAll(path);
        return [];
      }
      rethrow;
    }
  }

  @override
  String get protocolName => 'WebDAV';

  @override
  Map<String, dynamic> get config => Map.from(_config);

  @override
  void updateConfig(Map<String, dynamic> newConfig) {
    _config.addAll(newConfig);
    _initClient();
  }

  @override
  bool get isConfigured {
    return _config.containsKey('url') &&
        _config.containsKey('username') &&
        _config.containsKey('password') &&
        _config['url']?.isNotEmpty == true &&
        _config['username']?.isNotEmpty == true &&
        _config['password']?.isNotEmpty == true;
  }

  String _safeEncodePath(String path) {
    return Uri.encodeComponent(path).replaceAll('%2F', '/');
  }
}
