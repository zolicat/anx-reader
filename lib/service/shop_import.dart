import 'dart:io';

import 'package:flutter/foundation.dart';

import 'book_search.dart';
import 'book_sources.dart';
import 'source_accounts.dart';
import 'source_download.dart';

/// Owned by a detail route. Cancel can race with WebKit delivering a file.
class ShopTransfer extends ChangeNotifier {
  Future<void> Function()? stop;
  double? progress;
  bool cancelled = false;
  bool importing = false;

  void update(int received, int total) {
    if (cancelled || importing || total <= 0) return;
    final next = (received / total).clamp(0.0, 1.0);
    if (progress != null && next < progress! + .02 && next < 1) return;
    progress = next;
    notifyListeners();
  }

  void startImport() {
    importing = true;
    notifyListeners();
  }

  Future<void> cancel() async {
    if (cancelled || importing) return;
    cancelled = true;
    notifyListeners();
    try {
      await stop?.call();
    } catch (_) {
      // Late downloads are discarded even if native cancellation failed.
    }
  }
}

class ShopImports {
  final Future<File> Function(BookEdition, ShopTransfer) fetch;
  final Future<SourceReceipt> Function(File) save;
  final VoidCallback? onTrustError;
  final Future<bool> Function(String)? read;
  final _recent = <Uri, SourceReceipt>{};
  final _activity = <String, SourceReceipt>{};
  Iterable<SourceReceipt> get activity => _activity.values.toList().reversed;
  bool _busy = false;

  ShopImports(
      {required this.fetch, required this.save, this.read, this.onTrustError});

  Uri _key(BookEdition edition) {
    final url = edition.book.url;
    if (edition.origin == BookOrigin.personal ||
        edition.origin == BookOrigin.discovery) {
      return SourceExtensions.forHost(url.host).identity(url);
    }
    return edition.book.openEpub ?? url;
  }

  SourceReceipt? receipt(BookEdition edition) => _recent[_key(edition)];
  void clear() {
    _recent.clear();
    _activity.clear();
  }

  void forget(BookEdition edition) {
    final digest = _recent.remove(_key(edition))?.digest;
    _activity.remove(digest);
  }

  // Both the native book page and source adapters must take this same path.
  Future<SourceReceipt> importFile(File file, {BookEdition? edition}) async {
    final receipt = await save(file);
    try {
      await TrustedFileHosts.finishImport(file, receipt.outcome);
    } catch (_) {
      // A settings write failure must not turn a completed import into a retry.
      onTrustError?.call();
    }
    if (receipt.outcome != SourceOutcome.trashed) {
      if (edition != null) {
        if (_recent.length >= 100) _recent.remove(_recent.keys.first);
        _recent[_key(edition)] = receipt;
      }
      _activity.remove(receipt.digest);
      if (_activity.length >= 50) _activity.remove(_activity.keys.first);
      _activity[receipt.digest] = receipt;
    }
    return receipt;
  }

  Future<SourceOutcome?> acquire(BookEdition edition, ShopTransfer task) async {
    final key = _key(edition);
    if (_busy || _recent.containsKey(key) || task.cancelled) {
      return receipt(edition)?.outcome;
    }
    _busy = true;
    File? file;
    try {
      file = await fetch(edition, task);
      if (task.cancelled) return null;
      task.startImport();
      final saved = await importFile(file, edition: edition);
      file = null;
      return saved.outcome;
    } finally {
      task.stop = null;
      if (file != null) await SourceDownload.discard(file);
      _busy = false;
    }
  }
}
