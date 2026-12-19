import 'dart:io';

import 'package:anx_reader/utils/platform_utils.dart';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/database.dart';
import 'dart:ui' show AppExitResponse;
import 'package:anx_reader/page/reading_page.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/window_info.dart';
import 'package:anx_reader/page/home_page.dart';
import 'package:anx_reader/page/migration_page.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/service/network/http_proxy_overrides.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/utils/get_path/macos_migration.dart';
import 'package:anx_reader/utils/get_path/storage_migration.dart';
import 'package:anx_reader/utils/color_scheme.dart';
import 'package:anx_reader/utils/error/common.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/utils/windows_close_handoff.dart';
import 'package:anx_reader/utils/window_position_validator.dart';
import 'package:anx_reader/providers/sync.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:heroine/heroine.dart';
import 'package:provider/provider.dart' as provider;
import 'package:window_manager/window_manager.dart';
import 'package:webview_cef/webview_cef.dart' as cef;

final navigatorKey = GlobalKey<NavigatorState>();
late AudioHandler audioHandler;
final heroineController = HeroineController();

/// Whether macOS data migration is needed (checked at startup)
bool _needsMigration = false;
MigrationCheckResult? _migrationCheckResult;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Prefs().initPrefs();
  if (AnxPlatform.isWindows) await initialiseWindowsStorageSession();
  HttpOverrides.global = AnxHttpProxyOverrides();

  // Initialize desktop window with validated position
  if (AnxPlatform.isDesktop) {
    await initializeDesktopWindow();
  }

  if (AnxPlatform.isLinux) {
    await cef.WebviewManager().initialize();
  }

  // Check if migration is needed before initializing paths
  if (AnxPlatform.isMacOS) {
    _migrationCheckResult = await checkMigrationNeeded();
    _needsMigration = _migrationCheckResult?.needsMigration ?? false;
  }

  // If no migration needed, initialize paths normally
  if (!_needsMigration) {
    await initBasePath();
    AnxLog.init();
    AnxError.init();
    await DBHelper().initDB();
  }

  final readerReady = Server().start();

  audioHandler = await AudioService.init(
    builder: () => TtsHandler(),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.anx.reader.tts.channel.audio',
      androidNotificationChannelName: 'ANX Reader TTS',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
    ),
  );

  SmartDialog.config.custom = SmartConfigCustom(
    maskColor: Colors.black.withAlpha(35),
    useAnimation: !Prefs().eInkMode,
    animationType: SmartAnimationType.centerFade_otherSlide,
  );

  await readerReady;
  runApp(
    const ProviderScope(
      child: MyApp(),
    ),
  );
}

class MyApp extends ConsumerStatefulWidget {
  const MyApp({super.key});

  @override
  ConsumerState<ConsumerStatefulWidget> createState() => _MyAppState();
}

class _MyAppState extends ConsumerState<MyApp>
    with WidgetsBindingObserver, WindowListener {
  static const Locale _englishFallbackLocale = Locale('en');
  final _windowsClose = WindowsCloseHandoff();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    windowManager.addListener(this);
    if (!_needsMigration) ref.read(syncProvider.notifier);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<bool>? _closing;

  Future<bool> _prepareExit() async {
    if (_needsMigration) return true;
    final sync = ref.read(syncProvider.notifier);
    while (true) {
      readingPageKey.currentState?.saveSession();
      final saved = await sync.reading.finishWrites();
      final revision = sync.reading.revision;
      if (saved &&
          (_needsMigration ||
              await sync.flushForExit().timeout(const Duration(seconds: 15),
                  onTimeout: () => false))) {
        if (!await sync.reading.finishWrites() ||
            revision != sync.reading.revision) {
          continue;
        }
        break;
      }
      final ctx = navigatorKey.currentContext;
      if (ctx == null || !ctx.mounted) return false;
      final choice = await showDialog<bool>(
        context: ctx,
        barrierDismissible: false,
        builder: (context) {
          final l = L10n.of(context);
          return AlertDialog(
            title: Text(l.commonAttention),
            content: Text(saved ? l.syncExitPending : l.syncExitLocalError),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l.commonCancel)),
              if (saved)
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(l.syncExitAnyway)),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(l.commonRetry)),
            ],
          );
        },
      );
      if (choice == null) {
        readingPageKey.currentState?.resumeSession();
        return false;
      }
      if (!choice && await sync.reading.finishWrites()) break;
    }
    sync.reading.stopTimers();
    return true;
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    if (await (_closing ??= _prepareExit())) {
      await _releaseOnce();
      return AppExitResponse.exit;
    }
    _closing = null;
    return AppExitResponse.cancel;
  }

  Future<void>? _release;
  Future<void> _releaseOnce() => _release ??= _releaseWindowResources();

  @override
  Future<void> onWindowClose() async {
    if (_closing != null) return;
    if (!await (_closing = _prepareExit())) {
      _closing = null;
      return;
    }
    if (AnxPlatform.isWindows) {
      await _windowsClose.run(
        prepare: _releaseOnce,
        handOff: () async {
          AnxLog.info('onWindowClose: handing over to default close path');
          await _shutdownStep('hand over to default close path', () async {
            await windowManager.setPreventClose(false);
            await windowManager.close();
          }, const Duration(seconds: 2));
        },
        forceExit: () {
          AnxLog.warning('onWindowClose: graceful exit timed out, forcing exit');
          exit(0);
        },
      );
      return;
    }

    await _releaseOnce();
    final destroyed = await _shutdownStep('destroy window',
        () => windowManager.destroy(), const Duration(seconds: 3));
    if (!destroyed) {
      AnxLog.warning('onWindowClose: forcing exit');
      exit(0);
    }
  }

  Future<void> _releaseWindowResources() async {
    // 关闭窗口时先立即隐藏窗口：原先要等 Server/WebView2/数据库全部释放完
    // 才真正关闭窗口，期间窗口会长时间「无响应」（实测十几秒）。
    // 现在每一步都带超时兜底，任何一步卡住都不再拖住关闭流程。
    await _shutdownStep('hide window',
        () => windowManager.hide(), const Duration(seconds: 2));

    await _shutdownStep(
        'stop local server', () => Server().stop(), const Duration(seconds: 3));

    final environment = webViewEnvironment;
    webViewEnvironment = null;
    if (environment != null) {
      await _shutdownStep('dispose webview environment',
          () => environment.dispose(), const Duration(seconds: 5));
    }

    if (AnxPlatform.isLinux) {
      await _shutdownStep('quit CEF webview manager',
          () => cef.WebviewManager().quit(), const Duration(seconds: 5));
    }

    await _shutdownStep(
        'close database', () => DBHelper.close(), const Duration(seconds: 3));

  }

  /// 执行一步关闭清理：记录耗时、设置超时；返回是否在超时内完成。
  Future<bool> _shutdownStep(
    String name,
    Future<void> Function() action,
    Duration timeout,
  ) async {
    final stopwatch = Stopwatch()..start();
    try {
      await action().timeout(timeout);
      AnxLog.info(
          'onWindowClose: $name done in ${stopwatch.elapsedMilliseconds}ms');
      return true;
    } catch (e) {
      AnxLog.warning('onWindowClose: $name failed or timed out after '
          '${stopwatch.elapsedMilliseconds}ms: $e');
      return false;
    }
  }

  @override
  Future<void> onWindowMoved() async {
    await _updateWindowInfo();
  }

  @override
  Future<void> onWindowMaximize() async {
    await _updateWindowInfo();
  }

  @override
  Future<void> onWindowUnmaximize() async {
    await _updateWindowInfo();
  }

  @override
  Future<void> onWindowResized() async {
    await _updateWindowInfo();
  }

  Future<void> _updateWindowInfo() async {
    if (!AnxPlatform.isDesktop) {
      return;
    }
    final windowOffset = await windowManager.getPosition();
    final windowSize = await windowManager.getSize();
    final isMaximized = await windowManager.isMaximized();

    Prefs().windowInfo = WindowInfo(
        x: windowOffset.dx,
        y: windowOffset.dy,
        width: windowSize.width,
        height: windowSize.height,
        isMaximized: isMaximized);
    AnxLog.info('onWindowClose: Offset: $windowOffset, Size: $windowSize');
  }

  @override
  Future<void> didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (_closing != null || _needsMigration) return;
      readingPageKey.currentState?.saveSession();
      await ref.read(syncProvider.notifier).flushForExit();
    } else if (state == AppLifecycleState.resumed) {
      if (AnxPlatform.isIOS) {
        await Server().start();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return provider.MultiProvider(
      providers: [
        provider.ChangeNotifierProvider(
          create: (_) => Prefs(),
        ),
      ],
      child: provider.Consumer<Prefs>(
        builder: (context, prefsNotifier, child) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            scrollBehavior: ScrollConfiguration.of(context).copyWith(
              physics: const BouncingScrollPhysics(),
              // dragDevices: {
              //   PointerDeviceKind.touch,
              //   PointerDeviceKind.mouse,
              // },
            ),
            navigatorObservers: [
              FlutterSmartDialog.observer,
              heroineController
            ],
            builder: FlutterSmartDialog.init(),
            navigatorKey: navigatorKey,
            locale: prefsNotifier.locale,
            localeListResolutionCallback: _resolveLocale,
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            title: 'Anx Reader',
            themeMode: prefsNotifier.themeMode,
            theme: colorSchema(prefsNotifier, context, Brightness.light),
            darkTheme: colorSchema(prefsNotifier, context, Brightness.dark),
            home: _needsMigration
                ? _MigrationWrapper(
                    migrationCheckResult: _migrationCheckResult!)
                : const HomePage(),
          );
        },
      ),
    );
  }

  Locale _resolveLocale(
    List<Locale>? preferredLocales,
    Iterable<Locale> supportedLocales,
  ) {
    if (preferredLocales == null || preferredLocales.isEmpty) {
      return _englishFallbackLocale;
    }

    final Locale resolvedLocale = basicLocaleListResolution(
      preferredLocales,
      supportedLocales,
    );

    final bool hasMatch = preferredLocales.any((Locale preferredLocale) {
      return supportedLocales.any((Locale supportedLocale) {
        if (preferredLocale.languageCode != supportedLocale.languageCode) {
          return false;
        }

        final String? preferredCountryCode = preferredLocale.countryCode;
        final String? supportedCountryCode = supportedLocale.countryCode;

        return preferredCountryCode == null ||
            supportedCountryCode == null ||
            preferredCountryCode == supportedCountryCode;
      });
    });

    return hasMatch ? resolvedLocale : _englishFallbackLocale;
  }
}

/// Widget that wraps the migration flow on macOS.
/// Shows MigrationPage during migration, then navigates to HomePage.
class _MigrationWrapper extends StatefulWidget {
  final MigrationCheckResult migrationCheckResult;

  const _MigrationWrapper({required this.migrationCheckResult});

  @override
  State<_MigrationWrapper> createState() => _MigrationWrapperState();
}

class _MigrationWrapperState extends State<_MigrationWrapper> {
  bool _migrationComplete = false;

  Future<void> _onMigrationComplete() async {
    // Initialize paths and DB after macOS migration
    await initBasePath(refresh: true);
    AnxLog.init();
    AnxError.init();
    await DBHelper().initDB();

    if (mounted) {
      _needsMigration = false;
      setState(() {
        _migrationComplete = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_migrationComplete) {
      return const HomePage();
    }
    return MigrationPage(onMigrationComplete: _onMigrationComplete);
  }
}
