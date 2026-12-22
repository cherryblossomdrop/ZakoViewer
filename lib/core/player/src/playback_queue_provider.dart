import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';

/// Single entry in the active playback queue carrying optional local cache info.
@immutable
class PlaybackQueueItem {
  const PlaybackQueueItem({
    required this.videoId,
    this.localPath = '',
    this.forceOnline = false,
  });

  final String videoId;
  final String localPath;
  final bool forceOnline;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackQueueItem &&
          videoId == other.videoId &&
          localPath == other.localPath &&
          forceOnline == other.forceOnline;

  @override
  int get hashCode => Object.hash(videoId, localPath, forceOnline);
}

/// Ordered, deduplicated video playback queue synchronized across list entries.
@immutable
class PlaybackQueueState {
  const PlaybackQueueState({
    this.sourceTag = '',
    this.items = const [],
  });

  final String sourceTag;
  final List<PlaybackQueueItem> items;
}

/// Manages the active playback context queue for previous/next switching.
class PlaybackQueueNotifier extends Notifier<PlaybackQueueState> {
  @override
  PlaybackQueueState build() => const PlaybackQueueState();

  /// Replaces the queue with deduplicated [rawItems] preserving first-seen order.
  void setQueue(String sourceTag, Iterable<PlaybackQueueItem> rawItems) {
    final seen = <String>{};
    final deduped = <PlaybackQueueItem>[];
    for (final item in rawItems) {
      final id = item.videoId.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      deduped.add(
        PlaybackQueueItem(
          videoId: id,
          localPath: item.localPath.trim(),
          forceOnline: item.forceOnline,
        ),
      );
    }
    state = PlaybackQueueState(
      sourceTag: sourceTag,
      items: List.unmodifiable(deduped),
    );
  }

  /// Convenience helper converting ordered [videoIds] into queue entries.
  void setVideoIds(
    String sourceTag,
    Iterable<String> videoIds, {
    CompletedDownloadsIndex? completedDownloads,
  }) {
    setQueue(
      sourceTag,
      videoIds.map(
        (id) => PlaybackQueueItem(
          videoId: id,
          localPath: completedDownloads?[id]?.savePath ?? '',
        ),
      ),
    );
  }

  /// Activates a `[currentVideoId, ...relatedVideos]` queue when [currentVideoId]
  /// is not already in the active queue (e.g. direct cipher search launch).
  void activateRelatedFallbackIfNeeded(
    String currentVideoId,
    Iterable<VideoItem> relatedVideos, {
    CompletedDownloadsIndex? completedDownloads,
  }) {
    final currentId = currentVideoId.trim();
    if (currentId.isEmpty) return;
    if (state.items.any((item) => item.videoId == currentId)) return;
    final candidates = relatedVideos.where((v) => v.id != currentId).toList();
    if (candidates.isEmpty) return;
    setVideoIds(
      'related_fallback',
      [currentId, ...candidates.map((v) => v.id)],
      completedDownloads: completedDownloads,
    );
  }

  void clear() {
    state = const PlaybackQueueState();
  }
}

final playbackQueueProvider =
    NotifierProvider<PlaybackQueueNotifier, PlaybackQueueState>(
      PlaybackQueueNotifier.new,
    );

/// Resolves immediate previous & next neighbors for [currentVideoId] from the
/// active queue, falling back to related recommendations for single-video entry.
final playbackNeighborsProvider = Provider.family<
    ({PlaybackQueueItem? previous, PlaybackQueueItem? next}),
    String>((ref, currentVideoId) {
  final completed = ref.watch(completedDownloadsProvider);
  final currentVideo = ref.watch(videosByIdProvider)[currentVideoId];
  final playlist = currentVideo?.playlist;
  if (playlist != null && playlist.hasMultiple) {
    final prevEntry = playlist.previousEntryFor(currentVideoId);
    final nextEntry = playlist.nextEntryFor(currentVideoId);
    return (
      previous: prevEntry == null
          ? null
          : PlaybackQueueItem(
              videoId: prevEntry.id,
              localPath: completed[prevEntry.id]?.savePath ?? '',
            ),
      next: nextEntry == null
          ? null
          : PlaybackQueueItem(
              videoId: nextEntry.id,
              localPath: completed[nextEntry.id]?.savePath ?? '',
            ),
    );
  }

  final queue = ref.watch(playbackQueueProvider);
  final items = queue.items;
  final idx = items.indexWhere((item) => item.videoId == currentVideoId);

  PlaybackQueueItem resolveLocalPath(PlaybackQueueItem item) {
    if (item.localPath.isNotEmpty) return item;
    final cachedPath = completed[item.videoId]?.savePath ?? '';
    if (cachedPath.isEmpty) return item;
    return PlaybackQueueItem(
      videoId: item.videoId,
      localPath: cachedPath,
      forceOnline: item.forceOnline,
    );
  }

  if (idx >= 0) {
    return (
      previous: idx > 0 ? resolveLocalPath(items[idx - 1]) : null,
      next: idx + 1 < items.length ? resolveLocalPath(items[idx + 1]) : null,
    );
  }

  final related = ref.watch(relatedVideosProvider(currentVideoId));
  final firstRelated = related.where((v) => v.id != currentVideoId).firstOrNull;
  if (firstRelated == null) {
    return (previous: null, next: null);
  }
  return (
    previous: null,
    next: PlaybackQueueItem(
      videoId: firstRelated.id,
      localPath: completed[firstRelated.id]?.savePath ?? '',
    ),
  );
});
