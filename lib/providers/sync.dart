import 'dart:async';
import 'dart:io' as io;
import 'package:anx_reader/enums/sync_direction.dart';
import 'package:anx_reader/enums/sync_trigger.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/remote_file.dart';
import 'package:anx_reader/models/sync_state_model.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/sync_status.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/service/sync/sync_client_factory.dart';
import 'package:anx_reader/service/sync/file_sync_plan.dart';
import 'package:anx_reader/service/sync/sync_client_base.dart';
import 'package:anx_reader/service/database_sync_manager.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/utils/get_path/databases_path.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:anx_reader/service/sync/reading_sync.dart';
import 'package:anx_reader/service/sync/remote_revision.dart';
import 'package:anx_reader/service/sync/shop_sync.dart';
import 'package:anx_reader/service/sync/webdav_client.dart';
import 'package:dio/dio.dart' show DioException, DioExceptionType;
import 'package:anx_reader/page/reading_page.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:path/path.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'sync.g.dart';

@Riverpod(keepAlive: true)
class Sync extends _$Sync {
  static final Sync _instance = Sync._internal();

  factory Sync() {
    return _instance;
  }

  Sync._internal();

  // Flag to prevent multiple sync direction dialogs
  bool _isShowingDirectionDialog = false;

  Future<bool> _tail = Future.value(true);
  bool get _automatic => Prefs().webdavStatus && Prefs().autoSync;
  String? lastSyncError;
  bool _retryable = false;
  bool _shopQueued = false;
  bool _shopExplicit = false;
  String get _shopDestination {
    if (!Prefs().webdavStatus) return '';
    try {
      final protocol = SyncClientFactory.getCurrentSyncProtocol();
      return ShopSyncQueue.target(
          protocol.name, SyncClientFactory.getConfigForProtocol(protocol));
    } catch (_) {
      return '';
    }
  }

  late final _shop = ShopSyncQueue(
    destination: _shopDestination,
    pending: Prefs().prefs.getStringList('shopSyncPending') ?? const [],
    persist: (keys) => keys.isEmpty
        ? Prefs().prefs.remove('shopSyncPending')
        : Prefs().prefs.setStringList('shopSyncPending', keys),
    schedule: _scheduleShop,
  );

  List<ShopSyncTicket> get pendingShopBooks => _shop.snapshot;

  ValueListenable<ShopSyncState> syncShopBook(Book book, {bool retry = false}) {
    final prefs = Prefs();
    var configured = false;
    try {
      final client = prefs.webdavStatus ? _syncClient : null;
      configured = client != null &&
          client.isConfigured &&
          _shopDestination ==
              ShopSyncQueue.target(client.protocolName, client.config);
    } catch (_) {
      // Invalid cloud settings must not turn a committed import into a failure.
      AnxLog.warning('Cannot initialize the configured sync client');
    }
    return _shop.add(book,
        configured: configured, automatic: prefs.autoSync, retry: retry);
  }

  void _scheduleShop(bool retry) {
    if (!_shop.pending || (!retry && !_automatic)) return;
    _shopExplicit |= retry;
    if (_shopQueued) return;
    _shopQueued = true;
    unawaited(_enqueue(SyncDirection.upload, background: true, shopOnly: true));
  }

  late final reading = ReadingSync(
    canRetry: () => _retryable,
    enabled: () => _automatic,
    pending: Prefs().prefs.getBool('readingSyncPending') ?? false,
    persist: (dirty) async {
      if (!await Prefs().prefs.setBool('readingSyncPending', dirty)) {
        throw StateError('Cannot save sync marker');
      }
    },
    upload: () =>
        _enqueue(SyncDirection.upload, background: true, progressOnly: true),
  );

  @override
  SyncStateModel build() {
    var automatic = _automatic;
    var enabled = Prefs().webdavStatus;
    var destination = _shopDestination;
    _shop.bind(destination);
    void settingsChanged() {
      final current = _shopDestination;
      if (current != destination) {
        _shopExplicit = false;
        _shop.bind(current);
        destination = current;
      } else if ((enabled && !Prefs().webdavStatus) ||
          (automatic && !_automatic)) {
        _shopExplicit = false;
        _shop.disable();
      }
      automatic = _automatic;
      enabled = Prefs().webdavStatus;
    }

    Prefs().addListener(settingsChanged);
    final subscription =
        Connectivity().onConnectivityChanged.listen((networks) {
      if (_automatic &&
          networks.any((n) => n != ConnectivityResult.none) &&
          (!Prefs().onlySyncWhenWifi ||
              networks.contains(ConnectivityResult.wifi))) {
        _scheduleShop(false);
        if (reading.pending) unawaited(reading.flush());
      }
    });
    ref.onDispose(() {
      Prefs().removeListener(settingsChanged);
      subscription.cancel();
      _shop.stopTimer();
      reading.stopTimers();
    });
    return const SyncStateModel(
      direction: SyncDirection.both,
      isSyncing: false,
      total: 0,
      count: 0,
      fileName: '',
    );
  }

  void changeState(SyncStateModel s) {
    state = s;
  }

  SyncClientBase? get _syncClient {
    if (SyncClientFactory.currentClient == null) {
      SyncClientFactory.initializeCurrentClient();
    }
    return SyncClientFactory.currentClient;
  }

  Future<void> init() async {
    final client = _syncClient;
    if (client == null) {
      AnxLog.severe('No sync client configured');
      return;
    }

    AnxLog.info('${client.protocolName}: init');
  }

  Future<void> _createAnxDir(SyncClientBase client) async {
    for (final folder in ['file', 'cover']) {
      if (!await client.isExist('/anx/data/$folder')) {
        await client.mkdirAll('anx/data/$folder');
      }
    }
  }

  Future<bool> shouldSync() async {
    if (!Prefs().webdavStatus) {
      return false;
    }

    if (Prefs().onlySyncWhenWifi &&
        !(await Connectivity().checkConnectivity())
            .contains(ConnectivityResult.wifi)) {
      if (Prefs().syncCompletedToast) {
        AnxToast.show(L10n.of(navigatorKey.currentContext!).webdavOnlyWifi);
      }
      return false;
    }

    return true;
  }

  Future<void> leaveReader() async {
    if (!await reading.finishWrites()) {
      AnxLog.severe('Unable to save reading session');
      return;
    }
    ref.invalidate(bookListProvider);
    await reading.flush();
  }

  Future<bool> flushForExit() async {
    if (!await reading.finishWrites()) return false;
    await _shop.saved;
    // A new empty library may still have a restore dialog open. There is no
    // local progress to publish, and an empty snapshot must never go upstream.
    if (!_automatic) {
      await _tail;
      return true;
    }
    if (!reading.pending && !await bookDao.hasActiveBooks()) return true;
    await _tail;
    if (reading.pending) return reading.flush();
    if (_syncedLocal == await _localTime()) return true;
    return _enqueue(SyncDirection.upload, background: true, progressOnly: true);
  }

  DateTime? get _syncedLocal =>
      DateTime.tryParse(Prefs().prefs.getString('lastSyncedLocalTime') ?? '');

  Future<DateTime> _localTime() async => DBHelper.getLatestModTime(
      join(await getAnxDataBasesPath(), 'app_database.db'));

  Future<bool> _checkVersion(SyncClientBase client, bool background) async {
    final files = await client.safeReadDir('/anx');
    for (final file in files) {
      final match =
          RegExp(r'^database([0-9]+)\.db$').firstMatch(file.name ?? '');
      if (match == null) continue;
      final version = int.tryParse(match[1]!) ?? 0;
      if (version > currentDbVersion) {
        if (!background) await _showDatabaseVersionMismatchDialog(version);
        return false;
      }
    }
    return true;
  }

  Future<SyncDirection?> _showSyncDirectionDialog(
      DateTime localTime, RemoteFile remoteDb) async {
    // Prevent multiple dialogs from showing simultaneously
    if (_isShowingDirectionDialog) {
      AnxLog.info('Sync direction dialog already showing, skipping');
      return null;
    }

    _isShowingDirectionDialog = true;
    try {
      return await showDialog<SyncDirection>(
        context: navigatorKey.currentContext!,
        barrierDismissible: false, // Prevent dismissing by tapping outside
        builder: (context) => AlertDialog(
          title: Text(L10n.of(context).commonAttention),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(L10n.of(context).webdavSyncDirection),
              SizedBox(height: 10),
              Text(
                  '${L10n.of(context).bookSyncStatusLocalUpdateTime} $localTime'),
              Text(
                  '${L10n.of(context).syncRemoteDataUpdateTime} ${remoteDb.mTime}'),
            ],
          ),
          actionsOverflowDirection: VerticalDirection.up,
          actionsOverflowAlignment: OverflowBarAlignment.center,
          actionsOverflowButtonSpacing: 10,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(L10n.of(context).commonCancel),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).pop(SyncDirection.upload);
              },
              child: Text(L10n.of(context).webdavUpload),
            ),
            FilledButton(
              onPressed: () {
                Navigator.of(context).pop(SyncDirection.download);
              },
              child: Text(L10n.of(context).webdavDownload),
            ),
          ],
        ),
      );
    } finally {
      _isShowingDirectionDialog = false;
    }
  }

  Future<void> _showDatabaseVersionMismatchDialog(int remoteVersion) async {
    await SmartDialog.show(
      clickMaskDismiss: false,
      builder: (context) => AlertDialog(
        title: Text(L10n.of(context).webdavSyncAborted),
        content: Text(
            L10n.of(context).syncMismatchTip(currentDbVersion, remoteVersion)),
        actions: [
          TextButton(
            onPressed: () {
              SmartDialog.dismiss();
            },
            child: Text(L10n.of(context).commonOk),
          ),
        ],
      ),
    );
  }

  Future<void> syncData(
    SyncDirection direction,
    WidgetRef? ref, {
    SyncTrigger trigger = SyncTrigger.auto,
  }) async {
    if (direction == SyncDirection.upload && _automatic) {
      await Prefs().prefs.setBool('fileSyncPending', true);
    }
    await _enqueue(direction, manual: trigger == SyncTrigger.manual);
  }

  Future<bool> quickSync() =>
      _enqueue(SyncDirection.both, manual: true, progressOnly: true);

  Future<bool> _enqueue(
    SyncDirection direction, {
    bool manual = false,
    bool background = false,
    bool progressOnly = false,
    bool shopOnly = false,
  }) {
    return _tail = _tail.then((_) async {
      final explicit = shopOnly && _shopExplicit;
      if (shopOnly) {
        _shopQueued = _shopExplicit = false;
        if (!_shop.pending) return true;
      }
      var batch = <ShopSyncTicket>[];
      _retryable = false;
      lastSyncError = null;
      try {
        if (!manual && !explicit && !_automatic) return false;
        if (!manual || !progressOnly) batch = _shop.start();
        if (shopOnly && batch.isEmpty) return true;
        if (batch.isNotEmpty) {
          final networks = await Connectivity().checkConnectivity();
          if (!networks.any((n) => n != ConnectivityResult.none) ||
              (Prefs().onlySyncWhenWifi &&
                  !networks.contains(ConnectivityResult.wifi))) {
            _shop.finish(batch, ShopSyncState.waiting);
            batch = [];
            return false;
          }
        }
        if (!await reading.finishWrites()) return false;
        if (!manual &&
            progressOnly &&
            batch.isEmpty &&
            !reading.pending &&
            _syncedLocal == await _localTime()) {
          return true;
        }
        if (!await shouldSync()) {
          _shop.finish(batch, ShopSyncState.waiting);
          batch = [];
          return false;
        }
        final client = _syncClient;
        if (client == null || (batch.isNotEmpty && !client.isConfigured)) {
          return false;
        }
        changeState(state.copyWith(
            isSyncing: true,
            direction: direction,
            fileName: '',
            count: 0,
            total: 0));
        return await _transfer(client, direction, manual, background,
            progressOnly, batch, shopOnly, explicit);
      } catch (error) {
        final status = error is SyncPublishFailure
            ? error.status
            : error is DioException
                ? error.response?.statusCode
                : null;
        _retryable = error is io.SocketException ||
            error is TimeoutException ||
            (error is DioException &&
                const {
                  DioExceptionType.connectionError,
                  DioExceptionType.connectionTimeout,
                  DioExceptionType.receiveTimeout,
                  DioExceptionType.sendTimeout,
                }.contains(error.type)) ||
            const {408, 502, 503, 504}.contains(status);
        if (_retryable) reading.retryLater();
        lastSyncError = error is SyncPublishFailure
            ? error.toString()
            : status == null
                ? '同步失败（${error.runtimeType}）'
                : '同步失败（HTTP $status）';
        AnxLog.warning('Sync failed: $lastSyncError');
        if (!background && navigatorKey.currentContext != null) {
          AnxToast.show(lastSyncError!);
        }
        return false;
      } finally {
        _shop.finish(batch, ShopSyncState.failed);
        if (_retryable && _automatic && batch.isNotEmpty) _shop.retryLater();
        if (state.isSyncing) changeState(state.copyWith(isSyncing: false));
      }
    });
  }

  Future<bool> _transfer(
      SyncClientBase client,
      SyncDirection direction,
      bool manual,
      bool background,
      bool progressOnly,
      List<ShopSyncTicket> batch,
      bool shopOnly,
      bool explicit) async {
    if (!background && !progressOnly) await client.ping();
    if (!await _checkVersion(client, background)) return false;
    final name = 'database$currentDbVersion.db';
    final path = 'anx/$name';
    final remote = await client.readProps(path);
    final prefs = Prefs();
    final local = await _localTime();
    final revision = reading.revision;
    final changed = remote != null &&
        remoteChanged(remote, prefs.lastUploadBookDate,
            prefs.prefs.getString('lastRemoteETag'));
    final localChanged =
        batch.isNotEmpty || reading.pending || _syncedLocal != local;
    if (remote == null) {
      if (direction == SyncDirection.download) return false;
      direction = SyncDirection.upload;
    } else if (changed && (!manual || direction == SyncDirection.both)) {
      // An unattended upload must never silently overwrite another device.
      if (background || readingPageKey.currentState != null) {
        lastSyncError = '云端数据库有变化，请返回书架确认同步方向';
        return false;
      }
      final choice = await _showSyncDirectionDialog(local, remote);
      if (choice == null) return false;
      direction = choice;
    } else if (direction == SyncDirection.both || !manual) {
      if (!localChanged &&
          !manual &&
          prefs.prefs.getBool('fileSyncPending') != true) {
        return true;
      }
      direction = localChanged ? SyncDirection.upload : SyncDirection.both;
    }

    if (direction == SyncDirection.upload && !await bookDao.hasActiveBooks()) {
      if (manual) await _showSyncAbortedDialog();
      return false;
    }
    if (!background && prefs.syncCompletedToast) {
      AnxToast.show(L10n.of(navigatorKey.currentContext!).webdavSyncing);
    }
    var verified = remote;
    bool enabled() =>
        prefs.webdavStatus &&
        (manual || explicit || prefs.autoSync) &&
        identical(client, SyncClientFactory.currentClient);
    if (batch.isNotEmpty && direction == SyncDirection.upload) {
      if (!enabled()) return false;
      await _createAnxDir(client);
      await _shop.stage(batch, client,
          lookup: bookDao.getBookByMd5,
          enabled: enabled,
          localPath: getBasePath,
          progress: (path, count, total) => changeState(state.copyWith(
              direction: SyncDirection.upload,
              fileName: basename(path),
              count: count,
              total: total)));
      if (!enabled() || (shopOnly && !_shop.pending)) return false;
    }
    if (direction != SyncDirection.both) {
      Future<RemoteFile?> publish() => _syncDatabase(
          client, name, direction, remote, local, revision, background);
      verified = batch.isNotEmpty && direction == SyncDirection.upload
          ? await _shop.commit(batch,
              expected: remote,
              read: () => client.readProps(path),
              publish: publish,
              enabled: enabled)
          : await publish();
      if (verified == null) return false;
      if (direction == SyncDirection.download) {
        _shop.disable();
      } else if (batch.isNotEmpty) {
        ref.invalidate(syncStatusProvider);
      }
      await reading.acknowledge(revision);
    }
    if (shopOnly || progressOnly) {
      if (remote == null || direction == SyncDirection.download) {
        await prefs.prefs.setBool('fileSyncPending', true);
      }
      if (manual) AnxToast.show('数据库同步完成，未同步书籍和封面');
      return true;
    }
    await prefs.prefs.setBool('fileSyncPending', true);
    if (!sameRemote(verified, await client.readProps(path))) return false;
    if (batch.isEmpty || direction != SyncDirection.upload) {
      await _createAnxDir(client);
    }
    if (!await _syncFiles(client, path, verified)) return false;
    await prefs.prefs.remove('fileSyncPending');
    if (!background && prefs.syncCompletedToast) {
      AnxToast.show(L10n.of(navigatorKey.currentContext!).webdavSyncComplete);
    }
    return true;
  }

  Future<bool> _syncFiles(
      SyncClientBase client, String dbPath, RemoteFile? verified) async {
    final stamp = await _localTime();
    final books = await bookDao.selectNotDeleteBooks();
    if (books.isEmpty) return false;
    Future<List<String>> remotePaths(String directory) async {
      final files = await client.safeReadDir('/anx/data/$directory');
      return [for (final file in files) '$directory/${file.name!}'];
    }

    Future<List<String>> localPaths(String directory) =>
        io.Directory(getBasePath(directory))
            .list(followLinks: false)
            .where((entry) => entry is io.File)
            .map((entry) => '$directory/${basename(entry.path)}')
            .toList();

    final steps = planFileSync(
      current: (
        books: [for (final b in books) b.filePath],
        covers: [for (final b in books) b.coverPath]
      ),
      remote: (
        books: await remotePaths('file'),
        covers: await remotePaths('cover')
      ),
      local: (
        books: await localPaths('file'),
        covers: await localPaths('cover')
      ),
      localCoverExists: (path) => io.File(getBasePath(path)).existsSync(),
    );
    var checkedBeforeCleanup = false;
    for (final step in steps) {
      if (!checkedBeforeCleanup &&
          (step.operation == FileSyncOperation.removeLocal ||
              step.operation == FileSyncOperation.removeRemote)) {
        if (!sameRemote(verified, await client.readProps(dbPath)) ||
            stamp != await _localTime()) {
          return false;
        }
        checkedBeforeCleanup = true;
      }
      final path = step.path;
      switch (step.operation) {
        case FileSyncOperation.upload:
          await uploadFile(getBasePath(path), 'anx/data/$path');
        case FileSyncOperation.download:
          await downloadFile('anx/data/$path', getBasePath(path));
        case FileSyncOperation.removeRemote:
          await client.remove('anx/data/$path');
        case FileSyncOperation.removeLocal:
          await io.File(getBasePath(path)).delete();
      }
    }
    ref.invalidate(syncStatusProvider);
    return true;
  }

  Future<RemoteFile?> _syncDatabase(
      SyncClientBase client,
      String name,
      SyncDirection direction,
      RemoteFile? remote,
      DateTime local,
      int revision,
      bool background) async {
    final path = 'anx/$name';
    void progress(int count, int total) => changeState(state.copyWith(
          direction: direction,
          fileName: name,
          count: count,
          total: total,
        ));
    final RemoteFile verified;
    if (direction == SyncDirection.upload) {
      final snapshot = await DBHelper.prepareUploadSnapshot();
      try {
        verified = await client.publishDatabase(snapshot, path, remote,
            onProgress: progress);
      } finally {
        final file = io.File(snapshot);
        if (await file.exists()) await file.delete();
      }
    } else {
      if (remote == null || readingPageKey.currentState != null) return null;
      final result = await DatabaseSyncManager.safeDownloadDatabase(
        client: client,
        remoteDbFileName: name,
        onProgress: progress,
        canReplace: () async =>
            sameRemote(remote, await client.readProps(path)) &&
            readingPageKey.currentState == null &&
            reading.revision == revision &&
            await _localTime() == local,
      );
      if (!result.isSuccess) {
        if (!background) await DatabaseSyncManager.showSyncErrorDialog(result);
        return null;
      }
      verified = remote;
      imageCache.clear();
      imageCache.clearLiveImages();
      ref.invalidate(bookListProvider);
      ref.invalidate(groupDaoProvider);
    }
    final prefs = Prefs();
    prefs.lastUploadBookDate = verified.mTime;
    if (verified.eTag != null) {
      await prefs.prefs.setString('lastRemoteETag', verified.eTag!);
    } else {
      await prefs.prefs.remove('lastRemoteETag');
    }
    final stamp =
        direction == SyncDirection.download ? await _localTime() : local;
    await prefs.prefs.setString('lastSyncedLocalTime', stamp.toIso8601String());
    return verified;
  }

  Future<void> uploadFile(
    String localPath,
    String remotePath, [
    bool replace = true,
  ]) async {
    changeState(state.copyWith(
      direction: SyncDirection.upload,
      fileName: localPath.split('/').last,
    ));

    final client = _syncClient;
    if (client != null) {
      final busy = state.isSyncing;
      final status = ref.read(syncStatusProvider.notifier);
      try {
        status.addUploading(remotePath);
        await client.uploadFile(
          localPath,
          remotePath,
          replace: replace,
          onProgress: (sent, total) {
            changeState(state.copyWith(
              isSyncing: true,
              count: sent,
              total: total,
            ));
          },
        );
      } finally {
        if (!busy) {
          changeState(state.copyWith(isSyncing: false));
          ref.invalidate(syncStatusProvider);
        }
        status.removeUploading(remotePath);
      }
    } else {
      throw StateError('No sync client configured');
    }
  }

  Future<void> downloadFile(String remotePath, String localPath) async {
    changeState(state.copyWith(
      direction: SyncDirection.download,
      fileName: remotePath.split('/').last,
    ));

    final client = _syncClient;
    if (client != null) {
      final busy = state.isSyncing;
      final status = ref.read(syncStatusProvider.notifier);
      try {
        status.addDownloading(remotePath);
        await client.downloadFile(
          remotePath,
          localPath,
          onProgress: (received, total) {
            changeState(state.copyWith(
              isSyncing: true,
              count: received,
              total: total,
            ));
          },
        );
      } finally {
        if (!busy) {
          changeState(state.copyWith(isSyncing: false));
          ref.invalidate(syncStatusProvider);
        }
        status.removeDownloading(remotePath);
      }
    }
  }

  Future<List<String>> listRemoteBookFiles() async {
    final client = _syncClient;
    if (client == null || !client.isConfigured) {
      throw StateError('No sync client configured');
    }

    final remoteFiles = await client.safeReadDir('/anx/data/file');
    return remoteFiles.map((e) => e.name!).toList();
  }

  Future<void> downloadBook(Book book) async {
    final syncStatus = await ref.read(syncStatusProvider.future);

    if (!syncStatus.remoteOnly.contains(book.id)) {
      final l10n = L10n.of(navigatorKey.currentContext!);
      AnxToast.show(syncStatus.locationKnown(book.id)
          ? l10n.bookSyncStatusBookNotFoundRemote
          : l10n.webdavConnectionFailed);
      return;
    }

    try {
      await _downloadBook(book);
    } catch (e) {
      // Error handling is done in _downloadBook
    }
  }

  Future<void> releaseBook(Book book) async {
    final syncStatus = await ref.read(syncStatusProvider.future);
    if (!syncStatus.locationKnown(book.id) ||
        !Prefs().webdavStatus ||
        _syncClient?.isConfigured != true) {
      AnxToast.show(L10n.of(navigatorKey.currentContext!).webdavConnectionFailed);
      return;
    }

    Future<void> deleteLocalBook() async {
      await io.File(getBasePath(book.filePath)).delete();
    }

    Future<void> uploadBook() async {
      try {
        final remotePath = 'anx/data/${book.filePath}';
        final localPath = getBasePath(book.filePath);
        await uploadFile(localPath, remotePath);
      } catch (e) {
        AnxToast.show(
            L10n.of(navigatorKey.currentContext!).bookSyncStatusUploadFailed);
        AnxLog.severe('Failed to upload book\n$e');
        rethrow;
      }
    }

    if (syncStatus.remoteOnly.contains(book.id)) {
      AnxToast.show(
          L10n.of(navigatorKey.currentContext!).bookSyncStatusSpaceReleased);
      return;
    } else if (syncStatus.both.contains(book.id)) {
      await deleteLocalBook();
      ref.read(syncStatusProvider.notifier).refresh();
    } else if (syncStatus.localOnly.contains(book.id)) {
      try {
        await uploadBook();
        await deleteLocalBook();
      } catch (e) {
        AnxToast.show(
            L10n.of(navigatorKey.currentContext!).bookSyncStatusUploadFailed);
      }
    }
  }

  Future<void> downloadMultipleBooks(List<int> bookIds) async {
    AnxLog.info(
        'WebDAV: Starting download for ${bookIds.length} remote books.');
    int successCount = 0;
    int failCount = 0;

    try {
      final client = _syncClient;
      if (client != null) {
        await client.ping();
      } else {
        throw Exception('No sync client configured');
      }
    } catch (e) {
      AnxLog.severe(
          'WebDAV connection failed before batch download, ping failed\n${e.toString()}');
      return;
    }

    for (final bookId in bookIds) {
      try {
        final book = await bookDao.selectBookById(bookId);
        AnxLog.info('WebDAV: Downloading book ID $bookId: ${book.title}');
        await _downloadBook(book);
        successCount++;
      } catch (e) {
        AnxLog.severe('WebDAV: Failed to download book ID $bookId: $e');
        failCount++;
      }
    }

    AnxLog.info(L10n.of(navigatorKey.currentContext!)
        .webdavBatchDownloadFinishedReport(successCount, failCount));
    AnxToast.show(L10n.of(navigatorKey.currentContext!)
        .webdavBatchDownloadFinishedReport(successCount, failCount));
  }

  Future<void> _downloadBook(Book book) async {
    try {
      AnxToast.show(L10n.of(navigatorKey.currentContext!)
          .bookSyncStatusDownloadingBook(book.filePath));
      final remotePath = 'anx/data/${book.filePath}';
      final localPath = getBasePath(book.filePath);
      await downloadFile(remotePath, localPath);
    } catch (e) {
      AnxToast.show(
          L10n.of(navigatorKey.currentContext!).bookSyncStatusDownloadFailed);
      AnxLog.severe('Failed to download book\n$e');
      rethrow;
    }
  }

  /// Get available database backup list
  Future<List<String>> getAvailableBackups() async {
    return await DatabaseSyncManager.getAvailableBackups();
  }

  /// Show database backup management dialog
  Future<void> showBackupManagementDialog() async {
    try {
      final backups = await getAvailableBackups();

      await SmartDialog.show(
        builder: (context) => AlertDialog(
          title: Text(L10n.of(context).databaseBackupManagement),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(L10n.of(context).availableBackups),
                const SizedBox(height: 12),
                if (backups.isEmpty)
                  Text(
                    L10n.of(context).noBackupsAvailable,
                    style: const TextStyle(color: Colors.grey),
                  )
                else
                  SizedBox(
                    height: 200,
                    child: ListView.builder(
                      itemCount: backups.length,
                      itemBuilder: (context, index) {
                        final backup = backups[index];
                        final fileName = backup.split('/').last;
                        final timestamp = fileName
                            .replaceAll('backup_database_', '')
                            .replaceAll('.db', '');

                        return ListTile(
                          title: Text('Backup ${index + 1}'),
                          subtitle: Text(timestamp),
                          trailing: ElevatedButton(
                            onPressed: () async {
                              // Navigator.of(context).pop();
                              await _restoreFromBackup(backup);
                            },
                            child: Text(L10n.of(context).restore),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(L10n.of(context).commonCancel),
            ),
          ],
        ),
      );
    } catch (e) {
      AnxLog.severe('Failed to show backup management dialog: $e');
      AnxToast.show('Failed to get backup list: $e');
    }
  }

  /// Restore database from specified backup
  Future<void> _restoreFromBackup(String backupPath) async {
    try {
      // Confirmation dialog
      final confirmed = await SmartDialog.show<bool>(
        builder: (context) => AlertDialog(
          title: Text(L10n.of(context).confirmRestore),
          content: Text(L10n.of(context).restoreWarning),
          actions: [
            TextButton(
              onPressed: () => SmartDialog.dismiss(result: false),
              child: Text(L10n.of(context).commonCancel),
            ),
            FilledButton(
              onPressed: () => SmartDialog.dismiss(result: true),
              child: Text(L10n.of(context).commonConfirm),
            ),
          ],
        ),
      );

      if (confirmed != true) return;

      final restore = _tail.then((_) async {
        if (readingPageKey.currentState != null ||
            !await reading.finishWrites()) {
          AnxToast.show('请先退出阅读并保存进度后再恢复备份');
          return false;
        }
        final revision = reading.revision;
        final local = await _localTime();
        final result = await DatabaseSyncManager.restoreBackup(
          backupPath: backupPath,
          canReplace: () async =>
              await _localTime() == local &&
              readingPageKey.currentState == null &&
              reading.revision == revision,
        );
        if (!result.isSuccess) {
          await DatabaseSyncManager.showSyncErrorDialog(result);
          return false;
        }
        // Restoring an older library must not silently replace the cloud copy.
        Prefs().lastUploadBookDate = null;
        _shop.disable();
        imageCache.clear();
        imageCache.clearLiveImages();
        ref.invalidate(bookListProvider);
        ref.invalidate(groupDaoProvider);
        ref.invalidate(syncStatusProvider);
        AnxToast.show(L10n.of(navigatorKey.currentContext!).restoreSuccess);
        return true;
      });
      _tail = restore.catchError((Object _) => false);
      await restore;
    } catch (e) {
      AnxLog.severe('Failed to restore from backup: $e');
      AnxToast.show('Restore failed: $e');
    }
  }

  Future<void> _showSyncAbortedDialog() async {
    await SmartDialog.show(
      builder: (context) => AlertDialog(
        title: Text(L10n.of(context).webdavSyncAborted),
        content: Text(L10n.of(context).webdavSyncAbortedContent),
        actions: [
          TextButton(
            onPressed: () {
              SmartDialog.dismiss();
            },
            child: Text(L10n.of(context).commonOk),
          ),
        ],
      ),
    );
  }
}
