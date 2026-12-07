import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'core/cdn/source_line_cache.dart';
import 'core/config/app_preferences_store.dart';
import 'core/config/app_version.dart';
import 'core/logger/zako_logger.dart';
import 'core/platform/platform_capabilities_bridge.dart';
import 'core/platform/platform_media_control_bridge.dart';
import 'core/platform/platform_providers.dart';
import 'core/platform/platform_storage_bridge.dart';
import 'core/platform/platform_window_bridge.dart';
import 'core/player/player_kernel_adapter.dart';
import 'data/local/zako_database.dart';
import 'data/repositories/drift_library_repositories.dart';
import 'data/repositories/library_repositories.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final storageBridge = createPlatformStorageBridge();
  final storagePaths = await storageBridge.initialize();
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

  final preferencesStore = FileAppPreferencesStore(
    configDir: storagePaths.configDir,
    onDiagnostic: recordBootstrapDiagnostic,
  );
  final initialPrefs = await preferencesStore.load();

  final sourceLineCacheStore = FileSourceLineCacheStore(
    configDir: storagePaths.configDir,
    legacyCacheDir: storagePaths.cacheDir,
    onDiagnostic: recordBootstrapDiagnostic,
  );
  await sourceLineCacheStore.load();

  // Lazy database initialization: zero synchronous SQLite I/O at startup.
  final database = ZakoDatabase.lazyFile(storagePaths.dbDir);

  final windowBridge = createPlatformWindowBridge(
    onDiagnostic: recordBootstrapDiagnostic,
  );
  await windowBridge.initialize();
  final platformBrightness =
      WidgetsBinding.instance.platformDispatcher.platformBrightness;
  final initialStyle =
      initialPrefs.visualStyle ?? windowBridge.defaultVisualStyle;
  final effectiveBrightness = switch (initialPrefs.themeMode) {
    ThemeMode.light => Brightness.light,
    ThemeMode.dark => Brightness.dark,
    ThemeMode.system => platformBrightness,
  };
  await windowBridge.applyVisualStyle(initialStyle, effectiveBrightness);

  final capabilitiesBridge = createPlatformCapabilitiesBridge(
    portableRootDir: storagePaths.rootDir,
    onDiagnostic: recordBootstrapDiagnostic,
  );
  final mediaControlBridge = createPlatformMediaControlBridge();

  runApp(
    ProviderScope(
      overrides: [
        liveNetworkModeProvider.overrideWithValue(true),
        appPreferencesStoreProvider.overrideWithValue(preferencesStore),
        sourceLineCacheStoreProvider.overrideWithValue(sourceLineCacheStore),
        storageBridgeProvider.overrideWithValue(storageBridge),
        storagePathsProvider.overrideWithValue(storagePaths),
        windowBridgeProvider.overrideWithValue(windowBridge),
        playerKernelFactoryProvider.overrideWithValue(
          MediaKitPlayerKernel.new,
        ),
        platformMediaControlBridgeProvider.overrideWithValue(
          mediaControlBridge,
        ),
        platformCapabilitiesBridgeProvider.overrideWithValue(
          capabilitiesBridge,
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
          DriftHistoryRepository(database),
        ),
      ],
      child: const ZakoViewerApp(),
    ),
  );
}
