import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

class QwenFailure implements Exception {
  const QwenFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

enum BailianModel {
  plus('qwen-audio-3.1-tts-plus', 'Qwen Audio 3.1 TTS Plus'),
  flash('qwen-audio-3.1-tts-flash', 'Qwen Audio 3.1 TTS Flash'),
  cosyPlus('cosyvoice-v3-plus', 'CosyVoice v3 Plus'),
  cosyFlash('cosyvoice-v3-flash', 'CosyVoice v3 Flash');

  const BailianModel(this.id, this.label);
  final String id;
  final String label;
  bool get isQwen => this == plus || this == flash;
  static BailianModel fromId(Object? id) =>
      values.firstWhere((m) => m.id == id, orElse: () => plus);
}

typedef QwenConnect = Future<WebSocket> Function(Uri uri, String key);

/// A single consumer reuses a connection for successive sentence tasks.
/// Binary audio frames have no task ID, so tasks must never overlap.
class QwenSession {
  QwenSession(
      {QwenConnect? connect, this.timeout = const Duration(seconds: 20)})
      : _connect = connect ?? _open;

  static const regions = ['cn-beijing', 'ap-southeast-1'];
  static const cancelled = QwenFailure('朗读已停止');
  final QwenConnect _connect;
  final Duration timeout;
  WebSocket? _socket;
  StreamIterator<dynamic>? _events;
  Timer? _idle;
  int _version = 0;
  bool _busy = false;
  String? _activeTask;

  static Uri endpoint(String workspace, String region) {
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$').hasMatch(workspace) ||
        workspace.endsWith('-') ||
        !regions.contains(region)) {
      throw const QwenFailure('请检查百炼业务空间 ID 和地域');
    }
    return Uri(
        scheme: 'wss',
        host: '$workspace.$region.maas.aliyuncs.com',
        path: '/api-ws/v1/inference');
  }

  static Future<WebSocket> _open(Uri uri, String key) =>
      WebSocket.connect(uri.toString(),
          headers: {'Authorization': 'Bearer $key'});

  void close() {
    _version++;
    _idle?.cancel();
    final socket = _socket;
    final task = _activeTask;
    _activeTask = null;
    _socket = null;
    _key = null;
    _uri = null;
    final events = _events;
    _events = null;
    if (socket != null && socket.readyState == WebSocket.open && task != null) {
      _send(socket, task, 'finish-task', {
        'input': {'directive': 'cancel'}
      });
    }
    unawaited(events?.cancel());
    unawaited(socket?.close());
  }

  void _send(WebSocket socket, String task, String action,
      Map<String, dynamic> payload) {
    socket.add(jsonEncode({
      'header': {'action': action, 'streaming': 'duplex', 'task_id': task},
      'payload': payload,
    }));
  }

  Future<Uint8List> synthesize({
    required String workspace,
    required String region,
    required String key,
    required String text,
    required String voice,
    required double rate,
    required double pitch,
    BailianModel model = BailianModel.plus,
    String instruction = '',
  }) async {
    final uri = endpoint(workspace, region);
    if (key.isEmpty || key.contains(RegExp(r'\s'))) {
      throw const QwenFailure('请填写百炼 API Key');
    }
    if (text.trim().isEmpty) return Uint8List(0);
    if (text.length > 20000) throw const QwenFailure('朗读段落过长，请缩短文本');
    if (_busy) throw const QwenFailure('上一段语音正在合成');
    _busy = true;
    _idle?.cancel();
    if (_socket != null &&
        (_socket!.readyState != WebSocket.open || _uri != uri || _key != key)) {
      close();
    }
    final version = _version;
    final task = const Uuid().v4();
    try {
      if (_socket == null) {
        final socket = await _connect(uri, key).then((s) {
          if (version != _version) {
            unawaited(s.close());
            throw cancelled;
          }
          return s;
        }).timeout(timeout);
        _socket = socket;
        _uri = uri;
        _key = key;
        _events = StreamIterator(socket);
      }
      final socket = _socket!;
      final events = _events!;
      _activeTask = task;
      _send(socket, task, 'run-task', {
        'task_group': 'audio',
        'task': 'tts',
        'function': 'SpeechSynthesizer',
        'model': model.id,
        'input': <String, dynamic>{},
        'parameters': {
          'text_type': 'PlainText',
          'voice': voice,
          'format': 'mp3',
          'sample_rate': 22050,
          'rate': rate.clamp(0.5, 2.0),
          'pitch': pitch.clamp(0.5, 2.0),
          if (model.isQwen && instruction.trim().isNotEmpty)
            'instruction': instruction.trim(),
        },
      });
      final audio = BytesBuilder(copy: false);
      var started = false;
      while (await events.moveNext().timeout(timeout)) {
        if (version != _version) throw cancelled;
        final frame = events.current;
        if (frame is List<int>) {
          if (!started || audio.length + frame.length > 32 * 1024 * 1024) {
            throw const QwenFailure('语音数据异常');
          }
          audio.add(frame);
          continue;
        }
        final header = jsonDecode(frame as String)['header'] as Map;
        if (header['task_id'] != task) throw const QwenFailure('语音任务不匹配');
        switch (header['event']) {
          case 'task-started':
            if (started) throw const QwenFailure('语音任务重复启动');
            started = true;
            _send(socket, task, 'continue-task', {
              'input': {'text': text}
            });
            _send(socket, task, 'finish-task', {'input': <String, dynamic>{}});
          case 'task-failed':
            final code = header['error_code']?.toString() ?? '';
            final safe =
                RegExp(r'^[A-Za-z0-9_.-]{1,50}$').hasMatch(code) ? code : '';
            throw QwenFailure('百炼合成失败 $safe，请检查权限、额度和音色');
          case 'task-finished':
            _activeTask = null;
            if (audio.isEmpty) throw const QwenFailure('百炼未返回音频');
            _idle = Timer(const Duration(seconds: 15), close);
            return audio.takeBytes();
        }
      }
      throw const QwenFailure('百炼连接已中断，请重试');
    } catch (error) {
      if (version != _version) throw cancelled;
      close();
      if (error is QwenFailure) rethrow;
      if (error is TimeoutException) throw const QwenFailure('百炼合成超时，请检查网络');
      throw const QwenFailure('无法连接百炼，请检查网络、地域、业务空间 ID 和 API Key');
    } finally {
      _busy = false;
    }
  }

  Uri? _uri;
  String? _key;
}
