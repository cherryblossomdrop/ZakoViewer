import 'package:flutter/foundation.dart';

import 'package:zako_viewer/core/duration/duration_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

int parseDetailDurationSeconds(String duration) =>
    parsePlaybackDurationSeconds(duration);

String formatDetailTimestamp(double seconds) =>
    formatPlaybackTimestamp(seconds);

/// Returns whether [video] has at least one direct or named stream line.
bool hasPlayableDetailStreams(VideoItem? video) =>
    video != null &&
    (video.videoLines.isNotEmpty ||
        video.mp4Lines.isNotEmpty ||
        video.namedLines.isNotEmpty);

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

/// Builds initial detail session state when reclaiming a kernel from fullscreen.
VideoDetailSessionState buildDetailStateFromReclaimedHandoff({
  required String videoId,
  required FullscreenSessionHandoff reclaimed,
  required double totalSeconds,
  required String? fallbackNodeLabel,
  required bool isLoadingDetail,
}) {
  return VideoDetailSessionState(
    videoId: videoId,
    isPlaying: reclaimed.isPlaying,
    isBuffering: reclaimed.controller.isBuffering,
    aspectIndex: reclaimed.aspectIndex,
    speed: reclaimed.speed,
    totalSeconds: totalSeconds,
    currentSeconds: reclaimed.currentSeconds,
    bufferedSeconds: reclaimed.bufferedSeconds,
    hasKernel: true,
    isPrepared: reclaimed.controller.isPrepared,
    videoSize: reclaimed.videoSize,
    isLocalFileOverride: reclaimed.isLocalFileOverride,
    selectedCdnNode: reclaimed.selectedCdnNode,
    activeNodeLabel: reclaimed.activeNodeLabel ?? fallbackNodeLabel,
    isLoadingDetail: isLoadingDetail,
  );
}

/// Packages the active inline kernel session for fullscreen takeover.
FullscreenSessionHandoff buildDetailFullscreenHandoff({
  required PlayerKernelSessionController controller,
  required Object fromOwner,
  required String videoId,
  required VideoDetailSessionState state,
}) {
  return FullscreenSessionHandoff(
    controller: controller,
    fromOwner: fromOwner,
    videoId: videoId,
    isPlaying: state.isPlaying,
    currentSeconds: state.currentSeconds,
    totalSeconds: state.totalSeconds,
    bufferedSeconds: state.bufferedSeconds,
    speed: state.speed,
    aspectIndex: state.aspectIndex,
    selectedCdnNode: state.selectedCdnNode,
    activeNodeLabel: state.activeNodeLabel,
    isLocalFileOverride: state.isLocalFileOverride,
    videoSize: state.videoSize,
  );
}

/// Computes next state & timers metadata when returning with a reclaimed kernel.
({
  VideoDetailSessionState nextState,
  double speed,
  double nextSec,
  double nextTotal,
  bool nextPlaying,
}) resolveDetailSyncFromReclaimedHandoff({
  required VideoDetailSessionState state,
  required FullscreenSessionHandoff reclaimed,
  required PlayerFullscreenReturnPayload? payload,
}) {
  final speed = payload?.speed ?? reclaimed.speed;
  final aspectIndex = payload?.aspectIndex ?? reclaimed.aspectIndex;
  final nextTotal =
      reclaimed.totalSeconds > 0 ? reclaimed.totalSeconds : state.totalSeconds;
  final nextSec = clampPlayerSeekSeconds(
    payload?.seconds ?? reclaimed.currentSeconds,
    nextTotal,
  );
  final nextPlaying = payload?.isPlaying ?? reclaimed.isPlaying;
  final normNode =
      (payload?.selectedCdnNode ?? reclaimed.selectedCdnNode ?? '').trim();
  final nextState = state.copyWith(
    currentSeconds: nextSec,
    totalSeconds: nextTotal,
    bufferedSeconds: reclaimed.bufferedSeconds,
    clearScrub: true,
    speed: speed,
    aspectIndex: aspectIndex,
    selectedCdnNode: normNode.isNotEmpty ? normNode : null,
    activeNodeLabel:
        reclaimed.activeNodeLabel ?? (normNode.isNotEmpty ? normNode : null),
    isLocalFileOverride: reclaimed.isLocalFileOverride,
    videoSize: reclaimed.videoSize,
    isPrepared: reclaimed.controller.isPrepared,
    isPlaying: nextPlaying,
  );
  return (
    nextState: nextState,
    speed: speed,
    nextSec: nextSec,
    nextTotal: nextTotal,
    nextPlaying: nextPlaying,
  );
}

/// Computes next state & reload flag when returning without a reclaimed kernel.
({
  VideoDetailSessionState nextState,
  double clampedSeconds,
  bool nodeChanged,
}) resolveDetailSyncFromPayload({
  required VideoDetailSessionState state,
  required PlayerFullscreenReturnPayload payload,
}) {
  final clamped = clampPlayerSeekSeconds(payload.seconds, state.totalSeconds);
  final normNode = (payload.selectedCdnNode ?? '').trim();
  final currentNode = state.selectedCdnNode ?? state.activeNodeLabel;
  final nodeChanged = normNode.isNotEmpty && normNode != currentNode;
  final nextState = state.copyWith(
    currentSeconds: clamped,
    clearScrub: true,
    speed: payload.speed,
    aspectIndex: payload.aspectIndex,
    selectedCdnNode: nodeChanged ? normNode : null,
    activeNodeLabel: nodeChanged ? normNode : null,
    isPlaying: payload.isPlaying ? true : null,
  );
  return (
    nextState: nextState,
    clampedSeconds: clamped,
    nodeChanged: nodeChanged,
  );
}

/// Computes error/VIP lock state when inline source resolution returns null.
VideoDetailSessionState applyMissingDetailSourceState(
  VideoDetailSessionState state, {
  required bool isVipLocked,
}) {
  if (isVipLocked) {
    return state.copyWith(
      isBuffering: false,
      isPlaying: false,
      isVipLocked: true,
      clearPlaybackError: true,
    );
  }
  return state.copyWith(
    isBuffering: false,
    isVipLocked: false,
    playbackError: '当前线路解析失败，请切换节点或重试',
  );
}

/// Computes state when remote detail refresh fails or returns null.
VideoDetailSessionState applyMissingRemoteDetailState(
  VideoDetailSessionState state, {
  required bool shouldSurfacePlaybackError,
  required String? errorMessage,
}) {
  return state.copyWith(
    isLoadingDetail: false,
    isBuffering: shouldSurfacePlaybackError ? false : null,
    isVipLocked: shouldSurfacePlaybackError ? false : null,
    detailError: errorMessage,
    playbackError: shouldSurfacePlaybackError
        ? (errorMessage ?? '当前线路解析失败，请切换节点或重试')
        : null,
  );
}

/// Computes state after remote detail refresh succeeds.
({VideoDetailSessionState nextState, double nextTotal})
applyLoadedRemoteDetailState({
  required VideoDetailSessionState state,
  required VideoItem normalized,
  required String? preferredNodeName,
  required bool kernelHasOpened,
}) {
  final applyNode = !kernelHasOpened &&
      state.selectedCdnNode == null &&
      preferredNodeName != null;
  final parsed = parseDetailDurationSeconds(normalized.duration);
  final nextTotal = parsed > 0 ? parsed.toDouble() : state.totalSeconds;
  final nextState = state.copyWith(
    totalSeconds: nextTotal,
    currentSeconds:
        nextTotal > 0 ? state.currentSeconds.clamp(0.0, nextTotal) : state.currentSeconds,
    activeNodeLabel: applyNode ? preferredNodeName : null,
    isLoadingDetail: false,
    clearDetailError: true,
  );
  return (nextState: nextState, nextTotal: nextTotal);
}

/// Builds [PlayerKernelCallbacks] wired to inline detail state handlers.
PlayerKernelCallbacks buildDetailKernelCallbacks({
  required bool Function() isMounted,
  required bool Function() shouldIgnorePosition,
  required ValueChanged<double> onPosition,
  required ValueChanged<double> onDuration,
  required ValueChanged<double> onBuffer,
  required ValueChanged<bool> onPlaying,
  required ValueChanged<bool> onBuffering,
  required ValueChanged<PlayerVideoSize> onVideoSize,
  required ValueChanged<bool> onPreparedChanged,
  required ValueChanged<double> onPendingSeekFlushed,
  required VoidCallback onAudioExcluded,
  required VoidCallback onCompleted,
}) {
  return PlayerKernelCallbacks(
    onPosition: (sec) {
      if (!isMounted() || shouldIgnorePosition()) return;
      onPosition(sec);
    },
    onDuration: (total) {
      if (isMounted()) onDuration(total);
    },
    onBuffer: (buf) {
      if (isMounted()) onBuffer(buf);
    },
    onPlaying: (playing) {
      if (isMounted()) onPlaying(playing);
    },
    onBuffering: (b) {
      if (isMounted()) onBuffering(b);
    },
    onVideoSize: (size) {
      if (isMounted()) onVideoSize(size);
    },
    onPreparedChanged: (prepared) {
      if (isMounted()) onPreparedChanged(prepared);
    },
    onPendingSeekFlushed: (target) {
      if (isMounted()) onPendingSeekFlushed(target);
    },
    onAudioExcluded: () {
      if (isMounted()) onAudioExcluded();
    },
    onCompleted: () {
      if (isMounted()) onCompleted();
    },
  );
}

/// Releases coordinator ownership and disposes an owned inline kernel controller.
void releaseDetailKernelOnDispose({
  required PlayerKernelSessionController? controller,
  required PlayerSessionCoordinator coordinator,
  required Object owner,
  required String videoId,
  required String? offlineSessionId,
  required void Function(Future<void> future) trackFuture,
}) {
  coordinator.markOwnerDisposed(owner);
  coordinator.cancelFullscreenHandoffIfUnclaimed(videoId, owner);
  if (offlineSessionId != null) {
    coordinator.unregisterSession(offlineSessionId);
  }
  if (controller != null && controller.isOwnedBy(owner)) {
    trackFuture(controller.dispose());
  }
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
