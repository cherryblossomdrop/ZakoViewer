import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

/// Immutable filter state for the diagnostic log viewer.
@immutable
class LogViewerFilterState {
  const LogViewerFilterState({
    this.selectedLevel = '全部',
    this.query = '',
  });

  final String selectedLevel;
  final String query;

  LogViewerFilterState copyWith({
    String? selectedLevel,
    String? query,
  }) {
    return LogViewerFilterState(
      selectedLevel: selectedLevel ?? this.selectedLevel,
      query: query ?? this.query,
    );
  }
}

/// Filter, export, and clear controller for diagnostic logs.
class LogViewerFilterNotifier extends Notifier<LogViewerFilterState> {
  @override
  LogViewerFilterState build() => const LogViewerFilterState();

  void setSelectedLevel(String level) {
    if (state.selectedLevel == level) return;
    state = state.copyWith(selectedLevel: level);
  }

  void setQuery(String query) {
    if (state.query == query) return;
    state = state.copyWith(query: query);
  }

  String exportLogs(List<LogRecord> filtered) {
    final logsNotifier = ref.read(logsProvider.notifier);
    // `filtered` is newest-first for UI display; restore chronological order
    // for exported log text so it aligns with AboutPage and disk log files.
    final chronological = filtered.reversed.toList(growable: false);
    final formatted = logsNotifier.exportFormatted(chronological);
    logsNotifier.info(
      'LogViewer',
      'Exported ${filtered.length} log entries to ./data/logs',
    );
    return formatted;
  }

  void clearAllLogs() {
    ref.read(logsProvider.notifier).clearLogs();
  }
}

final logViewerFilterProvider =
    NotifierProvider<LogViewerFilterNotifier, LogViewerFilterState>(
      LogViewerFilterNotifier.new,
    );

/// Derived log records filtered by severity level and boolean search query,
/// ordered newest-first so the latest entries always appear at the top.
final filteredLogsProvider = Provider<List<LogRecord>>((ref) {
  final logs = ref.watch(logsProvider);
  final filter = ref.watch(logViewerFilterProvider);
  final parsed = SearchQueryParser.parse(filter.query);

  if (filter.selectedLevel == '全部' && parsed.rawQuery.isEmpty) {
    return List<LogRecord>.unmodifiable(logs.reversed);
  }

  final normalizedLevel = filter.selectedLevel == '全部'
      ? null
      : ZakoLogLevel.fromLabel(filter.selectedLevel).label;

  return List<LogRecord>.unmodifiable(
    logs.reversed.where((entry) {
      if (normalizedLevel != null && entry.level != normalizedLevel) {
        return false;
      }
      if (parsed.rawQuery.isEmpty) return true;
      return parsed.matchesFields([
        entry.tag,
        entry.message,
        entry.level,
        entry.timestamp,
      ]);
    }),
  );
});

/// Outcome produced by tapping the version card in [AboutPage].
enum AboutVersionTapOutcome {
  counting,
  alreadyUnlocked,
  unlockedNow,
}

/// Immutable tap-streak state for the 5-tap external plugin unlock gesture.
@immutable
class AboutUnlockState {
  const AboutUnlockState({
    this.tapCount = 0,
    this.lastTapTime,
  });

  final int tapCount;
  final DateTime? lastTapTime;
}

/// State machine tracking 5 consecutive version-card taps within 2500ms.
class AboutUnlockNotifier extends Notifier<AboutUnlockState> {
  static const int _kRequiredTaps = 5;
  static const int _kTapWindowMs = 2500;

  @override
  AboutUnlockState build() => const AboutUnlockState();

  AboutVersionTapOutcome registerTap({DateTime? now}) {
    final settings = ref.read(settingsProvider);
    if (settings.externalPluginsUnlocked) {
      return AboutVersionTapOutcome.alreadyUnlocked;
    }

    final current = now ?? DateTime.now();
    final previous = state.lastTapTime;
    final nextCount = (previous != null &&
            current.difference(previous).inMilliseconds < _kTapWindowMs)
        ? state.tapCount + 1
        : 1;

    if (nextCount >= _kRequiredTaps) {
      state = const AboutUnlockState(tapCount: 0, lastTapTime: null);
      ref.read(settingsProvider.notifier).unlockExternalPlugins();
      ref.read(logsProvider.notifier).info(
            'AboutUnlock',
            'Unlocked external plugin installation via 5-tap version gesture',
          );
      return AboutVersionTapOutcome.unlockedNow;
    }

    state = AboutUnlockState(tapCount: nextCount, lastTapTime: current);
    return AboutVersionTapOutcome.counting;
  }
}

final aboutUnlockProvider =
    NotifierProvider<AboutUnlockNotifier, AboutUnlockState>(
      AboutUnlockNotifier.new,
    );

/// Collects pure technical runtime metadata for diagnostic log export headers.
Map<String, String> buildDiagnosticContextSummary(WidgetRef ref) {
  final settings = ref.read(settingsProvider);
  final historyCount = ref.read(watchHistoryStoreProvider).length;
  final downloads = ref.read(downloadsStoreProvider).tasks;
  final completedDownloads = downloads.where((t) => t.isCompleted).length;
  final favoritesCount = ref.read(favoritesStoreProvider).items.length;
  final watchLaterCount = ref.read(watchLaterStoreProvider).length;
  final pluginRecords = ref.read(jsPluginManagerProvider).records;
  final installedPlugins = pluginRecords.isEmpty
      ? 'none'
      : pluginRecords
            .map((r) {
              final state = r.quarantined
                  ? 'quarantined'
                  : (r.enabled ? 'enabled' : 'disabled');
              return '${r.id}@${r.manifest.version}[$state]';
            })
            .join(', ');
  return Map<String, String>.unmodifiable({
    'ActiveSource': settings.activeSourceId,
    'InstalledPlugins': installedPlugins,
    'AutoCheckUpdate': settings.autoCheckUpdateOnStartup.toString(),
    'NetworkProxy': HttpDiagnosticFormatter.formatProxyHeaderSummary(
      NetworkProxyRuntime.current,
    ),
    'PlayerEngine': settings.defaultEngine,
    'HwDec': settings.hwDecMode,
    'Incognito': settings.incognitoMode.toString(),
    'HistoryCount': historyCount.toString(),
    'DownloadsCount': '$completedDownloads/${downloads.length}',
    'FavoritesCount': favoritesCount.toString(),
    'WatchLaterCount': watchLaterCount.toString(),
  });
}
