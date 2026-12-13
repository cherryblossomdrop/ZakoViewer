import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'platform_capabilities_bridge.dart';
import 'platform_media_control_bridge.dart';
import 'platform_storage_bridge.dart';
import 'platform_window_bridge.dart';

export 'package:zako_viewer/core/logger/logger_api.dart' show zakoLogSinkProvider;

/// Hermetic test isolation flag: `false` by default in tests so seed data stays
/// deterministic and offline; overridden to `true` in production `main.dart`.
final liveNetworkModeProvider = Provider<bool>((ref) => false);

final zakoDatabaseProvider = Provider<ZakoDatabase?>((ref) => null);

final appPreferencesStoreProvider = Provider<AppPreferencesStore>(
  (ref) => InMemoryAppPreferencesStore(),
);

final windowBridgeProvider = Provider<PlatformWindowBridge>(
  (ref) => NoopWindowBridge(),
);

final storageBridgeProvider = Provider<PlatformStorageBridge>(
  (ref) => NoopStorageBridge(),
);

final storagePathsProvider = Provider<AppStoragePaths>(
  (ref) => const AppStoragePaths(
    rootDir: '',
    dbDir: '',
    cacheDir: '',
    logsDir: '',
    configDir: '',
  ),
);

/// Lazy player kernel factory; `null` by default so widget tests stay hermetic
/// and never load native `libmpv` libraries. Overridden in production `main.dart`.
final playerKernelFactoryProvider = Provider<PlayerKernelFactory?>(
  (ref) => null,
);

final platformMediaControlBridgeProvider = Provider<PlatformMediaControlBridge>(
  (ref) => NoopMediaControlBridge(),
);

final platformCapabilitiesBridgeProvider = Provider<PlatformCapabilitiesBridge>(
  (ref) => NoopCapabilitiesBridge(),
);
