import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import '../../../../core/platform/platform_media_control_bridge.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

export '../../../../core/player/player_api.dart'
    show
        PlayerFullscreenReturnPayload,
        PlayerHudKind,
        PlayerHudState,
        PlayerVideoSize,
        kPlayerAspectRatioLabels;

int parseDetailDurationSeconds(String duration) =>
    parsePlaybackDurationSeconds(duration);

String formatDetailTimestamp(double seconds) =>
    formatPlaybackTimestamp(seconds);

/// Safely clamps [seconds] against [totalSeconds], avoiding `clamp(0.0, total)`
/// when [totalSeconds] is `<= 0` (before duration probe completes).
double clampPlayerSeekSeconds(double seconds, double totalSeconds) =>
    totalSeconds > 0
        ? seconds.clamp(0.0, totalSeconds)
        : math.max(0.0, seconds);

/// Normalizes a route pop result (`PlayerFullscreenReturnPayload` or `double`).
PlayerFullscreenReturnPayload? parseFullscreenReturnPayload(
  Object? result, {
  required double currentSpeed,
  required int currentAspectIndex,
}) {
  if (result is PlayerFullscreenReturnPayload) return result;
  if (result is double) {
    return PlayerFullscreenReturnPayload(
      seconds: result,
      speed: currentSpeed,
      aspectIndex: currentAspectIndex,
    );
  }
  return null;
}

/// Reads initial system brightness and volume when live mode starts.
Future<void> syncInitialDeviceMedia({
  required PlatformMediaControlBridge bridge,
  required bool Function() isMounted,
  required void Function(double? brightness, double? volume) onApply,
}) async {
  final b = await bridge.getBrightness();
  final v = await bridge.getVolume();
  if (!isMounted()) return;
  if (b != null || v != null) onApply(b, v);
}

/// Applies hardware brightness or falls back to software veil when unsupported.
void applyBrightnessStep({
  required PlatformMediaControlBridge bridge,
  required double delta,
  required double currentBrightness,
  required bool softwareVeil,
  required bool Function() isMounted,
  required void Function(double brightness, bool softwareVeil) onUpdate,
}) {
  if (softwareVeil) {
    final next = (currentBrightness + delta).clamp(0.05, 1.0);
    onUpdate(next, true);
    unawaited(bridge.setBrightness(next));
    return;
  }
  final next = (currentBrightness + delta).clamp(0.0, 1.0);
  onUpdate(next, false);
  unawaited(
    bridge.setBrightness(next).then((supported) {
      if (!supported && isMounted()) {
        onUpdate((1.0 + delta).clamp(0.05, 1.0), true);
      }
    }),
  );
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
    parseDetailDurationSeconds(activeVideo?.duration ?? '').toDouble(),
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

/// Outcome returned by [fetchNormalizedRemoteVideoDetail].
@immutable
class RemoteDetailFetchResult {
  const RemoteDetailFetchResult({this.video, this.errorMessage});

  final VideoItem? video;
  final String? errorMessage;
}

/// Fetches and duration-normalizes remote video metadata for [VideoDetailNotifier].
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

/// Immutable state for the inline player and collapsible comments on [VideoDetailPage].
@immutable
class VideoDetailSessionState {
  const VideoDetailSessionState({
    required this.videoId,
    this.isPlaying = false,
    this.isBuffering = false,
    this.isLocked = false,
    this.showOverlay = true,
    this.aspectIndex = 0,
    this.speed = 1.0,
    this.isLongPressSpeeding = false,
    this.brightness = 0.72,
    this.volume = 0.65,
    this.softwareBrightnessVeil = false,
    required this.totalSeconds,
    required this.currentSeconds,
    this.bufferedSeconds = 0.0,
    this.hasKernel = false,
    this.isPrepared = false,
    this.videoSize,
    this.isLocalFileOverride,
    this.scrubSeconds,
    this.isHorizontalSeeking = false,
    this.hud,
    this.areCommentsExpanded = false,
    this.selectedCdnNode,
    this.activeNodeLabel,
    this.isLoadingDetail = false,
    this.detailError,
    this.isVipLocked = false,
    this.playbackError,
  });

  final String videoId;
  final bool isPlaying;
  final bool isBuffering;
  final bool isLocked;
  final bool showOverlay;
  final int aspectIndex;
  final double speed;
  final bool isLongPressSpeeding;
  final double brightness;
  final double volume;
  final bool softwareBrightnessVeil;
  final double totalSeconds;
  final double currentSeconds;
  final double bufferedSeconds;
  final bool hasKernel;
  final bool isPrepared;
  final PlayerVideoSize? videoSize;
  final bool? isLocalFileOverride;
  final double? scrubSeconds;
  final bool isHorizontalSeeking;
  final PlayerHudState? hud;
  final bool areCommentsExpanded;
  final String? selectedCdnNode;
  final String? activeNodeLabel;
  final bool isLoadingDetail;
  final String? detailError;
  final bool isVipLocked;
  final String? playbackError;

  bool get isLocalPlayback => isLocalFileOverride ?? false;

  double get videoAspectRatio =>
      (videoSize != null && videoSize!.isValid) ? videoSize!.aspectRatio : (16.0 / 9.0);

  String get aspectLabel =>
      kPlayerAspectRatioLabels[aspectIndex % kPlayerAspectRatioLabels.length];

  double get displaySeconds => scrubSeconds ?? currentSeconds;

  double get progress =>
      totalSeconds > 0 ? (displaySeconds / totalSeconds).clamp(0.0, 1.0) : 0.0;

  double get bufferedProgress =>
      totalSeconds > 0 ? (bufferedSeconds / totalSeconds).clamp(0.0, 1.0) : 0.0;

  String get formattedCurrent => formatDetailTimestamp(displaySeconds);
  String get formattedTotal => formatDetailTimestamp(totalSeconds);
  String formattedDurationLabel(String fallbackDuration) {
    if (totalSeconds > 0) return formattedTotal;
    final normalized = DurationFormatter.format(fallbackDuration);
    if (normalized.isNotEmpty) return normalized;
    return fallbackDuration.trim().isNotEmpty ? fallbackDuration.trim() : '--:--';
  }

  VideoDetailSessionState copyWith({
    bool? isPlaying,
    bool? isBuffering,
    bool? isLocked,
    bool? showOverlay,
    int? aspectIndex,
    double? speed,
    bool? isLongPressSpeeding,
    double? brightness,
    double? volume,
    bool? softwareBrightnessVeil,
    double? totalSeconds,
    double? currentSeconds,
    double? bufferedSeconds,
    bool? hasKernel,
    bool? isPrepared,
    PlayerVideoSize? videoSize,
    bool? isLocalFileOverride,
    double? scrubSeconds,
    bool clearScrub = false,
    bool? isHorizontalSeeking,
    PlayerHudState? hud,
    bool clearHud = false,
    bool? areCommentsExpanded,
    String? selectedCdnNode,
    String? activeNodeLabel,
    bool clearActiveNodeLabel = false,
    bool? isLoadingDetail,
    String? detailError,
    bool clearDetailError = false,
    bool? isVipLocked,
    String? playbackError,
    bool clearPlaybackError = false,
  }) {
    return VideoDetailSessionState(
      videoId: videoId,
      isPlaying: isPlaying ?? this.isPlaying,
      isBuffering: isBuffering ?? this.isBuffering,
      isLocked: isLocked ?? this.isLocked,
      showOverlay: showOverlay ?? this.showOverlay,
      aspectIndex: aspectIndex ?? this.aspectIndex,
      speed: speed ?? this.speed,
      isLongPressSpeeding: isLongPressSpeeding ?? this.isLongPressSpeeding,
      brightness: brightness ?? this.brightness,
      volume: volume ?? this.volume,
      softwareBrightnessVeil:
          softwareBrightnessVeil ?? this.softwareBrightnessVeil,
      totalSeconds: totalSeconds ?? this.totalSeconds,
      currentSeconds: currentSeconds ?? this.currentSeconds,
      bufferedSeconds: bufferedSeconds ?? this.bufferedSeconds,
      hasKernel: hasKernel ?? this.hasKernel,
      isPrepared: isPrepared ?? this.isPrepared,
      videoSize: videoSize ?? this.videoSize,
      isLocalFileOverride: isLocalFileOverride ?? this.isLocalFileOverride,
      scrubSeconds: clearScrub ? null : (scrubSeconds ?? this.scrubSeconds),
      isHorizontalSeeking: isHorizontalSeeking ?? this.isHorizontalSeeking,
      hud: clearHud ? null : (hud ?? this.hud),
      areCommentsExpanded: areCommentsExpanded ?? this.areCommentsExpanded,
      selectedCdnNode: selectedCdnNode ?? this.selectedCdnNode,
      activeNodeLabel: clearActiveNodeLabel
          ? null
          : (activeNodeLabel ?? this.activeNodeLabel),
      isLoadingDetail: isLoadingDetail ?? this.isLoadingDetail,
      detailError: clearDetailError ? null : (detailError ?? this.detailError),
      isVipLocked: isVipLocked ?? this.isVipLocked,
      playbackError:
          clearPlaybackError ? null : (playbackError ?? this.playbackError),
    );
  }
}
