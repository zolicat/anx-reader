import 'dart:async';

import 'package:anx_reader/service/sync/reading_sync.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  var online = true;
  var enabled = true;
  var saves = 0;
  var uploads = 0;
  var persisted = false;
  late ReadingSync sync;

  ReadingSync create({Future<bool> Function()? send}) => ReadingSync(
        enabled: () => enabled,
        persist: (value) async {
          persisted = value;
        },
        pending: persisted,
        upload: send ??
            () async {
              uploads++;
              return online;
            },
      );
  void turn() => sync.save(() async {
        saves++;
      });

  setUp(() {
    enabled = online = true;
    persisted = false;
    uploads = saves = 0;
    sync = create();
  });
  tearDown(() => sync.stopTimers());

  testWidgets('each page is local, upload after 30 idle seconds',
      (tester) async {
    sync = create();
    turn();
    await tester.pump();
    await tester.pump(const Duration(seconds: 25));
    turn();
    await tester.pump();
    await tester.pump(const Duration(seconds: 29));
    expect([saves, uploads, persisted], [2, 0, true]);
    await tester.pump(const Duration(seconds: 1));
    expect([uploads, persisted], [1, false]);
    await tester.pump(const Duration(minutes: 5));
    expect(uploads, 1);
  });
  testWidgets('continuous turns have a three minute deadline', (tester) async {
    sync = create();
    for (var i = 0; i < 9; i++) {
      turn();
      await tester.pump();
      expect(uploads, 0);
      await tester.pump(const Duration(seconds: 20));
    }
    expect([saves, uploads], [9, 1]);
  });
  test('pending survives offline exit and restart, disabled sync sends nothing',
      () async {
    online = false;
    turn();
    expect(await sync.flush(), isFalse);
    expect(persisted, isTrue);
    sync = create();
    enabled = false;
    turn();
    expect(await sync.flush(), isTrue);
    expect([saves, uploads, persisted], [2, 1, true]);
    enabled = online = true;
    expect(await sync.flush(), isTrue);
    expect([uploads, persisted], [2, false]);
  });
  test('exit waits for in-flight upload then sends newer position once',
      () async {
    final gate = Completer<bool>();
    final started = Completer<void>();
    sync = create(send: () async {
      if (++uploads == 1) {
        started.complete();
        return gate.future;
      }
      return true;
    });
    turn();
    final first = sync.flush();
    await started.future;
    turn();
    final exit = sync.flush();
    await sync.finishWrites();
    expect([saves, uploads, persisted], [2, 1, true]);
    gate.complete(true);
    expect(await first, isTrue);
    expect(await exit, isTrue);
    expect([uploads, persisted], [2, false]);
  });
  test('marker retry never duplicates a committed reading session', () async {
    var failure = true;
    sync = ReadingSync(
        enabled: () => true,
        pending: false,
        persist: (dirty) async {
          if (failure) throw StateError('write');
          persisted = dirty;
        },
        upload: () async => true);
    turn();
    expect(await sync.finishWrites(), isFalse);
    failure = false;
    expect(await sync.finishWrites(), isTrue);
    expect(persisted, isTrue);
    expect(await sync.flush(), isTrue);
    expect(saves, 1);
  });
  test('a delayed acknowledgement cannot clear a newer page on disk', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    persisted = true;
    sync = ReadingSync(
        enabled: () => true,
        pending: true,
        persist: (dirty) async {
          if (!dirty) {
            started.complete();
            await release.future;
          }
          persisted = dirty;
        },
        upload: () async => true);
    final first = sync.flush();
    await started.future;
    turn();
    await Future<void>.delayed(Duration.zero);
    release.complete();
    expect(await first, isTrue);
    expect(await sync.finishWrites(), isTrue);
    expect([saves, sync.pending, persisted], [1, true, true]);
  });
  test('a failed acknowledgement does not poison the write queue', () async {
    sync = ReadingSync(
        enabled: () => true,
        pending: true,
        persist: (dirty) async {
          if (!dirty) throw StateError('disk');
          persisted = dirty;
        },
        upload: () async => true);
    expect(await sync.flush(), isFalse);
    turn();
    expect(await sync.finishWrites(), isTrue);
    expect([saves, sync.pending, persisted], [1, true, true]);
  });
  test('a partial retry persists the marker for the committed page', () async {
    var attempts = 0;
    sync.save(() async {
      if (++attempts == 1) throw StateError('busy');
      saves++;
    });
    sync.save(() async => throw StateError('disk'));
    expect(await sync.finishWrites(), isFalse);
    expect([saves, persisted, uploads], [1, true, 0]);
  });
  test('failed local writes must be retried before upload', () async {
    var fail = true;
    final messages = <int>[];
    sync.save(() async {
      if (fail) throw StateError('disk');
      messages.add(1);
    });
    sync.save(() async {
      messages.add(2);
    });
    expect(await sync.flush(), isFalse);
    expect(uploads, 0);
    fail = false;
    expect(await sync.flush(), isTrue);
    expect(messages, [1, 2]);
    expect(uploads, 1);
  });
  testWidgets('pending progress retries after recovery without a page turn',
      (tester) async {
    sync = create();
    online = false;
    turn();
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(uploads, 1);
    online = true;
    await tester.pump(const Duration(minutes: 2));
    expect(uploads, 2);
    expect(persisted, false);
  });
  testWidgets('stop retrying after three attempts and never retry conflicts',
      (tester) async {
    sync = create();
    online = false;
    turn();
    await tester.pump();
    for (final delay in [30, 15, 60, 180, 600]) {
      await tester.pump(Duration(seconds: delay));
    }
    expect(uploads, 4);
    expect(sync.pending, isTrue);
    sync = ReadingSync(
        enabled: () => true,
        persist: (_) async {},
        pending: true,
        canRetry: () => false,
        upload: () async {
          uploads++;
          return false;
        });
    await sync.flush();
    await tester.pump(const Duration(minutes: 10));
    expect(uploads, 5);
  });
}
