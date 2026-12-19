typedef SyncFiles = ({List<String> books, List<String> covers});

enum FileSyncOperation { upload, download, removeRemote, removeLocal }

typedef FileSyncStep = ({FileSyncOperation operation, String path});

Iterable<FileSyncStep> planFileSync({
  required SyncFiles current,
  required SyncFiles local,
  required SyncFiles remote,
  required bool Function(String) localCoverExists,
}) sync* {
  final wanted = {...current.covers, ...current.books};
  if (wanted.isEmpty) return;
  final remoteBooks = remote.books.toSet();
  final remoteCovers = remote.covers.toSet();
  final localBooks = local.books.toSet();
  final localCovers = local.covers.toSet();

  for (final path in current.covers) {
    if (!remoteCovers.contains(path) && localCovers.contains(path)) {
      yield (operation: FileSyncOperation.upload, path: path);
    }
    // A previous step may already have downloaded a shared cover.
    if (remoteCovers.contains(path) && !localCoverExists(path)) {
      yield (operation: FileSyncOperation.download, path: path);
    }
  }
  for (final path in current.books) {
    if (!remoteBooks.contains(path) && localBooks.contains(path)) {
      yield (operation: FileSyncOperation.upload, path: path);
    }
  }
  for (final path in remote.books.followedBy(remote.covers)) {
    if (!wanted.contains(path)) {
      yield (operation: FileSyncOperation.removeRemote, path: path);
    }
  }
  for (final path in local.books.followedBy(local.covers)) {
    if (!wanted.contains(path)) {
      yield (operation: FileSyncOperation.removeLocal, path: path);
    }
  }
}
