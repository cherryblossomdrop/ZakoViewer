import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'video_id_alias_index.dart';

/// Contract for loading the video catalog from memory, network, or local cache.
abstract interface class CatalogRepository {
  bool get requiresActivation;

  List<VideoItem> loadCatalog();
}

/// Default empty in-memory catalog repository (tests may inject fixtures via [seed]).
class InMemoryCatalogRepository implements CatalogRepository {
  InMemoryCatalogRepository({
    List<VideoItem>? seed,
    this.requiresActivation = false,
  }) : _seed = List<VideoItem>.unmodifiable(seed ?? const []);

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
          video.lines.isEmpty &&
          video.sections.isEmpty) {
        next[video.id] = video.copyWith(
          canonicalId: video.canonicalId ?? existing.canonicalId,
          aliasIds: video.aliasIds.isNotEmpty
              ? video.aliasIds
              : existing.aliasIds,
          lines: existing.lines,
          sections: existing.sections,
          accessLock: video.accessLock ?? existing.accessLock,
          subtitle: video.subtitle.isNotEmpty
              ? video.subtitle
              : existing.subtitle,
          badges: video.badges.isNotEmpty ? video.badges : existing.badges,
          duration: video.duration.isNotEmpty
              ? video.duration
              : existing.duration,
          publishDate: video.publishDate.isNotEmpty
              ? video.publishDate
              : existing.publishDate,
          coverHeaders: video.coverHeaders.isNotEmpty
              ? video.coverHeaders
              : existing.coverHeaders,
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
  final sectionRelated = current.relatedMediaItems;
  if (sectionRelated.isNotEmpty) {
    return List.unmodifiable([
      for (final v in sectionRelated)
        if (!sfwOnly || !v.isNsfw) v,
    ].take(12));
  }
  if (liveMode || !catalog.any((v) => v.id == current.id)) {
    return const <VideoItem>[];
  }
  final others = catalog
      .where((v) => v.id != current.id && (!sfwOnly || !v.isNsfw))
      .toList();
  return List.unmodifiable(others.take(6));
});

/// Lazily exposed secondary media-rail items attached to a cached [VideoItem].
final trendingVideosProvider =
    Provider.family<List<VideoItem>, String>((ref, videoId) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final current = ref.watch(videosByIdProvider)[videoId];
  if (current == null) return const [];
  final rails = current.sections.whereType<DetailMediaRailSection>().toList();
  if (rails.length < 2) return const [];
  return List.unmodifiable([
    for (final v in rails[1].items)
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
