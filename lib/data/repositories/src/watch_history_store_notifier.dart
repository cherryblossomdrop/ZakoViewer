import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'catalog_repository.dart';
import 'library_notifiers.dart';
import 'library_repositories.dart';
import 'video_id_alias_index.dart';

/// Interactive watch history state respecting incognito mode.
class WatchHistoryStoreNotifier extends Notifier<List<WatchHistoryEntry>> {
  @override
  List<WatchHistoryEntry> build() {
    final repo = ref.watch(historyRepositoryProvider);
    bindLibraryStream(ref, repo.watchEntries(), (e) => state = List<WatchHistoryEntry>.unmodifiable(e));
    return repo.loadEntries();
  }

  void deleteEntries(Set<String> videoIds) {
    if (videoIds.isEmpty) return;
    state = List<WatchHistoryEntry>.unmodifiable(
      state.where((e) => !videoIds.contains(e.videoId)),
    );
    unawaited(_runRepoOp('delete', () => ref.read(historyRepositoryProvider).deleteEntriesByIds(videoIds)));
  }

  void clearAll() {
    state = const [];
    unawaited(_runRepoOp('clear', () => ref.read(historyRepositoryProvider).clearEntries()));
  }

  Future<void> _runRepoOp(String op, Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (ref.mounted) {
        ref.read(logsProvider.notifier).error('WatchHistory', 'History $op failed: $e');
      }
    }
  }

  void recordWatch(
    VideoItem video, {
    String progressLabel = '00:00',
    int playbackPositionMs = -1,
    int totalDurationMs = -1,
    bool preserveExistingProgressOnLowPosition = false,
    Iterable<String> aliasVideoIds = const [],
  }) {
    if (ref.read(settingsProvider).incognitoMode) {
      ref.read(logsProvider.notifier).info(
        'WatchHistory',
        'Skipped recordWatch: ${formatLogFields({'reason': 'incognito', 'videoId': video.id, 'sourceId': video.sourceId})}',
      );
      return;
    }
    final aliasIndex = ref.read(videoIdAliasIndexProvider);
    final equivalentIds = aliasIndex.expandAll(
      [video.id, ...aliasVideoIds],
      sourceId: video.sourceId,
    );
    final matches = [
      for (final e in state)
        if (equivalentIds.contains(e.videoId.trim())) e,
    ];
    final preferredCanonical = aliasIndex.canonicalIdFor(
      video.id,
      sourceId: video.sourceId,
    );
    final targetId = (preferredCanonical != null &&
            matches.any((e) => e.videoId.trim() == preferredCanonical))
        ? preferredCanonical
        : video.id.trim();
    final bestPosPrev = matches
        .where((e) => e.playbackPositionMs > 0)
        .firstOrNull;
    final prev =
        matches.where((e) => e.videoId.trim() == targetId).firstOrNull ??
        bestPosPrev ??
        matches.firstOrNull;
    final bestPrevPosMs =
        bestPosPrev?.playbackPositionMs ?? (prev?.playbackPositionMs ?? 0);
    final bestPrevTotalMs = matches
            .where((e) => e.totalDurationMs > 0)
            .firstOrNull
            ?.totalDurationMs ??
        (prev?.totalDurationMs ?? 0);
    final protectLow =
        preserveExistingProgressOnLowPosition &&
        playbackPositionMs >= 0 &&
        playbackPositionMs < 3000;
    final keepPrevPos =
        playbackPositionMs < 0 || (protectLow && bestPrevPosMs > 0);
    final resolvedPosMs = keepPrevPos ? bestPrevPosMs : playbackPositionMs;
    final resolvedTotalMs = totalDurationMs > 0
        ? totalDurationMs
        : bestPrevTotalMs;
    final resolvedLabel = keepPrevPos &&
            bestPosPrev != null &&
            bestPosPrev.progressLabel.isNotEmpty
        ? bestPosPrev.progressLabel
        : (playbackPositionMs < 0 &&
                  progressLabel == '00:00' &&
                  prev != null &&
                  prev.progressLabel.isNotEmpty
              ? prev.progressLabel
              : progressLabel);

    final optimistic = WatchHistoryEntry(
      videoId: targetId,
      title: video.title.isNotEmpty ? video.title : (prev?.title ?? targetId),
      duration: video.duration.isNotEmpty ? video.duration : (prev?.duration ?? ''),
      progressLabel: resolvedLabel,
      dayBucket: '今天',
      watchedAt: '刚刚',
      posterSeed: video.posterSeed,
      coverUrl: video.coverUrl.isNotEmpty ? video.coverUrl : (prev?.coverUrl ?? ''),
      author: video.subtitle.isNotEmpty ? video.subtitle : (prev?.author ?? ''),
      viewsLabel: video.badges.isNotEmpty
          ? video.badges.join(' · ')
          : (prev?.viewsLabel ?? ''),
      isVip: video.isAccessLocked || (prev?.isVip ?? false),
      isNsfw: video.isNsfw || (prev?.isNsfw ?? false),
      playbackPositionMs: resolvedPosMs,
      totalDurationMs: resolvedTotalMs,
    );
    state = List<WatchHistoryEntry>.unmodifiable([
      optimistic,
      for (final e in state)
        if (!equivalentIds.contains(e.videoId.trim())) e,
    ]);
    final repoEntry = WatchHistoryEntry(
      videoId: optimistic.videoId,
      title: optimistic.title,
      duration: optimistic.duration,
      progressLabel: optimistic.progressLabel,
      dayBucket: optimistic.dayBucket,
      watchedAt: optimistic.watchedAt,
      posterSeed: optimistic.posterSeed,
      coverUrl: optimistic.coverUrl,
      author: optimistic.author,
      viewsLabel: optimistic.viewsLabel,
      isVip: optimistic.isVip,
      isNsfw: optimistic.isNsfw,
      playbackPositionMs: playbackPositionMs,
      totalDurationMs: totalDurationMs,
    );
    unawaited(
      _runRepoOp(
        'upsert($targetId)',
        () => ref.read(historyRepositoryProvider).upsertEntry(
          repoEntry,
          mergeAliasIds: equivalentIds,
          preserveExistingProgressOnLowPosition:
              preserveExistingProgressOnLowPosition,
        ),
      ),
    );
    ref.read(logsProvider.notifier).info(
      'WatchHistory',
      'Recorded watch: ${formatLogFields({'videoId': targetId, 'sourceId': video.sourceId, 'posMs': resolvedPosMs, if (equivalentIds.length > 1) 'mergedAliases': equivalentIds.length})}',
    );
  }
}

/// Resolves [VideoItem] metadata for watch history across catalog, downloads,
/// favorites, watch-later, existing history, or offline local path fallback.
VideoItem? resolveVideoForWatchHistory(
  Ref ref,
  String videoId, {
  VideoItem? primary,
  String localPath = '',
}) {
  if (primary != null && primary.id.isNotEmpty) return primary;
  final fromCatalog = ref.read(videosByIdProvider)[videoId];
  if (fromCatalog != null) return fromCatalog;

  final sourceId =
      ref.read(dataSourceRegistryProvider).resolveSourceForVideoId(videoId)?.id ??
      '';
  final equivalentIds = ref
      .read(videoIdAliasIndexProvider)
      .equivalentIds(videoId, sourceId: sourceId);
  final byId = ref.read(videosByIdProvider);
  for (final eqId in equivalentIds) {
    final aliasCatalog = byId[eqId];
    if (aliasCatalog != null) return aliasCatalog;
  }
  final dl = ref.read(downloadsStoreProvider).tasks.where((t) => equivalentIds.contains(t.videoId.trim())).firstOrNull;
  if (dl != null) {
    final trimmedAuthor = dl.author.trim();
    final trimmedViews = dl.viewsLabel.trim();
    return VideoItem(
      id: dl.videoId,
      sourceId: dl.sourceId.isNotEmpty ? dl.sourceId : sourceId,
      title: dl.title.isNotEmpty ? dl.title : dl.videoId,
      coverUrl: dl.coverUrl,
      duration: dl.duration,
      isNsfw: dl.isNsfw,
      posterSeed: dl.posterSeed,
      subtitle: trimmedAuthor.isNotEmpty ? trimmedAuthor : trimmedViews,
      badges: [
        if (dl.resolution.trim().isNotEmpty) dl.resolution.trim(),
        if (dl.sizeLabel.trim().isNotEmpty) dl.sizeLabel.trim(),
      ],
    );
  }
  final fav = ref.read(favoritesStoreProvider).items.where((f) => equivalentIds.contains(f.videoId.trim())).firstOrNull;
  if (fav != null) {
    final trimmedAuthor = fav.author.trim();
    final trimmedViews = fav.viewsLabel.trim();
    return VideoItem(
      id: fav.videoId,
      sourceId: sourceId,
      title: fav.customTitle.isNotEmpty ? fav.customTitle : fav.videoId,
      coverUrl: fav.coverUrl,
      duration: fav.duration,
      publishDate: fav.addedAt,
      isNsfw: fav.isNsfw,
      posterSeed: fav.videoId.hashCode.abs() % 5,
      subtitle: trimmedAuthor.isNotEmpty ? trimmedAuthor : trimmedViews,
      badges: trimmedAuthor.isNotEmpty && trimmedViews.isNotEmpty
          ? [trimmedViews]
          : const [],
      accessLock: fav.isVip
          ? const MediaAccessLock(badge: '受限', title: '当前内容受限，暂不可播放')
          : null,
    );
  }
  final later = ref.read(watchLaterStoreProvider).where((v) => equivalentIds.contains(v.id.trim())).firstOrNull;
  if (later != null) return later;
  final hist = ref.read(watchHistoryStoreProvider).where((h) => equivalentIds.contains(h.videoId.trim())).firstOrNull;
  if (hist != null) {
    final trimmedAuthor = hist.author.trim();
    final trimmedViews = hist.viewsLabel.trim();
    return VideoItem(
      id: hist.videoId,
      sourceId: sourceId,
      title: hist.title.isNotEmpty ? hist.title : hist.videoId,
      coverUrl: hist.coverUrl,
      duration: hist.duration,
      isNsfw: hist.isNsfw,
      posterSeed: hist.posterSeed,
      subtitle: trimmedAuthor.isNotEmpty ? trimmedAuthor : trimmedViews,
      badges: trimmedAuthor.isNotEmpty && trimmedViews.isNotEmpty
          ? [trimmedViews]
          : const [],
      accessLock: hist.isVip
          ? const MediaAccessLock(badge: '受限', title: '当前内容受限，暂不可播放')
          : null,
    );
  }
  if (localPath.trim().isNotEmpty) {
    return VideoItem(
      id: videoId,
      sourceId: sourceId,
      title: videoId,
      isNsfw: true,
      posterSeed: videoId.hashCode.abs() % 5,
    );
  }
  return null;
}

final watchHistoryStoreProvider =
    NotifierProvider<WatchHistoryStoreNotifier, List<WatchHistoryEntry>>(
      WatchHistoryStoreNotifier.new,
    );
