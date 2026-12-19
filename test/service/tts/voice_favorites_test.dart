import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/page/settings_page/narrate.dart';
import 'package:anx_reader/service/tts/qwen_session.dart';
import 'package:anx_reader/service/tts/qwen_tts_backend.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final p = QwenTtsProvider.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'ttsService': 'qwen'});
    await Prefs().initPrefs();
    p.saveConfig({...p.getConfig(), 'model': BailianModel.flash.id});
    expect(p.favorites, isEmpty);
    await p.toggleFavorite('yuxiaoyun_v3.1');
  });
  test('favorites survive reload and are scoped to available voices', () async {
    expect(p.favorites.single.name, '于小云');
    await p.toggleFavorite('yuxiaoyun_v3.1');
    await Prefs().prefs.reload();
    expect(p.favorites, isEmpty);
    await p.toggleFavorite('longsanshu_v3.1');
    p.saveConfig({...p.getConfig(), 'region': 'ap-southeast-1'});
    expect(p.favorites, isEmpty);
    p.saveConfig({
      ...p.getConfig(),
      'model': BailianModel.cosyFlash.id,
      'region': 'cn-beijing'
    });
    await p.toggleFavorite('longanyang');
    expect(p.favorites.single.name, '龙安洋');
    p.saveConfig({...p.getConfig(), 'model': BailianModel.flash.id});
    expect(p.favorites.single.name, '龙三叔');
  });

  testWidgets('favorite selects a voice without opening the full list',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(920, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            navigatorKey: navigatorKey,
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: const Scaffold(body: NarrateSettings()))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('于小云'));
    await tester.pumpAndSettle();
    expect(p.getSelectedVoice(), 'yuxiaoyun_v3.1');
    await tester.tap(find.byIcon(Icons.star_rounded));
    await tester.pumpAndSettle();
    expect(p.favorites, isEmpty);
    expect(p.getSelectedVoice(), 'yuxiaoyun_v3.1');
    await tester.tap(find.text('获取语音列表'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '龙三叔');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byIcon(Icons.star_border_rounded));
    await tester.tap(find.byIcon(Icons.star_border_rounded));
    await tester.pumpAndSettle();
    expect(p.favorites.single.name, '龙三叔');
  });
}
