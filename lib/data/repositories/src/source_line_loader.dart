import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'catalog_repository.dart';

/// Cache-first per-source stream line loader: fetches dynamically only when
/// [sourceLineCacheProvider] has no persisted line list for the target `sourceId`,
/// and suppresses repeated retry storms when a source is unreachable or blocked.
class SourceLineLoader {
  SourceLineLoader(this._ref);

  static const String _tag = 'SourceLineLoader';
  static const Duration _failureCooldown = Duration(minutes: 10);

  final Ref _ref;
  final Map<String, Future<List<String>>> _inflight = {};
  final Map<String, DateTime> _failedUntil = {};
  final Map<String, int> _generations = {};

  /// Invalidates cached lines, cooldowns, and in-flight probes for [sourceId].
  void invalidateSource(String sourceId) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty) return;
    _generations[normalized] = (_generations[normalized] ?? 0) + 1;
    _inflight.remove(normalized);
    _failedUntil.remove(normalized);
    if (_ref.mounted) {
      unawaited(
        _ref.read(sourceLineCacheProvider.notifier).clearSource(normalized),
      );
    }
  }

  Future<List<String>> ensureLinesLoaded(
    String sourceId, {
    bool forceRetry = false,
    List<VideoItem>? seedItems,
  }) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty) return Future<List<String>>.value(const []);
    final cached = _ref.read(sourceLineCacheProvider)[normalized];
    if (cached != null && cached.isNotEmpty) {
      _failedUntil.remove(normalized);
      return Future<List<String>>.value(cached);
    }

    final activeInflight = _inflight[normalized];
    if (activeInflight != null) return activeInflight;

    if (forceRetry) {
      _failedUntil.remove(normalized);
    } else {
      final cooldownUntil = _failedUntil[normalized];
      if (cooldownUntil != null && DateTime.now().isBefore(cooldownUntil)) {
        return Future<List<String>>.value(const []);
      }
    }

    return _inflight[normalized] = _fetchAndCache(
      normalized,
      seedItems: seedItems,
    );
  }

  Future<List<String>> _fetchAndCache(
    String sourceId, {
    List<VideoItem>? seedItems,
  }) async {
    final gen = _generations[sourceId] ?? 0;
    bool isStale() => !_ref.mounted || (_generations[sourceId] ?? 0) != gen;
    try {
      final memNames = _scanRemoteMemoryCache(sourceId);
      if (memNames.isNotEmpty) {
        if (isStale()) return const [];
        _ref.read(sourceLineCacheProvider.notifier).recordLines(sourceId, memNames);
        _failedUntil.remove(sourceId);
        return _ref.read(sourceLineCacheProvider)[sourceId] ?? memNames;
      }

      final liveMode = _ref.read(liveNetworkModeProvider);
      if (!liveMode) {
        return const [];
      }

      final source = _ref.read(dataSourceRegistryProvider).findById(sourceId);
      if (source == null) return const [];

      _ref.read(fetchingSourceLinesProvider.notifier).setFetching(sourceId, true);
      final logs = _ref.read(logsProvider.notifier);
      logs.info(_tag, 'Cache miss for $sourceId lines; probing remote catalog...');

      List<VideoItem> items =
          (seedItems != null && seedItems.isNotEmpty) ? seedItems : const [];
      var hardFailure = false;
      if (items.isEmpty && source.supportsHomeSections) {
        try {
          final sections = await source.getHomeSections();
          items = [
            for (final section in sections) ...section.items,
          ];
        } on CloudflareChallengeException {
          hardFailure = true;
        } on DioException {
          hardFailure = true;
        } catch (_) {
          items = const [];
        }
      }
      if (items.isEmpty && !hardFailure) {
        try {
          items = (await source.getFeed(page: 1, limit: 5)).items;
        } on CloudflareChallengeException {
          hardFailure = true;
        } on DioException {
          hardFailure = true;
        } catch (_) {
          items = const [];
        }
      }
      if (isStale()) return const [];

      if (items.isNotEmpty) {
        if (seedItems == null) {
          _ref.read(remoteVideosCacheProvider.notifier).putAll(items);
        }
        final listNames = _collectNamesFromVideos(items, sourceId);
        if (listNames.isNotEmpty) {
          _ref.read(sourceLineCacheProvider.notifier).recordLines(sourceId, listNames);
          _failedUntil.remove(sourceId);
          logs.info(_tag, 'Cached ${listNames.length} lines for $sourceId from list');
          return _ref.read(sourceLineCacheProvider)[sourceId] ?? listNames;
        }
      }

      for (final candidate in items.take(2)) {
        try {
          final detail = await source.getDetail(candidate.id);
          if (isStale()) return const [];
          if (detail == null) continue;
          _ref.read(remoteVideosCacheProvider.notifier).put(detail);
          final names = _collectNamesFromVideos([detail], sourceId);
          if (names.isNotEmpty) {
            _ref.read(sourceLineCacheProvider.notifier).recordLines(sourceId, names);
            _failedUntil.remove(sourceId);
            logs.info(
              _tag,
              'Cached ${names.length} lines for $sourceId from detail (${candidate.id}): ${names.join(', ')}',
            );
            return _ref.read(sourceLineCacheProvider)[sourceId] ?? names;
          }
        } on CloudflareChallengeException {
          break;
        } on DioException {
          break;
        } catch (_) {
          // Try next sample item.
        }
      }

      if (isStale()) return const [];
      _failedUntil[sourceId] = DateTime.now().add(_failureCooldown);
      logs.warn(_tag, 'No stream lines discovered yet for $sourceId');
      return const [];
    } catch (e) {
      if (isStale()) return const [];
      _failedUntil[sourceId] = DateTime.now().add(_failureCooldown);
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
      if ((_generations[sourceId] ?? 0) == gen) {
        _inflight.remove(sourceId);
      }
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
      final lines = collectCandidateStreamLines(v);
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

final sourceLineLoaderProvider = Provider<SourceLineLoader>((ref) {
  final loader = SourceLineLoader(ref);
  ref.listen<(int, String?)>(
    jsPluginManagerProvider.select(
      (s) => (s.revision, s.lastInvalidatedPluginId),
    ),
    (prev, next) {
      final pluginId = next.$2;
      if (pluginId != null && pluginId.isNotEmpty) {
        loader.invalidateSource(pluginId);
      }
    },
  );
  return loader;
});
