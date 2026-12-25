import 'package:flutter/foundation.dart';
import 'package:zako_viewer/core/network/network_api.dart';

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
