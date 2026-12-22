import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'app_settings_state.dart';

/// Returns whether [raw] is a legacy hardcoded region node name that must be filtered.
bool isLegacyRegionCdnName(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return true;
  final upper = trimmed.toUpperCase();
  return const {'HK', 'JP', 'SG', 'US', 'AUTO'}.contains(upper) ||
      RegExp(r'\b(HK|JP|SG|US)-\d+').hasMatch(upper) ||
      trimmed.contains('节点');
}

/// Immutable snapshot of user visual & application preferences persisted on disk.
@immutable
class AppPreferencesSnapshot {
  const AppPreferencesSnapshot({
    this.visualStyle,
    this.themeMode = ThemeMode.system,
    this.settings = const AppSettingsState(),
  });

  final AppVisualStyle? visualStyle;
  final ThemeMode themeMode;
  final AppSettingsState settings;

  AppPreferencesSnapshot copyWith({
    AppVisualStyle? visualStyle,
    bool clearVisualStyle = false,
    ThemeMode? themeMode,
    AppSettingsState? settings,
  }) {
    return AppPreferencesSnapshot(
      visualStyle: clearVisualStyle ? null : (visualStyle ?? this.visualStyle),
      themeMode: themeMode ?? this.themeMode,
      settings: settings ?? this.settings,
    );
  }

  Map<String, Object?> toJson() => {
    'visualStyle': visualStyle?.name,
    'themeMode': themeMode.name,
    'settings': {
      'dynamicColor': settings.dynamicColor,
      'customSeedColor': settings.customSeedColor,
      'appIconStyle': settings.appIconStyle,
      'appIconFollowTheme': settings.appIconFollowTheme,
      'coverBlurEnabled': settings.coverBlurEnabled,
      'autoCreateNomedia': settings.autoCreateNomedia,
      'incognitoMode': settings.incognitoMode,
      'sfwOnly': settings.sfwOnly,
      'longPressShareEnabled': settings.longPressShareEnabled,
      'defaultEngine': settings.defaultEngine,
      'hwDecMode': settings.hwDecMode,
      'longPressSpeed': settings.longPressSpeed,
      'doubleTapPause': settings.doubleTapPause,
      'swipeBrightnessVolume': settings.swipeBrightnessVolume,
      'autoPlayNextEpisode': settings.autoPlayNextEpisode,
      'externalPlayerName': settings.externalPlayerName,
      'externalPluginsUnlocked': settings.externalPluginsUnlocked,
      'autoCdnRoute': settings.autoCdnRoute,
      'preferredCdnNode': settings.preferredCdnNode,
      'preferredCdnNodeBySource': settings.preferredCdnNodeBySource,
      'downloadThreads': settings.downloadThreads,
      'customDownloadDir': settings.customDownloadDir,
      'cacheSizeLabel': settings.cacheSizeLabel,
      'activeSourceId': settings.activeSourceId,
      'sourceCookies': settings.sourceCookies,
      'sourceUserAgents': settings.sourceUserAgents,
      'sourceClientHints': settings.sourceClientHints,
      'networkProxyConfig': settings.networkProxyConfig.toJson(),
      'optimalDownloadThreadsBySource': settings.optimalDownloadThreadsBySource,
      'sfwBookmarkedArticleIds': settings.sfwBookmarkedArticleIds,
      'sfwReadHistoryIds': settings.sfwReadHistoryIds,
      'autoCheckUpdateOnStartup': settings.autoCheckUpdateOnStartup,
      'ignoredUpdateVersion': settings.ignoredUpdateVersion,
    },
  };

  factory AppPreferencesSnapshot.fromJson(Map<String, Object?> json) {
    final styleName = json['visualStyle'] as String?;
    final parsedStyle = styleName == null
        ? null
        : AppVisualStyle.values
              .where((value) => value.name == styleName)
              .firstOrNull;
    final themeModeName = json['themeMode'] as String?;
    final parsedThemeMode =
        ThemeMode.values
            .where((value) => value.name == themeModeName)
            .firstOrNull ??
        ThemeMode.system;

    final rawSettings = json['settings'];
    final settingsMap = rawSettings is Map
        ? <String, Object?>{
            for (final entry in rawSettings.entries)
              if (entry.key is String) entry.key as String: entry.value,
          }
        : const <String, Object?>{};

    const defaults = AppSettingsState();
    bool boolOr(String key, bool fallback) =>
        settingsMap[key] is bool ? settingsMap[key]! as bool : fallback;
    String stringOr(String key, String fallback) =>
        settingsMap[key] is String ? settingsMap[key]! as String : fallback;
    double doubleOr(String key, double fallback) =>
        settingsMap[key] is num
            ? (settingsMap[key]! as num).toDouble()
            : fallback;
    int intOr(String key, int fallback) =>
        settingsMap[key] is num ? (settingsMap[key]! as num).toInt() : fallback;
    Map<String, String> stringMapOr(String key) {
      final raw = settingsMap[key];
      if (raw is! Map) return const {};
      return Map<String, String>.unmodifiable({
        for (final entry in raw.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      });
    }

    Map<String, Map<String, String>> nestedStringMapOr(String key) {
      final raw = settingsMap[key];
      if (raw is! Map) return const {};
      final out = <String, Map<String, String>>{};
      for (final entry in raw.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        final inner = <String, String>{};
        for (final sub in (entry.value as Map).entries) {
          if (sub.key is String && sub.value is String) {
            inner[sub.key as String] = sub.value as String;
          }
        }
        if (inner.isNotEmpty) {
          out[entry.key as String] = Map<String, String>.unmodifiable(inner);
        }
      }
      return Map<String, Map<String, String>>.unmodifiable(out);
    }

    Map<String, int> intMapOr(String key) {
      final raw = settingsMap[key];
      if (raw is! Map) return const {};
      return Map<String, int>.unmodifiable({
        for (final entry in raw.entries)
          if (entry.key is String && entry.value is num)
            entry.key as String: (entry.value as num).toInt(),
      });
    }

    List<String> stringListOr(String key) {
      final raw = settingsMap[key];
      if (raw is! List) return const [];
      return List<String>.unmodifiable(raw.whereType<String>());
    }

    final rawSeed = settingsMap['customSeedColor'];
    final rawIconStyle = stringOr('appIconStyle', defaults.appIconStyle);
    final normalizedIconStyle =
        rawIconStyle == 'monet_line' ? 'monet_line' : 'color';
    final rawEngine = stringOr('defaultEngine', defaults.defaultEngine);
    final normalizedEngine =
        rawEngine == '系统播放器' ? '系统内核 (省电)' : rawEngine;
    final rawHwDec = stringOr('hwDecMode', defaults.hwDecMode);
    final normalizedHwDec =
        (rawHwDec == 'software' || rawHwDec == 'no') ? 'no (软解)' : rawHwDec;
    final activeSourceId = stringOr('activeSourceId', defaults.activeSourceId);
    final rawCdnNode = stringOr('preferredCdnNode', defaults.preferredCdnNode).trim();
    final isLegacyCdnNode = isLegacyRegionCdnName(rawCdnNode);
    final rawBySource = stringMapOr('preferredCdnNodeBySource');
    final sanitizedBySource = <String, String>{};
    for (final entry in rawBySource.entries) {
      final k = entry.key.trim();
      final v = entry.value.trim();
      if (k.isNotEmpty && v.isNotEmpty && !isLegacyRegionCdnName(v)) {
        sanitizedBySource[k] = v;
      }
    }
    final cleanRawNode = isLegacyCdnNode ? '' : rawCdnNode;
    if (activeSourceId.isNotEmpty &&
        !sanitizedBySource.containsKey(activeSourceId) &&
        cleanRawNode.isNotEmpty) {
      sanitizedBySource[activeSourceId] = cleanRawNode;
    }
    final normalizedCdnNode = sanitizedBySource[activeSourceId] ?? '';

    return AppPreferencesSnapshot(
      visualStyle: parsedStyle,
      themeMode: parsedThemeMode,
      settings: AppSettingsState(
        dynamicColor: boolOr('dynamicColor', defaults.dynamicColor),
        customSeedColor: rawSeed is num ? rawSeed.toInt() : null,
        appIconStyle: normalizedIconStyle,
        appIconFollowTheme: boolOr('appIconFollowTheme', defaults.appIconFollowTheme),
        coverBlurEnabled: boolOr('coverBlurEnabled', defaults.coverBlurEnabled),
        autoCreateNomedia: boolOr('autoCreateNomedia', defaults.autoCreateNomedia),
        incognitoMode: boolOr('incognitoMode', defaults.incognitoMode),
        sfwOnly: boolOr('sfwOnly', defaults.sfwOnly),
        longPressShareEnabled: boolOr('longPressShareEnabled', defaults.longPressShareEnabled),
        defaultEngine: normalizedEngine,
        hwDecMode: normalizedHwDec,
        longPressSpeed: doubleOr('longPressSpeed', defaults.longPressSpeed),
        doubleTapPause: boolOr('doubleTapPause', defaults.doubleTapPause),
        swipeBrightnessVolume: boolOr('swipeBrightnessVolume', defaults.swipeBrightnessVolume),
        autoPlayNextEpisode: boolOr('autoPlayNextEpisode', defaults.autoPlayNextEpisode),
        externalPlayerName: stringOr('externalPlayerName', defaults.externalPlayerName),
        externalPluginsUnlocked: boolOr(
          'externalPluginsUnlocked',
          defaults.externalPluginsUnlocked,
        ),
        autoCdnRoute: boolOr('autoCdnRoute', defaults.autoCdnRoute),
        preferredCdnNode: normalizedCdnNode,
        preferredCdnNodeBySource: Map.unmodifiable(sanitizedBySource),
        downloadThreads: intOr('downloadThreads', defaults.downloadThreads),
        customDownloadDir: stringOr('customDownloadDir', defaults.customDownloadDir),
        cacheSizeLabel: stringOr('cacheSizeLabel', defaults.cacheSizeLabel),
        activeSourceId: activeSourceId,
        sourceCookies: stringMapOr('sourceCookies'),
        sourceUserAgents: stringMapOr('sourceUserAgents'),
        sourceClientHints: nestedStringMapOr('sourceClientHints'),
        networkProxyConfig: NetworkProxyConfig.fromJson(
          settingsMap['networkProxyConfig'],
        ),
        optimalDownloadThreadsBySource: intMapOr(
          'optimalDownloadThreadsBySource',
        ),
        sfwBookmarkedArticleIds: stringListOr('sfwBookmarkedArticleIds'),
        sfwReadHistoryIds: stringListOr('sfwReadHistoryIds'),
        autoCheckUpdateOnStartup: boolOr(
          'autoCheckUpdateOnStartup',
          defaults.autoCheckUpdateOnStartup,
        ),
        ignoredUpdateVersion:
            settingsMap['ignoredUpdateVersion'] is String &&
                (settingsMap['ignoredUpdateVersion']! as String).trim().isNotEmpty
            ? (settingsMap['ignoredUpdateVersion']! as String).trim()
            : null,
      ),
    );
  }
}

/// Persistence contract for portable application preferences.
abstract interface class AppPreferencesStore {
  AppPreferencesSnapshot get current;

  Future<AppPreferencesSnapshot> load();

  Future<void> saveVisualStyle(AppVisualStyle style);

  Future<void> saveThemeMode(ThemeMode mode);

  Future<void> saveSettings(AppSettingsState settings);
}

/// Ephemeral in-memory store used as the default test-safe provider value.
class InMemoryAppPreferencesStore implements AppPreferencesStore {
  InMemoryAppPreferencesStore([
    AppPreferencesSnapshot initial = const AppPreferencesSnapshot(),
  ]) : _current = initial;

  AppPreferencesSnapshot _current;

  @override
  AppPreferencesSnapshot get current => _current;

  @override
  Future<AppPreferencesSnapshot> load() async => _current;

  @override
  Future<void> saveVisualStyle(AppVisualStyle style) async {
    _current = _current.copyWith(visualStyle: style);
  }

  @override
  Future<void> saveThemeMode(ThemeMode mode) async {
    _current = _current.copyWith(themeMode: mode);
  }

  @override
  Future<void> saveSettings(AppSettingsState settings) async {
    _current = _current.copyWith(settings: settings);
  }
}

/// JSON file-backed store confined to [configDir]/[fileName] (portable `./data/config/`).
class FileAppPreferencesStore implements AppPreferencesStore {
  FileAppPreferencesStore({
    required this.configDir,
    this.fileName = 'preferences.json',
    this.onDiagnostic,
  });

  final String configDir;
  final String fileName;
  final void Function(ZakoLogLevel level, String tag, String message)?
      onDiagnostic;

  AppPreferencesSnapshot _current = const AppPreferencesSnapshot();
  Future<void> _writeChain = Future<void>.value();

  String get filePath => path.join(configDir, fileName);

  @override
  AppPreferencesSnapshot get current => _current;

  @override
  Future<AppPreferencesSnapshot> load() async {
    final file = File(filePath);
    try {
      if (!await file.exists()) return _current;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return _current;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        onDiagnostic?.call(
          ZakoLogLevel.warn,
          'AppPreferencesStore',
          'Ignoring non-map preferences JSON',
        );
        return _current;
      }
      final map = <String, Object?>{
        for (final entry in decoded.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
      _current = AppPreferencesSnapshot.fromJson(map);
    } on IOException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.error,
        'AppPreferencesStore',
        'Failed to load preferences: $e',
      );
    } on FormatException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.error,
        'AppPreferencesStore',
        'Failed to load preferences: $e',
      );
    }
    return _current;
  }

  @override
  Future<void> saveVisualStyle(AppVisualStyle style) {
    _current = _current.copyWith(visualStyle: style);
    return _enqueueWrite(_current);
  }

  @override
  Future<void> saveThemeMode(ThemeMode mode) {
    _current = _current.copyWith(themeMode: mode);
    return _enqueueWrite(_current);
  }

  @override
  Future<void> saveSettings(AppSettingsState settings) {
    _current = _current.copyWith(settings: settings);
    return _enqueueWrite(_current);
  }

  Future<void> _enqueueWrite(AppPreferencesSnapshot snapshot) {
    _writeChain = _writeChain.then((_) => _writeSnapshot(snapshot));
    return _writeChain;
  }

  Future<void> _writeSnapshot(AppPreferencesSnapshot snapshot) async {
    final dir = Directory(configDir);
    final target = File(filePath);
    final tmp = File('$filePath.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(snapshot.toJson());
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
      await tmp.writeAsString(encoded, flush: true);
      try {
        await tmp.rename(target.path);
      } on FileSystemException {
        await target.writeAsString(encoded, flush: true);
        if (await tmp.exists()) await tmp.delete();
      }
    } on IOException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.error,
        'AppPreferencesStore',
        'Failed to write preferences: $e',
      );
    }
  }
}

final appPreferencesStoreProvider = Provider<AppPreferencesStore>(
  (ref) => InMemoryAppPreferencesStore(),
);

/// Global three-state visual style notifier backed by [appPreferencesStoreProvider].
class VisualStyleNotifier extends Notifier<AppVisualStyle> {
  @override
  AppVisualStyle build() {
    final store = ref.watch(appPreferencesStoreProvider);
    return store.current.visualStyle ?? resolveDefaultVisualStyle();
  }

  void setStyle(AppVisualStyle style) {
    if (state != style) {
      state = style;
      unawaited(ref.read(appPreferencesStoreProvider).saveVisualStyle(style));
    }
  }
}

final visualStyleProvider =
    NotifierProvider<VisualStyleNotifier, AppVisualStyle>(
      VisualStyleNotifier.new,
    );

/// Global light / dark / system theme mode notifier orthogonal to [AppVisualStyle].
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.watch(appPreferencesStoreProvider).current.themeMode;

  void setThemeMode(ThemeMode mode) {
    if (state != mode) {
      state = mode;
      unawaited(ref.read(appPreferencesStoreProvider).saveThemeMode(mode));
    }
  }

  void toggleLightDark(Brightness currentEffective) {
    final next = currentEffective == Brightness.light
        ? ThemeMode.dark
        : ThemeMode.light;
    state = next;
    unawaited(ref.read(appPreferencesStoreProvider).saveThemeMode(next));
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);
