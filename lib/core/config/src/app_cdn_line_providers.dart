import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'app_settings_state.dart';

/// Tracks exact CDN/stream line names observed for the active source in session.
class ObservedCdnLineNamesNotifier extends Notifier<List<String>> {
  @override
  List<String> build() {
    final activeSource = ref.watch(settingsProvider.select((s) => s.activeSourceId));
    return ref.watch(sourceLineCacheProvider.select((m) => m[activeSource] ?? const []));
  }

  void updateNames(List<String> names, {String? sourceId}) {
    final targetSource = (sourceId != null && sourceId.trim().isNotEmpty)
        ? sourceId.trim()
        : ref.read(settingsProvider).activeSourceId;
    ref.read(sourceLineCacheProvider.notifier).recordLines(targetSource, names);
  }
}

final observedCdnLineNamesProvider =
    NotifierProvider<ObservedCdnLineNamesNotifier, List<String>>(
      ObservedCdnLineNamesNotifier.new,
    );

/// Tracks the number of CDN lines resolved for the active/last video in session.
class ObservedCdnLineCountNotifier extends Notifier<int> {
  @override
  int build() => ref.watch(observedCdnLineNamesProvider).length;

  void updateCount(int count, {String? sourceId}) {
    if (count <= 0) return;
    final targetSource = (sourceId != null && sourceId.trim().isNotEmpty)
        ? sourceId.trim()
        : ref.read(settingsProvider).activeSourceId;
    if (targetSource != 'cosav') return;
    final current = ref.read(sourceLineCacheProvider)[targetSource] ?? const [];
    if (current.length != count) {
      ref.read(sourceLineCacheProvider.notifier).recordLines(
        targetSource,
        [for (var i = 0; i < count; i++) '线路 ${i + 1}'],
      );
    }
  }
}

final observedCdnLineCountProvider =
    NotifierProvider<ObservedCdnLineCountNotifier, int>(
      ObservedCdnLineCountNotifier.new,
    );

/// Per-source CDN line dropdown labels resolved from cached lines for [sourceId].
final sourceLinesForProvider = Provider.family<List<String>, String>((ref, sourceId) {
  final normalized = sourceId.trim().isEmpty ? 'cosav' : sourceId.trim();
  final cached = ref.watch(sourceLineCacheProvider.select((m) => m[normalized]));
  if (cached != null && cached.isNotEmpty) return cached;
  final preferred = ref.watch(
    settingsProvider.select((s) => s.preferredNodeForSource(normalized)),
  );
  if (preferred.isNotEmpty) {
    return List<String>.unmodifiable([preferred]);
  }
  return normalized == 'cosav' ? const ['线路 1'] : const [];
});

/// Dynamically builds CDN line dropdown labels for the currently active data source.
final dynamicCdnLineOptionsProvider = Provider<List<String>>((ref) {
  final activeSource = ref.watch(settingsProvider.select((s) => s.activeSourceId));
  return ref.watch(sourceLinesForProvider(activeSource));
});

/// Convenience selector watched by privacy-aware video cards.
final coverBlurEnabledProvider = Provider<bool>(
  (ref) => ref.watch(settingsProvider.select((s) => s.coverBlurEnabled)),
);

/// Convenience selector indicating whether media unlock mode is active.
final isAppUnlockedProvider = Provider<bool>(
  (ref) => ref.watch(
    settingsProvider.select((s) => s.cosAvUnlocked && !s.msnModeEnabled),
  ),
);

/// Convenience selector indicating whether the user has ever unlocked media mode.
final hasEverUnlockedProvider = Provider<bool>(
  (ref) => ref.watch(settingsProvider.select((s) => s.cosAvUnlocked)),
);

/// Controls whether the player hides the desktop custom title bar in fullscreen.
class FullscreenPlayerModeNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setFullscreen(bool value) {
    if (!ref.mounted) return;
    if (state != value) {
      state = value;
    }
  }
}

final fullscreenPlayerModeProvider =
    NotifierProvider<FullscreenPlayerModeNotifier, bool>(
      FullscreenPlayerModeNotifier.new,
    );
