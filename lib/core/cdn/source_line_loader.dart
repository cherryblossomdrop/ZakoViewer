import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/video_models.dart';
import '../../data/repositories/catalog_repository.dart';
import '../../data/source/video_data_source.dart';
import '../config/app_settings_state.dart';
import '../logger/zako_logger.dart';
import '../platform/platform_providers.dart';
import '../player/playback_source_coordinator.dart';

/// Cache-first per-source stream line loader: fetches dynamically only when
/// [sourceLineCacheProvider] has no cached line list for the target `sourceId`.
class SourceLineLoader {
  SourceLineLoader(this._ref);

  static const String _tag = 'SourceLineLoader';
  final Ref _ref;
  final Map<String, Future<List<String>>> _inflight = {};

  Future<List<String>> ensureLinesLoaded(String sourceId) {
    final normalized = sourceId.trim().isEmpty ? 'cosav' : sourceId.trim();
    final cached = _ref.read(sourceLineCacheProvider)[normalized];
    if (cached != null && cached.isNotEmpty) {
      return Future<List<String>>.value(cached);
    }
    return _inflight[normalized] ??= _fetchAndCache(normalized);
  }

  Future<List<String>> _fetchAndCache(String sourceId) async {
    try {
      final memNames = _scanRemoteMemoryCache(sourceId);
      if (memNames.isNotEmpty) {
        _ref.read(sourceLineCacheProvider.notifier).recordLines(sourceId, memNames);
        return _ref.read(sourceLineCacheProvider)[sourceId] ?? memNames;
      }

      final liveMode = _ref.read(liveNetworkModeProvider);
      final unlocked = _ref.read(settingsProvider).cosAvUnlocked;
      if (!liveMode || !unlocked) {
        return const [];
      }

      final source = _ref.read(dataSourceRegistryProvider).findById(sourceId);
      if (source == null) return const [];

      _ref.read(fetchingSourceLinesProvider.notifier).setFetching(sourceId, true);
      final logs = _ref.read(logsProvider.notifier);
      logs.info(_tag, 'Cache miss for $sourceId lines; probing remote catalog...');

      List<VideoItem> items = const [];
      try {
        items = await source.getRecommend();
      } catch (_) {
        items = const [];
      }
      if (items.isEmpty) {
        try {
          items = (await source.getVideoLists(page: 1, limit: 5)).items;
        } catch (_) {
          items = const [];
        }
      }
      if (!_ref.mounted) return const [];

      if (items.isNotEmpty) {
        _ref.read(remoteVideosCacheProvider.notifier).putAll(items);
        final listNames = _collectNamesFromVideos(items, sourceId);
        if (listNames.isNotEmpty) {
          _ref.read(sourceLineCacheProvider.notifier).recordLines(sourceId, listNames);
          logs.info(_tag, 'Cached ${listNames.length} lines for $sourceId from list');
          return _ref.read(sourceLineCacheProvider)[sourceId] ?? listNames;
        }
      }

      for (final candidate in items.take(2)) {
        try {
          final detail = await source.getVideoDetail(candidate.id);
          if (!_ref.mounted || detail == null) continue;
          _ref.read(remoteVideosCacheProvider.notifier).put(detail);
          final names = _collectNamesFromVideos([detail], sourceId);
          if (names.isNotEmpty) {
            _ref.read(sourceLineCacheProvider.notifier).recordLines(sourceId, names);
            logs.info(
              _tag,
              'Cached ${names.length} lines for $sourceId from detail (${candidate.id}): ${names.join(', ')}',
            );
            return _ref.read(sourceLineCacheProvider)[sourceId] ?? names;
          }
        } catch (_) {
          // Try next sample item.
        }
      }

      logs.warn(_tag, 'No stream lines discovered yet for $sourceId');
      return const [];
    } catch (e) {
      if (_ref.mounted) {
        _ref.read(logsProvider.notifier).warn(
          _tag,
          'Failed loading dynamic lines for $sourceId: $e',
        );
      }
      return const [];
    } finally {
      if (_ref.mounted) {
        _ref.read(fetchingSourceLinesProvider.notifier).setFetching(sourceId, false);
      }
      _inflight.remove(sourceId);
    }
  }

  List<String> _scanRemoteMemoryCache(String sourceId) {
    final remoteMap = _ref.read(remoteVideosCacheProvider);
    return _collectNamesFromVideos(remoteMap.values, sourceId);
  }

  List<String> _collectNamesFromVideos(
    Iterable<VideoItem> videos,
    String sourceId,
  ) {
    final seen = <String>{};
    final collected = <String>[];
    for (final v in videos) {
      final resolvedSource = resolveVideoSourceId(
        v,
        fallbackActiveSourceId: '',
      );
      if (resolvedSource != sourceId) continue;
      final lines = PlaybackSourceCoordinator.collectCandidateLines(v);
      for (final line in lines) {
        final name = line.name.trim();
        if (name.isNotEmpty && seen.add(name)) {
          collected.add(name);
        }
      }
      if (collected.length >= 2) break;
    }
    return collected;
  }
}

final sourceLineLoaderProvider = Provider<SourceLineLoader>(
  SourceLineLoader.new,
);
