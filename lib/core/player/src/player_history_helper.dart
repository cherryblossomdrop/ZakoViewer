import 'dart:async';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'player_session_models.dart';

/// Callback signature for structured player & history diagnostic events.
typedef PlayerDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Returns a saved resume position in seconds if [WatchHistoryEntry.playbackPositionMs] > 1000
/// and not already near the end of the video.
double? resolveSavedPlaybackSeconds({
  required String videoId,
  required List<WatchHistoryEntry> storeEntries,
  required List<WatchHistoryEntry> repoEntries,
  required double maxSeconds,
}) {
  final match =
      storeEntries
          .where((e) => e.videoId == videoId && e.playbackPositionMs > 0)
          .firstOrNull ??
      repoEntries
          .where((e) => e.videoId == videoId && e.playbackPositionMs > 0)
          .firstOrNull;
  if (match == null || match.playbackPositionMs <= 1000) return null;
  final seconds = match.playbackPositionMs / 1000.0;
  if (maxSeconds > 5 && seconds >= maxSeconds - 3.0) return null;
  return maxSeconds > 0 ? seconds.clamp(0.0, maxSeconds) : seconds;
}

/// Persists `playbackPositionMs`, `totalDurationMs`, `duration`, `author`,
/// `viewsLabel`, and `isVip` atomically via `upsertEntry` without ever wiping
/// unrelated source history rows.
void persistWatchHistoryProgress({
  required bool incognitoMode,
  required VideoItem? video,
  required double positionSeconds,
  required double totalSeconds,
  WatchHistoryStoreNotifier? watchHistoryNotifier,
  List<WatchHistoryEntry> currentEntries = const [],
  required HistoryRepository historyRepository,
  PlayerDiagnosticLogger? onLog,
}) {
  if (incognitoMode) {
    onLog?.call(
      ZakoLogLevel.info,
      'WatchHistory',
      'Skipped persistWatchHistoryProgress: ${formatLogFields({'reason': 'incognito', 'videoId': video?.id})}',
    );
    return;
  }
  if (video == null) {
    onLog?.call(
      ZakoLogLevel.warn,
      'WatchHistory',
      'Skipped persistWatchHistoryProgress: reason=missing_video',
    );
    return;
  }
  final posMs = (positionSeconds * 1000).round().clamp(0, 86400000);
  final totalMs = (totalSeconds * 1000).round().clamp(0, 86400000);
  final label = formatPlaybackTimestamp(positionSeconds);

  if (watchHistoryNotifier != null) {
    watchHistoryNotifier.recordWatch(
      video,
      progressLabel: label,
      playbackPositionMs: posMs,
      totalDurationMs: totalMs,
    );
    return;
  }

  final updatedEntry = WatchHistoryEntry(
    videoId: video.id,
    title: video.title,
    duration: video.duration,
    progressLabel: label,
    dayBucket: '今天',
    watchedAt: '刚刚',
    posterSeed: video.posterSeed,
    coverUrl: video.coverUrl,
    author: video.author,
    viewsLabel: video.viewsLabel,
    isVip: video.isVip,
    playbackPositionMs: posMs,
    totalDurationMs: totalMs,
  );
  unawaited(
    historyRepository.upsertEntry(updatedEntry).catchError((Object e) {
      onLog?.call(
        ZakoLogLevel.error,
        'WatchHistory',
        'Atomic upsert on cleanup failed: ${formatLogFields({'videoId': video.id, 'error': e})}',
      );
    }),
  );
}
