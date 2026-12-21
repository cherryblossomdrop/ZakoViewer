import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'platform_capabilities_bridge.dart';
import 'platform_download_keep_alive_bridge.dart';
import 'platform_media_control_bridge.dart';
import 'platform_storage_bridge.dart';
import 'platform_window_bridge.dart';

/// Hermetic test isolation flag: `false` by default in tests so seed data stays
/// deterministic and offline; overridden to `true` in production `main.dart`.
final liveNetworkModeProvider = Provider<bool>((ref) => false);

final windowBridgeProvider = Provider<PlatformWindowBridge>(
  (ref) => NoopWindowBridge(),
);

final screenOrientationCoordinatorProvider =
    Provider<ScreenOrientationCoordinator>((ref) {
      final bridge = ref.watch(windowBridgeProvider);
      final coordinator = ScreenOrientationCoordinator(bridge);
      ref.onDispose(coordinator.dispose);
      return coordinator;
    });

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

final platformMediaControlBridgeProvider = Provider<PlatformMediaControlBridge>(
  (ref) => NoopMediaControlBridge(),
);

final platformCapabilitiesBridgeProvider = Provider<PlatformCapabilitiesBridge>(
  (ref) => NoopCapabilitiesBridge(),
);

final downloadKeepAliveBridgeProvider = Provider<DownloadKeepAliveBridge>(
  (ref) => NoopDownloadKeepAliveBridge(),
);
