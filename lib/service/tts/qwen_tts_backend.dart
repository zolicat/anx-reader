import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:flutter/widgets.dart';

import 'bailian_voices.dart';
import 'models/tts_voice.dart';
import 'qwen_keychain.dart';
import 'qwen_session.dart';
import 'tts_service.dart';
import 'tts_service_provider.dart';

class QwenTtsProvider extends TtsServiceProvider {
  QwenTtsProvider._();
  static final instance = QwenTtsProvider._();
  final _session = QwenSession();
  int _revision = 0;
  String? _account;
  String? _key;

  @override
  TtsService get service => TtsService.qwen;

  @override
  String getLabel(BuildContext context) => '阿里云百炼 · 语音合成';

  BailianModel get model => BailianModel.fromId(getConfig()['model']);
  List<TtsVoice> get voices =>
      BailianVoices.available(model, getConfig()['region']);
  String get _voiceKey =>
      model == BailianModel.plus ? serviceId : '${serviceId}_${model.id}';

  String get _favoriteKey => 'ttsFavorites_$_voiceKey';

  Set<String> get favoriteIds {
    final saved = Prefs().prefs.getStringList(_favoriteKey);
    return saved?.toSet() ?? <String>{};
  }

  List<TtsVoice> get favorites {
    final ids = favoriteIds;
    return voices.where((voice) => ids.contains(voice.shortName)).toList();
  }

  Future<void> toggleFavorite(String id) async {
    if (!voices.any((voice) => voice.shortName == id)) return;
    final ids = favoriteIds;
    if (!ids.remove(id)) ids.add(id);
    await Prefs().prefs.setStringList(_favoriteKey, ids.toList());
  }

  @override
  void setSelectedVoice(String voice) =>
      Prefs().setTtsVoiceModel(_voiceKey, voice);

  @override
  Future<List<TtsVoice>> getVoices() async => voices;

  @override
  String getSelectedVoice() {
    final name = Prefs().getTtsVoiceModel(_voiceKey);
    return voices.any((v) => v.shortName == name)
        ? name
        : voices.first.shortName;
  }

  @override
  Map<String, dynamic> getConfig() {
    final stored = Prefs().getOnlineTtsConfig(serviceId);
    return {
      'model': BailianModel.fromId(stored['model']).id,
      'workspace': stored['workspace'] ?? '',
      'region': QwenSession.regions.contains(stored['region'])
          ? stored['region']
          : QwenSession.regions.first,
      'instruction': stored['instruction'] ?? '',
    };
  }

  String get account {
    final cfg = getConfig();
    return QwenSession.endpoint(cfg['workspace'], cfg['region']).host;
  }

  @override
  void saveConfig(Map<String, dynamic> config) {
    cancel();
    Prefs().saveOnlineTtsConfig(serviceId, {
      'model': BailianModel.fromId(config['model']).id,
      'workspace': config['workspace'].toString().trim(),
      'region': config['region'],
      'instruction': config['instruction'].toString().trim(),
    });
  }

  void cancel() {
    _revision++;
    _session.close();
  }

  Future<void> setKey(String value, {required bool remember}) async {
    final id = account;
    final key = value.trim();
    if (key.isEmpty || key.contains(RegExp(r'\s'))) {
      throw const QwenFailure('请填写百炼 API Key');
    }
    cancel();
    if (remember) await QwenKeychain.write(id, key);
    _account = id;
    _key = key;
  }

  Future<void> forgetKey() async {
    final id = account;
    cancel();
    _account = null;
    _key = null;
    if (Platform.isMacOS) await QwenKeychain.write(id, '');
  }

  @override
  Future<Uint8List> speak(
      String text, String? voice, double rate, double pitch) async {
    final config = getConfig();
    final selected = resolveVoice(voice);
    if (!voices.any((v) => v.shortName == selected)) {
      throw const QwenFailure('音色与当前模型不匹配，请重新选择');
    }
    final id = account;
    final revision = _revision;
    var key = _account == id ? _key : null;
    if (key == null && Platform.isMacOS) {
      try {
        key = await QwenKeychain.read(id);
      } catch (_) {
        throw const QwenFailure('无法读取钥匙串，请在朗读设置中重新输入密钥');
      }
      if (revision != _revision) throw QwenSession.cancelled;
      _account = id;
      _key = key;
    }
    if (key == null || key.isEmpty) {
      throw const QwenFailure('请先在朗读设置中为当前地域和业务空间配置百炼 API Key');
    }
    return _session.synthesize(
        workspace: config['workspace'],
        region: config['region'],
        key: key,
        model: BailianModel.fromId(config['model']),
        voice: selected,
        text: text,
        rate: rate,
        pitch: pitch,
        instruction: config['instruction']);
  }
}
