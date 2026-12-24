import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'core/player/player_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final storageBridge = createPlatformStorageBridge();
  final storagePaths = await storageBridge.initialize();
  unawaited(purgePickedFileCache(cacheDir: storagePaths.cacheDir));
  const buildMode = kReleaseMode
      ? 'release'
      : (kProfileMode ? 'profile' : 'debug');
  final logSink = FileLogSink(
    logsDir: storagePaths.logsDir,
    appVersion: kAppVersionName,
    buildNumber: kAppBuildNumber,
    buildMode: buildMode,
  );
  await logSink.initialize(platformLabel: defaultTargetPlatform.name);

  installGlobalErrorHooks(logSink: logSink);
  void recordBootstrapDiagnostic(
    ZakoLogLevel level,
    String tag,
    String message,
  ) {
    unawaited(
      logSink.append(
        LogRecord.now(level: level.label, tag: tag, message: message),
      ),
    );
  }

  void recordPlatformDiagnostic(
    PlatformDiagnosticLevel level,
    String tag,
    String message,
  ) {
    unawaited(
      logSink.append(
        LogRecord.now(level: level.label, tag: tag, message: message),
      ),
    );
  }

  final preferencesStore = FileAppPreferencesStore(
    configDir: storagePaths.configDir,
    onDiagnostic: recordBootstrapDiagnostic,
  );
  final initialPrefs = await preferencesStore.load();
  NetworkProxyRuntime.setCurrent(initialPrefs.settings.networkProxyConfig);

  final sourceLineCacheStore = FileSourceLineCacheStore(
    configDir: storagePaths.configDir,
    legacyCacheDir: storagePaths.cacheDir,
    onDiagnostic: recordBootstrapDiagnostic,
  );
  await sourceLineCacheStore.load();

  // Lazy database initialization: zero synchronous SQLite I/O at startup.
  final database = ZakoDatabase.lazyFile(
    storagePaths.dbDir,
    onLog: recordBootstrapDiagnostic,
  );

  final windowBridge = createPlatformWindowBridge(
    onDiagnostic: recordPlatformDiagnostic,
  );
  await windowBridge.initialize();
  final platformBrightness =
      WidgetsBinding.instance.platformDispatcher.platformBrightness;
  final initialStyle =
      initialPrefs.visualStyle ??
      visualStyleForWindowBackdrop(windowBridge.defaultBackdropStyle);
  final effectiveBrightness = switch (initialPrefs.themeMode) {
    ThemeMode.light => Brightness.light,
    ThemeMode.dark => Brightness.dark,
    ThemeMode.system => platformBrightness,
  };
  await windowBridge.applyBackdropStyle(
    windowBackdropForVisualStyle(initialStyle),
    effectiveBrightness,
  );

  final capabilitiesBridge = createPlatformCapabilitiesBridge(
    portableRootDir: storagePaths.rootDir,
    onDiagnostic: recordPlatformDiagnostic,
  );
  unawaited(() async {
    final proxy = initialPrefs.settings.networkProxyConfig;
    if (proxy.mode == NetworkProxyMode.system) {
      final sysProxy = await capabilitiesBridge.resolveSystemHttpProxy();
      NetworkProxyRuntime.setPlatformSystemProxy(sysProxy);
    }
    await capabilitiesBridge.syncWebViewProxy(
      mode: proxy.mode.name,
      proxyUrl: proxy.httpProxyUrl,
    );
  }());
  final mediaControlBridge = createPlatformMediaControlBridge();
  final downloadKeepAliveBridge = createDownloadKeepAliveBridge(
    onDiagnostic: recordPlatformDiagnostic,
  );

  runApp(
    ProviderScope(
      observers: [ZakoProviderErrorObserver(logSink)],
      overrides: [
        liveNetworkModeProvider.overrideWithValue(true),
        appPreferencesStoreProvider.overrideWithValue(preferencesStore),
        sourceLineCacheStoreProvider.overrideWithValue(sourceLineCacheStore),
        storageBridgeProvider.overrideWithValue(storageBridge),
        storagePathsProvider.overrideWithValue(storagePaths),
        windowBridgeProvider.overrideWithValue(windowBridge),
        playerKernelFactoryProvider.overrideWith(
          buildProductionPlayerKernelFactory,
        ),
        platformMediaControlBridgeProvider.overrideWithValue(
          mediaControlBridge,
        ),
        platformCapabilitiesBridgeProvider.overrideWithValue(
          capabilitiesBridge,
        ),
        downloadKeepAliveBridgeProvider.overrideWithValue(
          downloadKeepAliveBridge,
        ),
        zakoLogSinkProvider.overrideWithValue(logSink),
        zakoDatabaseProvider.overrideWithValue(database),
        favoritesRepositoryProvider.overrideWithValue(
          DriftFavoritesRepository(database),
        ),
        downloadsRepositoryProvider.overrideWithValue(
          DriftDownloadsRepository(database),
        ),
        historyRepositoryProvider.overrideWithValue(
          DriftHistoryRepository(
            database,
            onLog: recordBootstrapDiagnostic,
          ),
        ),
      ],
      child: const ZakoViewerApp(),
    ),
  );
}
