import 'dart:async';

/// Serializes local writes independently from network transfers.
class ReadingSync {
  ReadingSync({
    required this.enabled,
    required this.persist,
    required this.upload,
    required this.pending,
    this.canRetry,
  });

  final bool Function() enabled;
  final Future<void> Function(bool) persist;
  final Future<bool> Function() upload;
  final bool Function()? canRetry;
  bool pending;
  Timer? _retry;
  int _retryIndex = 0;
  static const _delays = [15, 60, 180];
  int revision = 0;
  bool _markerFailed = false;
  Timer? _idle;
  Timer? _deadline;
  Future<void> _writes = Future.value();
  final _failed = <Future<void> Function()>[];
  Future<bool>? _active;

  void save(Future<void> Function() write) {
    _writes = _writes.then((_) async {
      // Retry in order so an older position cannot replace a newer one.
      _failed.add(write);
      await _drain();
    });
  }

  Future<void> _drain() async {
    while (_failed.isNotEmpty) {
      try {
        await _failed.first();
      } catch (_) {
        // An earlier write in this batch may already have committed.
        break;
      }
      _failed.removeAt(0);
      revision++;
      _retryIndex = 0;
      if (!enabled()) continue;
      _idle?.cancel();
      _idle = Timer(const Duration(seconds: 30), flush);
      _deadline ??= Timer(const Duration(minutes: 3), flush);
      if (!pending) {
        pending = true;
        _markerFailed = true;
      }
    }
    if (_markerFailed) {
      try {
        await persist(pending);
        _markerFailed = false;
      } catch (_) {
        // A marker retry must not repeat a committed reading-time increment.
      }
    }
  }

  Future<bool> finishWrites() async {
    _writes = _writes.then((_) => _drain());
    do {
      final writes = _writes;
      await writes;
      if (identical(writes, _writes)) return _failed.isEmpty && !_markerFailed;
    } while (true);
  }

  Future<void> acknowledge(int uploaded) {
    // A slow marker clear must finish before a newer page marks itself dirty.
    final clear = _writes.then((_) async {
      if (revision != uploaded || !pending || _failed.isNotEmpty) return;
      _markerFailed = true;
      await persist(false);
      _markerFailed = false;
      pending = false;
      stopTimers();
      _retryIndex = 0;
    });
    // Report the failure to the caller without blocking subsequent writes.
    _writes = clear.catchError((Object _) {});
    return clear;
  }

  Future<bool> flush() async {
    if (!await finishWrites()) return false;
    if (!pending || !enabled()) return true;
    final active = _active;
    if (active != null) {
      if (!await active) return false;
      return flush();
    }
    stopTimers();
    final captured = revision;
    final attempt = _active = _tryUpload(captured);
    try {
      return await attempt;
    } finally {
      _active = null;
    }
  }

  Future<bool> _tryUpload(int captured) async {
    try {
      if (!await upload()) {
        retryLater();
        return false;
      }
      await acknowledge(captured);
      return true;
    } catch (_) {
      return false;
    }
  }

  void retryLater() {
    if (!pending ||
        !enabled() ||
        _retry != null ||
        _retryIndex >= _delays.length ||
        !(canRetry?.call() ?? true)) {
      return;
    }
    _retry = Timer(Duration(seconds: _delays[_retryIndex++]), () {
      _retry = null;
      if (pending && enabled() && (canRetry?.call() ?? true)) {
        unawaited(flush());
      }
    });
  }

  void stopTimers() {
    _retry?.cancel();
    _retry = null;
    _idle?.cancel();
    _deadline?.cancel();
    _idle = _deadline = null;
  }
}
