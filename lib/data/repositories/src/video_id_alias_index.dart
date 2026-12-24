import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

/// Immutable, source-scoped bidirectional equivalence index mapping between
/// requested alias video IDs and canonical plugin video IDs.
@immutable
class VideoIdAliasIndex {
  const VideoIdAliasIndex._({
    required this._groupsBySource,
    required this._canonicalByScopedKey,
  });

  const VideoIdAliasIndex.empty()
    : _groupsBySource = const {},
      _canonicalByScopedKey = const {};

  final Map<String, Map<String, Set<String>>> _groupsBySource;
  final Map<String, String> _canonicalByScopedKey;

  bool get isEmpty => _groupsBySource.isEmpty;

  static String _scopedKey(String sourceId, String videoId) =>
      '$sourceId\u0000$videoId';

  /// Returns all known equivalent IDs for [videoId], scoped to [sourceId] when
  /// non-empty (plus unscoped aliases) to prevent cross-source collisions.
  Set<String> equivalentIds(String videoId, {String sourceId = ''}) {
    final id = videoId.trim();
    if (id.isEmpty) return const {};
    final src = sourceId.trim();
    final result = <String>{id};
    if (src.isNotEmpty) {
      final scoped = _groupsBySource[src]?[id];
      if (scoped != null) result.addAll(scoped);
      final unscoped = _groupsBySource['']?[id];
      if (unscoped != null) result.addAll(unscoped);
    } else {
      for (final sourceMap in _groupsBySource.values) {
        final group = sourceMap[id];
        if (group != null) result.addAll(group);
      }
    }
    return Set<String>.unmodifiable(result);
  }

  /// Expands every non-empty trimmed ID in [candidateIds] into the union of
  /// their equivalent alias sets.
  Set<String> expandAll(Iterable<String> candidateIds, {String sourceId = ''}) {
    final result = <String>{};
    for (final raw in candidateIds) {
      final id = raw.trim();
      if (id.isEmpty) continue;
      result.addAll(equivalentIds(id, sourceId: sourceId));
    }
    return Set<String>.unmodifiable(result);
  }

  /// Returns the preferred canonical ID associated with [videoId], if known.
  String? canonicalIdFor(String videoId, {String sourceId = ''}) {
    final id = videoId.trim();
    if (id.isEmpty) return null;
    final src = sourceId.trim();
    if (src.isNotEmpty) {
      return _canonicalByScopedKey[_scopedKey(src, id)] ??
          _canonicalByScopedKey[_scopedKey('', id)];
    }
    final unscoped = _canonicalByScopedKey[_scopedKey('', id)];
    if (unscoped != null) return unscoped;
    for (final sourceKey in _groupsBySource.keys) {
      final found = _canonicalByScopedKey[_scopedKey(sourceKey, id)];
      if (found != null) return found;
    }
    return null;
  }

  /// Returns a new index with [requestedId] and [canonicalId] merged into the
  /// same equivalence group under [sourceId], setting [canonicalId] as preferred.
  VideoIdAliasIndex withAlias({
    required String requestedId,
    required String canonicalId,
    String sourceId = '',
  }) {
    final req = requestedId.trim();
    final canon = canonicalId.trim();
    final src = sourceId.trim();
    if (req.isEmpty || canon.isEmpty || req == canon) return this;

    final existingSourceMap = _groupsBySource[src];
    final currentGroup = existingSourceMap?[canon];
    if (currentGroup != null &&
        currentGroup.contains(req) &&
        _canonicalByScopedKey[_scopedKey(src, req)] == canon &&
        _canonicalByScopedKey[_scopedKey(src, canon)] == canon) {
      return this;
    }

    final merged = <String>{req, canon};
    final reqGroup = existingSourceMap?[req];
    if (reqGroup != null) merged.addAll(reqGroup);
    if (currentGroup != null) merged.addAll(currentGroup);

    if (src.isNotEmpty) {
      final unscoped = _groupsBySource[''];
      if (unscoped != null) {
        final uReq = unscoped[req];
        if (uReq != null) merged.addAll(uReq);
        final uCanon = unscoped[canon];
        if (uCanon != null) merged.addAll(uCanon);
      }
    }

    final frozenGroup = Set<String>.unmodifiable(merged);
    final nextGroupsBySource = <String, Map<String, Set<String>>>{
      for (final entry in _groupsBySource.entries) entry.key: entry.value,
    };
    final nextSourceMap = <String, Set<String>>{
      ...?existingSourceMap,
    };
    final nextCanonical = Map<String, String>.from(_canonicalByScopedKey);

    for (final member in frozenGroup) {
      nextSourceMap[member] = frozenGroup;
      nextCanonical[_scopedKey(src, member)] = canon;
    }
    nextGroupsBySource[src] = Map<String, Set<String>>.unmodifiable(nextSourceMap);

    return VideoIdAliasIndex._(
      groupsBySource: Map<String, Map<String, Set<String>>>.unmodifiable(
        nextGroupsBySource,
      ),
      canonicalByScopedKey: Map<String, String>.unmodifiable(nextCanonical),
    );
  }
}

/// Runtime notifier holding observed `requestedAliasId <-> canonicalId` mappings.
class VideoIdAliasIndexNotifier extends Notifier<VideoIdAliasIndex> {
  @override
  VideoIdAliasIndex build() => const VideoIdAliasIndex.empty();

  /// Registers a bidirectional alias link between [requestedId] and [canonicalId].
  void registerAlias({
    required String requestedId,
    required String canonicalId,
    String sourceId = '',
  }) {
    final next = state.withAlias(
      requestedId: requestedId,
      canonicalId: canonicalId,
      sourceId: sourceId,
    );
    if (!identical(next, state)) {
      state = next;
    }
  }
}

final videoIdAliasIndexProvider =
    NotifierProvider<VideoIdAliasIndexNotifier, VideoIdAliasIndex>(
      VideoIdAliasIndexNotifier.new,
    );

bool _isSourceCompatible(String a, String b) {
  final sa = a.trim();
  final sb = b.trim();
  return sa.isEmpty || sb.isEmpty || sa == sb;
}

bool _isHttpCover(String url) {
  final lower = url.trim().toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

bool _areDurationsCompatible(String a, String b) {
  final da = DurationFormatter.format(a);
  final db = DurationFormatter.format(b);
  if (da.isEmpty || db.isEmpty) return true;
  return da == db;
}

/// Discovers generic, safe alias IDs for [video] in offline scenarios without
/// relying on any hardcoded plugin name or site prefix.
Set<String> discoverOfflineAliasIdsForVideo({
  required VideoItem video,
  Iterable<DownloadTask> downloadTasks = const [],
  Iterable<FavoriteVideo> favorites = const [],
  Iterable<WatchHistoryEntry> historyEntries = const [],
}) {
  final id = video.id.trim();
  final knownAliases = <String>{
    if (video.canonicalId != null && video.canonicalId!.trim().isNotEmpty)
      video.canonicalId!.trim(),
    for (final a in video.aliasIds)
      if (a.trim().isNotEmpty) a.trim(),
  }..remove(id);
  final sourceId = video.sourceId.trim();
  final normTitle = video.title.trim().toLowerCase();
  final coverUrl = video.coverUrl.trim();
  final discovered = <String>{...knownAliases};

  // Rule 1: Exact canonical/alias ID match across local library records.
  if (knownAliases.isNotEmpty) {
    for (final task in downloadTasks) {
      final tid = task.videoId.trim();
      if (knownAliases.contains(tid) &&
          _isSourceCompatible(sourceId, task.sourceId)) {
        discovered.add(tid);
      }
    }
    for (final fav in favorites) {
      final fid = fav.videoId.trim();
      if (knownAliases.contains(fid)) discovered.add(fid);
    }
    for (final hist in historyEntries) {
      final hid = hist.videoId.trim();
      if (knownAliases.contains(hid)) discovered.add(hid);
    }
  }

  // Rule 2: Same non-empty sourceId + exact title (>=4 chars) + exact HTTP coverUrl
  // (+ compatible duration when both sides are present).
  if (sourceId.isNotEmpty && normTitle.length >= 4 && _isHttpCover(coverUrl)) {
    for (final task in downloadTasks) {
      final tid = task.videoId.trim();
      if (tid.isEmpty || tid == id) continue;
      if (task.sourceId.trim() != sourceId) continue;
      if (task.title.trim().toLowerCase() != normTitle) continue;
      if (task.coverUrl.trim() != coverUrl) continue;
      if (!_areDurationsCompatible(video.duration, task.duration)) continue;
      discovered.add(tid);
    }
  }

  return Set<String>.unmodifiable(discovered);
}
