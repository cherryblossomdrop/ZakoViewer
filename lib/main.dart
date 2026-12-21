import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'core/player/player_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';

String _summarizeErrorStack(StackTrace? stack, {int maxFrames = 6}) {
  if (stack == null) return '';
  final lines = stack
      .toString()
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .take(maxFrames)
      .toList();
  return lines.join(' | ');
}

final class _ZakoProviderErrorObserver extends ProviderObserver {
  _ZakoProviderErrorObserver(this._logSink);

  final FileLogSink _logSink;

  @override
  void providerDidFail(
    ProviderObserverContext context,
    Object error,
    StackTrace stackTrace,
  ) {
    final providerName =
        context.provider.name ?? context.provider.runtimeType.toString();
    final msg = formatLogFields({
      'provider': providerName,
      'errorType': error.runtimeType,
      'error': error,
      'stack': _summarizeErrorStack(stackTrace),
    });
    unawaited(
      _logSink.append(
        LogRecord.now(level: 'ERROR', tag: 'ProviderError', message: msg),
      ),
    );
  }
}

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

  final prevFlutterOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    final msg = formatLogFields({
      'source': 'FlutterError',
      'library': details.library,
      'context': details.context?.toDescription(),
      'errorType': details.exception.runtimeType,
      'error': details.exceptionAsString(),
      'stack': _summarizeErrorStack(details.stack),
    });
    unawaited(
      logSink.append(
        LogRecord.now(level: 'ERROR', tag: 'GlobalError', message: msg),
      ),
    );
    if (prevFlutterOnError != null) {
      prevFlutterOnError(details);
    } else {
      FlutterError.presentError(details);
    }
  };

  final prevPlatformOnError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    final msg = formatLogFields({
      'source': 'PlatformDispatcher',
      'errorType': error.runtimeType,
      'error': error,
      'stack': _summarizeErrorStack(stack),
    });
    unawaited(
      logSink.append(
        LogRecord.now(level: 'ERROR', tag: 'GlobalError', message: msg),
      ),
    );
    return prevPlatformOnError?.call(error, stack) ?? false;
  };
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

  final sourceLineCacheStore = FileSourceLineCacheStore(
    configDir: storagePaths.configDir,
    legacyCacheDir: storagePaths.cacheDir,
    onDiagnostic: recordBootstrapDiagnostic,
  );
  await sourceLineCacheStore.load();

  // Lazy database initialization: zero synchronous SQLite I/O at startup.
  final database = ZakoDatabase.lazyFile(storagePaths.dbDir);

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
  final mediaControlBridge = createPlatformMediaControlBridge();
  final downloadKeepAliveBridge = createDownloadKeepAliveBridge(
    onDiagnostic: recordPlatformDiagnostic,
  );

  runApp(
    ProviderScope(
      observers: [_ZakoProviderErrorObserver(logSink)],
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
