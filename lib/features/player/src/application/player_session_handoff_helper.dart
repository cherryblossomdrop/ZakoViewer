import 'package:zako_viewer/core/duration/duration_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

/// Returns whether [video] has at least one direct or named stream line.
bool hasPlayablePlayerStreams(VideoItem? video) =>
    video != null &&
    (video.videoLines.isNotEmpty ||
        video.mp4Lines.isNotEmpty ||
        video.namedLines.isNotEmpty);

/// Builds the initial [PlayerSessionState] when adopting an inline kernel handoff.
PlayerSessionState buildPlayerStateFromAdoptedHandoff({
  required PlayerSessionArgs args,
  required FullscreenSessionHandoff handoff,
  required double totalSeconds,
  required String? fallbackNodeLabel,
}) {
  return PlayerSessionState(
    args: args,
    isPlaying: handoff.isPlaying,
    isBuffering: handoff.controller.isBuffering,
    aspectIndex: handoff.aspectIndex,
    playbackSpeed: handoff.speed,
    totalSeconds: totalSeconds,
    currentSeconds: handoff.currentSeconds,
    bufferedSeconds: handoff.bufferedSeconds,
    hasKernel: true,
    isPrepared: handoff.controller.isPrepared,
    videoSize: handoff.videoSize,
    isLocalFileOverride: handoff.isLocalFileOverride,
    selectedCdnNode: handoff.selectedCdnNode,
    activeNodeLabel: handoff.activeNodeLabel ?? fallbackNodeLabel,
    availableQualities: handoff.availableQualities,
    selectedQualityId: handoff.selectedQualityId,
    bufferingSpeedBytesPerSec: handoff.bufferingSpeedBytesPerSec,
    resolvedEstimatedBytes: handoff.resolvedEstimatedBytes,
  );
}

/// Packages the active fullscreen kernel session for zero-reload return handoff.
FullscreenSessionHandoff buildPlayerReturnHandoff({
  required PlayerKernelSessionController controller,
  required Object fromOwner,
  required String videoId,
  required PlayerSessionState state,
  ResolvedPlaybackSource? resolvedSource,
}) {
  return FullscreenSessionHandoff(
    controller: controller,
    fromOwner: fromOwner,
    videoId: videoId,
    isPlaying: state.isPlaying,
    currentSeconds: state.currentSeconds,
    totalSeconds: state.totalSeconds,
    bufferedSeconds: state.bufferedSeconds,
    speed: state.playbackSpeed,
    aspectIndex: state.aspectIndex,
    selectedCdnNode: state.selectedCdnNode,
    activeNodeLabel: state.activeNodeLabel,
    isLocalFileOverride: state.isLocalFileOverride,
    videoSize: state.videoSize,
    availableQualities: state.availableQualities,
    selectedQualityId: state.selectedQualityId,
    bufferingSpeedBytesPerSec: state.bufferingSpeedBytesPerSec,
    resolvedEstimatedBytes: state.resolvedEstimatedBytes,
    resolvedSource: resolvedSource,
  );
}

/// Computes pure state transition for adopting an already-active handoff.
({PlayerSessionState nextState, bool nodeChanged})
resolveAdoptedInitialHandoffUpdate({
  required PlayerSessionState state,
  required String? normalizedNode,
  required double? initialSpeed,
  required int? initialAspectIndex,
  required bool? initialPlaying,
}) {
  final nodeChanged = normalizedNode != null &&
      normalizedNode != (state.selectedCdnNode ?? state.activeNodeLabel);
  final nextState = state.copyWith(
    selectedCdnNode: nodeChanged ? normalizedNode : null,
    activeNodeLabel: nodeChanged ? normalizedNode : null,
    playbackSpeed: initialSpeed,
    aspectIndex: initialAspectIndex,
    isPlaying: initialPlaying,
  );
  return (nextState: nextState, nodeChanged: nodeChanged);
}

/// Computes pure state transition for applying route query handoff parameters.
({
  PlayerSessionState nextState,
  double? clampedStartSeconds,
  bool nodeChanged,
}) resolveColdInitialHandoffUpdate({
  required PlayerSessionState state,
  required double? startSeconds,
  required String? normalizedNode,
  required double? initialSpeed,
  required int? initialAspectIndex,
  required bool? initialPlaying,
}) {
  final clamped = startSeconds != null
      ? clampPlayerSeekSeconds(startSeconds, state.totalSeconds)
      : null;
  final nodeChanged =
      normalizedNode != null && normalizedNode != state.selectedCdnNode;
  final nextState = state.copyWith(
    currentSeconds: clamped,
    clearScrub: clamped != null,
    selectedCdnNode: nodeChanged ? normalizedNode : null,
    activeNodeLabel: nodeChanged ? normalizedNode : null,
    playbackSpeed: initialSpeed,
    aspectIndex: initialAspectIndex,
    isPlaying: initialPlaying,
  );
  return (
    nextState: nextState,
    clampedStartSeconds: clamped,
    nodeChanged: nodeChanged,
  );
}

/// Computes error/VIP lock state when playback source resolution returns null.
PlayerSessionState applyMissingPlayerSourceState(
  PlayerSessionState state, {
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

/// Applies handoff updates to an already-opened [controller], returning `true`
/// when a CDN node switch requires reopening the stream.
bool applyOpenedControllerHandoff({
  required PlayerKernelSessionController controller,
  required bool adoptedFromHandoff,
  required bool nodeChanged,
  required double? initialSpeed,
  required bool hasStartSeconds,
  required double currentSeconds,
  required bool? initialPlaying,
}) {
  if (initialSpeed != null &&
      (!adoptedFromHandoff ||
          (initialSpeed - controller.playbackRate).abs() > 0.001)) {
    controller.setRate(initialSpeed);
  }
  if (nodeChanged) {
    controller.resetOpenedFlag();
    return true;
  }
  if (!adoptedFromHandoff && hasStartSeconds) {
    controller.seekSeconds(currentSeconds);
  }
  if (initialPlaying != null &&
      (!adoptedFromHandoff || initialPlaying != controller.isPlaying)) {
    initialPlaying ? controller.play() : controller.pause();
  }
  return false;
}

/// Releases or disposes [controller] when [PlayerSessionNotifier] disposes.
void releasePlayerKernelOnDispose({
  required PlayerKernelSessionController? controller,
  required PlayerSessionCoordinator coordinator,
  required Object owner,
  required bool releasedForReturn,
  required bool adoptedFromHandoff,
  required void Function(Future<void> future) trackFuture,
  String reason = 'player_dispose',
}) {
  if (controller == null || releasedForReturn) return;
  if (adoptedFromHandoff) {
    coordinator.releaseAdoptedControllerOnDispose(controller, owner);
  } else if (controller.isOwnedBy(owner)) {
    trackFuture(controller.dispose(reason: reason));
  }
}

/// Computes next state after remote detail metadata is fetched for fullscreen playback.
({PlayerSessionState nextState, double nextTotal})
applyLoadedRemotePlayerState({
  required PlayerSessionState state,
  required VideoItem normalized,
  required String? preferredNodeName,
}) {
  final parsed = parsePlaybackDurationSeconds(normalized.duration);
  final nextTotal =
      (state.totalSeconds <= 0 && parsed > 0) ? parsed.toDouble() : state.totalSeconds;
  final nextState = state.copyWith(
    totalSeconds: nextTotal,
    activeNodeLabel: state.selectedCdnNode == null ? preferredNodeName : null,
  );
  return (nextState: nextState, nextTotal: nextTotal);
}

/// Computes error state when remote detail fetch fails in fullscreen player.
PlayerSessionState applyMissingRemotePlayerState(
  PlayerSessionState state, {
  required String? errorMessage,
}) {
  return state.copyWith(
    isBuffering: false,
    isVipLocked: false,
    playbackError: errorMessage ?? '当前线路解析失败，请切换节点或重试',
  );
}

/// Tracks failed startup lines and picks the next fallback line or terminal error.
class PlayerStartupFailoverTracker {
  final Set<String> failedNames = <String>{};
  final Set<String> failedUrls = <String>{};

  void clear() {
    failedNames.clear();
    failedUrls.clear();
  }

  String? recordFailureAndPickNext({
    required VideoItem? video,
    String? failedName,
    String? failedUrl,
  }) {
    if (failedName != null && failedName.trim().isNotEmpty) {
      failedNames.add(failedName.trim());
    }
    if (failedUrl != null && failedUrl.trim().isNotEmpty) {
      failedUrls.add(failedUrl.trim());
    }
    for (final line in PlaybackSourceCoordinator.collectCandidateLines(video)) {
      if (!failedNames.contains(line.name) && !failedUrls.contains(line.url)) {
        return line.name;
      }
    }
    return null;
  }

  static String formatExhaustedError(String reason) => reason.contains('403')
      ? '视频分片拒绝访问 (403)，请切换线路或重试'
      : '当前视频所有线路起播失败，请切换节点或重试';
}
