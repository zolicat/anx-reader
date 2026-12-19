import 'package:anx_reader/service/sync/file_sync_plan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const empty = (books: <String>[], covers: <String>[]);
  test('empty or identical listings do not schedule changes', () {
    const files = (books: ['file/b'], covers: ['cover/c']);
    for (final library in [empty, files]) {
      expect(
          planFileSync(
              current: library,
              local: files,
              remote: files,
              localCoverExists: (_) => true),
          isEmpty);
    }
  });

  test('preserves operation order and checks shared covers after download', () {
    const current =
        (books: ['file/b'], covers: ['cover/a', 'cover/b', 'cover/b']);
    const local = (books: ['file/b', 'file/old'], covers: ['cover/a']);
    const remote = (books: ['file/old'], covers: ['cover/b', 'cover/old']);
    final onDisk = local.covers.toSet();
    final actual = <FileSyncStep>[];
    for (final step in planFileSync(
        current: current,
        local: local,
        remote: remote,
        localCoverExists: onDisk.contains)) {
      actual.add(step);
      if (step.operation == FileSyncOperation.download) onDisk.add(step.path);
    }
    expect(actual, [
      (operation: FileSyncOperation.upload, path: 'cover/a'),
      (operation: FileSyncOperation.download, path: 'cover/b'),
      (operation: FileSyncOperation.upload, path: 'file/b'),
      (operation: FileSyncOperation.removeRemote, path: 'file/old'),
      (operation: FileSyncOperation.removeRemote, path: 'cover/old'),
      (operation: FileSyncOperation.removeLocal, path: 'file/old'),
    ]);
  });
}
