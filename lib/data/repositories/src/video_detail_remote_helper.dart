import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'catalog_repository.dart';
import 'video_id_alias_index.dart';
import 'video_metadata_resolver.dart';

/// Notice displayed when remote detail loading fails but a valid local download exists.
const String kOfflineDownloadDetailNotice = '离线模式：仅显示本地已下载信息';

/// Returns `true` when [task] is completed and points to an existing local file.
bool hasValidCompletedDownloadFile(DownloadTask? task) {
  if (task == null || !task.isCompleted) return false;
  final path = task.savePath.trim();
  if (path.isEmpty) return false;
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

/// Finds the best matching [DownloadTask] across [candidateIds] (optionally
/// expanded via [aliasIndex]), preferring tasks backed by an existing completed
/// file, then completed tasks, then any match.
DownloadTask? findMatchingDownloadTask(
  Iterable<DownloadTask> tasks,
  Iterable<String> candidateIds, {
  VideoIdAliasIndex? aliasIndex,
  String sourceId = '',
}) {
  final normalizedSource = sourceId.trim();
  final rawIds = <String>{
    for (final raw in candidateIds)
      if (raw.trim().isNotEmpty) raw.trim(),
  };
  if (rawIds.isEmpty) return null;
  final ids = aliasIndex != null
      ? aliasIndex.expandAll(rawIds, sourceId: normalizedSource)
      : rawIds;
  DownloadTask? completedValidOtherSource;
  DownloadTask? completedFallback;
  DownloadTask? anyFallback;
  for (final task in tasks) {
    final tid = task.videoId.trim();
    if (!ids.contains(tid)) continue;
    final taskSource = task.sourceId.trim();
    final sourceCompatible =
        normalizedSource.isEmpty ||
        taskSource.isEmpty ||
        taskSource == normalizedSource;
    if (hasValidCompletedDownloadFile(task)) {
      if (sourceCompatible) return task;
      completedValidOtherSource ??= task;
      continue;
    }
    if (task.isCompleted) {
      if (sourceCompatible) {
        completedFallback ??= task;
      } else {
        anyFallback ??= task;
      }
    } else if (sourceCompatible) {
      anyFallback ??= task;
    } else {
      anyFallback ??= task;
    }
  }
  return completedValidOtherSource ?? completedFallback ?? anyFallback;
}

/// Builds a fallback [VideoItem] from a local [DownloadTask] for offline detail/playback.
VideoItem buildVideoItemFromDownloadTask(
  DownloadTask task, {
  String? fallbackSourceId,
}) {
  final normalizedDuration = DurationFormatter.format(task.duration);
  final sizeLabel = VideoMetadataResolver.resolveVideoSizeLabel(
    completedTask: task,
    catalogSizeLabel: task.sizeLabel,
  );
  final resolution = task.resolution.trim().isNotEmpty
      ? task.resolution.trim()
      : task.quality.trim();
  final sourceId = task.sourceId.trim().isNotEmpty
      ? task.sourceId.trim()
      : (fallbackSourceId?.trim() ?? '');
  final subtitle = VideoMetadataResolver.firstValid([
    task.author,
    task.viewsLabel,
  ]);
  final badges = <String>[
    if (resolution.isNotEmpty) resolution,
    if (sizeLabel.isNotEmpty) sizeLabel,
  ];
  return VideoItem(
    id: task.videoId,
    sourceId: sourceId,
    title: task.title.trim().isNotEmpty ? task.title.trim() : task.videoId,
    coverUrl: task.coverUrl,
    duration: normalizedDuration.isNotEmpty ? normalizedDuration : task.duration,
    isNsfw: task.isNsfw,
    posterSeed: task.posterSeed,
    subtitle: subtitle,
    badges: badges,
  );
}

/// Outcome returned by [fetchNormalizedRemoteVideoDetail].
@immutable
class RemoteDetailFetchResult {
  const RemoteDetailFetchResult({
    this.video,
    this.errorMessage,
    this.errorCategory,
    this.challenge,
  });

  final VideoItem? video;
  final String? errorMessage;
  final String? errorCategory;

  /// Human-verification challenge to surface for manual completion, if any.
  final CloudflareChallengeException? challenge;
}

/// Self-heals missing/invalid duration metadata across cache and local DB when
/// a player probe or embed response reports a positive [totalSeconds].
void healVideoDurationOnProbe({
  required Ref ref,
  required String videoId,
  required VideoItem? activeVideo,
  required double totalSeconds,
  required ValueChanged<VideoItem> onUpdatedVideo,
  double? knownDurationSeconds,
  bool isLocalFile = false,
}) {
  if (!totalSeconds.isFinite || totalSeconds <= 0) return;
  final existingSec = math.max(
    knownDurationSeconds ?? 0.0,
    parsePlaybackDurationSeconds(activeVideo?.duration ?? '').toDouble(),
  );
  if (isSuspiciousDurationCollapse(
    probedSeconds: totalSeconds,
    knownSeconds: existingSec,
  )) {
    return;
  }
  if (!isLocalFile && existingSec <= 0 && totalSeconds < 15.0) {
    return;
  }
  final formatted = DurationFormatter.formatSeconds(totalSeconds.round());
  if (formatted.isNotEmpty &&
      activeVideo != null &&
      VideoDurationManager.isInvalidDuration(activeVideo.duration)) {
    final healed = activeVideo.copyWith(duration: formatted);
    onUpdatedVideo(healed);
    ref.read(remoteVideosCacheProvider.notifier).put(healed, aliasId: videoId);
    final db = ref.read(zakoDatabaseProvider);
    if (db != null) {
      final manager = VideoDurationManager(db);
      final targetIds = <String>{
        if (videoId.trim().isNotEmpty) videoId.trim(),
        if (healed.id.trim().isNotEmpty) healed.id.trim(),
      };
      for (final targetId in targetIds) {
        unawaited(manager.updateDurationAcrossAllTables(targetId, formatted));
      }
    }
  }
}

/// Fetches and duration-normalizes remote video metadata.
Future<RemoteDetailFetchResult> fetchNormalizedRemoteVideoDetail({
  required VideoDataSource dataSource,
  required String videoId,
  required bool hasExistingVideo,
  required CancelToken cancelToken,
}) async {
  try {
    final detail =
        await dataSource.getDetail(videoId, cancelToken: cancelToken);
    if (cancelToken.isCancelled) return const RemoteDetailFetchResult();
    if (detail == null) {
      return RemoteDetailFetchResult(
        errorMessage: hasExistingVideo ? null : '未找到对应视频 ($videoId)',
        errorCategory: 'not_found',
      );
    }
    final healedDuration = DurationFormatter.format(detail.duration);
    final normalized =
        (healedDuration.isNotEmpty && healedDuration != detail.duration)
            ? detail.copyWith(duration: healedDuration)
            : detail;
    return RemoteDetailFetchResult(video: normalized);
  } on TimeoutException {
    return const RemoteDetailFetchResult(
      errorMessage: '网络请求超时，请稍后重试',
      errorCategory: 'timeout',
    );
  } on CloudflareChallengeException catch (e) {
    return RemoteDetailFetchResult(
      errorMessage: e.message,
      errorCategory: 'cloudflare_challenge',
      challenge: e,
    );
  } on DataSourceException catch (e) {
    return RemoteDetailFetchResult(
      errorMessage: e.message,
      errorCategory: 'data_source',
    );
  } on DioException catch (e) {
    if (CancelToken.isCancel(e)) return const RemoteDetailFetchResult();
    return RemoteDetailFetchResult(
      errorMessage: '网络请求失败，请稍后重试',
      errorCategory: 'dio_${e.type.name}',
    );
  } catch (e) {
    return RemoteDetailFetchResult(
      errorMessage: '视频详情加载失败',
      errorCategory: e.runtimeType.toString(),
    );
  }
}

/// Caches [video] (and optional [requestedVideoId] alias) along with its section media items.
void cacheNormalizedVideoWithCollections(
  Ref ref,
  VideoItem video, {
  String? requestedVideoId,
}) {
  final cache = ref.read(remoteVideosCacheProvider.notifier)
    ..put(video, aliasId: requestedVideoId);
  for (final alias in video.aliasIds) {
    if (alias.trim().isNotEmpty && alias.trim() != video.id) {
      ref.read(videoIdAliasIndexProvider.notifier).registerAlias(
            requestedId: alias.trim(),
            canonicalId: video.effectiveCanonicalId,
            sourceId: video.sourceId,
          );
    }
  }
  final related = video.relatedMediaItems;
  if (related.isNotEmpty) cache.putAll(related);
}

/// Fetches, normalizes, caches, and updates observed CDN line names for [videoId].
Future<
  ({
    VideoItem? video,
    String? errorMessage,
    String? errorCategory,
    String? preferredNodeName,
    CloudflareChallengeException? challenge,
  })
>
fetchAndCacheRemoteVideoDetail({
  required Ref ref,
  required String videoId,
  required bool hasExistingVideo,
  required CancelToken cancelToken,
}) async {
  final dataSource = ref.read(dataSourceRegistryProvider).resolveForVideoId(
        videoId,
        fallback: ref.read(activeDataSourceProvider),
      );
  if (dataSource == null) {
    return (
      video: null,
      errorMessage: null,
      errorCategory: 'no_source',
      preferredNodeName: null,
      challenge: null,
    );
  }
  final watch = Stopwatch()..start();
  final result = await fetchNormalizedRemoteVideoDetail(
    dataSource: dataSource,
    videoId: videoId,
    hasExistingVideo: hasExistingVideo,
    cancelToken: cancelToken,
  );
  watch.stop();
  if (!ref.mounted || cancelToken.isCancelled) {
    return (
      video: null,
      errorMessage: null,
      errorCategory: null,
      preferredNodeName: null,
      challenge: null,
    );
  }
  final logs = ref.read(logsProvider.notifier);
  final normalized = result.video;
  if (normalized == null) {
    logs.warn(
      'VideoDetail',
      'remoteFailed: ${formatLogFields({'videoId': videoId, 'sourceId': dataSource.id, 'reason': result.errorCategory ?? 'unknown', 'elapsedMs': watch.elapsedMilliseconds, 'error': result.errorMessage})}',
    );
    return (
      video: null,
      errorMessage: result.errorMessage,
      errorCategory: result.errorCategory,
      preferredNodeName: null,
      challenge: result.challenge,
    );
  }
  cacheNormalizedVideoWithCollections(ref, normalized, requestedVideoId: videoId);
  final db = ref.read(zakoDatabaseProvider);
  if (db != null) {
    final ids = <String>{
      if (normalized.id.trim().isNotEmpty) normalized.id.trim(),
      if (videoId.trim().isNotEmpty) videoId.trim(),
    };
    for (final targetId in ids) {
      unawaited(
        db.backfillVideoMetadata(
          videoId: targetId,
          author: normalized.subtitle,
          viewsLabel: normalized.badges.join(' · '),
          coverUrl: normalized.coverUrl,
        ),
      );
    }
  }
  final lines = collectCandidateStreamLines(normalized);
  final resolvedSourceId = resolveVideoSourceId(
    normalized,
    videoId: videoId,
    fallbackActiveSourceId: dataSource.id,
  );
  final canonicalId = normalized.id.trim();
  if (canonicalId.isNotEmpty && canonicalId != videoId.trim()) {
    logs.info(
      'VideoDetail',
      'aliasMapped: ${formatLogFields({'requestedVideoId': videoId, 'canonicalId': canonicalId, 'sourceId': resolvedSourceId})}',
    );
  }
  logs.info(
    'VideoDetail',
    'hit=remote: ${formatLogFields({'videoId': videoId, 'canonicalId': canonicalId, 'sourceId': resolvedSourceId, 'lines': lines.length, 'elapsedMs': watch.elapsedMilliseconds})}',
  );
  if (lines.isNotEmpty) {
    ref
        .read(sourceLineCacheProvider.notifier)
        .recordLines(resolvedSourceId, [for (final l in lines) l.name]);
  }
  final pref = ref.read(settingsProvider).preferredNodeForSource(resolvedSourceId);
  final prefLine =
      lines.where((l) => l.name == pref || l.url == pref).firstOrNull ??
      lines.firstOrNull;
  return (
    video: normalized,
    errorMessage: null,
    errorCategory: null,
    preferredNodeName: prefLine?.name,
    challenge: null,
  );
}
