import 'dart:async';
import 'dart:io';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/system_tts.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // The app does not use the native speech channel on Linux.
  if (Platform.isLinux) return;
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_tts');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final spoken = <String>[];
  late SystemTts tts;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    spoken.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getVoices') return [];
      if (call.method == 'speak') spoken.add(call.arguments as String);
      return 1;
    });
    tts = SystemTts();
  });
  tearDown(() async {
    await tts.stop();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('waits for the new chapter, speaks its first line once and stops',
      () async {
    var steps = 0;
    await tts.init(() async => 'end', () async {
      await Future<void>.delayed(Duration.zero);
      return ++steps == 1 ? 'begin' : '';
    }, () async => '');
    await tts.speak();
    expect(spoken, ['end', 'begin']);
    expect(steps, 2);
    expect(tts.ttsStateNotifier.value, TtsStateEnum.stopped);
  });

  test('late chapter result cannot restart stopped playback', () async {
    final moving = Completer<void>();
    final next = Completer<String>();
    await tts.init(() async => 'end', () {
      moving.complete();
      return next.future;
    }, () async => '');
    final playback = tts.speak();
    await moving.future.timeout(const Duration(seconds: 2));
    await tts.stop();
    next.complete('stale');
    await playback;
    expect(spoken, ['end']);
    expect(tts.currentVoiceText, isNull);
  });

  test('stopping while an explicit skip is pending keeps playback stopped',
      () async {
    final moving = Completer<void>();
    final next = Completer<String>();
    await tts.init(() async => 'old', () {
      moving.complete();
      return next.future;
    }, () async => '');
    final skip = tts.next();
    await moving.future.timeout(const Duration(seconds: 2));
    await tts.stop();
    next.complete('outdated');
    await skip;
    await Future<void>.delayed(Duration.zero);
    expect(spoken, isEmpty);
    expect(tts.currentVoiceText, isNull);
    expect(tts.ttsStateNotifier.value, TtsStateEnum.stopped);
  });

  test('a failed skip releases the controls for another attempt', () async {
    var attempts = 0;
    await tts.init(() async => '', () async {
      if (++attempts == 1) throw StateError('section load failed');
      return '';
    }, () async => '');
    await expectLater(tts.next(), throwsStateError);
    await tts.next();
    expect(attempts, 2);
    expect(spoken, isEmpty);
  });
}
