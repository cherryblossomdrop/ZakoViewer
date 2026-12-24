import 'dart:async';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'player_session_models.dart';

/// Callback signature for structured player & history diagnostic events.
typedef PlayerDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Returns a saved resume position in seconds if [WatchHistoryEntry.playbackPositionMs] > 1000
/// and not already near the end of the video, checking [videoId] and optional [aliasVideoIds].
/// Skips stale `00:00`/`00:01` alias rows so they never shadow valid non-zero progress.
double? resolveSavedPlaybackSeconds({
  required String videoId,
  Iterable<String> aliasVideoIds = const [],
  required List<WatchHistoryEntry> storeEntries,
  required List<WatchHistoryEntry> repoEntries,
  required double maxSeconds,
}) {
  final ids = <String>{
    if (videoId.trim().isNotEmpty) videoId.trim(),
    for (final alias in aliasVideoIds)
      if (alias.trim().isNotEmpty) alias.trim(),
  };
  if (ids.isEmpty) return null;
  final match =
      storeEntries
          .where((e) => ids.contains(e.videoId.trim()) && e.playbackPositionMs > 1000)
          .firstOrNull ??
      repoEntries
          .where((e) => ids.contains(e.videoId.trim()) && e.playbackPositionMs > 1000)
          .firstOrNull;
  if (match == null) return null;
  final seconds = match.playbackPositionMs / 1000.0;
  if (maxSeconds > 5 && seconds >= maxSeconds - 3.0) return null;
  return maxSeconds > 0 ? seconds.clamp(0.0, maxSeconds) : seconds;
}

/// Keeps watch-history updates anchored to an existing legacy [requestedVideoId]
/// row when the canonical `video.id` does not yet exist, avoiding duplicate rows.
VideoItem alignVideoIdForWatchHistory({
  required VideoItem video,
  required String requestedVideoId,
  required List<WatchHistoryEntry> currentEntries,
}) {
  final req = requestedVideoId.trim();
  final canonical = video.id.trim();
  if (req.isEmpty || canonical.isEmpty || req == canonical) return video;
  final hasCanonical = currentEntries.any((e) => e.videoId.trim() == canonical);
  if (hasCanonical) return video;
  final hasRequested = currentEntries.any((e) => e.videoId.trim() == req);
  return hasRequested ? video.copyWith(id: req) : video;
}

/// Persists `playbackPositionMs`, `totalDurationMs`, `duration`, `author`,
/// `viewsLabel`, and `isVip` atomically via `upsertEntry` while merging alias
/// rows and protecting existing non-zero progress from low/zero overwrites
/// during startup, unlanded resume, or failed-open teardown.
void persistWatchHistoryProgress({
  required bool incognitoMode,
  required VideoItem? video,
  required double positionSeconds,
  required double totalSeconds,
  WatchHistoryStoreNotifier? watchHistoryNotifier,
  List<WatchHistoryEntry> currentEntries = const [],
  Iterable<String> aliasVideoIds = const [],
  required HistoryRepository historyRepository,
  PlayerDiagnosticLogger? onLog,
  bool allowZeroOverwrite = false,
  bool hasPendingInitialResume = false,
  bool isStartupAutoRecord = false,
  bool hasFirstFrame = true,
  bool startupFailed = false,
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
  final allIds = <String>{
    if (video.id.trim().isNotEmpty) video.id.trim(),
    for (final alias in aliasVideoIds)
      if (alias.trim().isNotEmpty) alias.trim(),
  };
  final protectLowPosition =
      !allowZeroOverwrite &&
      (isStartupAutoRecord ||
          hasPendingInitialResume ||
          startupFailed ||
          !hasFirstFrame ||
          positionSeconds < 3.0);

  if (watchHistoryNotifier != null) {
    watchHistoryNotifier.recordWatch(
      video,
      progressLabel: label,
      playbackPositionMs: posMs,
      totalDurationMs: totalMs,
      preserveExistingProgressOnLowPosition: protectLowPosition,
      aliasVideoIds: allIds,
    );
    return;
  }

  final repoEntries = historyRepository.loadEntries();
  final bestPrev =
      currentEntries
          .where((e) => allIds.contains(e.videoId.trim()) && e.playbackPositionMs > 0)
          .firstOrNull ??
      repoEntries
          .where((e) => allIds.contains(e.videoId.trim()) && e.playbackPositionMs > 0)
          .firstOrNull;
  final preservePrev =
      protectLowPosition && posMs < 3000 && (bestPrev?.playbackPositionMs ?? 0) > 0;
  final effectivePosMs = preservePrev ? bestPrev!.playbackPositionMs : posMs;
  final effectiveLabel = preservePrev && bestPrev!.progressLabel.isNotEmpty
      ? bestPrev.progressLabel
      : label;

  final updatedEntry = WatchHistoryEntry(
    videoId: video.id,
    title: video.title,
    duration: video.duration,
    progressLabel: effectiveLabel,
    dayBucket: '今天',
    watchedAt: '刚刚',
    posterSeed: video.posterSeed,
    coverUrl: video.coverUrl,
    author: video.subtitle,
    viewsLabel: video.badges.isNotEmpty ? video.badges.first : '',
    isVip: video.isAccessLocked,
    playbackPositionMs: effectivePosMs,
    totalDurationMs: totalMs,
  );
  unawaited(
    historyRepository
        .upsertEntry(
          updatedEntry,
          mergeAliasIds: allIds,
          preserveExistingProgressOnLowPosition: protectLowPosition,
        )
        .catchError((Object e) {
          onLog?.call(
            ZakoLogLevel.error,
            'WatchHistory',
            'Atomic upsert on cleanup failed: ${formatLogFields({'videoId': video.id, 'error': e})}',
          );
        }),
  );
}
