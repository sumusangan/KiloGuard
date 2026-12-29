import 'src/widgets/sound-guard.dart';
import 'src/widgets/shield.dart';
import 'src/providers/settings_provider.dart';
import 'dart:async';
import 'src/widgets/floating-player.dart';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;
import 'package:real_liquid_glass/real_liquid_glass.dart';
import 'dart:ffi' as ffi;
import 'package:ffi/ffi.dart';

import 'src/screens/login_screen.dart';
import 'src/screens/main_screen.dart';
import 'src/widgets/desktop_floating_lyric.dart';
import 'src/utils/theme.dart';
import 'src/services/storage_service.dart';
import 'src/services/proxy_config.dart';
import 'src/services/audio-runtime.dart';
import 'src/services/account_database.dart';
import 'src/services/cache_service.dart';
import 'src/services/download_service.dart';
import 'src/services/floating_lyric_service.dart';
import 'src/services/log_service.dart';
import 'src/services/audio_player_service.dart';
import 'src/services/playback_history_service.dart';
import 'src/models/work.dart';
import 'l10n/app_localizations.dart';
import 'src/providers/audio_provider.dart';
import 'src/providers/auth_provider.dart';
import 'src/providers/locale_provider.dart';
import 'src/providers/theme_provider.dart';
import 'src/providers/update_provider.dart';
import 'src/utils/desktop_window_options.dart';
import 'src/utils/global_keys.dart';
import 'src/utils/system_ui_style.dart';
import 'src/widgets/screen_awake_observer.dart';

void _setEnv(String key, String value) {
  {
    final keyNative = key.toNativeUtf16();
    final valueNative = value.toNativeUtf16();
    try {
      final setEnvironmentVariable = ffi.DynamicLibrary.open('kernel32.dll')
          .lookupFunction<
            ffi.Int32 Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>),
            int Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>)
          >('SetEnvironmentVariableW');
      setEnvironmentVariable(keyNative, valueNative);
    } finally {
      calloc.free(keyNative);
      calloc.free(valueNative);
    }
  }
}

void _initSqfliteFfi() {
  sqfliteFfiInit();
}

Future<void> _configureMpv() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final passthrough = prefs.getBool('audio_passthrough_enabled') ?? false;
    final httpProxyUrl = ProxyConfig.httpProxyUrl;
    final httpsProxyUrl = ProxyConfig.httpsProxyUrl;
    final hasProxy = httpProxyUrl != null || httpsProxyUrl != null;

    // media_kit/mpv is a native network stack and does not inherit Dart's
    // HttpOverrides. Export the configured HTTP proxy before libmpv is
    // initialized so direct URL playback uses the same route as API/Dio.
    if (hasProxy) {
      if (httpProxyUrl != null) {
        _setEnv('http_proxy', httpProxyUrl);
        _setEnv('HTTP_PROXY', httpProxyUrl);
      }
      if (httpsProxyUrl != null) {
        _setEnv('https_proxy', httpsProxyUrl);
        _setEnv('HTTPS_PROXY', httpsProxyUrl);
      }
      // Keep loopback, private IPv4, and local IPv6 endpoints on the direct
      // path, matching ProxyConfig.findProxyFor().
      const noProxy =
          'localhost,127.0.0.1,127.*,10.*,169.254.*,192.168.*,172.16.*,172.17.*,'
          '172.18.*,172.19.*,172.20.*,172.21.*,172.22.*,172.23.*,'
          '172.24.*,172.25.*,172.26.*,172.27.*,172.28.*,172.29.*,'
          '172.30.*,172.31.*,::1,fc00::*,fd*,fe80::*';
      _setEnv('no_proxy', noProxy);
      _setEnv('NO_PROXY', noProxy);
      LogService.instance.captureOutput('[Audio] 已配置原生播放代理');
    } else {
      // A direct-mode session must also bypass proxy variables inherited from
      // the shell or an older launcher environment.
      _setEnv('no_proxy', '*');
      _setEnv('NO_PROXY', '*');
    }

    Directory configDir;
    {
      final exePath = Platform.resolvedExecutable;
      final exeDir = p.dirname(exePath);
      configDir = Directory(p.join(exeDir, 'portable_config'));
    }

    if (!await configDir.exists()) {
      await configDir.create(recursive: true);
    }

    final configFile = File(p.join(configDir.path, 'mpv.conf'));

    // Force set MPV_HOME to ensure config is read
    _setEnv('MPV_HOME', configDir.path);
    LogService.instance.captureOutput(
      '[Audio] Set MPV_HOME to: ${configDir.path}',
    );

    if (passthrough) {
      String configContent;
      {
        configContent = '''
ao=wasapi
audio-exclusive=yes
audio-spdif=ac3,dts,eac3
volume-max=400
msg-level=all=warn
video=no
sub-auto=no
''';
      }

      await configFile.writeAsString(configContent);
      LogService.instance.captureOutput(
        '[Audio] Updated mpv.conf: Exclusive Mode ENABLED (Forced)',
      );
    } else {
      // 即使不开启直通，也建议禁用视频输出以避免 Texture 崩溃
      String configContent;
      {
        configContent = '''
volume-max=400
msg-level=all=warn
video=no
sub-auto=no
''';
      }
      await configFile.writeAsString(configContent);
      LogService.instance.captureOutput(
        '[Audio] Updated mpv.conf: Video Disabled',
      );
    }
  } catch (e) {
    LogService.instance.captureOutput('[Audio] Error configuring mpv: $e');
  }
}

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // 初始化代理配置，并让所有 HttpClient（API/下载/音频流）走代理
  await ProxyConfig.init();
  HttpOverrides.global = KiloGuardHttpOverrides();

  // 初始化日志系统，拦截 print/debugPrint 输出
  setupLogCapture();

  if (args.firstOrNull == 'multi_window') {
    final windowId = args.length > 1 ? args[1] : '0';
    Map<String, dynamic> argument;
    try {
      argument = (args.length > 2 && args[2].isNotEmpty)
          ? jsonDecode(args[2]) as Map<String, dynamic>
          : const <String, dynamic>{};
    } catch (e) {
      LogService.instance.captureOutput(
        '[MultiWindow] Failed to parse arguments: $e',
      );
      argument = const <String, dynamic>{};
    }

    // Initialize window manager for the new window
    await windowManager.ensureInitialized();

    if (argument['playerOwner'] is String) {
      runApp(FloatingPlayer(argument['playerOwner'] as String));
      return;
    }
    runApp(DesktopFloatingLyric(windowId: windowId, arguments: argument));
    return;
  }

  try {
    await _startMainWindow();
  } catch (error) {
    final busy =
        error is FileSystemException &&
        (error.osError?.errorCode == 33 || error.osError?.errorCode == 32);
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  busy
                      ? "已有其他实例正在使用 KiloGuard 本地数据，请先退出该实例。"
                      : "启动失败，请检查本地数据目录和磁盘空间。",
                ),
                const SizedBox(height: 16),
                const FilledButton(
                  onPressed: _closeWindowsWindow,
                  child: Text("关闭"),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// 让窗口先处理关闭消息，再由宿主退出消息循环，避免引擎析构时访问已释放的视图。
Future<void> _closeWindowsWindow() async {
  await windowManager.setPreventClose(false);
  await windowManager.close();
}

Future<void> _startMainWindow() async {
  {
    final runtime = await prepareAudioRuntime();
    await _configureMpv();
    // 使用 mpv 原生倍速，避免独立变调模式在调速时覆盖均衡器。
    JustAudioMediaKit.pitch = false;
    JustAudioMediaKit.ensureInitialized(libmpv: runtime);
  }

  {
    _initSqfliteFfi();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _initSqfliteFfi);
  }

  // Set minimum window size for desktop platforms
  {
    await windowManager.ensureInitialized();

    final windowOptions = createDesktopWindowOptions(isWindows: true);

    windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.setTitle('KiloGuard');
      await windowManager.show();
      await windowManager.focus();
    });
  }

  // Initialize Hive for local storage
  {
    // For desktop platforms, use application documents directory
    final appDocDir = await getApplicationDocumentsDirectory();
    await Hive.initFlutter(p.join(appDocDir.path, 'KikoFlu'));
  }
  await StorageService.init();
  await CacheService.initialize();
  final privacyPrefs = await StorageService.getPrefs();

  // Initialize account database
  await AccountDatabase.instance.database;

  // 启动时检查并清理缓存（如果超过上限）
  CacheService.checkAndCleanCache(force: true).catchError((e) {
    LogService.instance.captureOutput('[Cache] 启动时检查缓存失�? $e');
  });

  // 初始化下载服�?
  await DownloadService.instance.initialize();

  {
    SystemChrome.setSystemUIOverlayStyle(transparentSystemBarsStyle);
  }

  // 允许横竖屏旋�?
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  // Resolve the real native-material capability before providers choose the
  // first-run navigation style. Older Apple OSes stay on the classic default.
  await LiquidGlass.capabilities();

  {
    await windowManager.setPreventClose(true);
    soundGuard.init(privacyPrefs);
  }
  runZonedGuarded(
    () => runApp(
      ProviderScope(
        overrides: [
          themeSettingsProvider.overrideWith(
            (_) => ThemeSettingsNotifier(privacyPrefs),
          ),
          privacyModeSettingsProvider.overrideWith(
            (ref) => PrivacyModeSettingsNotifier(privacyPrefs),
          ),
        ],
        child: const KiloGuardApp(),
      ),
    ),
    (error, stack) {
      LogService.instance.error('$error\n$stack', tag: 'Zone');
    },
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {
        parent.print(zone, line);
        LogService.instance.captureOutput(line);
      },
    ),
  );
}

class KiloGuardApp extends ConsumerStatefulWidget {
  const KiloGuardApp({super.key});

  @override
  ConsumerState<KiloGuardApp> createState() => _KiloGuardAppState();
}

class _KiloGuardAppState extends ConsumerState<KiloGuardApp>
    with WindowListener, WidgetsBindingObserver {

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    {
      windowManager.addListener(this);
    }
    // Initialize audio and video services
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initPlaybackHistoryService();
      ref.read(audioPlayerControllerProvider.notifier).initialize();

      // Silent update check on startup
      _checkForUpdates();
    });
  }

  void _initPlaybackHistoryService() {
    final historyService = PlaybackHistoryService.instance;

    // 注入 Work 获取回调
    historyService.onFetchWork = (workId) async {
      final api = ref.read(kikoeruApiServiceProvider);
      final json = await api.getWork(workId);
      return Work.fromJson(json);
    };

    // 绑定播放器
    historyService.attachPlayer(AudioPlayerService.instance);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);

    {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    // 应用进入后台时立即 flush 播放历史
    if (_closing) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      PlaybackHistoryService.instance.flushNow(
        reason: FlushReason.appBackground,
      );
      AudioPlayerService.instance.persistPlaybackPosition();
    }
  }

  bool _closing = false;

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    try {
      await soundGuard.shutdown();
      try {
        await PlayerWindow.close();
      } on Exception catch (error) {
        LogService.instance.captureOutput('关闭悬浮播放器失败：$error');
      }
      await PlaybackHistoryService.instance.flushNow(
        reason: FlushReason.dispose,
      );
      {
        // 先保存进度，再解除播放器的原生回调，避免引擎退出后仍收到事件。
        await Future.wait([
          AudioPlayerService.instance.dispose(),
          Hive.box('settings').flush(),
        ]);
      }
      await FloatingLyricService.instance.hide();
    } finally {
      await _closeWindowsWindow();
      super.onWindowClose();
    }
  }

  /// Silently check for updates on startup
  Future<void> _checkForUpdates() async {
    try {
      final updateService = ref.read(updateServiceProvider);
      final updateInfo = await updateService.checkForUpdates();

      if (updateInfo != null && updateInfo.hasNewVersion) {
        ref.read(updateInfoProvider.notifier).state = updateInfo;
        ref.read(hasNewVersionProvider.notifier).state = true;

        // Check if red dot should be shown
        final shouldShow = await updateService.shouldShowRedDot();
        ref.read(showUpdateRedDotProvider.notifier).state = shouldShow;
      }
    } catch (e) {
      // Silent failure - no user notification
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeSettings = ref.watch(themeSettingsProvider);

    final locale = ref.watch(localeProvider);
    final effectiveLocale =
        locale ?? WidgetsBinding.instance.platformDispatcher.locale;

    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        // 根据用户设置决定是否使用动态颜�?
        final ColorScheme? lightScheme =
            themeSettings.colorSchemeType == ColorSchemeType.dynamic
            ? lightDynamic
            : null;
        final ColorScheme? darkScheme =
            themeSettings.colorSchemeType == ColorSchemeType.dynamic
            ? darkDynamic
            : null;

        // 根据用户设置决定主题模式
        final requestedMode = switch (themeSettings.themeMode) {
          AppThemeMode.system => ThemeMode.system,
          AppThemeMode.light => ThemeMode.light,
          AppThemeMode.dark => ThemeMode.dark,
        };
        final mode = requestedMode;

        return MaterialApp(
          builder: (context, child) => ListenableBuilder(
            listenable: soundGuard,
            child: child,
            builder: (context, app) => Stack(
              fit: StackFit.expand,
              children: [
                NameShortcuts(child: app!),
                if (soundGuard.muted)
                  Positioned(
                    right: 16,
                    bottom: 86,
                    child: Material(
                      elevation: 4,
                      borderRadius: BorderRadius.circular(20),
                      child: TextButton.icon(
                        onPressed: soundGuard.available
                            ? soundGuard.resume
                            : null,
                        icon: const Icon(Icons.volume_off),
                        label: Text(
                          soundGuard.available ? "已静音 · 点击恢复" : "已静音 · 设备离线",
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          scaffoldMessengerKey: rootScaffoldMessengerKey,
          title: 'KiloGuard',
          debugShowCheckedModeBanner: false,
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          locale: locale,
          theme: themeSettings.style.apply(
            AppTheme.lightTheme(
              lightScheme,
              themeSettings.colorSchemeType,
              effectiveLocale,
            ),
          ),
          darkTheme: themeSettings.style.apply(
            AppTheme.darkTheme(
              darkScheme,
              themeSettings.colorSchemeType,
              effectiveLocale,
            ),
          ),
          themeMode: mode,
          home: ScreenAwakeObserver(child: _buildHomeScreen()),
        );
      },
    );
  }

  Widget _buildHomeScreen() {
    final authState = ref.watch(authProvider);

    // 如果有用户信息（包括离线模式），显示主页
    // 这样用户可以访问本地下载的内�?
    if (authState.currentUser != null) {
      return const MainScreen();
    } else {
      return const LoginScreen();
    }
  }
}
