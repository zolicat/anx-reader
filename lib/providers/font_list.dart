import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart';
import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/utils/font_parser.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'dart:io';

part 'font_list.g.dart';

@Riverpod(keepAlive: true)
class FontList extends _$FontList {
  @override
  Future<List<FontModel>> build() async {
    return await loadFonts();
  }

  Future<List<FontModel>> loadFonts() async {
    Directory fontDir = getFontDir();
    List<FontModel> fontList = [
      FontModel(
        label: L10n.of(navigatorKey.currentContext!).systemFont,
        name: 'system',
        path: '',
      ),
    ];

    await for (final element in fontDir.list(followLinks: false)) {
      if (element is! File) continue;
      final name = element.path.split(Platform.pathSeparator).last;
      if (!RegExp(r'\.(otf|ttf|ttc|woff2?)$', caseSensitive: false)
          .hasMatch(name)) {
        continue;
      }
      try {
        final bytes = await element.readAsBytes();
        final label = getFontName(element, bytes);
        final loader = FontLoader(name);
        loader.addFont(Future.value(bytes.buffer.asByteData()));
        await loader.load();
        fontList.add(FontModel(
            label: label,
            name: 'customFont${fontList.length - 1}',
            path: name));
      } on FileSystemException {
        continue;
      } on RangeError {
        continue;
      }
    }
    return fontList;
  }

  Future<void> refresh() async {
    state = AsyncData(await loadFonts());
  }
}
