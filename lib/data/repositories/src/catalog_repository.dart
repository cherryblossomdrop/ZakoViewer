import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'seed_videos_data.dart';
import 'video_id_alias_index.dart';

/// Contract for loading the video catalog from memory, network, or local cache.
abstract interface class CatalogRepository {
  bool get requiresActivation;

  List<VideoItem> loadCatalog();
}

/// Default test-safe in-memory catalog repository backed by [kSeedVideos].
class InMemoryCatalogRepository implements CatalogRepository {
  InMemoryCatalogRepository({
    List<VideoItem>? seed,
    this.requiresActivation = false,
  }) : _seed = List<VideoItem>.unmodifiable(seed ?? kSeedVideos);

  final List<VideoItem> _seed;

  @override
  final bool requiresActivation;

  @override
  List<VideoItem> loadCatalog() => _seed;
}

final catalogRepositoryProvider = Provider<CatalogRepository>(
  (ref) => InMemoryCatalogRepository(),
);

/// Full catalog of videos supplied by [catalogRepositoryProvider].
final catalogVideosProvider = Provider<List<VideoItem>>(
  (ref) => ref.watch(catalogRepositoryProvider).loadCatalog(),
);

/// In-memory cache of live remote videos fetched via [VideoDataSource].
class RemoteVideosCacheNotifier extends Notifier<Map<String, VideoItem>> {
  @override
  Map<String, VideoItem> build() {
    ref.listen<(int, String?)>(
      jsPluginManagerProvider.select(
        (s) => (s.revision, s.lastInvalidatedPluginId),
      ),
      (prev, next) {
        final pluginId = next.$2;
        if (pluginId != null && pluginId.isNotEmpty) {
          removeBySourceId(pluginId);
        }
      },
    );
    ref.listen<bool>(sfwOnlyEnabledProvider, (prev, next) {
      if (next) {
        removeNsfwItems();
      }
    });
    return const {};
  }

  /// Evicts all NSFW-rated remote items from the in-memory cache.
  void removeNsfwItems() {
    if (state.isEmpty) return;
    final next = <String, VideoItem>{};
    var removed = false;
    for (final entry in state.entries) {
      if (entry.value.isNsfw) {
        removed = true;
      } else {
        next[entry.key] = entry.value;
      }
    }
    if (removed) {
      state = Map.unmodifiable(next);
    }
  }

  /// Drops all cached remote items originating from [sourceId].
  void removeBySourceId(String sourceId) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty || state.isEmpty) return;
    final next = <String, VideoItem>{};
    var removed = false;
    for (final entry in state.entries) {
      if (entry.value.sourceId.trim() == normalized) {
        removed = true;
      } else {
        next[entry.key] = entry.value;
      }
    }
    if (removed) {
      final removedCount = state.length - next.length;
      state = Map.unmodifiable(next);
      ref.read(logsProvider.notifier).debug(
        'CatalogCache',
        'Evicted cached remote items: ${formatLogFields({'sourceId': normalized, 'removed': removedCount})}',
      );
    }
  }

  void put(VideoItem video, {String? aliasId}) {
    final canonicalId = video.id.trim();
    final normalizedAlias = aliasId?.trim() ?? '';
    if (canonicalId.isEmpty && normalizedAlias.isEmpty) return;
    final next = Map<String, VideoItem>.from(state);
    if (canonicalId.isNotEmpty) next[canonicalId] = video;
    if (normalizedAlias.isNotEmpty && normalizedAlias != canonicalId) {
      next[normalizedAlias] = video;
    }
    state = Map.unmodifiable(next);
    if (canonicalId.isNotEmpty &&
        normalizedAlias.isNotEmpty &&
        normalizedAlias != canonicalId) {
      ref
          .read(videoIdAliasIndexProvider.notifier)
          .registerAlias(
            requestedId: normalizedAlias,
            canonicalId: canonicalId,
            sourceId: video.sourceId,
          );
    }
  }

  void putAll(Iterable<VideoItem> videos) {
    final next = Map<String, VideoItem>.from(state);
    var changed = false;
    for (final video in videos) {
      if (video.id.isEmpty) continue;
      final existing = next[video.id];
      if (existing != null &&
          video.videoLines.isEmpty &&
          video.mp4Lines.isEmpty &&
          video.namedLines.isEmpty &&
          video.comments.isEmpty &&
          video.relatedVideos.isEmpty) {
        next[video.id] = video.copyWith(
          videoLines: existing.videoLines,
          mp4Lines: existing.mp4Lines,
          namedLines: video.namedLines.isNotEmpty
              ? video.namedLines
              : existing.namedLines,
          comments: existing.comments,
          relatedVideos: existing.relatedVideos,
          trendingVideos: video.trendingVideos.isNotEmpty
              ? video.trendingVideos
              : existing.trendingVideos,
          isVip: video.isVip || existing.isVip,
          vipUnlockDays: video.vipUnlockDays ?? existing.vipUnlockDays,
          vipUnlockMessage: video.vipUnlockMessage ?? existing.vipUnlockMessage,
          viewsCount: video.viewsCount > 0
              ? video.viewsCount
              : existing.viewsCount,
          viewsLabel: video.viewsLabel.isNotEmpty
              ? video.viewsLabel
              : existing.viewsLabel,
          author: video.author.isNotEmpty ? video.author : existing.author,
          duration: video.duration.isNotEmpty
              ? video.duration
              : existing.duration,
          description: video.description.isNotEmpty
              ? video.description
              : existing.description,
          galleryUrls: video.galleryUrls.isNotEmpty
              ? video.galleryUrls
              : existing.galleryUrls,
          metadataLinks: video.metadataLinks.isNotEmpty
              ? video.metadataLinks
              : existing.metadataLinks,
          coverHeaders: video.coverHeaders.isNotEmpty
              ? video.coverHeaders
              : existing.coverHeaders,
          likesCount: video.likesCount ?? existing.likesCount,
          likeRatio: video.likeRatio ?? existing.likeRatio,
          playlist: video.playlist ?? existing.playlist,
          commentsCount: video.commentsCount ?? existing.commentsCount,
        );
      } else {
        next[video.id] = video;
      }
      changed = true;
    }
    if (changed) {
      state = Map.unmodifiable(next);
    }
  }
}

final remoteVideosCacheProvider =
    NotifierProvider<RemoteVideosCacheNotifier, Map<String, VideoItem>>(
      RemoteVideosCacheNotifier.new,
    );

/// Lazily built unmodifiable lookup map (`videoId -> VideoItem`) for O(1) access,
/// merging local seed catalog and cached remote items.
final videosByIdProvider = Provider<Map<String, VideoItem>>((ref) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final catalog = ref.watch(catalogVideosProvider);
  final remote = ref.watch(remoteVideosCacheProvider);
  return Map.unmodifiable({
    for (final video in catalog)
      if (!sfwOnly || !video.isNsfw) video.id: video,
    for (final entry in remote.entries)
      if (!sfwOnly || !entry.value.isNsfw) entry.key: entry.value,
  });
});

/// Lazily computed and cached related videos for a given `videoId`.
final relatedVideosProvider =
    Provider.family<List<VideoItem>, String>((ref, videoId) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final liveMode = ref.watch(liveNetworkModeProvider);
  final catalog = ref.watch(catalogVideosProvider);
  final current = ref.watch(videosByIdProvider)[videoId];
  if (current == null) return const [];
  if (current.relatedVideos.isNotEmpty) {
    return List.unmodifiable([
      for (final v in current.relatedVideos)
        if (!sfwOnly || !v.isNsfw) v,
    ].take(12));
  }
  if (liveMode || !catalog.any((v) => v.id == current.id)) {
    return const <VideoItem>[];
  }
  final others = catalog
      .where((v) => v.id != current.id && (!sfwOnly || !v.isNsfw))
      .toList();
  others.sort((a, b) {
    final aMatch = a.category == current.category ? 0 : 1;
    final bMatch = b.category == current.category ? 0 : 1;
    if (aMatch != bMatch) return aMatch.compareTo(bMatch);
    return b.viewsCount.compareTo(a.viewsCount);
  });
  return List.unmodifiable(others.take(6));
});

/// Lazily exposed trending videos attached to a cached [VideoItem].
final trendingVideosProvider =
    Provider.family<List<VideoItem>, String>((ref, videoId) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final current = ref.watch(videosByIdProvider)[videoId];
  if (current == null || current.trendingVideos.isEmpty) return const [];
  return List.unmodifiable([
    for (final v in current.trendingVideos)
      if (!sfwOnly || !v.isNsfw) v,
  ]);
});

/// Active [SourceFilterCatalog] resolved dynamically for the current data source.
final activeSourceFilterCatalogProvider = Provider<SourceFilterCatalog>((ref) {
  final isLiveMode = ref.watch(liveNetworkModeProvider);
  if (!isLiveMode) {
    final catalog = ref.watch(catalogVideosProvider);
    return buildOfflineFilterCatalog(catalog);
  }

  final activeSource = ref.watch(activeDataSourceProvider);
  final configuredSourceId = ref.watch(
    settingsProvider.select((s) => s.activeSourceId),
  );
  final store = ref.watch(sourceFilterCatalogStoreProvider);
  final sourceId = activeSource?.id ?? configuredSourceId.trim();
  return store[sourceId] ??
      activeSource?.defaultFilterCatalog ??
      defaultFilterCatalogForSource(sourceId);
});
