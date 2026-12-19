import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/qwen_tts_backend.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:anx_reader/widgets/settings/qwen_tts_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });
  test('provider is opt-in and stores voice separately from NLS', () async {
    expect(Prefs().ttsService, 'system');
    final provider = getTtsService('qwen').provider;
    expect(provider, isA<QwenTtsProvider>());
    expect(provider.getSelectedVoice(), 'longanhuan_v3.1');
    expect((await provider.getVoices()).map((e) => e.shortName),
        contains('xunanchuan_v3.1'));
    provider.setSelectedVoice('xunanchuan_v3.1');
    expect(provider.getSelectedVoice(), 'xunanchuan_v3.1');
    expect(Prefs().getTtsVoiceModel('aliyun'), isEmpty);
    expect(getTtsService('aliyun'), TtsService.aliyun);
  });
  testWidgets('switching models retains credentials and separate voice choices',
      (tester) async {
    final p = QwenTtsProvider.instance;
    p.setSelectedVoice('xunanchuan_v3.1');
    var changes = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: QwenTtsForm(onModelChanged: () => changes++)))));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'ws-mock');
    await tester.enterText(fields.at(1), 'test-marker');
    await tester.tap(find.text('Qwen Audio 3.1 TTS Plus'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CosyVoice v3 Flash').last);
    await tester.pumpAndSettle();
    expect(changes, 1);
    expect(p.getConfig()['model'], 'cosyvoice-v3-flash');
    expect(p.getSelectedVoice(), 'longanhuan');
    expect(fields, findsNWidgets(2));
    expect(
        tester.widget<TextField>(fields.at(1)).controller!.text, 'test-marker');
    p.setSelectedVoice('longanyang');
    await tester.tap(find.text('CosyVoice v3 Flash'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Qwen Audio 3.1 TTS Plus').last);
    await tester.pumpAndSettle();
    expect(changes, 2);
    expect(p.getSelectedVoice(), 'xunanchuan_v3.1');
    expect(fields, findsNWidgets(3));
    expect(p.account, 'ws-mock.cn-beijing.maas.aliyuncs.com');
  });
  testWidgets('session credential is masked, cleared and excluded from backups',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: QwenTtsForm()))));
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(3));
    await tester.enterText(fields.at(0), 'ws-mock');
    await tester.enterText(fields.at(1), 'test-marker-do-not-store');
    expect(tester.widget<TextField>(fields.at(1)).obscureText, isTrue);
    await tester.tap(find.text('仅本次使用'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本次运行有效'), findsOneWidget);
    expect(tester.widget<TextField>(fields.at(1)).controller!.text, isEmpty);
    await tester.enterText(fields.at(2), '自然朗读');
    await tester.pumpAndSettle();
    expect(QwenTtsProvider.instance.account,
        'ws-mock.cn-beijing.maas.aliyuncs.com');
    final prefs = await Prefs().buildPrefsBackupMap();
    expect(jsonEncode(prefs), isNot(contains('test-marker-do-not-store')));
    expect(Prefs().getOnlineTtsConfig('qwen')['instruction'], '自然朗读');
    await tester.tap(find.text('北京'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新加坡').last);
    await tester.pumpAndSettle();
    expect(QwenTtsProvider.instance.account,
        'ws-mock.ap-southeast-1.maas.aliyuncs.com');
  });
}
