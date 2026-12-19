import 'dart:io';

import 'package:path/path.dart';

const databaseBackupPrefix = 'backup_database_';

List<File> databaseBackups(Directory directory) => directory
    .listSync(followLinks: false)
    .whereType<File>()
    .where((file) =>
        basename(file.path).startsWith(databaseBackupPrefix) &&
        file.path.endsWith('.db'))
    .toList();

/// Keep partial copies out of the backup list and off the active database.
Future<void> copyDatabaseAtomically(File source, String destination) async {
  final staged = File('$destination.incoming');
  try {
    await source.copy(staged.path);
    await staged.rename(destination);
  } finally {
    if (await staged.exists()) await staged.delete();
  }
}
