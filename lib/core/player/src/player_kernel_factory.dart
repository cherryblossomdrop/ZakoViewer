import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'media_kit_player_kernel.dart';
import 'system_player_kernel.dart';

/// Returns the diagnostic engine identifier emitted in `PlayerKernel: open`.
String resolvePlayerKernelEngineId(PlayerKernel kernel) =>
    kernel is SystemPlayerKernel ? SystemPlayerKernel.kEngineId : 'libmpv';

/// Returns the diagnostic log tag for forwarded messages from [kernel].
String resolvePlayerKernelLogTag(PlayerKernel kernel) =>
    kernel is SystemPlayerKernel ? SystemPlayerKernel.kLogTag : 'Libmpv';

/// Creates the configured [PlayerKernel] for the active platform.
///
/// Only instantiates [SystemPlayerKernel] on Android when the user explicitly
/// selects the system engine option; all other cases use [MediaKitPlayerKernel].
PlayerKernel createConfiguredPlayerKernel({
  required String configuredEngine,
  @visibleForTesting bool? isAndroidOverride,
  PlayerKernel Function()? createMediaKitKernel,
  PlayerKernel Function()? createSystemKernel,
}) {
  final isAndroid = isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
  if (isAndroid && isSystemPlayerEngine(configuredEngine)) {
    return (createSystemKernel ?? SystemPlayerKernel.new)();
  }
  return (createMediaKitKernel ?? MediaKitPlayerKernel.new)();
}

/// Builds the production [PlayerKernelFactory] wired into `main.dart`.
PlayerKernelFactory buildProductionPlayerKernelFactory(Ref ref) => () {
  final normalized = normalizePlayerEngineForPlatform(
    ref.read(settingsProvider).defaultEngine,
    ref.read(effectivePlayerEnginesProvider),
  );
  return createConfiguredPlayerKernel(configuredEngine: normalized);
};

/// Lazy player kernel factory; `null` by default so widget tests stay hermetic
/// and never load native `libmpv` libraries. Overridden in production `main.dart`.
final playerKernelFactoryProvider = Provider<PlayerKernelFactory?>(
  (ref) => null,
);
