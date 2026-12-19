import 'dart:io';

import 'package:anx_reader/service/sync/database_backup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';

void main() {
  late Directory directory;
  late File current;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('backup_database_test_');
    current = await File(join(directory.path, 'app_database.db'))
        .writeAsString('current');
  });
  tearDown(() => directory.delete(recursive: true));

  test('backup retention excludes sidecars, partial copies and directories',
      () async {
    final path = join(directory.path, 'backup_database_1.db');
    await copyDatabaseAtomically(current, path);
    for (final suffix in ['-wal', '-shm', '.incoming']) {
      await File('$path$suffix').create();
    }
    await Directory(join(directory.path, 'backup_database_2.db')).create();
    expect(databaseBackups(directory).map((file) => file.path), [path]);
  });

  test('a failed copy preserves the current database', () async {
    final backup = File(join(directory.path, 'backup_database_1.db'));
    await expectLater(copyDatabaseAtomically(backup, current.path),
        throwsA(isA<FileSystemException>()));
    expect(await current.readAsString(), 'current');
    expect(await File('${current.path}.incoming').exists(), isFalse);
    await backup.writeAsString('restored');
    await copyDatabaseAtomically(backup, current.path);
    expect(await current.readAsString(), 'restored');
    expect(await backup.readAsString(), 'restored');
  });
}
