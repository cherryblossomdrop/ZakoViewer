import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../cdn/source_line_cache.dart';
import '../cover/cover_cache_manager.dart';
import '../logger/zako_logger.dart';
import '../platform/platform_capabilities_bridge.dart';
import '../platform/platform_providers.dart';

export '../cdn/source_line_cache.dart'
    show
        FileSourceLineCacheStore,
        InMemorySourceLineCacheStore,
        SourceLineCacheNotifier,
        SourceLineCacheStore,
        fetchingSourceLinesProvider,
        resolveVideoSourceId,
        sourceLineCacheProvider,
        sourceLineCacheStoreProvider;
export 'app_cdn_line_providers.dart';

const List<String> kPlayerEngineOptions = ['libmpv (推荐)', '系统内核 (省电)'];

/// Platform-filtered hardware decoding options for the active OS.
final effectiveHwDecModesProvider = Provider<List<String>>(
  (ref) => ref.watch(platformCapabilitiesBridgeProvider).supportedHwDecModes,
);

/// Immutable application settings state shared across settings pages and runtime.
@immutable
class AppSettingsState {
  const AppSettingsState({
    this.dynamicColor = true,
    this.customSeedColor,
    this.appIconStyle = 'color',
    this.appIconFollowTheme = false,
    this.coverBlurEnabled = false,
    this.incognitoMode = false,
    this.longPressShareUnlocked = false,
    this.sfwCipherShare = true,
    this.shareIncludeTitle = true,
    this.defaultEngine = 'libmpv (推荐)',
    this.hwDecMode = 'auto-safe',
    this.longPressSpeed = 2.0,
    this.doubleTapPause = true,
    this.swipeBrightnessVolume = true,
    this.externalPlayerName = '系统默认',
    this.cosAvUnlocked = false,
    this.msnModeEnabled = false,
    this.cosAvEnabled = false,
    this.autoCdnRoute = true,
    this.preferredCdnNode = '线路 1',
    this.preferredCdnNodeBySource = const {},
    this.downloadThreads = 16,
    this.customDownloadDir = '',
    this.cacheSizeLabel = '',
    this.activeSourceId = 'cosav',
    this.javGuruEnabled = true,
    this.sourceCookies = const {},
    this.sourceUserAgents = const {},
    this.optimalDownloadThreadsBySource = const {},
    this.sfwBookmarkedArticleIds = const [],
    this.sfwReadHistoryIds = const [],
  });

  final bool dynamicColor;
  final int? customSeedColor;
  final String appIconStyle;
  final bool appIconFollowTheme;
  final bool coverBlurEnabled;
  final bool incognitoMode;
  final bool longPressShareUnlocked;
  final bool sfwCipherShare;
  final bool shareIncludeTitle;
  final String defaultEngine;
  final String hwDecMode;
  final double longPressSpeed;
  final bool doubleTapPause;
  final bool swipeBrightnessVolume;
  final String externalPlayerName;
  final bool cosAvUnlocked;
  final bool msnModeEnabled;
  final bool cosAvEnabled;
  final bool autoCdnRoute;
  final String preferredCdnNode;
  final Map<String, String> preferredCdnNodeBySource;
  final int downloadThreads;
  final String customDownloadDir;
  final String cacheSizeLabel;
  final String activeSourceId;
  final bool javGuruEnabled;
  final Map<String, String> sourceCookies;
  final Map<String, String> sourceUserAgents;
  final Map<String, int> optimalDownloadThreadsBySource;
  final List<String> sfwBookmarkedArticleIds;
  final List<String> sfwReadHistoryIds;

  String preferredNodeForSource(String sourceId) {
    final normalized = sourceId.trim();
    final mapped = preferredCdnNodeBySource[normalized]?.trim();
    if (mapped != null && mapped.isNotEmpty) return mapped;
    if (normalized == activeSourceId && preferredCdnNode.trim().isNotEmpty) {
      return preferredCdnNode.trim();
    }
    return '线路 1';
  }

  AppSettingsState copyWith({
    bool? dynamicColor,
    int? customSeedColor,
    bool clearCustomSeedColor = false,
    String? appIconStyle,
    bool? appIconFollowTheme,
    bool? coverBlurEnabled,
    bool? incognitoMode,
    bool? longPressShareUnlocked,
    bool? sfwCipherShare,
    bool? shareIncludeTitle,
    String? defaultEngine,
    String? hwDecMode,
    double? longPressSpeed,
    bool? doubleTapPause,
    bool? swipeBrightnessVolume,
    String? externalPlayerName,
    bool? cosAvUnlocked,
    bool? msnModeEnabled,
    bool? cosAvEnabled,
    bool? autoCdnRoute,
    String? preferredCdnNode,
    Map<String, String>? preferredCdnNodeBySource,
    int? downloadThreads,
    String? customDownloadDir,
    String? cacheSizeLabel,
    String? activeSourceId,
    bool? javGuruEnabled,
    Map<String, String>? sourceCookies,
    Map<String, String>? sourceUserAgents,
    Map<String, int>? optimalDownloadThreadsBySource,
    List<String>? sfwBookmarkedArticleIds,
    List<String>? sfwReadHistoryIds,
  }) {
    return AppSettingsState(
      dynamicColor: dynamicColor ?? this.dynamicColor,
      customSeedColor: clearCustomSeedColor
          ? null
          : (customSeedColor ?? this.customSeedColor),
      appIconStyle: appIconStyle ?? this.appIconStyle,
      appIconFollowTheme: appIconFollowTheme ?? this.appIconFollowTheme,
      coverBlurEnabled: coverBlurEnabled ?? this.coverBlurEnabled,
      incognitoMode: incognitoMode ?? this.incognitoMode,
      longPressShareUnlocked:
          longPressShareUnlocked ?? this.longPressShareUnlocked,
      sfwCipherShare: sfwCipherShare ?? this.sfwCipherShare,
      shareIncludeTitle: shareIncludeTitle ?? this.shareIncludeTitle,
      defaultEngine: defaultEngine ?? this.defaultEngine,
      hwDecMode: hwDecMode ?? this.hwDecMode,
      longPressSpeed: longPressSpeed ?? this.longPressSpeed,
      doubleTapPause: doubleTapPause ?? this.doubleTapPause,
      swipeBrightnessVolume:
          swipeBrightnessVolume ?? this.swipeBrightnessVolume,
      externalPlayerName: externalPlayerName ?? this.externalPlayerName,
      cosAvUnlocked: cosAvUnlocked ?? this.cosAvUnlocked,
      msnModeEnabled: msnModeEnabled ?? this.msnModeEnabled,
      cosAvEnabled: cosAvEnabled ?? this.cosAvEnabled,
      autoCdnRoute: autoCdnRoute ?? this.autoCdnRoute,
      preferredCdnNode: preferredCdnNode ?? this.preferredCdnNode,
      preferredCdnNodeBySource:
          preferredCdnNodeBySource ?? this.preferredCdnNodeBySource,
      downloadThreads: downloadThreads ?? this.downloadThreads,
      customDownloadDir: customDownloadDir ?? this.customDownloadDir,
      cacheSizeLabel: cacheSizeLabel ?? this.cacheSizeLabel,
      activeSourceId: activeSourceId ?? this.activeSourceId,
      javGuruEnabled: javGuruEnabled ?? this.javGuruEnabled,
      sourceCookies: sourceCookies ?? this.sourceCookies,
      sourceUserAgents: sourceUserAgents ?? this.sourceUserAgents,
      optimalDownloadThreadsBySource:
          optimalDownloadThreadsBySource ?? this.optimalDownloadThreadsBySource,
      sfwBookmarkedArticleIds:
          sfwBookmarkedArticleIds ?? this.sfwBookmarkedArticleIds,
      sfwReadHistoryIds: sfwReadHistoryIds ?? this.sfwReadHistoryIds,
    );
  }
}

class AppSettingsNotifier extends Notifier<AppSettingsState> {
  @override
  AppSettingsState build() {
    final prefs = ref.watch(appPreferencesStoreProvider).current.settings;
    final supported = ref
        .watch(platformCapabilitiesBridgeProvider)
        .supportedHwDecModes;
    if (supported.isNotEmpty && !supported.contains(prefs.hwDecMode)) {
      return prefs.copyWith(hwDecMode: supported.first);
    }
    return prefs;
  }

  void _commit(AppSettingsState next) {
    state = next;
    unawaited(ref.read(appPreferencesStoreProvider).saveSettings(next));
  }

  void setDynamicColor(bool value) {
    if (!ref
        .read(platformCapabilitiesBridgeProvider)
        .supportsThemeColorCustomization) {
      return;
    }
    _commit(state.copyWith(dynamicColor: value));
    _syncLauncherIconIfNeeded();
  }

  void setCustomSeedColor(int? argb) {
    if (!ref
        .read(platformCapabilitiesBridgeProvider)
        .supportsThemeColorCustomization) {
      return;
    }
    if (argb == null) {
      _commit(state.copyWith(clearCustomSeedColor: true, dynamicColor: true));
    } else {
      _commit(state.copyWith(customSeedColor: argb, dynamicColor: false));
    }
    _syncLauncherIconIfNeeded();
  }

  void setAppIconStyle(String style) {
    if (!ref
        .read(platformCapabilitiesBridgeProvider)
        .supportsDynamicLauncherIcon) {
      return;
    }
    final normalized = style == 'monet_line' ? 'monet_line' : 'color';
    _commit(state.copyWith(appIconStyle: normalized));
    _syncLauncherIconIfNeeded(force: true);
  }

  void setAppIconFollowTheme(bool value) {
    if (!ref
        .read(platformCapabilitiesBridgeProvider)
        .supportsDynamicLauncherIcon) {
      return;
    }
    _commit(state.copyWith(appIconFollowTheme: value));
    _syncLauncherIconIfNeeded(force: true);
  }

  void _syncLauncherIconIfNeeded({bool force = false}) {
    final bridge = ref.read(platformCapabilitiesBridgeProvider);
    if (!bridge.supportsDynamicLauncherIcon) return;
    if (!force && !state.appIconFollowTheme) return;
    unawaited(
      bridge.syncLauncherIcon(
        iconStyle: state.appIconStyle,
        followTheme: state.appIconFollowTheme,
        seedColorArgb: state.dynamicColor ? null : state.customSeedColor,
      ),
    );
  }

  void setCoverBlurEnabled(bool value) =>
      _commit(state.copyWith(coverBlurEnabled: value));

  void setIncognitoMode(bool value) =>
      _commit(state.copyWith(incognitoMode: value));

  void setLongPressShareUnlocked(bool value) =>
      _commit(state.copyWith(longPressShareUnlocked: value));

  void setSfwCipherShare(bool value) =>
      _commit(state.copyWith(sfwCipherShare: value));

  void setShareIncludeTitle(bool value) =>
      _commit(state.copyWith(shareIncludeTitle: value));

  void setDefaultEngine(String value) =>
      _commit(state.copyWith(defaultEngine: value));

  void setHwDecMode(String value) {
    final supported = ref
        .read(platformCapabilitiesBridgeProvider)
        .supportedHwDecModes;
    _commit(state.copyWith(hwDecMode: normalizeHwDecForPlatform(value, supported)));
  }

  void setLongPressSpeed(double value) =>
      _commit(state.copyWith(longPressSpeed: value));

  void setDoubleTapPause(bool value) =>
      _commit(state.copyWith(doubleTapPause: value));

  void setSwipeBrightnessVolume(bool value) =>
      _commit(state.copyWith(swipeBrightnessVolume: value));

  void setExternalPlayerName(String value) =>
      _commit(state.copyWith(externalPlayerName: value));

  void unlockCosAv() {
    final isFirstUnlock = !state.cosAvUnlocked;
    _commit(
      state.copyWith(
        cosAvUnlocked: true,
        msnModeEnabled: false,
        cosAvEnabled: true,
        longPressShareUnlocked: true,
        coverBlurEnabled: isFirstUnlock ? true : state.coverBlurEnabled,
      ),
    );
  }

  void setMsnModeEnabled(bool value) =>
      _commit(state.copyWith(msnModeEnabled: value));

  void lockToSfwMode() => setMsnModeEnabled(true);

  void setCosAvEnabled(bool value) =>
      _commit(state.copyWith(cosAvEnabled: value));

  void setActiveSourceId(String value) {
    final target = value.trim().isEmpty ? 'cosav' : value.trim();
    final cachedLines = ref.read(sourceLineCacheProvider)[target] ?? const [];
    final mapped = state.preferredCdnNodeBySource[target]?.trim();
    final resolvedPreferred = (mapped != null && mapped.isNotEmpty)
        ? mapped
        : (cachedLines.isNotEmpty ? cachedLines.first : '线路 1');
    _commit(
      state.copyWith(
        activeSourceId: target,
        preferredCdnNode: resolvedPreferred,
      ),
    );
  }

  void setJavGuruEnabled(bool value) =>
      _commit(state.copyWith(javGuruEnabled: value));

  void saveSourceClearance({
    required String sourceId,
    required String cookie,
    String userAgent = '',
  }) {
    if (sourceId.trim().isEmpty) return;
    final nextCookies = Map<String, String>.from(state.sourceCookies)
      ..[sourceId] = cookie;
    final nextUserAgents = userAgent.isNotEmpty
        ? (Map<String, String>.from(state.sourceUserAgents)
            ..[sourceId] = userAgent)
        : null;
    _commit(
      state.copyWith(
        sourceCookies: Map.unmodifiable(nextCookies),
        sourceUserAgents: nextUserAgents != null
            ? Map.unmodifiable(nextUserAgents)
            : null,
      ),
    );
  }

  void clearSourceClearance(String sourceId) {
    final nextCookies = Map<String, String>.from(state.sourceCookies)
      ..remove(sourceId);
    final nextUserAgents = Map<String, String>.from(state.sourceUserAgents)
      ..remove(sourceId);
    _commit(
      state.copyWith(
        sourceCookies: Map.unmodifiable(nextCookies),
        sourceUserAgents: Map.unmodifiable(nextUserAgents),
      ),
    );
  }

  void recordOptimalDownloadThreads(String sourceId, int threads) {
    if (sourceId.trim().isEmpty) return;
    final next = Map<String, int>.from(state.optimalDownloadThreadsBySource)
      ..[sourceId] = threads.clamp(1, 32);
    _commit(
      state.copyWith(optimalDownloadThreadsBySource: Map.unmodifiable(next)),
    );
  }

  void toggleSfwBookmark(String articleId) {
    if (articleId.trim().isEmpty) return;
    final current = state.sfwBookmarkedArticleIds;
    final next = current.contains(articleId)
        ? [for (final id in current) if (id != articleId) id]
        : [articleId, ...current];
    _commit(state.copyWith(sfwBookmarkedArticleIds: List.unmodifiable(next)));
  }

  void recordSfwReadHistory(String articleId) {
    if (state.incognitoMode || articleId.trim().isEmpty) return;
    final next = [
      articleId,
      for (final id in state.sfwReadHistoryIds)
        if (id != articleId) id,
    ];
    final capped = next.length > 100 ? next.sublist(0, 100) : next;
    _commit(state.copyWith(sfwReadHistoryIds: List.unmodifiable(capped)));
  }

  void clearSfwReadHistory() =>
      _commit(state.copyWith(sfwReadHistoryIds: const []));

  void setAutoCdnRoute(bool value) =>
      _commit(state.copyWith(autoCdnRoute: value));

  void setPreferredCdnNode(String value, {String? sourceId}) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    final targetSource = (sourceId != null && sourceId.trim().isNotEmpty)
        ? sourceId.trim()
        : state.activeSourceId;
    final nextMap = Map<String, String>.from(state.preferredCdnNodeBySource)
      ..[targetSource] = trimmed;
    _commit(
      state.copyWith(
        preferredCdnNode:
            targetSource == state.activeSourceId ? trimmed : state.preferredCdnNode,
        preferredCdnNodeBySource: Map.unmodifiable(nextMap),
      ),
    );
  }

  void setDownloadThreads(int value) =>
      _commit(state.copyWith(downloadThreads: value));

  void setCustomDownloadDir(String value) =>
      _commit(state.copyWith(customDownloadDir: value));

  void clearCache() {
    _commit(state.copyWith(cacheSizeLabel: '0 B'));
    unawaited(ref.read(sourceLineCacheProvider.notifier).clearAll());
    final cacheDir = ref.read(storagePathsProvider).cacheDir;
    if (cacheDir.isNotEmpty) {
      unawaited(_clearCacheOnDisk());
    }
    ref.read(logsProvider.notifier).info(
          'CacheManager',
          'Cleared cover, source line cache, and temporary segment cache',
        );
  }

  Future<void> _clearCacheOnDisk() async {
    final manager = ref.read(coverCacheManagerProvider);
    await manager.clearCacheDirectory();
    await refreshCacheSizeLabel();
  }

  Future<void> refreshCacheSizeLabel() async {
    final cacheDir = ref.read(storagePathsProvider).cacheDir;
    if (cacheDir.isEmpty) return;
    final bytes = await ref.read(coverCacheManagerProvider).computeCacheBytes();
    if (!ref.mounted) return;
    _commit(
      state.copyWith(cacheSizeLabel: StorageByteFormatter.formatBytes(bytes)),
    );
  }
}

final settingsProvider = NotifierProvider<AppSettingsNotifier, AppSettingsState>(
  AppSettingsNotifier.new,
);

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
