import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/bailian_voices.dart';
import 'package:anx_reader/service/tts/qwen_session.dart';
import 'package:anx_reader/service/tts/qwen_tts_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const counts = {
    BailianModel.plus: [4, 4],
    BailianModel.flash: [73, 4],
    BailianModel.cosyPlus: [2, 2],
    BailianModel.cosyFlash: [66, 30],
  };
  for (final entry in counts.entries) {
    test('unique voices and regional availability for ${entry.key.id}', () {
      final bj = BailianVoices.available(entry.key, 'cn-beijing');
      final sg = BailianVoices.available(entry.key, 'ap-southeast-1');
      expect([bj.length, sg.length], entry.value);
      for (final list in [bj, sg]) {
        expect(list.map((v) => v.shortName).toSet(), hasLength(list.length));
        expect(list.every((v) => v.name.isNotEmpty && v.shortName.isNotEmpty),
            isTrue);
      }
      expect(bj, containsAll(sg));
    });
  }
  test('find narration voices by name, description and ID', () {
    final voices = BailianVoices.available(BailianModel.flash, 'cn-beijing');
    expect(BailianVoices.search(voices, ' 龙小诚 ').single.shortName,
        'longxiaocheng_v3.1');
    expect(
        BailianVoices.search(voices, '磁性').map((v) => v.name), contains('龙小诚'));
    expect(BailianVoices.search(voices, 'LONGSANSHU').single.name, '龙三叔');
    expect(BailianVoices.search(voices, '不存在'), isEmpty);
    expect(BailianVoices.search(voices, ''), same(voices));
  });
  test('switching regions hides unsupported voices without losing selection',
      () async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    final p = QwenTtsProvider.instance;
    p.saveConfig({
      ...p.getConfig(),
      'model': BailianModel.flash.id,
      'region': 'cn-beijing'
    });
    p.setSelectedVoice('longxiaocheng_v3.1');
    expect(p.getSelectedVoice(), 'longxiaocheng_v3.1');
    p.saveConfig({...p.getConfig(), 'region': 'ap-southeast-1'});
    expect(p.getSelectedVoice(), 'longanhuan_v3.1');
    await expectLater(
        p.speak('测试', 'longxiaocheng_v3.1', 1, 1), throwsA(isA<QwenFailure>()));
    p.saveConfig({...p.getConfig(), 'region': 'cn-beijing'});
    expect(p.getSelectedVoice(), 'longxiaocheng_v3.1');
  });
}
