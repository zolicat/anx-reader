import 'dart:io';

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/utils/app_version.dart';
import 'package:anx_reader/widgets/settings/about.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pubspec_parse/pubspec_parse.dart';

void main() {
  testWidgets('About shows the complete release version and build number',
      (tester) async {
    final release = Pubspec.parse(File('pubspec.yaml').readAsStringSync());
    final expected = release.version!.toString();
    final bundled = await tester.runAsync(getAppVersion);
    expect(bundled, expected);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const Scaffold(body: About()),
    ));
    await tester.pumpAndSettle();
    await tester.runAsync(openAboutDialog);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining(expected),
        ),
        findsOneWidget);
    const build = String.fromEnvironment('FLUTTER_BUILD_NUMBER');
    if (build.isNotEmpty) {
      expect(bundled!.split('+').last, build);
    }
  });
}
