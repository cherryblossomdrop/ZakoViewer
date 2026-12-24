import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'app_preferences_store.dart';

const List<String> kPlayerEngineOptions = kAndroidPlayerEngines;

/// Platform-filtered hardware decoding options for the active OS.
final effectiveHwDecModesProvider = Provider<List<String>>(
  (ref) => ref.watch(platformCapabilitiesBridgeProvider).supportedHwDecModes,
);

/// Platform-filtered playback engine options for the active OS.
final effectivePlayerEnginesProvider = Provider<List<String>>(
  (ref) => ref.watch(platformCapabilitiesBridgeProvider).supportedPlayerEngines,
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
    this.autoCreateNomedia = false,
    this.incognitoMode = false,
    this.sfwOnly = false,
    this.longPressShareEnabled = false,
    this.defaultEngine = 'libmpv (推荐)',
    this.hwDecMode = 'auto-safe',
    this.longPressSpeed = 2.0,
    this.doubleTapPause = true,
    this.swipeBrightnessVolume = true,
    this.autoPlayNextEpisode = true,
    this.externalPlayerName = '系统默认',
    this.externalPluginsUnlocked = false,
    this.autoCdnRoute = true,
    this.preferredCdnNode = '',
    this.preferredCdnNodeBySource = const {},
    this.downloadThreads = 16,
    this.customDownloadDir = '',
    this.cacheSizeLabel = '',
    this.activeSourceId = 'msn_news',
    this.sourceCookies = const {},
    this.sourceUserAgents = const {},
    this.sourceClientHints = const {},
    this.networkProxyConfig = const NetworkProxyConfig.direct(),
    this.optimalDownloadThreadsBySource = const {},
    this.sfwBookmarkedArticleIds = const [],
    this.sfwReadHistoryIds = const [],
    this.autoCheckUpdateOnStartup = false,
    this.ignoredUpdateVersion,
  });

  final bool dynamicColor;
  final int? customSeedColor;
  final String appIconStyle;
  final bool appIconFollowTheme;
  final bool coverBlurEnabled;
  final bool autoCreateNomedia;
  final bool incognitoMode;
  final bool sfwOnly;
  final bool longPressShareEnabled;
  final String defaultEngine;
  final String hwDecMode;
  final double longPressSpeed;
  final bool doubleTapPause;
  final bool swipeBrightnessVolume;
  final bool autoPlayNextEpisode;
  final String externalPlayerName;
  final bool externalPluginsUnlocked;
  final bool autoCdnRoute;
  final String preferredCdnNode;
  final Map<String, String> preferredCdnNodeBySource;
  final int downloadThreads;
  final String customDownloadDir;
  final String cacheSizeLabel;
  final String activeSourceId;
  final Map<String, String> sourceCookies;
  final Map<String, String> sourceUserAgents;
  final Map<String, Map<String, String>> sourceClientHints;
  final NetworkProxyConfig networkProxyConfig;
  final Map<String, int> optimalDownloadThreadsBySource;
  final List<String> sfwBookmarkedArticleIds;
  final List<String> sfwReadHistoryIds;
  final bool autoCheckUpdateOnStartup;
  final String? ignoredUpdateVersion;

  String preferredNodeForSource(String sourceId) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty) return '';
    final mapped = preferredCdnNodeBySource[normalized]?.trim();
    if (mapped != null && mapped.isNotEmpty) {
      return mapped;
    }
    if (normalized == activeSourceId && preferredCdnNode.trim().isNotEmpty) {
      return preferredCdnNode.trim();
    }
    return '';
  }

  AppSettingsState copyWith({
    bool? dynamicColor,
    int? customSeedColor,
    bool clearCustomSeedColor = false,
    String? appIconStyle,
    bool? appIconFollowTheme,
    bool? coverBlurEnabled,
    bool? autoCreateNomedia,
    bool? incognitoMode,
    bool? sfwOnly,
    bool? longPressShareEnabled,
    String? defaultEngine,
    String? hwDecMode,
    double? longPressSpeed,
    bool? doubleTapPause,
    bool? swipeBrightnessVolume,
    bool? autoPlayNextEpisode,
    String? externalPlayerName,
    bool? externalPluginsUnlocked,
    bool? autoCdnRoute,
    String? preferredCdnNode,
    Map<String, String>? preferredCdnNodeBySource,
    int? downloadThreads,
    String? customDownloadDir,
    String? cacheSizeLabel,
    String? activeSourceId,
    Map<String, String>? sourceCookies,
    Map<String, String>? sourceUserAgents,
    Map<String, Map<String, String>>? sourceClientHints,
    NetworkProxyConfig? networkProxyConfig,
    Map<String, int>? optimalDownloadThreadsBySource,
    List<String>? sfwBookmarkedArticleIds,
    List<String>? sfwReadHistoryIds,
    bool? autoCheckUpdateOnStartup,
    String? ignoredUpdateVersion,
    bool clearIgnoredUpdateVersion = false,
  }) {
    return AppSettingsState(
      dynamicColor: dynamicColor ?? this.dynamicColor,
      customSeedColor: clearCustomSeedColor
          ? null
          : (customSeedColor ?? this.customSeedColor),
      appIconStyle: appIconStyle ?? this.appIconStyle,
      appIconFollowTheme: appIconFollowTheme ?? this.appIconFollowTheme,
      coverBlurEnabled: coverBlurEnabled ?? this.coverBlurEnabled,
      autoCreateNomedia: autoCreateNomedia ?? this.autoCreateNomedia,
      incognitoMode: incognitoMode ?? this.incognitoMode,
      sfwOnly: sfwOnly ?? this.sfwOnly,
      longPressShareEnabled:
          longPressShareEnabled ?? this.longPressShareEnabled,
      defaultEngine: defaultEngine ?? this.defaultEngine,
      hwDecMode: hwDecMode ?? this.hwDecMode,
      longPressSpeed: longPressSpeed ?? this.longPressSpeed,
      doubleTapPause: doubleTapPause ?? this.doubleTapPause,
      swipeBrightnessVolume:
          swipeBrightnessVolume ?? this.swipeBrightnessVolume,
      autoPlayNextEpisode: autoPlayNextEpisode ?? this.autoPlayNextEpisode,
      externalPlayerName: externalPlayerName ?? this.externalPlayerName,
      externalPluginsUnlocked:
          externalPluginsUnlocked ?? this.externalPluginsUnlocked,
      autoCdnRoute: autoCdnRoute ?? this.autoCdnRoute,
      preferredCdnNode: preferredCdnNode ?? this.preferredCdnNode,
      preferredCdnNodeBySource:
          preferredCdnNodeBySource ?? this.preferredCdnNodeBySource,
      downloadThreads: downloadThreads ?? this.downloadThreads,
      customDownloadDir: customDownloadDir ?? this.customDownloadDir,
      cacheSizeLabel: cacheSizeLabel ?? this.cacheSizeLabel,
      activeSourceId: activeSourceId ?? this.activeSourceId,
      sourceCookies: sourceCookies ?? this.sourceCookies,
      sourceUserAgents: sourceUserAgents ?? this.sourceUserAgents,
      sourceClientHints: sourceClientHints ?? this.sourceClientHints,
      networkProxyConfig: networkProxyConfig ?? this.networkProxyConfig,
      optimalDownloadThreadsBySource:
          optimalDownloadThreadsBySource ?? this.optimalDownloadThreadsBySource,
      sfwBookmarkedArticleIds:
          sfwBookmarkedArticleIds ?? this.sfwBookmarkedArticleIds,
      sfwReadHistoryIds: sfwReadHistoryIds ?? this.sfwReadHistoryIds,
      autoCheckUpdateOnStartup:
          autoCheckUpdateOnStartup ?? this.autoCheckUpdateOnStartup,
      ignoredUpdateVersion: clearIgnoredUpdateVersion
          ? null
          : (ignoredUpdateVersion ?? this.ignoredUpdateVersion),
    );
  }
}

class AppSettingsNotifier extends Notifier<AppSettingsState> {
  String? _preSfwActiveSourceId;

  @override
  AppSettingsState build() {
    final prefs = ref.watch(appPreferencesStoreProvider).current.settings;
    final caps = ref.watch(platformCapabilitiesBridgeProvider);
    final supportedHwDec = caps.supportedHwDecModes;
    final supportedEngines = caps.supportedPlayerEngines;
    final nextHwDec = normalizeHwDecForPlatform(prefs.hwDecMode, supportedHwDec);
    final nextEngine = normalizePlayerEngineForPlatform(
      prefs.defaultEngine,
      supportedEngines,
    );
    NetworkProxyRuntime.setCurrent(prefs.networkProxyConfig);
    if ((supportedHwDec.isNotEmpty && nextHwDec != prefs.hwDecMode) ||
        (supportedEngines.isNotEmpty && nextEngine != prefs.defaultEngine)) {
      return prefs.copyWith(hwDecMode: nextHwDec, defaultEngine: nextEngine);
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

  Future<bool> setAutoCreateNomedia(bool value) async {
    _commit(state.copyWith(autoCreateNomedia: value));
    if (!value) return true;
    return _ensureNomediaInCurrentDir();
  }

  void setIncognitoMode(bool value) =>
      _commit(state.copyWith(incognitoMode: value));

  /// Toggles global hide-only SFW mode without deleting any user data or plugins.
  ///
  /// When turning ON while an NSFW source is active, remembers the prior
  /// `activeSourceId` in session memory and optionally switches to [fallbackSfwSourceId].
  /// When turning OFF in the same session, restores the remembered source ID.
  void setSfwOnly(
    bool value, {
    bool currentSourceIsNsfw = false,
    String? fallbackSfwSourceId,
  }) {
    if (state.sfwOnly == value) return;
    if (value) {
      String? nextActiveId;
      if (currentSourceIsNsfw) {
        _preSfwActiveSourceId = state.activeSourceId;
        final fallback = fallbackSfwSourceId?.trim() ?? '';
        if (fallback.isNotEmpty) {
          nextActiveId = fallback;
        }
      }
      _commit(
        state.copyWith(
          sfwOnly: true,
          activeSourceId: nextActiveId ?? state.activeSourceId,
        ),
      );
    } else {
      final restored = _preSfwActiveSourceId;
      _preSfwActiveSourceId = null;
      _commit(
        state.copyWith(
          sfwOnly: false,
          activeSourceId: (restored != null && restored.trim().isNotEmpty)
              ? restored
              : state.activeSourceId,
        ),
      );
    }
    ref.read(logsProvider.notifier).info(
      'Privacy',
      'Global SFW Only mode ${value ? "enabled" : "disabled"}',
    );
  }

  void setLongPressShareEnabled(bool value) =>
      _commit(state.copyWith(longPressShareEnabled: value));

  void setDefaultEngine(String value) {
    final supported = ref
        .read(platformCapabilitiesBridgeProvider)
        .supportedPlayerEngines;
    _commit(
      state.copyWith(
        defaultEngine: normalizePlayerEngineForPlatform(value, supported),
      ),
    );
  }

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

  void setAutoPlayNextEpisode(bool value) =>
      _commit(state.copyWith(autoPlayNextEpisode: value));

  void setExternalPlayerName(String value) =>
      _commit(state.copyWith(externalPlayerName: value));

  /// Persistently unlocks external JS plugin import UI after 5-tap gesture.
  void unlockExternalPlugins() {
    if (state.externalPluginsUnlocked) return;
    _commit(state.copyWith(externalPluginsUnlocked: true));
  }

  /// Persists whether startup silently checks GitHub for a newer stable release.
  void setAutoCheckUpdateOnStartup(bool value) =>
      _commit(state.copyWith(autoCheckUpdateOnStartup: value));

  /// Persists the version string ignored by silent startup update checks.
  void setIgnoredUpdateVersion(String? version) {
    final trimmed = version?.trim() ?? '';
    if (trimmed.isEmpty) {
      _commit(state.copyWith(clearIgnoredUpdateVersion: true));
    } else {
      _commit(state.copyWith(ignoredUpdateVersion: trimmed));
    }
  }

  void setActiveSourceId(
    String value, {
    List<String> cachedLines = const [],
  }) {
    final target = value.trim().isEmpty ? 'msn_news' : value.trim();
    final mapped = state.preferredNodeForSource(target);
    final resolvedPreferred =
        (mapped.isNotEmpty &&
                (cachedLines.isEmpty || cachedLines.contains(mapped)))
            ? mapped
            : (cachedLines.isNotEmpty ? cachedLines.first : '');
    final prevSource = state.activeSourceId;
    _commit(
      state.copyWith(
        activeSourceId: target,
        preferredCdnNode: resolvedPreferred,
      ),
    );
    if (prevSource != target) {
      ref.read(logsProvider.notifier).info(
        'DataSource',
        'Switched active source $prevSource -> $target (preferredNode=${resolvedPreferred.isEmpty ? "auto" : resolvedPreferred})',
      );
    }
  }

  void saveSourceClearance({
    required String sourceId,
    required String cookie,
    String userAgent = '',
    Map<String, String> clientHints = const {},
  }) {
    if (sourceId.trim().isEmpty) return;
    final nextCookies = Map<String, String>.from(state.sourceCookies)
      ..[sourceId] = cookie;
    final nextUserAgents = userAgent.isNotEmpty
        ? (Map<String, String>.from(state.sourceUserAgents)
            ..[sourceId] = userAgent)
        : null;
    final nextClientHints = clientHints.isNotEmpty
        ? (Map<String, Map<String, String>>.from(state.sourceClientHints)
            ..[sourceId] = Map<String, String>.unmodifiable(clientHints))
        : null;
    _commit(
      state.copyWith(
        sourceCookies: Map.unmodifiable(nextCookies),
        sourceUserAgents: nextUserAgents != null
            ? Map.unmodifiable(nextUserAgents)
            : null,
        sourceClientHints: nextClientHints != null
            ? Map.unmodifiable(nextClientHints)
            : null,
      ),
    );
  }

  void clearSourceClearance(String sourceId) {
    final nextCookies = Map<String, String>.from(state.sourceCookies)
      ..remove(sourceId);
    final nextUserAgents = Map<String, String>.from(state.sourceUserAgents)
      ..remove(sourceId);
    final nextClientHints =
        Map<String, Map<String, String>>.from(state.sourceClientHints)
          ..remove(sourceId);
    _commit(
      state.copyWith(
        sourceCookies: Map.unmodifiable(nextCookies),
        sourceUserAgents: Map.unmodifiable(nextUserAgents),
        sourceClientHints: Map.unmodifiable(nextClientHints),
      ),
    );
  }

  /// Persists and immediately activates [config] across Dart HTTP clients,
  /// `libmpv`, `LocalStreamProxy`, and platform WebView proxy controllers.
  Future<void> setNetworkProxyConfig(NetworkProxyConfig config) async {
    final normalized = config.isValid ? config : const NetworkProxyConfig.direct();
    NetworkProxyRuntime.setCurrent(normalized);
    _commit(state.copyWith(networkProxyConfig: normalized));
    final caps = ref.read(platformCapabilitiesBridgeProvider);
    if (normalized.mode == NetworkProxyMode.system) {
      final detected = await caps.resolveSystemHttpProxy();
      NetworkProxyRuntime.setPlatformSystemProxy(detected);
    } else {
      NetworkProxyRuntime.setPlatformSystemProxy(null);
    }
    await caps.syncWebViewProxy(
      mode: normalized.mode.name,
      proxyUrl: normalized.httpProxyUrl,
    );
    if (!ref.mounted) return;
    ref.read(logsProvider.notifier).info(
      'NetworkProxy',
      'Updated proxy policy: ${normalized.redactedSummary}',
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

  Future<bool> setCustomDownloadDir(String value) async {
    _commit(state.copyWith(customDownloadDir: value));
    if (!state.autoCreateNomedia) return true;
    return _ensureNomediaInCurrentDir(overrideCustomDir: value);
  }

  Future<bool> _ensureNomediaInCurrentDir({String? overrideCustomDir}) async {
    final logs = ref.read(logsProvider.notifier);
    final customDir = (overrideCustomDir ?? state.customDownloadDir).trim();
    final paths = ref.read(storagePathsProvider);
    final targetDir = customDir.isNotEmpty
        ? customDir
        : (paths.defaultDownloadsDir.trim().isNotEmpty
              ? paths.defaultDownloadsDir.trim()
              : (paths.cacheDir.trim().isNotEmpty
                    ? path.join(paths.cacheDir.trim(), 'downloads')
                    : ''));
    if (targetDir.isEmpty) {
      logs.warn(
        'NomediaGuard',
        'Skipped creating .nomedia because no active download directory is configured',
      );
      return false;
    }
    return ensureNomediaFile(
      targetDir,
      onLog: (level, tag, message) => logs.appendLog(level.label, tag, message),
    );
  }

  void clearCache() {
    unawaited(clearCacheAsync());
  }

  Future<int> clearCacheAsync() {
    _commit(state.copyWith(cacheSizeLabel: '0 B'));
    ref.read(logsProvider.notifier).info(
          'CacheManager',
          'Cleared cover and temporary segment cache (preserved per-source line configs)',
        );
    final cacheDir = ref.read(storagePathsProvider).cacheDir;
    if (cacheDir.isEmpty) return Future<int>.value(0);
    return _clearCacheOnDisk();
  }

  Future<int> _clearCacheOnDisk() async {
    final manager = ref.read(coverCacheManagerProvider);
    await manager.clearCacheDirectory();
    await purgePickedFileCache(
      cacheDir: ref.read(storagePathsProvider).cacheDir,
    );
    return refreshCacheSizeLabel();
  }

  Future<int> refreshCacheSizeLabel() async {
    final cacheDir = ref.read(storagePathsProvider).cacheDir;
    if (cacheDir.isEmpty) return 0;
    final bytes = await ref.read(coverCacheManagerProvider).computeCacheBytes();
    if (!ref.mounted) return bytes;
    _commit(
      state.copyWith(cacheSizeLabel: StorageByteFormatter.formatBytes(bytes)),
    );
    return bytes;
  }
}

final settingsProvider = NotifierProvider<AppSettingsNotifier, AppSettingsState>(
  AppSettingsNotifier.new,
);

/// Convenience selector watched by privacy-aware video cards.
final coverBlurEnabledProvider = Provider<bool>(
  (ref) => ref.watch(settingsProvider.select((s) => s.coverBlurEnabled)),
);

/// Global hide-only SFW mode selector.
final sfwOnlyEnabledProvider = Provider<bool>(
  (ref) => ref.watch(settingsProvider.select((s) => s.sfwOnly)),
);

/// Read-only selector gating external JS plugin installation UI.
final externalPluginsUnlockedProvider = Provider<bool>(
  (ref) => ref.watch(settingsProvider.select((s) => s.externalPluginsUnlocked)),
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
