import 'dart:async';
import 'dart:typed_data';

import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/models/tts_sentence.dart';
import 'package:anx_reader/service/tts/online_tts.dart';
import 'package:anx_reader/service/tts/tts_service_provider.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';

class _Backend extends Fake implements TtsServiceProvider {
  final submitted = <String>[];
  bool silent = true;

  @override
  Future<Uint8List> speak(
      String text, String? voice, double rate, double pitch) async {
    submitted.add(text);
    return Uint8List(silent ? 0 : 1);
  }
}

class _ReaderTts extends OnlineTts {
  _ReaderTts(this.lines) : super.forTesting();

  final List<String> lines;
  int cursor = 0;
  int queries = 0;
  int playerAttempts = 0;

  @override
  final _Backend backend = _Backend();

  @override
  double get rate => 1;

  @override
  double get pitch => 1;

  @override
  AudioPlayer createPlayer() {
    playerAttempts++;
    throw StateError('Audio device unavailable');
  }

  @override
  Future<List<TtsSentence>> collectSentences({
    required int count,
    required bool includeCurrent,
    required int offset,
  }) async {
    queries++;
    return lines
        .skip(cursor + (includeCurrent ? 0 : offset))
        .take(count)
        .map((text) => TtsSentence(text: text))
        .toList();
  }

  Future<void> open() => init(
        () async => lines.isEmpty ? '' : lines.first,
        () async => ++cursor < lines.length ? lines[cursor] : '',
        () async => '',
      );
}

void main() {
  const timeout = Duration(seconds: 4);

  test('chapter-scoped lookahead refills after an asynchronous section change',
      () async {
    final tts = _ReaderTts(['末句']);
    var section = 0;
    await tts.init(() async => '末句', () async {
      if (++tts.cursor < tts.lines.length) return tts.lines[tts.cursor];
      if (++section > 1) return '';
      await Future<void>.delayed(const Duration(milliseconds: 130));
      tts.lines
        ..clear()
        ..addAll(['首句', '第二句']);
      tts.cursor = 0;
      return tts.lines.first;
    }, () async => '');
    await tts.speak().timeout(timeout);
    expect(tts.backend.submitted, ['末句', '首句', '第二句']);
    expect(tts.ttsStateNotifier.value, TtsStateEnum.stopped);
  });

  test('repeated sentences without CFIs retain their order across refills',
      () async {
    final lines = ['甲', '甲', ...List.generate(10, (i) => '第$i句')];
    final tts = _ReaderTts(lines);
    await tts.open();
    await tts.speak().timeout(timeout);
    expect(tts.backend.submitted, lines);
    expect(tts.cursor, lines.length);
    expect(tts.ttsStateNotifier.value, TtsStateEnum.stopped);
    expect(tts.playerAttempts, 0);
  });

  test('empty pages and missing sentence details stop without polling',
      () async {
    final tts = _ReaderTts([]);
    await tts.open();
    await tts.speak().timeout(timeout);
    expect(tts.queries, 0);
    await tts.speak(content: '已定位').timeout(timeout);
    expect(tts.queries, 1);
    expect(tts.backend.submitted, isEmpty);
    expect(tts.ttsStateNotifier.value, TtsStateEnum.stopped);
  });

  test('player initialization failure releases the loop and allows retry',
      () async {
    final tts = _ReaderTts(['正文']);
    await tts.open();
    tts.backend.silent = false;
    await tts.speak().timeout(timeout);
    expect(tts.playerAttempts, 1);
    expect(tts.ttsStateNotifier.value, TtsStateEnum.stopped);
    await tts.stop().timeout(timeout);
    tts.backend.silent = true;
    await tts.speak().timeout(timeout);
    expect(tts.cursor, 1);
    expect(tts.backend.submitted, ['正文', '正文']);
  });

  test('a stale reader callback cannot stop a newer playback request',
      () async {
    final tts = _ReaderTts(['新段落']);
    final first = Completer<String>();
    await tts.init(() => first.future, () async => '', () async => '');
    final pending = tts.speak();
    await tts.stop();
    await tts.open();
    final current = tts.speak();
    first.complete('');
    await pending;
    expect(tts.ttsStateNotifier.value, TtsStateEnum.playing);
    await current.timeout(timeout);
    expect(tts.backend.submitted, ['新段落']);
  });
}
