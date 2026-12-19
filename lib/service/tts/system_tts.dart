import 'dart:async';
import 'package:anx_reader/utils/platform_utils.dart';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

class SystemTts extends BaseTts {
  static final SystemTts _instance = SystemTts._internal();

  factory SystemTts() {
    return _instance;
  }

  SystemTts._internal();

  final FlutterTts flutterTts = FlutterTts();

  String? _currentVoiceText;
  int _generation = 0;

  bool restarting = false;

  late Function getHereFunction;
  late Function getNextTextFunction;
  late Function getPrevTextFunction;

  @override
  final ValueNotifier<TtsStateEnum> ttsStateNotifier =
      ValueNotifier<TtsStateEnum>(TtsStateEnum.stopped);

  @override
  void updateTtsState(TtsStateEnum newState) {
    ttsStateNotifier.value = newState;
  }

  bool get isIOS => AnxPlatform.isIOS;
  bool get isAndroid => AnxPlatform.isAndroid;
  bool get isWindows => AnxPlatform.isWindows;
  bool get isLinux => AnxPlatform.isLinux;
  bool get isWeb => kIsWeb;

  @override
  double get volume => Prefs().ttsVolume;

  @override
  set volume(double volume) {
    Prefs().ttsVolume = volume;
    restart();
  }

  @override
  double get pitch => Prefs().ttsPitch;

  @override
  set pitch(double pitch) {
    Prefs().ttsPitch = pitch;
    restart();
  }

  @override
  double get rate => Prefs().ttsRate;

  @override
  set rate(double rate) {
    Prefs().ttsRate = rate;
    restart();
  }

  @override
  bool get isPlaying => ttsStateNotifier.value == TtsStateEnum.playing;

  @override
  String? get currentVoiceText => _currentVoiceText;

  @override
  Future<void> init(Function getCurrentText, Function getNextText,
      Function getPrevText) async {
    getHereFunction = getCurrentText;
    getNextTextFunction = getNextText;
    getPrevTextFunction = getPrevText;

    if (isLinux) {
      return;
    }

    await setAwaitOptions();

    if (isAndroid) {
      await getDefaultEngine();
      await getDefaultVoice();
    }

  }

  Future<void> setAwaitOptions() async {
    if (isLinux) {
      return;
    }
    await flutterTts.awaitSpeakCompletion(true);
    if (isAndroid) {
      await flutterTts.awaitSynthCompletion(true);
      // Android only awaits the utterance in QUEUE_FLUSH mode.
      await flutterTts.setQueueMode(0);
    }
  }

  Future<void> getDefaultEngine() async {
    var engine = await flutterTts.getDefaultEngine;
    if (engine != null) {}
  }

  Future<void> getDefaultVoice() async {
    var voice = await flutterTts.getDefaultVoice;
    if (voice != null) {}
  }

  /// Apply the voice by shortName
  Future<void> _applyVoice(String? voiceShortName) async {
    if (voiceShortName == null || voiceShortName.isEmpty) {
      return;
    }

    try {
      // Get all voices to find the matching one
      final voices = await flutterTts.getVoices;
      if (voices is List) {
        for (var voice in voices) {
          final map = Map<String, dynamic>.from(voice);
          if (map['name'] == voiceShortName) {
            // flutter_tts setVoice expects a Map with 'name' and 'locale'
            await flutterTts.setVoice({
              'name': map['name'],
              'locale': map['locale'],
            });
            return;
          }
        }
      }
    } catch (e) {
      // Fallback: try to set voice directly (some platforms support this)
      // Ignore errors if voice not found
    }
  }

  /// For testing a specific voice in settings (matching OnlineTts API)
  Future<void> speakWithVoice(String content, String voiceShortName) async {
    if (isLinux) {
      return;
    }
    await stop();
    await flutterTts.setVolume(volume);
    await flutterTts.setSpeechRate(rate);
    await flutterTts.setPitch(pitch);
    await _applyVoice(voiceShortName);
    await flutterTts.speak(content);
  }

  @override
  Future<void> speak({String? content}) async {
    if (isLinux) {
      return;
    }
    final run = ++_generation;
    updateTtsState(TtsStateEnum.playing);
    try {
      await setAwaitOptions();
      String? text = content ?? _currentVoiceText ?? await getHereFunction();
      if (run != _generation || text == null || text.isEmpty) return;
      await flutterTts.setVolume(volume);
      await flutterTts.setSpeechRate(rate);
      await flutterTts.setPitch(pitch);
      await _applyVoice(SystemTtsProvider().getSelectedVoice());

      while (run == _generation && isPlaying && text != null && text.isNotEmpty) {
        _currentVoiceText = text;
        final result = await flutterTts.speak(text);
        if (run != _generation || !isPlaying || result == 0) return;
        text = await getNextTextFunction();
      }
    } finally {
      if (run == _generation) {
        _currentVoiceText = null;
        updateTtsState(TtsStateEnum.stopped);
      }
    }
  }

  @override
  Future<dynamic> stop() async {
    ++_generation;
    _currentVoiceText = null;
    updateTtsState(TtsStateEnum.stopped);
    if (isLinux) {
      _currentVoiceText = null;
      return null;
    }
    final result = await _ignoreMissingPlugin(() => flutterTts.stop());
    return result;
  }

  @override
  Future<void> pause() async {
    ++_generation;
    updateTtsState(TtsStateEnum.paused);
    if (isLinux) return;
    await _ignoreMissingPlugin(() => flutterTts.stop());
  }

  @override
  Future<void> resume() => speak(content: _currentVoiceText);

  Future<void> _move([Function? select]) async {
    if (restarting) return;
    restarting = true;
    try {
      final stopping = stop();
      final run = _generation;
      await stopping;
      if (run != _generation) return;
      final String? text = select == null ? null : await select();
      if (run != _generation || (select != null && (text == null || text.isEmpty))) {
        return;
      }
      unawaited(speak(content: text));
    } finally {
      restarting = false;
    }
  }

  @override
  Future<void> prev() => _move(getPrevTextFunction);

  @override
  Future<void> next() => _move(getNextTextFunction);

  @override
  Future<void> restart() => _move();

  @override
  Future<List<TtsVoice>> getVoices() async {
    if (isLinux) {
      return [];
    }
    try {
      dynamic voices = await flutterTts.getVoices;
      if (voices is List) {
        return voices.map((e) {
          final map = Map<String, dynamic>.from(e);
          return TtsVoice(
              shortName: map['name'] ?? '',
              name: map['name'] ?? '',
              locale: map['locale']?.replaceAll('_', '-') ?? '',
              gender: map['gender']?.toString().toLowerCase() ?? '',
              rawData: map);
        }).toList();
      }
      return [];
    } catch (e) {
      return [];
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
  }

  Future<T?> _ignoreMissingPlugin<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on MissingPluginException {
      return null;
    }
  }
}
