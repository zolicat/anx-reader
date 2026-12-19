import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/sync_status.dart';
import 'package:anx_reader/providers/sync.dart';
import 'package:anx_reader/providers/sync_status.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Shelf extends SyncStatus {
  _Shelf(this.snapshot);
  final SyncStatusModel snapshot;

  @override
  Future<SyncStatusModel> build() async => snapshot;
}

void main() {
  final books = [
    for (var id = 1; id <= 4; id++)
      Book.mock().copyWith(id: id, filePath: 'file/$id.epub'),
  ];
  const local = {'1.epub', '2.epub'};

  test('two remote listing failures leave all locations unknown', () async {
    var attempts = 0;
    final status =
        await SyncStatus.locateBooks(books, local, listRemote: () async {
      attempts++;
      throw const SocketException('offline');
    });
    expect(attempts, 2);
    expect(status.localOnly, isEmpty);
    expect(status.nonExistent, isEmpty);
    expect(status.remoteOnly, isEmpty);
    expect(status.both, isEmpty);
    expect(books.any((book) => status.locationKnown(book.id)), isFalse);
  });

  test('a successful retry classifies both local and remote files', () async {
    var attempts = 0;
    final status =
        await SyncStatus.locateBooks(books, local, listRemote: () async {
      if (++attempts == 1) throw const SocketException('offline');
      return ['2.epub', '3.epub'];
    });
    expect(attempts, 2);
    expect(status.localOnly, {1});
    expect(status.both, {2});
    expect(status.remoteOnly, {3});
    expect(status.nonExistent, {4});
    expect(books.every((book) => status.locationKnown(book.id)), isTrue);
  });

  test('a confirmed empty directory and disabled sync retain local status',
      () async {
    var attempts = 0;
    final empty =
        await SyncStatus.locateBooks(books, local, listRemote: () async {
      attempts++;
      return [];
    });
    final disabled =
        await SyncStatus.locateBooks(books, local, listRemote: null);
    expect(attempts, 1);
    expect(empty.localOnly, {1, 2});
    expect(empty.nonExistent, {3, 4});
    expect(disabled, empty);
  });

  testWidgets('release preserves local files when the sync client is missing',
      (tester) async {
    SharedPreferences.setMockInitialValues({'webdavStatus': true});
    await Prefs().initPrefs();
    const channel =
        MethodChannel('dev.fluttercommunity.plus/connectivity_status');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final root = Directory.systemTemp.createTempSync('shelf-status-');
    final previous = documentPath;
    documentPath = root.path;
    addTearDown(() {
      documentPath = previous;
      root.deleteSync(recursive: true);
    });
    getFileDir().createSync();
    for (final book in books.take(3)) {
      File(book.fileFullPath).writeAsStringSync('local');
    }
    // A local-only file, a previously synced file, and a newly imported file.
    final stale = await SyncStatus.locateBooks(books.take(2), local,
        listRemote: () async => ['2.epub']);
    final container = ProviderContainer(overrides: [
      syncStatusProvider.overrideWith(() => _Shelf(stale)),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const Scaffold(),
    ));
    await tester.pumpAndSettle();
    AnxToast.fToast.init(tester.element(find.byType(Scaffold)));
    final sync = container.read(syncProvider.notifier);
    await expectLater(sync.listRemoteBookFiles(), throwsStateError);
    await expectLater(
        sync.uploadFile(books.first.fileFullPath, 'anx/data/file/1.epub'),
        throwsStateError);
    for (final book in books.take(3)) {
      await sync.releaseBook(book);
      expect(File(book.fileFullPath).readAsStringSync(), 'local');
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    }
  });
}
