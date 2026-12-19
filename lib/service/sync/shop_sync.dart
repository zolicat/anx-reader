import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/remote_file.dart';
import 'package:anx_reader/service/sync/remote_revision.dart';
import 'package:anx_reader/service/sync/sync_client_base.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

enum ShopSyncState { disabled, waiting, syncing, complete, failed }

class ShopSyncTicket extends ValueNotifier<ShopSyncState> {
  ShopSyncTicket(this.digest, [this.file, this.cover])
      : super(ShopSyncState.waiting);

  final String digest;
  String? file, cover;
  bool _manual = false;
  bool _requested = false;
  bool get _ready => !_manual || _requested;

  bool matches(Book book) =>
      !book.isDeleted &&
      book.md5 == digest &&
      (file == null || (file == book.filePath && cover == book.coverPath));
}

/// Paths always come from the current, non-deleted library record. Manual
/// requests are one-shot, even if the app exits before an upload completes.
class ShopSyncQueue {
  ShopSyncQueue({
    required Iterable<String> pending,
    required this.persist,
    required this.schedule,
    String? destination,
  }) : _destination = destination {
    final entries = pending.toSet();
    final scoped = entries.isNotEmpty && entries.first.startsWith('scope:');
    if (destination == '' ||
        (scoped && !entries.remove('scope:$destination'))) {
      if (entries.isNotEmpty) _save();
      return;
    }
    for (final entry in entries) {
      final manual = entry.startsWith('manual:');
      final digest = manual ? entry.substring(7) : entry;
      if (digest.isEmpty || digest.contains(':')) continue;
      final item = ShopSyncTicket(digest).._manual = manual;
      _pending.add(_tickets[digest] = item);
    }
    if (!scoped && destination != null && _pending.isNotEmpty) _save();
  }

  // The persisted binding never contains a password, URL or account label.
  static String target(String protocol, Map<String, dynamic> config) {
    final url = config['url'];
    final user = config['username'];
    if (url is! String || user is! String || user.isEmpty) return '';
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      return '';
    }
    final identity = [protocol.toLowerCase(), uri.origin, uri.path, user];
    return sha256.convert(utf8.encode(jsonEncode(identity))).toString();
  }

  String? _destination;
  void bind(String destination) {
    if (destination == _destination) return;
    disable();
    _tickets.clear();
    _destination = destination;
  }

  final Future<bool> Function(List<String>) persist;
  final void Function(bool retry) schedule;
  final _tickets = <String, ShopSyncTicket>{};
  final _pending = <ShopSyncTicket>{};
  Future<void> _writes = Future.value();
  Timer? _timer;
  int _attempt = 0;
  bool get pending => _pending.any((item) => item._ready);
  List<ShopSyncTicket> get snapshot => List.unmodifiable(_pending);
  Future<void> get saved => _writes;

  void _save() {
    final keys = [
      if (_pending.isNotEmpty && _destination != null) 'scope:$_destination',
      for (final item in _pending)
        item._manual ? 'manual:${item.digest}' : item.digest,
    ];
    _writes = _writes.then((_) async {
      try {
        if (await persist(keys)) return;
      } catch (_) {
        // Keep the in-memory queue usable even if preferences are unavailable.
      }
      for (final item in _pending.toList()) {
        if (item.value == ShopSyncState.waiting) {
          item.value = ShopSyncState.failed;
        }
      }
    });
  }

  ValueListenable<ShopSyncState> add(Book book,
      {required bool configured, required bool automatic, bool retry = false}) {
    final digest = book.md5;
    if (digest == null || digest.isEmpty || book.isDeleted) {
      return ValueNotifier(ShopSyncState.failed);
    }
    var item = _tickets[digest];
    if (item != null && !item.matches(book)) {
      if (_pending.remove(item) && (!configured || _destination == '')) {
        _save();
      }
      item.value = ShopSyncState.failed;
      item = null;
    }
    item ??= _tickets[digest] = ShopSyncTicket(digest);
    item.file = book.filePath;
    item.cover = book.coverPath;
    if (!configured || _destination == '') {
      if (_pending.remove(item)) _save();
      item._manual = item._requested = false;
      item.value = ShopSyncState.disabled;
      return item;
    }
    if (item.value == ShopSyncState.syncing ||
        (!retry &&
            (_pending.contains(item) ||
                item.value == ShopSyncState.complete))) {
      return item;
    }
    item.value = ShopSyncState.waiting;
    final wasManual = item._manual;
    item._manual = !automatic || wasManual;
    item._requested = retry;
    if (_pending.add(item) || wasManual != item._manual) _save();
    if (!item._ready) return item;
    _attempt = 0;
    schedule(retry);
    return item;
  }

  List<ShopSyncTicket> start() {
    stopTimer();
    final batch = _pending.where((item) => item._ready).toList();
    for (final item in batch) {
      item.value = ShopSyncState.syncing;
    }
    return batch;
  }

  void finish(List<ShopSyncTicket> batch, ShopSyncState state) {
    var changed = false;
    for (final item in batch) {
      if (!_pending.contains(item)) continue;
      item._requested = false;
      if (state == ShopSyncState.disabled) item._manual = false;
      if (state == ShopSyncState.complete || state == ShopSyncState.disabled) {
        _pending.remove(item);
        changed = true;
      }
      item.value = state;
    }
    if (changed) _save();
  }

  void disable() {
    stopTimer();
    finish(_pending.toList(), ShopSyncState.disabled);
    _tickets.removeWhere((_, item) => item.value == ShopSyncState.complete);
  }

  void stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void retryLater() {
    const delays = [15, 60, 180];
    if (!pending || _timer != null || _attempt >= delays.length) return;
    _timer = Timer(Duration(seconds: delays[_attempt++]), () {
      _timer = null;
      if (pending) schedule(false);
    });
  }

  /// Recheck the database after the potentially slow book upload. A later
  /// change during publication is also caught by the client's conditional MOVE.
  Future<RemoteFile?> commit(
    List<ShopSyncTicket> batch, {
    required RemoteFile? expected,
    required Future<RemoteFile?> Function() read,
    required Future<RemoteFile?> Function() publish,
    required bool Function() enabled,
  }) async {
    try {
      if (!enabled() || !sameRemote(expected, await read()) || !enabled()) {
        return null;
      }
      final result = await publish();
      if (result == null ||
          (result.size ?? 0) <= 0 ||
          !enabled() ||
          !sameRemote(result, await read()) ||
          !enabled()) {
        return null;
      }
      finish(batch, ShopSyncState.complete);
      return result;
    } finally {
      finish(batch, ShopSyncState.failed);
    }
  }

  Future<void> stage(List<ShopSyncTicket> batch, SyncClientBase client,
      {required Future<Book?> Function(String digest) lookup,
      required bool Function() enabled,
      required String Function(String path) localPath,
      required void Function(String path, int count, int total)
          progress}) async {
    for (final item in batch) {
      final book = await lookup(item.digest);
      if (book == null || !item.matches(book)) {
        if (_pending.remove(item)) {
          item.value = ShopSyncState.failed;
          _save();
        }
        continue;
      }
      item.file = book.filePath;
      item.cover = book.coverPath;
      void check() {
        if (!enabled() || !_pending.contains(item)) {
          throw StateError('Shop sync interrupted');
        }
      }

      Future<void> stageFile(String path, String folder) async {
        check();
        if (path.contains('\\') ||
            p.posix.dirname(path) != folder ||
            p.posix.basename(path) == '..' ||
            p.posix.basename(path) == '.') {
          throw const FormatException('Invalid library path');
        }
        final file = File(localPath(path));
        // saveBook stores an extensionless placeholder when there is no image.
        if (folder == 'cover' &&
            path ==
                'cover/${p.posix.basenameWithoutExtension(book.filePath)}' &&
            !await file.exists()) {
          return;
        }
        final size = await file.length();
        if (size == 0) throw StateError('Empty library file');
        final remotePath = 'anx/data/$path';
        check();
        final remote = await client.readProps(remotePath);
        if (remote?.isDir == true) throw StateError('Unexpected remote folder');
        if (remote?.size == size) return;
        check();
        final verified = await client.publishFile(file.path, remotePath, remote,
            onProgress: (count, total) => progress(path, count, total));
        if (verified.size != size ||
            verified.isDir == true ||
            await file.length() != size) {
          throw StateError('Library file verification failed');
        }
      }

      await stageFile(book.filePath, 'file');
      if (book.coverPath.isNotEmpty) await stageFile(book.coverPath, 'cover');
      final current = await lookup(item.digest);
      check();
      if (current == null || !item.matches(current)) {
        throw StateError('Library record changed during transfer');
      }
    }
  }
}
