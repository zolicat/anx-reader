import 'dart:async';
import 'dart:io';

import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/remote_file.dart';
import 'package:anx_reader/service/sync/shop_sync.dart';
import 'package:anx_reader/service/sync/sync_client_base.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _MemoryClient implements SyncClientBase {
  final files = <String, RemoteFile>{};
  final writes = <String>[];
  bool short = false;
  void Function()? afterWrite;

  @override
  Future<RemoteFile?> readProps(String path) async => files[path];

  @override
  Future<RemoteFile> publishFile(
      String localPath, String path, RemoteFile? expected,
      {void Function(int, int)? onProgress}) async {
    expect(files[path], same(expected));
    writes.add(path);
    final length = await File(localPath).length();
    afterWrite?.call();
    return files[path] = RemoteFile(size: short ? length - 1 : length);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const file = 'file/中文 #1.epub';
  const cover = 'cover/中文 #1.jpeg';
  late Directory directory;
  late List<String> saved;
  late List<bool> requests;
  late ShopSyncQueue queue;
  late _MemoryClient client;
  late Book book;
  ShopSyncQueue create([String? destination]) => ShopSyncQueue(
        destination: destination,
        pending: saved,
        persist: (keys) async {
          saved = keys;
          return true;
        },
        schedule: requests.add,
      );
  String local(String path) => p.join(directory.path, path);
  Future<void> stage(List<ShopSyncTicket> batch) => queue.stage(batch, client,
      lookup: (_) async => book,
      enabled: () => true,
      localPath: local,
      progress: (_, __, ___) {});

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('anx-shop-sync-');
    for (final path in [file, cover]) {
      final target = await File(local(path)).create(recursive: true);
      await target.writeAsString(path);
    }
    saved = [];
    requests = [];
    book =
        Book.mock().copyWith(md5: 'digest', filePath: file, coverPath: cover);
    queue = create();
    client = _MemoryClient();
  });
  tearDown(() async {
    queue.stopTimer();
    await directory.delete(recursive: true);
  });

  test('disabled and manual-only settings do not initiate automatic sync',
      () async {
    final state = queue.add(book, configured: false, automatic: true);
    expect(state.value, ShopSyncState.disabled);
    expect(queue.snapshot, isEmpty);
    expect(queue.add(book, configured: true, automatic: false), same(state));
    expect(state.value, ShopSyncState.waiting);
    expect(requests, isEmpty);
    expect(queue.pending, isFalse);
    queue.add(book, configured: true, automatic: false, retry: true);
    expect(requests, [true]);
    queue.disable();
    await queue.saved;
    expect(state.value, ShopSyncState.disabled);
    expect(saved, isEmpty);
  });

  test('manual imports survive restart and require per-book consent', () async {
    queue = create('target');
    queue.add(book, configured: true, automatic: false);
    queue.add(book.copyWith(md5: 'other'), configured: true, automatic: false);
    await queue.saved;
    queue = create('target');
    expect(queue.snapshot.map((item) => item.digest), ['digest', 'other']);
    expect(queue.start(), isEmpty);
    expect(requests, isEmpty);
    final state =
        queue.add(book, configured: true, automatic: false, retry: true);
    expect(requests, [true]);
    final batch = queue.start();
    expect(batch.single.digest, 'digest');
    await stage(batch);
    expect(client.writes, ['anx/data/$file', 'anx/data/$cover']);
    queue.finish(batch, ShopSyncState.failed);
    expect(state.value, ShopSyncState.failed);
    expect(queue.start(), isEmpty);
    queue.add(book, configured: true, automatic: false, retry: true);
    await queue.saved;
    queue = create('target');
    expect(queue.start(), isEmpty);
    queue.add(book, configured: true, automatic: false, retry: true);
    queue.finish(queue.start(), ShopSyncState.complete);
    await queue.saved;
    expect(create('target').snapshot.single.digest, 'other');
  });

  test('manual tasks stay outside unrelated automatic batches', () async {
    queue.add(book, configured: true, automatic: false);
    queue.add(book.copyWith(md5: 'other'), configured: true, automatic: true);
    expect(queue.start().single.digest, 'other');
    queue.disable();
    await queue.saved;
    expect(saved, isEmpty);
  });

  test('legacy digests bind once and cannot follow a changed account or path',
      () async {
    String target(String user, String path) => ShopSyncQueue.target(
        'webdav', {'url': 'https://books.example.org/$path', 'username': user});
    final first = target('reader', 'a');
    final second = target('other', 'a');
    final third = target('reader', 'b');
    expect(first, isNot(second));
    expect(first, isNot(third));
    expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
    saved = ['digest'];
    queue = create(first);
    await queue.saved;
    expect(saved, ['scope:$first', 'digest']);
    expect(queue.start().single.digest, 'digest');
    final next = queue.add(book.copyWith(md5: 'other'),
        configured: true, automatic: false);
    await queue.saved;
    final archived = saved;
    queue.bind(second);
    await queue.saved;
    expect(next.value, ShopSyncState.disabled);
    expect(saved, isEmpty);
    expect(queue.start(), isEmpty);
    saved = archived;
    queue = create(third);
    expect(queue.snapshot, isEmpty);
    await queue.saved;
    expect(saved, isEmpty);
    expect(requests, isEmpty);
  });

  test('repeated imports share work and wait for the database acknowledgement',
      () async {
    final state = queue.add(book, configured: true, automatic: true);
    expect(queue.add(book.copyWith(), configured: true, automatic: true),
        same(state));
    final batch = queue.start();
    await stage(batch);
    queue.add(book, configured: true, automatic: true, retry: true);
    expect(requests, [false]);
    expect(client.writes, ['anx/data/$file', 'anx/data/$cover']);
    expect(state.value, ShopSyncState.syncing);
    await queue.saved;
    expect(saved, ['digest']);
    // A rejected database update must leave the files queued.
    await expectLater(
        queue.commit(batch,
            expected: null,
            read: () async => null,
            publish: () async => throw StateError('publish'),
            enabled: () => true),
        throwsStateError);
    expect(state.value, ShopSyncState.failed);
    expect(queue.snapshot.single.digest, 'digest');
    queue.add(book, configured: true, automatic: true, retry: true);
    final retry = queue.start();
    await stage(retry);
    RemoteFile? remote;
    await queue.commit(retry,
        expected: null,
        read: () async => remote,
        publish: () async =>
            remote = RemoteFile(size: 100, mTime: DateTime(2026)),
        enabled: () => true);
    await queue.saved;
    expect(state.value, ShopSyncState.complete);
    expect(saved, isEmpty);
    expect(client.writes, hasLength(2));
  });

  for (final before in [true, false]) {
    test(
        'a cloud edit ${before ? "before" : "during"} publication prevents acknowledgement',
        () async {
      final old = RemoteFile(size: 100, mTime: DateTime(2026), eTag: 'old');
      final changed = RemoteFile(size: 100, mTime: old.mTime, eTag: 'changed');
      final state = queue.add(book, configured: true, automatic: true);
      final batch = queue.start();
      await stage(batch);
      var publishes = 0;
      final result = await queue.commit(batch,
          expected: old,
          read: () async => before || publishes > 0 ? changed : old,
          publish: () async {
            publishes++;
            return RemoteFile(size: 100, mTime: old.mTime, eTag: 'local');
          },
          enabled: () => true);
      expect(result, isNull);
      expect(publishes, before ? 0 : 1);
      expect(state.value, ShopSyncState.failed);
      await queue.saved;
      expect(saved, ['digest']);
    });
  }

  test('one retry timer is scheduled and disabling cancels it', () async {
    final timers = <Timer>[];
    final delays = <Duration>[];
    queue.add(book, configured: true, automatic: true);
    runZoned(() {
      queue.retryLater();
      queue.retryLater();
    }, zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
      delays.add(duration);
      final timer = parent.createTimer(zone, duration, callback);
      timers.add(timer);
      return timer;
    }));
    expect(delays, [const Duration(seconds: 15)]);
    queue.disable();
    expect(timers.single.isActive, isFalse);
    expect(requests, [false]);
  });

  test('offline queue survives a restart and repairs a short upload', () async {
    queue.add(book, configured: true, automatic: true);
    queue.finish(queue.start(), ShopSyncState.waiting);
    await queue.saved;
    queue = create();
    expect(queue.pending, isTrue);
    final batch = queue.start();
    client.short = true;
    await expectLater(stage(batch), throwsStateError);
    queue.finish(batch, ShopSyncState.failed);
    client.short = false;
    final retry = queue.start();
    await stage(retry);
    queue.finish(retry, ShopSyncState.complete);
    expect(
        client.writes, ['anx/data/$file', 'anx/data/$file', 'anx/data/$cover']);
    await queue.saved;
    expect(saved, isEmpty);
  });

  test('a new import during a transfer is not cleared by the first batch',
      () async {
    queue.add(book, configured: true, automatic: true);
    final batch = queue.start();
    final next = queue.add(book.copyWith(md5: 'second'),
        configured: true, automatic: true);
    await stage(batch);
    queue.finish(batch, ShopSyncState.complete);
    await queue.saved;
    expect(saved, ['second']);
    expect(next.value, ShopSyncState.waiting);
  });

  test('a reimport with changed paths supersedes an in-flight upload',
      () async {
    final old = queue.add(book, configured: true, automatic: true);
    final batch = queue.start();
    client.afterWrite = () {
      book = book.copyWith(filePath: 'file/new.epub');
      queue.add(book, configured: true, automatic: true);
    };
    await expectLater(stage(batch), throwsStateError);
    queue.finish(batch, ShopSyncState.complete);
    await queue.saved;
    expect(old.value, ShopSyncState.failed);
    expect(saved, ['digest']);
    expect(client.writes, ['anx/data/$file']);
  });

  test('disabling sync in flight stops the next file and clears durable work',
      () async {
    final state = queue.add(book, configured: true, automatic: true);
    final batch = queue.start();
    client.afterWrite = queue.disable;
    await expectLater(stage(batch), throwsStateError);
    queue.finish(batch, ShopSyncState.failed);
    await queue.saved;
    expect(state.value, ShopSyncState.disabled);
    expect(saved, isEmpty);
    expect(client.writes, ['anx/data/$file']);
  });

  test('missing real cover fails while an empty cover placeholder is optional',
      () async {
    await File(local(cover)).delete();
    queue.add(book, configured: true, automatic: true);
    await expectLater(
        stage(queue.start()), throwsA(isA<FileSystemException>()));
    book = book.copyWith(coverPath: 'cover/中文 #1');
    queue.add(book, configured: true, automatic: true);
    await stage(queue.start());
    expect(client.writes, ['anx/data/$file']);
  });

  test('a stale queue entry cannot publish a deleted library record', () async {
    final state = queue.add(book, configured: true, automatic: true);
    book = book.copyWith(isDeleted: true);
    await stage(queue.start());
    expect(client.writes, isEmpty);
    expect(state.value, ShopSyncState.failed);
    expect(queue.pending, isFalse);
  });
}
