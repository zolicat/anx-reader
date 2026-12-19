import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/service/tts/qwen_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late QwenSession session;
  late HttpServer server;
  late String mode;
  late List<Map> messages;
  late Completer<void> submitted;
  late int opened;
  final peers = <WebSocket>[];

  Future<WebSocket> connect(Uri uri, String key) async {
    opened++;
    return WebSocket.connect('ws://127.0.0.1:${server.port}/test');
  }

  setUp(() async {
    opened = 0;
    mode = 'success';
    messages = [];
    submitted = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      peers.add(socket);
      socket.listen((frame) {
        final event = jsonDecode(frame as String) as Map;
        messages.add(event);
        final id = event['header']['task_id'];
        void reply(String type) => socket.add(jsonEncode({
              'header': {
                'task_id': mode == 'wrong-id' ? 'wrong' : id,
                'event': type,
                'error_code': 'InvalidParameter',
                'error_message': 'private text'
              },
            }));
        switch (event['header']['action']) {
          case 'run-task':
            reply('task-started');
          case 'continue-task':
            if (!submitted.isCompleted) submitted.complete();
          case 'finish-task':
            if (mode == 'hang') return;
            if (mode == 'error') {
              reply('task-failed');
              return;
            }
            if (mode != 'empty') {
              socket.add([1, 2, 3]);
              reply('result-generated');
              socket.add([4, 5]);
            }
            if (mode == 'disconnect') {
              socket.close();
              return;
            }
            reply('task-finished');
        }
      });
    });
    session =
        QwenSession(connect: connect, timeout: const Duration(seconds: 2));
  });
  tearDown(() async {
    session.close();
    for (final socket in peers) {
      await socket.close();
    }
    peers.clear();
    await server.close(force: true);
  });
  Future<List<int>> speak(String text, {String region = 'cn-beijing'}) =>
      session.synthesize(
          workspace: 'ws-example',
          region: region,
          key: 'fixture',
          text: text,
          voice: 'longanhuan_v3.1',
          rate: 0.1,
          pitch: 3,
          instruction: '自然');
  for (final model in BailianModel.values) {
    test('uses the selected model and compatible options: ${model.id}',
        () async {
      final voice = model.isQwen ? 'longanhuan_v3.1' : 'longanyang';
      await session.synthesize(
          workspace: 'ws-example',
          region: 'cn-beijing',
          key: 'fixture',
          text: '测试',
          voice: voice,
          model: model,
          rate: 1,
          pitch: 1,
          instruction: '自然');
      final payload = messages.first['payload'];
      expect(payload['model'], model.id);
      expect(payload['parameters']['voice'], voice);
      expect(payload['parameters']['instruction'], model.isQwen ? '自然' : null);
    });
  }

  test('only sends to the selected Bailian workspace host', () {
    expect(QwenSession.endpoint('ws-test', 'cn-beijing').toString(),
        'wss://ws-test.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference');
    for (final invalid in ['', 'a/b', 'a.b', 'a@b', 'a?b', 'a:1234']) {
      expect(() => QwenSession.endpoint(invalid, 'cn-beijing'),
          throwsA(isA<QwenFailure>()));
    }
    expect(() => QwenSession.endpoint('ws-test', 'other'),
        throwsA(isA<QwenFailure>()));
  });

  test('ordered binary audio, isolated task IDs, one reusable connection',
      () async {
    expect(await speak('第一句。'), [1, 2, 3, 4, 5]);
    expect(await speak('Second.'), [1, 2, 3, 4, 5]);
    expect(opened, 1);
    final commands = messages.map((e) => e['header']['action']);
    expect(commands, [
      ...['run-task', 'continue-task', 'finish-task'],
      ...['run-task', 'continue-task', 'finish-task']
    ]);
    final ids = messages.map((e) => e['header']['task_id']).toList();
    expect(ids.take(3).toSet(), hasLength(1));
    expect(ids[0], isNot(ids[3]));
    expect(messages[0]['payload']['model'], 'qwen-audio-3.1-tts-plus');
    final params = messages[0]['payload']['parameters'];
    expect(params['voice'], 'longanhuan_v3.1');
    expect(params['instruction'], '自然');
    expect(params['rate'], 0.5);
    expect(params['pitch'], 2.0);
    expect(messages[1]['payload']['input']['text'], '第一句。');
    expect(jsonEncode(messages), isNot(contains('fixture')));
    await speak('换地域', region: 'ap-southeast-1');
    expect(opened, 2);
  });

  for (final failure in ['disconnect', 'wrong-id', 'empty', 'error']) {
    test('reject $failure without partial playback or automatic retry',
        () async {
      mode = failure;
      await expectLater(
          speak('正文'),
          throwsA(isA<QwenFailure>().having(
              (e) => e.message, 'redacted', isNot(contains('private text')))));
      expect(opened, 1);
      mode = 'success';
      expect(await speak('重试'), [1, 2, 3, 4, 5]);
      expect(opened, 2);
    });
  }

  test('stop cancels a pending response and permits restarting', () async {
    mode = 'hang';
    final result = speak('取消');
    await submitted.future.timeout(const Duration(seconds: 2));
    await expectLater(speak('重叠'), throwsA(isA<QwenFailure>()));
    final assertion = expectLater(result, throwsA(same(QwenSession.cancelled)));
    session.close();
    await assertion;
    mode = 'success';
    expect(await speak('重新开始'), [1, 2, 3, 4, 5]);
  });

  test('bounds, whitespace and timeout', () async {
    expect(await speak('  '), isEmpty);
    await expectLater(speak('字' * 20001), throwsA(isA<QwenFailure>()));
    expect(opened, 0);
    mode = 'hang';
    session = QwenSession(
        connect: connect, timeout: const Duration(milliseconds: 300));
    await expectLater(speak('超时'), throwsA(isA<QwenFailure>()));
    expect(opened, 1);
  });
}
