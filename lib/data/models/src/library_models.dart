import 'package:flutter/foundation.dart';

/// Hierarchical favorite folder node.
@immutable
class FavoriteFolder {
  const FavoriteFolder({
    required this.id,
    required this.parentId,
    required this.name,
    required this.createdAt,
    this.isNsfw = false,
  });

  final String id;
  final String? parentId;
  final String name;
  final String createdAt;
  final bool isNsfw;

  FavoriteFolder copyWith({
    String? id,
    String? parentId,
    String? name,
    String? createdAt,
    bool? isNsfw,
  }) {
    return FavoriteFolder(
      id: id ?? this.id,
      parentId: parentId ?? this.parentId,
      name: name ?? this.name,
      createdAt: createdAt ?? this.createdAt,
      isNsfw: isNsfw ?? this.isNsfw,
    );
  }
}

/// Collects all non-root folders marked as NSFW along with all of their
/// nested descendant folder IDs.
Set<String> collectEffectiveNsfwFolderIds(List<FavoriteFolder> folders) {
  final nsfwIds = <String>{
    for (final folder in folders)
      if (folder.parentId != null && folder.isNsfw) folder.id,
  };
  if (nsfwIds.isEmpty) return const <String>{};
  var added = true;
  while (added) {
    added = false;
    for (final folder in folders) {
      if (folder.parentId != null &&
          nsfwIds.contains(folder.parentId) &&
          nsfwIds.add(folder.id)) {
        added = true;
      }
    }
  }
  return Set<String>.unmodifiable(nsfwIds);
}

/// Resolves [currentFolderId] to the nearest visible (non-NSFW) ancestor when
/// [sfwOnly] is enabled, falling back to `'root'` (or first visible folder).
String resolveVisibleFavoriteFolderId({
  required String currentFolderId,
  required List<FavoriteFolder> folders,
  required bool sfwOnly,
}) {
  if (!sfwOnly) return currentFolderId;
  final hiddenIds = collectEffectiveNsfwFolderIds(folders);
  if (!hiddenIds.contains(currentFolderId)) return currentFolderId;

  final byId = {for (final f in folders) f.id: f};
  var cursor = byId[currentFolderId]?.parentId;
  var guard = 0;
  while (cursor != null && guard < 32) {
    if (!hiddenIds.contains(cursor) && byId.containsKey(cursor)) {
      return cursor;
    }
    cursor = byId[cursor]?.parentId;
    guard++;
  }
  if (byId.containsKey('root')) return 'root';
  for (final folder in folders) {
    if (!hiddenIds.contains(folder.id)) return folder.id;
  }
  return 'root';
}

/// Favorite video reference inside a [FavoriteFolder].
@immutable
class FavoriteVideo {
  const FavoriteVideo({
    required this.id,
    required this.folderId,
    required this.videoId,
    required this.customTitle,
    required this.addedAt,
    this.coverUrl = '',
    this.duration = '',
    this.author = '',
    this.viewsLabel = '',
    this.isVip = false,
    this.isNsfw = false,
  });

  final String id;
  final String folderId;
  final String videoId;
  final String customTitle;
  final String addedAt;
  final String coverUrl;
  final String duration;
  final String author;
  final String viewsLabel;
  final bool isVip;
  final bool isNsfw;

  FavoriteVideo copyWith({
    String? id,
    String? folderId,
    String? videoId,
    String? customTitle,
    String? addedAt,
    String? coverUrl,
    String? duration,
    String? author,
    String? viewsLabel,
    bool? isVip,
    bool? isNsfw,
  }) {
    return FavoriteVideo(
      id: id ?? this.id,
      folderId: folderId ?? this.folderId,
      videoId: videoId ?? this.videoId,
      customTitle: customTitle ?? this.customTitle,
      addedAt: addedAt ?? this.addedAt,
      coverUrl: coverUrl ?? this.coverUrl,
      duration: duration ?? this.duration,
      author: author ?? this.author,
      viewsLabel: viewsLabel ?? this.viewsLabel,
      isVip: isVip ?? this.isVip,
      isNsfw: isNsfw ?? this.isNsfw,
    );
  }
}

/// Execution stage of a [DownloadTask].
enum DownloadTaskPhase {
  queued,
  resolving,
  connecting,
  downloading,
  paused,
  completed,
  failed,
}

/// Download task entry for Downloads screen and local cache matching.
@immutable
class DownloadTask {
  const DownloadTask({
    required this.videoId,
    required this.title,
    required this.duration,
    required this.sizeLabel,
    required this.savePath,
    required this.resolution,
    required this.progress,
    required this.speedLabel,
    required this.isCompleted,
    required this.isPaused,
    required this.posterSeed,
    this.coverUrl = '',
    this.author = '',
    this.viewsLabel = '',
    this.totalBytes = 0,
    this.downloadedBytes = 0,
    this.status = 'PENDING',
    this.errorMessage = '',
    this.cdnUrls = const [],
    this.sourceId = '',
    String? quality,
    this.speedBytesPerSec = 0,
    this.lastLineName,
    this.isNsfw = false,
    bool isRepairing = false,
    DownloadTaskPhase? phase,
  }) : quality = quality ?? resolution,
       // A completed task is never still repairing: completion clears
       // the persisted repair marker on every construction path.
       isRepairing = isRepairing && !isCompleted,
       phase =
           phase ??
           (isCompleted
               ? DownloadTaskPhase.completed
               : ((status == 'FAILED' ||
                         status == 'ERROR' ||
                         errorMessage != '')
                     ? DownloadTaskPhase.failed
                     : ((isPaused || status == 'PAUSED')
                           ? DownloadTaskPhase.paused
                           : (status == 'DOWNLOADING'
                                 ? DownloadTaskPhase.downloading
                                 : DownloadTaskPhase.queued))));

  final String videoId;
  final String title;
  final String duration;
  final String sizeLabel;
  final String savePath;
  final String resolution;
  final double progress;
  final String speedLabel;
  final bool isCompleted;
  final bool isPaused;
  final int posterSeed;
  final String coverUrl;
  final String author;
  final String viewsLabel;
  final int totalBytes;
  final int downloadedBytes;
  final String status;
  final String errorMessage;
  final List<String> cdnUrls;
  final String sourceId;
  final String quality;
  final int speedBytesPerSec;
  final String? lastLineName;
  final bool isNsfw;

  /// Persisted missing-file repair marker: set when a lost completed
  /// file is re-enqueued, kept across pause/failure/restart, cleared
  /// on completion (see constructor) or deletion of the record.
  final bool isRepairing;
  final DownloadTaskPhase phase;

  bool get isError =>
      !isCompleted &&
      (status == 'FAILED' || status == 'ERROR' || errorMessage.isNotEmpty);

  DownloadTask copyWith({
    String? videoId,
    String? title,
    String? duration,
    String? sizeLabel,
    String? savePath,
    String? resolution,
    double? progress,
    String? speedLabel,
    bool? isCompleted,
    bool? isPaused,
    int? posterSeed,
    String? coverUrl,
    String? author,
    String? viewsLabel,
    int? totalBytes,
    int? downloadedBytes,
    String? status,
    String? errorMessage,
    List<String>? cdnUrls,
    String? sourceId,
    String? quality,
    int? speedBytesPerSec,
    String? lastLineName,
    bool clearLastLineName = false,
    bool? isNsfw,
    bool? isRepairing,
    DownloadTaskPhase? phase,
  }) {
    final nextQuality = quality ?? (resolution ?? this.quality);
    final nextResolution = resolution ?? (quality ?? this.resolution);
    final nextCompleted = isCompleted ?? this.isCompleted;
    final nextPaused = isPaused ?? this.isPaused;
    final nextStatus = status ?? this.status;
    final nextError = errorMessage ?? this.errorMessage;
    final nextPhase =
        phase ??
        (nextCompleted
            ? DownloadTaskPhase.completed
            : ((nextStatus == 'FAILED' ||
                      nextStatus == 'ERROR' ||
                      nextError.isNotEmpty)
                  ? DownloadTaskPhase.failed
                  : ((nextPaused || nextStatus == 'PAUSED')
                        ? DownloadTaskPhase.paused
                        : this.phase)));
    return DownloadTask(
      videoId: videoId ?? this.videoId,
      title: title ?? this.title,
      duration: duration ?? this.duration,
      sizeLabel: sizeLabel ?? this.sizeLabel,
      savePath: savePath ?? this.savePath,
      resolution: nextResolution,
      progress: progress ?? this.progress,
      speedLabel: speedLabel ?? this.speedLabel,
      isCompleted: nextCompleted,
      isPaused: nextPaused,
      posterSeed: posterSeed ?? this.posterSeed,
      coverUrl: coverUrl ?? this.coverUrl,
      author: author ?? this.author,
      viewsLabel: viewsLabel ?? this.viewsLabel,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      status: nextStatus,
      errorMessage: nextError,
      cdnUrls: cdnUrls ?? this.cdnUrls,
      sourceId: sourceId ?? this.sourceId,
      quality: nextQuality,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      lastLineName: clearLastLineName
          ? null
          : (lastLineName ?? this.lastLineName),
      isNsfw: isNsfw ?? this.isNsfw,
      isRepairing: isRepairing ?? this.isRepairing,
      phase: nextPhase,
    );
  }
}

/// Immutable structural index of completed downloads (`videoId -> task`).
@immutable
class CompletedDownloadsIndex {
  CompletedDownloadsIndex(Map<String, DownloadTask> byVideoId)
    : byVideoId = Map.unmodifiable(byVideoId);

  final Map<String, DownloadTask> byVideoId;

  bool contains(String videoId) => byVideoId.containsKey(videoId);

  DownloadTask? operator [](String videoId) => byVideoId[videoId];

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! CompletedDownloadsIndex) return false;
    if (byVideoId.length != other.byVideoId.length) return false;
    for (final entry in byVideoId.entries) {
      final otherTask = other.byVideoId[entry.key];
      if (otherTask == null) return false;
      final t = entry.value;
      if (t.videoId != otherTask.videoId ||
          t.savePath != otherTask.savePath ||
          t.sizeLabel != otherTask.sizeLabel ||
          t.totalBytes != otherTask.totalBytes ||
          t.coverUrl != otherTask.coverUrl ||
          t.author != otherTask.author ||
          t.viewsLabel != otherTask.viewsLabel ||
          t.resolution != otherTask.resolution ||
          t.duration != otherTask.duration ||
          t.title != otherTask.title ||
          t.isCompleted != otherTask.isCompleted ||
          t.isNsfw != otherTask.isNsfw) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    byVideoId.length,
    Object.hashAllUnordered([
      for (final t in byVideoId.values)
        Object.hash(
          t.videoId,
          t.savePath,
          t.sizeLabel,
          t.totalBytes,
          t.coverUrl,
          t.author,
          t.viewsLabel,
          t.resolution,
          t.duration,
          t.title,
          t.isCompleted,
          t.isNsfw,
        ),
    ]),
  );
}

/// Watch history entry grouped by `dayBucket` ('今天' | '昨天' | '更早').
@immutable
class WatchHistoryEntry {
  const WatchHistoryEntry({
    required this.videoId,
    required this.title,
    required this.duration,
    required this.progressLabel,
    required this.dayBucket,
    required this.watchedAt,
    required this.posterSeed,
    this.coverUrl = '',
    this.author = '',
    this.viewsLabel = '',
    this.isVip = false,
    this.isNsfw = false,
    this.playbackPositionMs = 0,
    this.totalDurationMs = 0,
  });

  final String videoId;
  final String title;
  final String duration;
  final String progressLabel;
  final String dayBucket;
  final String watchedAt;
  final int posterSeed;
  final String coverUrl;
  final String author;
  final String viewsLabel;
  final bool isVip;
  final bool isNsfw;
  final int playbackPositionMs;
  final int totalDurationMs;

  WatchHistoryEntry copyWith({
    String? videoId,
    String? title,
    String? duration,
    String? progressLabel,
    String? dayBucket,
    String? watchedAt,
    int? posterSeed,
    String? coverUrl,
    String? author,
    String? viewsLabel,
    bool? isVip,
    bool? isNsfw,
    int? playbackPositionMs,
    int? totalDurationMs,
  }) {
    return WatchHistoryEntry(
      videoId: videoId ?? this.videoId,
      title: title ?? this.title,
      duration: duration ?? this.duration,
      progressLabel: progressLabel ?? this.progressLabel,
      dayBucket: dayBucket ?? this.dayBucket,
      watchedAt: watchedAt ?? this.watchedAt,
      posterSeed: posterSeed ?? this.posterSeed,
      coverUrl: coverUrl ?? this.coverUrl,
      author: author ?? this.author,
      viewsLabel: viewsLabel ?? this.viewsLabel,
      isVip: isVip ?? this.isVip,
      isNsfw: isNsfw ?? this.isNsfw,
      playbackPositionMs: playbackPositionMs ?? this.playbackPositionMs,
      totalDurationMs: totalDurationMs ?? this.totalDurationMs,
    );
  }
}
