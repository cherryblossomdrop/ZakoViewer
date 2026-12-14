import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'catalog_repository.dart';

/// Outcome returned by [fetchNormalizedRemoteVideoDetail].
@immutable
class RemoteDetailFetchResult {
  const RemoteDetailFetchResult({this.video, this.errorMessage});

  final VideoItem? video;
  final String? errorMessage;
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
    ref.read(remoteVideosCacheProvider.notifier).put(healed);
    final db = ref.read(zakoDatabaseProvider);
    if (db != null) {
      unawaited(
        VideoDurationManager(db).updateDurationAcrossAllTables(videoId, formatted),
      );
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
        await dataSource.getVideoDetail(videoId, cancelToken: cancelToken);
    if (cancelToken.isCancelled) return const RemoteDetailFetchResult();
    if (detail == null) {
      return RemoteDetailFetchResult(
        errorMessage: hasExistingVideo ? null : '未找到对应视频 ($videoId)',
      );
    }
    final healedDuration = DurationFormatter.format(detail.duration);
    final normalized =
        (healedDuration.isNotEmpty && healedDuration != detail.duration)
            ? detail.copyWith(duration: healedDuration)
            : detail;
    return RemoteDetailFetchResult(video: normalized);
  } on CloudflareChallengeException catch (e) {
    return RemoteDetailFetchResult(errorMessage: e.message);
  } on DataSourceException catch (e) {
    return RemoteDetailFetchResult(errorMessage: e.message);
  } on DioException catch (e) {
    if (CancelToken.isCancel(e)) return const RemoteDetailFetchResult();
    return const RemoteDetailFetchResult(errorMessage: '网络请求失败，请稍后重试');
  } catch (_) {
    return const RemoteDetailFetchResult(errorMessage: '视频详情加载失败');
  }
}

/// Caches [video] along with its related & trending lists into [remoteVideosCacheProvider].
void cacheNormalizedVideoWithCollections(Ref ref, VideoItem video) {
  final cache = ref.read(remoteVideosCacheProvider.notifier)..put(video);
  if (video.relatedVideos.isNotEmpty) cache.putAll(video.relatedVideos);
  if (video.trendingVideos.isNotEmpty) cache.putAll(video.trendingVideos);
}

/// Fetches, normalizes, caches, and updates observed CDN line names for [videoId].
Future<({VideoItem? video, String? errorMessage, String? preferredNodeName})>
fetchAndCacheRemoteVideoDetail({
  required Ref ref,
  required String videoId,
  required bool hasExistingVideo,
  required CancelToken cancelToken,
}) async {
  final dataSource = videoId.startsWith('jg_')
      ? (ref.read(dataSourceRegistryProvider).findById('javguru') ??
            ref.read(activeDataSourceProvider))
      : ref.read(activeDataSourceProvider);
  if (dataSource == null) {
    return (video: null, errorMessage: null, preferredNodeName: null);
  }
  final result = await fetchNormalizedRemoteVideoDetail(
    dataSource: dataSource,
    videoId: videoId,
    hasExistingVideo: hasExistingVideo,
    cancelToken: cancelToken,
  );
  if (!ref.mounted || cancelToken.isCancelled) {
    return (video: null, errorMessage: null, preferredNodeName: null);
  }
  final normalized = result.video;
  if (normalized == null) {
    return (
      video: null,
      errorMessage: result.errorMessage,
      preferredNodeName: null,
    );
  }
  cacheNormalizedVideoWithCollections(ref, normalized);
  final db = ref.read(zakoDatabaseProvider);
  if (db != null) {
    unawaited(
      db.backfillVideoMetadata(
        videoId: normalized.id,
        author: normalized.author,
        viewsLabel: normalized.viewsLabel,
        coverUrl: normalized.coverUrl,
      ),
    );
  }
  final lines = PlaybackSourceCoordinator.collectCandidateLines(normalized);
  final resolvedSourceId = resolveVideoSourceId(
    normalized,
    videoId: videoId,
    fallbackActiveSourceId: dataSource.id,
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
    preferredNodeName: prefLine?.name,
  );
}
