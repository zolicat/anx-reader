import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/reading_page.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/qwen_session.dart';
import 'package:anx_reader/service/tts/qwen_tts_backend.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:anx_reader/service/tts/tts_service_provider.dart';
import 'package:anx_reader/service/tts/models/tts_segment.dart';
import 'package:anx_reader/service/tts/models/tts_sentence.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

class OnlineTts extends BaseTts {
  static final OnlineTts _instance = OnlineTts._internal();

  factory OnlineTts() {
    return _instance;
  }

  OnlineTts._internal();

  @visibleForTesting
  OnlineTts.forTesting();

  // ============ Configuration ============
  bool get _qwen => backend is QwenTtsProvider;
  int get _bufferCapacity => _qwen ? 2 : 10;
  int get _batchSize => _qwen ? 1 : 5;
  QwenFailure? _failure;
  bool get _paused => ttsStateNotifier.value == TtsStateEnum.paused;
  static const int _fetchTimeoutSeconds = 10;
  static const int _maxRetries = 2;

  // ============ Audio Player ============
  AudioPlayer? _player;
  StreamSubscription<void>? _playerCompleteSubscription;

  // ============ Ordered Buffer ============
  // Segments are added in order; audio is fetched in background
  final List<TtsSegment> _buffer = [];
  TtsSegment? _currentSegment;
  String? _currentVoiceText;
  int _cursorRevision = 0;
  bool _advancing = false;
  int _audioFetchVersion = 0; // Version counter for audio fetches
  // ============ Prefetcher State ============
  bool _isPrefetcherRunning = false;
  Completer<void>? _prefetcherCompleter;

  // ============ Player State ============
  bool _isPlayerRunning = false;
  Completer<void>? _playerCompleter;
  Completer<void>? _playbackCompleter;

  // ============ Lifecycle ============
  late Function getHereFunction;
  late Function getNextTextFunction;
  late Function getPrevTextFunction;
  bool isInit = false;
  bool _shouldStop = false;
  Future<void>? _stopping;
  int _playRequest = 0;

  // ============ Backend ============
  TtsServiceProvider? _currentBackend;

  TtsServiceProvider get backend {
    TtsService service = getTtsService(Prefs().ttsService);
    if (_currentBackend?.service != service) {
      _currentBackend = service.provider;
    }
    return _currentBackend!;
  }

  // ============ TtsStateNotifier ============
  @override
  final ValueNotifier<TtsStateEnum> ttsStateNotifier =
      ValueNotifier<TtsStateEnum>(TtsStateEnum.stopped);

  @override
  void updateTtsState(TtsStateEnum newState) {
    ttsStateNotifier.value = newState;
  }

  // ============ Properties ============
  @override
  double get volume => Prefs().ttsVolume;

  @override
  set volume(double volume) {
    Prefs().ttsVolume = volume;
    _player?.setVolume(volume);
  }

  @override
  double get pitch => Prefs().ttsPitch;

  @override
  set pitch(double pitch) {
    Prefs().ttsPitch = pitch;
    // Clear pending audio so it will be re-fetched with new pitch
    _clearPendingAudio();
  }

  @override
  set rate(double rate) {
    Prefs().ttsRate = rate;
    // Clear pending audio so it will be re-fetched with new rate
    _clearPendingAudio();
  }

  @override
  double get rate => Prefs().ttsRate;

  @override
  bool get isPlaying => ttsStateNotifier.value == TtsStateEnum.playing;

  @override
  String? get currentVoiceText => _currentVoiceText;

  @override
  Future<List<TtsVoice>> getVoices() async {
    return await backend.getVoices();
  }

  // ============ Initialization ============
  @override
  Future<void> init(Function getCurrentText, Function getNextText,
      Function getPrevText) async {
    getHereFunction = getCurrentText;
    getNextTextFunction = getNextText;
    getPrevTextFunction = getPrevText;
    isInit = true;
  }

  // ============ Audio Player Management ============
  @protected
  AudioPlayer createPlayer() => AudioPlayer();

  Future<AudioPlayer> _ensurePlayer() async {
    if (_player != null) return _player!;

    _player = createPlayer();
    await _player!.setReleaseMode(ReleaseMode.stop);
    await _player!.setPlayerMode(PlayerMode.mediaPlayer);
    await _player!.setVolume(volume);

    _playerCompleteSubscription = _player!.onPlayerComplete.listen((_) {
      _finishPlayback();
    });

    return _player!;
  }

  void _finishPlayback() {
    final playback = _playbackCompleter;
    if (playback != null && !playback.isCompleted) playback.complete();
  }

  Future<void> _disposePlayer() async {
    final player = _player;
    final subscription = _playerCompleteSubscription;
    _playerCompleteSubscription = null;
    _player = null;
    try {
      await subscription?.cancel();
    } finally {
      await player?.dispose();
    }
  }

  // ============ Buffer Management ============
  void _resetBuffer() {
    _failure = null;
    _buffer.clear();
    _currentSegment = null;
    _currentVoiceText = null;
  }

  /// Clear audio for all pending segments (not currently playing)
  /// so they will be re-fetched with new settings
  void _clearPendingAudio() {
    if (_currentBackend is QwenTtsProvider) {
      QwenTtsProvider.instance.cancel();
      _failure = null;
    }
    _audioFetchVersion++; // Increment version to invalidate in-flight fetches
    for (final segment in _buffer) {
      // Clear audio so it will be re-fetched
      segment.audio = null;
      segment.isSilent = false;
      segment.fetchVersion = _audioFetchVersion; // Mark with current version
    }
    AnxLog.info(
        'Cleared pending audio buffer - will re-fetch with new settings (version: $_audioFetchVersion)');
  }

  // ============ Producer: Prefetcher Loop ============
  Future<void> _startPrefetcher() async {
    if (_isPrefetcherRunning) return;
    _isPrefetcherRunning = true;
    _prefetcherCompleter = Completer<void>();
    int? exhaustedCursor;

    try {
      while (!_shouldStop) {
        if (_qwen && (_paused || _failure != null)) {
          await Future.delayed(const Duration(milliseconds: 80));
          continue;
        }
        // Check for segments that need audio re-fetch (after settings change)
        final segmentsNeedingAudio =
            _buffer.where((s) => !s.isReady && !s.isSilent).toList();

        if (segmentsNeedingAudio.isNotEmpty) {
          // Re-fetch audio for segments that were cleared
          for (var i = 0; i < segmentsNeedingAudio.length; i += _batchSize) {
            if (_shouldStop) break;
            final batch =
                segmentsNeedingAudio.skip(i).take(_batchSize).toList();
            final futures =
                batch.map((segment) => _fetchAudioForSegment(segment));
            await Future.wait(futures);
          }
        }

        final neededCount = _bufferCapacity - _buffer.length;

        if (neededCount <= 0 ||
            _advancing ||
            exhaustedCursor == _cursorRevision) {
          await Future.delayed(const Duration(milliseconds: 50));
          continue;
        }

        // The reader's cursor stays on the playing sentence. When playback
        // hasn't started yet, the first queued sentence occupies that slot.
        final cursor = _cursorRevision;
        final offset = _buffer.length + (_currentSegment == null ? 0 : 1);
        final sentences = await collectSentences(
          count: neededCount,
          includeCurrent: offset == 0,
          offset: offset == 0 ? 1 : offset,
        );
        if (_shouldStop || _advancing || cursor != _cursorRevision) continue;

        if (sentences.length < neededCount) exhaustedCursor = cursor;
        if (sentences.isEmpty) {
          if (_buffer.isEmpty && _currentSegment == null) break;
          continue;
        }

        // Identical text may occur at distinct positions even without CFIs.
        final newSegments =
            sentences.map((s) => TtsSegment(sentence: s)).toList();
        _buffer.addAll(newSegments);

        // Now fetch audio in batches to limit concurrency
        for (var i = 0; i < newSegments.length; i += _batchSize) {
          if (_shouldStop) break;
          final batch = newSegments.skip(i).take(_batchSize).toList();
          final futures =
              batch.map((segment) => _fetchAudioForSegment(segment));
          await Future.wait(futures);
        }
      }
    } catch (e) {
      AnxLog.severe('Prefetcher error: ${e.runtimeType}');
    } finally {
      _isPrefetcherRunning = false;
      _prefetcherCompleter?.complete();
      _prefetcherCompleter = null;
    }
  }

  @protected
  Future<List<TtsSentence>> collectSentences({
    required int count,
    required bool includeCurrent,
    required int offset,
  }) async {
    final state = epubPlayerKey.currentState;
    if (state == null) return [];
    return state.ttsCollectDetails(
      count: count,
      includeCurrent: includeCurrent,
      offset: offset,
    );
  }

  Future<void> _fetchAudioForSegment(TtsSegment segment) async {
    if (_shouldStop) return;
    if (segment.isReady) return;

    // Capture the version at the start of fetching
    final targetVersion = segment.fetchVersion;

    // Paid requests are serialized. A failed sentence must not be skipped
    // or submitted a second time automatically after an ambiguous timeout.
    if (_qwen) {
      if (_paused || _failure != null) return;
      try {
        final bytes =
            await backend.speak(segment.sentence.text, null, rate, pitch);
        if (_shouldStop || segment.fetchVersion != targetVersion) return;
        segment.audio = bytes;
        segment.isSilent = bytes.isEmpty;
      } catch (error) {
        if (!_shouldStop && segment.fetchVersion == targetVersion) {
          _failure =
              error is QwenFailure ? error : const QwenFailure('千问语音合成失败');
        }
      }
      return;
    }

    for (var attempt = 0; attempt <= _maxRetries; attempt++) {
      if (_shouldStop) return;
      if (segment.isReady) return;

      try {
        final bytes = await backend
            .speak(
              segment.sentence.text,
              null,
              rate,
              pitch,
            )
            .timeout(Duration(seconds: _fetchTimeoutSeconds));

        // Check if version is still valid (settings haven't changed during fetch)
        if (segment.fetchVersion != targetVersion) {
          AnxLog.info(
              'Audio fetch completed but version changed - discarding (segment version: ${segment.fetchVersion}, target: $targetVersion)');
          return;
        }

        if (bytes.isEmpty) {
          segment.isSilent = true;
        } else {
          segment.audio = bytes;
        }
        return; // Success, exit retry loop
      } on TimeoutException {
        AnxLog.severe(
            'Fetch timeout (attempt ${attempt + 1}/${_maxRetries + 1})');
        if (attempt == _maxRetries) {
          // Check version before marking as silent
          if (segment.fetchVersion == targetVersion) {
            segment.isSilent = true;
          }
        }
      } catch (e) {
        AnxLog.severe('Fetch error (attempt ${attempt + 1}): ${e.runtimeType}');
        if (attempt == _maxRetries) {
          // Check version before marking as silent
          if (segment.fetchVersion == targetVersion) {
            segment.isSilent = true;
          }
        }
      }
    }
  }

  // ============ Consumer: Player Loop ============
  Future<bool> _advance() async {
    if (_shouldStop) return false;
    _advancing = true;
    try {
      final String next = await getNextTextFunction();
      return next.isNotEmpty;
    } finally {
      _cursorRevision++;
      _currentSegment = null;
      _advancing = false;
    }
  }

  Future<void> _startPlayer() async {
    if (_isPlayerRunning) return;
    _isPlayerRunning = true;
    _playerCompleter = Completer<void>();

    try {
      while (!_shouldStop) {
        // Wait for buffer to have a segment
        while (_buffer.isEmpty && _isPrefetcherRunning && !_shouldStop) {
          await Future.delayed(const Duration(milliseconds: 50));
        }
        if (_shouldStop || _buffer.isEmpty) break;

        // Get the FIRST segment (preserving order)
        final segment = _buffer.first;

        // Wait for this segment's audio to be ready
        while ((!segment.isReady || _paused) && !_shouldStop) {
          if (!segment.isReady && _failure != null) throw _failure!;
          if (!segment.isReady && !_isPrefetcherRunning) return;
          await Future.delayed(const Duration(milliseconds: 30));
        }
        if (_shouldStop) break;

        // Now remove it from buffer
        _buffer.removeAt(0);
        _currentSegment = segment;
        _currentVoiceText = segment.sentence.text;

        // Highlight current sentence
        await _highlightSegment(segment);

        while (_paused && !_shouldStop) {
          await Future.delayed(const Duration(milliseconds: 50));
        }
        if (_shouldStop) break;

        // Handle silent segment
        if (segment.isSilent) {
          await Future.delayed(const Duration(milliseconds: 100));
          if (!await _advance()) break;
          continue;
        }

        // Play audio
        final audioPlayer = await _ensurePlayer();
        if (_shouldStop) break;
        _playbackCompleter = Completer<void>();
        final source = BytesSource(segment.audio!, mimeType: 'audio/mp3');

        try {
          await audioPlayer.play(source);
          if (_paused) await audioPlayer.pause();
          await _playbackCompleter!.future;
        } catch (e) {
          if (_qwen) throw const QwenFailure('音频播放失败，请重试');
          AnxLog.severe('Playback error: ${e.runtimeType}');
        }

        _playbackCompleter = null;
        if (!await _advance()) break;
      }
    } on QwenFailure catch (error) {
      QwenTtsProvider.instance.cancel();
      if (!_shouldStop) AnxToast.show(error.message);
    } catch (e) {
      AnxLog.severe('Player loop error: ${e.runtimeType}');
    } finally {
      _shouldStop = true;
      _playbackCompleter = null;
      try {
        await _prefetcherCompleter?.future;
        await _disposePlayer();
      } finally {
        _resetBuffer();
        _isPlayerRunning = false;
        _playerCompleter?.complete();
        _playerCompleter = null;
        updateTtsState(TtsStateEnum.stopped);
      }
    }
  }

  Future<void> _highlightSegment(TtsSegment segment) async {
    final cfi = segment.sentence.cfi;
    if (cfi == null || cfi.isEmpty) return;
    try {
      await epubPlayerKey.currentState?.ttsHighlightByCfi(cfi);
    } catch (_) {}
  }

  // ============ Public API ============
  @override
  Future<void> speak({String? content}) async {
    final request = ++_playRequest;
    if (_stopping != null) await _stopping;
    if (request != _playRequest || _isPlayerRunning) return;
    _shouldStop = false;
    updateTtsState(TtsStateEnum.playing);

    // A skip has already positioned the reader. Re-anchoring here would
    // jump back to the top of the page or to the original selection.
    if (content == null) {
      try {
        final String? text = await getHereFunction();
        if (request != _playRequest) return;
        if (text == null || text.isEmpty) {
          updateTtsState(TtsStateEnum.stopped);
          return;
        }
      } catch (_) {
        if (request != _playRequest) return;
        updateTtsState(TtsStateEnum.stopped);
        return;
      }
    }
    if (_shouldStop) return;

    // Start both loops
    unawaited(_startPrefetcher());
    await _startPlayer();
  }

  @override
  Future<void> stop() {
    _playRequest++;
    return _stopping ??= _stop().whenComplete(() => _stopping = null);
  }

  Future<void> _stop() async {
    _shouldStop = true;
    updateTtsState(TtsStateEnum.stopped);

    if (_currentBackend is QwenTtsProvider) QwenTtsProvider.instance.cancel();
    // Complete any pending playback
    try {
      await _player?.stop();
    } finally {
      _finishPlayback();
      await _playerCompleter?.future;
      // A settings preview has no player loop to release its resources.
      await _disposePlayer();
      _resetBuffer();
    }
  }

  @override
  Future<void> pause() async {
    updateTtsState(TtsStateEnum.paused);
    await _player?.pause();
  }

  @override
  Future<void> resume() async {
    if (_playbackCompleter != null) await _player?.resume();
    updateTtsState(TtsStateEnum.playing);
  }

  @override
  Future<void> prev() async {
    await stop();
    final String text = await getPrevTextFunction();
    if (text.isNotEmpty) await speak(content: text);
  }

  @override
  Future<void> next() async {
    await stop();
    final String text = await getNextTextFunction();
    if (text.isNotEmpty) await speak(content: text);
  }

  @override
  Future<void> restart() async {
    await stop();
    await speak();
  }

  /// For testing a specific voice in settings
  Future<void> speakWithVoice(String content, String voice) async {
    await stop();
    final audioPlayer = await _ensurePlayer();

    final bytes = await backend.speak(content, voice, rate, pitch);
    if (bytes.isNotEmpty) {
      final source = BytesSource(bytes, mimeType: 'audio/mp3');
      await audioPlayer.play(source);
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    isInit = false;
  }
}
