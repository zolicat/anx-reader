import 'dart:io';

import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/enums/sync_direction.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/sync_status.dart';
import 'package:anx_reader/providers/sync.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'sync_status.g.dart';

extension BookLocations on SyncStatusModel {
  bool locationKnown(int id) =>
      localOnly.contains(id) ||
      remoteOnly.contains(id) ||
      both.contains(id) ||
      nonExistent.contains(id);
}

@Riverpod(keepAlive: true)
class SyncStatus extends _$SyncStatus {
  Map<String, int> _files = {};

  @override
  Future<SyncStatusModel> build() async {
    final books = await bookDao.selectNotDeleteBooks();
    _files = {for (final book in books) book.filePath.split('/').last: book.id};
    final localNames = await getFileDir()
        .list()
        .map((file) => file.path.split(Platform.pathSeparator).last)
        .toSet();
    final status = await locateBooks(books, localNames,
        listRemote: Prefs().webdavStatus
            ? () => ref.read(syncProvider.notifier).listRemoteBookFiles()
            : null);
    final webdav = ref.read(syncProvider);
    final active = webdav.isSyncing ? _files[webdav.fileName] : null;
    if (active == null) return status;
    return status.copyWith(
      downloading: {if (webdav.direction == SyncDirection.download) active},
      uploading: {if (webdav.direction == SyncDirection.upload) active},
    );
  }

  static Future<SyncStatusModel> locateBooks(
      Iterable<Book> books, Set<String> localNames,
      {required Future<List<String>> Function()? listRemote}) async {
    final remoteNames =
        listRemote == null ? <String>{} : await _remoteNames(listRemote);
    final local = <int>{};
    final remote = <int>{};
    final missing = <int>{};
    // An unreadable directory leaves locations unclassified (checking).
    if (remoteNames != null) {
      for (final book in books) {
        final name = book.filePath.split('/').last;
        if (localNames.contains(name)) local.add(book.id);
        if (remoteNames.contains(name)) remote.add(book.id);
        if (!local.contains(book.id) && !remote.contains(book.id)) {
          missing.add(book.id);
        }
      }
    }
    return SyncStatusModel(
      localOnly: local.difference(remote),
      remoteOnly: remote.difference(local),
      both: local.intersection(remote),
      nonExistent: missing,
      downloading: {},
      uploading: {},
    );
  }

  Future<void> refresh() async {
    state = AsyncData(await build());
  }

  static Future<Set<String>?> _remoteNames(
      Future<List<String>> Function() listRemote) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        return (await listRemote()).toSet();
      } catch (_) {
        AnxLog.warning('WebDAV: Failed to list remote books');
      }
    }
    return null;
  }

  int? pathToBookId(String filePath) => _files[filePath.split('/').last];

  void _transfer(String path, bool download, bool active) {
    final id = pathToBookId(path);
    final data = state.valueOrNull;
    if (path.contains('/cover/') || id == null || data == null) return;
    final ids = {...(download ? data.downloading : data.uploading)};
    if (active) {
      ids.add(id);
    } else {
      ids.remove(id);
    }
    state = AsyncData(download
        ? data.copyWith(downloading: ids)
        : data.copyWith(uploading: ids));
  }

  void addDownloading(String path) => _transfer(path, true, true);
  void addUploading(String path) => _transfer(path, false, true);
  void removeDownloading(String path) => _transfer(path, true, false);
  void removeUploading(String path) => _transfer(path, false, false);
}
