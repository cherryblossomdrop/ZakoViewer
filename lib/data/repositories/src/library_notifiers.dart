import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'catalog_repository.dart';
import 'library_repositories.dart';

export 'downloads_store_notifier.dart';
export 'favorites_store_notifier.dart';
export 'watch_history_store_notifier.dart';

/// Binds a repository stream to a notifier for its lifetime.
void bindLibraryStream<T>(
  Ref ref,
  Stream<T>? stream,
  void Function(T data) onData,
) {
  if (stream == null) return;
  final sub = stream.listen(onData);
  ref.onDispose(sub.cancel);
}

/// Search history state supporting single removal, clear all, add, and SFW-only hiding.
class SearchHistoryNotifier extends Notifier<List<String>> {
  List<SearchHistoryEntity> _allEntries = const [];

  List<String> _projectVisible(List<SearchHistoryEntity> entries, bool sfwOnly) {
    return List<String>.unmodifiable([
      for (final e in entries)
        if (!sfwOnly || !e.isNsfw) e.query,
    ]);
  }

  @override
  List<String> build() {
    final repo = ref.watch(historyRepositoryProvider);
    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
    final entityStream = repo.watchSearchHistoryEntities();
    if (entityStream != null) {
      bindLibraryStream<List<SearchHistoryEntity>>(ref, entityStream, (entries) {
        _allEntries = List<SearchHistoryEntity>.unmodifiable(entries);
        state = _projectVisible(_allEntries, ref.read(sfwOnlyEnabledProvider));
      });
    } else {
      bindLibraryStream(ref, repo.watchSearchHistory(), (queries) {
        final prevRating = {for (final e in _allEntries) e.query: e.isNsfw};
        _allEntries = List<SearchHistoryEntity>.unmodifiable([
          for (final q in queries)
            SearchHistoryEntity(
              query: q,
              searchedAt: 0,
              isNsfw: prevRating[q] ?? false,
            ),
        ]);
        state = _projectVisible(_allEntries, ref.read(sfwOnlyEnabledProvider));
      });
    }
    _allEntries = List<SearchHistoryEntity>.unmodifiable(
      repo.loadSearchHistoryEntities(),
    );
    return _projectVisible(_allEntries, sfwOnly);
  }

  void add(String query, {bool? isNsfw}) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    final resolvedNsfw =
        isNsfw ??
        (sfwOnly
            ? false
            : (ref.read(activeDataSourceProvider)?.isNsfw ?? false));
    final entry = SearchHistoryEntity(
      query: trimmed,
      searchedAt: DateTime.now().millisecondsSinceEpoch,
      isNsfw: resolvedNsfw,
    );
    _allEntries = List<SearchHistoryEntity>.unmodifiable([
      entry,
      for (final item in _allEntries)
        if (item.query != trimmed) item,
    ].take(50));
    state = _projectVisible(_allEntries, sfwOnly).take(12).toList(growable: false);
    unawaited(
      ref
          .read(historyRepositoryProvider)
          .upsertSearchHistory(trimmed, isNsfw: resolvedNsfw),
    );
  }

  void remove(String query) {
    final nextAll = [
      for (final item in _allEntries)
        if (item.query != query) item,
    ];
    if (nextAll.length == _allEntries.length) return;
    _allEntries = List<SearchHistoryEntity>.unmodifiable(nextAll);
    state = _projectVisible(_allEntries, ref.read(sfwOnlyEnabledProvider));
    unawaited(ref.read(historyRepositoryProvider).deleteSearchHistory(query));
  }

  void clear() {
    if (_allEntries.isEmpty && state.isEmpty) return;
    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    if (sfwOnly) {
      // Hide-only: only clear visible SFW search entries; preserve hidden NSFW ones.
      final hidden = [for (final e in _allEntries) if (e.isNsfw) e];
      final removed = [for (final e in _allEntries) if (!e.isNsfw) e.query];
      _allEntries = List<SearchHistoryEntity>.unmodifiable(hidden);
      state = const [];
      final repo = ref.read(historyRepositoryProvider);
      for (final q in removed) {
        unawaited(repo.deleteSearchHistory(q));
      }
      return;
    }
    _allEntries = const [];
    state = const [];
    unawaited(ref.read(historyRepositoryProvider).clearSearchHistory());
  }
}

final searchHistoryProvider =
    NotifierProvider<SearchHistoryNotifier, List<String>>(SearchHistoryNotifier.new);

/// Interactive watch-later queue.
class WatchLaterStoreNotifier extends Notifier<List<VideoItem>> {
  @override
  List<VideoItem> build() {
    final repo = ref.watch(historyRepositoryProvider);
    final ids = repo.loadWatchLaterIds();
    final byId = ref.read(videosByIdProvider);
    final entityStream = repo.watchWatchLaterEntities();
    if (entityStream != null) {
      bindLibraryStream<List<WatchLaterEntity>>(ref, entityStream, (entities) {
        final lookup = ref.read(videosByIdProvider);
        state = List<VideoItem>.unmodifiable([
          for (final e in entities)
            if (lookup[e.videoId] case final catalogVideo?)
              catalogVideo.copyWith(
                subtitle: catalogVideo.subtitle.isNotEmpty
                    ? catalogVideo.subtitle
                    : (e.author.trim().isNotEmpty
                          ? e.author.trim()
                          : e.viewsLabel.trim()),
                badges: catalogVideo.badges.isNotEmpty
                    ? catalogVideo.badges
                    : (e.viewsLabel.trim().isNotEmpty
                          ? [e.viewsLabel.trim()]
                          : const []),
                duration: catalogVideo.duration.isNotEmpty
                    ? catalogVideo.duration
                    : e.duration,
                isNsfw: catalogVideo.isNsfw || e.isNsfw,
              )
            else
              e.toVideoItem(),
        ]);
      });
    } else {
      bindLibraryStream<List<String>>(ref, repo.watchWatchLaterIds(), (nextIds) {
        final lookup = ref.read(videosByIdProvider);
        state = List<VideoItem>.unmodifiable([for (final id in nextIds) ?lookup[id]]);
      });
    }
    return List<VideoItem>.unmodifiable([for (final id in ids) ?byId[id]]);
  }

  void _commit(List<VideoItem> next) {
    state = List<VideoItem>.unmodifiable(next);
    unawaited(ref.read(historyRepositoryProvider).saveWatchLaterItems(state));
  }

  void add(VideoItem video) {
    if (!state.any((v) => v.id == video.id)) _commit([video, ...state]);
  }

  void addAllByIds(Iterable<String> videoIds) {
    final byId = ref.read(videosByIdProvider);
    final existingIds = {for (final video in state) video.id};
    final additions = <VideoItem>[];
    for (final id in videoIds) {
      if (existingIds.contains(id)) continue;
      final video = byId[id];
      if (video == null) continue;
      existingIds.add(id);
      additions.add(video);
    }
    if (additions.isNotEmpty) _commit([...additions, ...state]);
  }

  void removeBatch(Set<String> videoIds) {
    final next = state.where((v) => !videoIds.contains(v.id)).toList();
    if (next.length != state.length) _commit(next);
  }
}

final watchLaterStoreProvider =
    NotifierProvider<WatchLaterStoreNotifier, List<VideoItem>>(WatchLaterStoreNotifier.new);
