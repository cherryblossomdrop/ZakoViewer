import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart'
    show StreamQualityOption;

import 'playback_source_coordinator.dart' show PlaybackSourceCoordinator;

/// View surface host attached to a shared player session.
enum PlayerViewHost { inline, fullscreen }

/// Contract for any playback controller that can be paused by global audio exclusion.
abstract interface class AudioExcludableSession {
  String get sessionId;
  void pauseByAudioExclusion();
}

/// Abstract registry decoupling [PlayerKernelSessionController] from
/// [PlayerSessionCoordinator] to maintain strictly acyclic dependencies.
abstract interface class PlaybackSessionRegistry {
  void registerAudioSession(AudioExcludableSession session);
  void unregisterSession(String sessionId);
  void claimActivePlayback(String sessionId);
}

/// Real-time decoded video frame dimensions reported by a player kernel.
@immutable
class PlayerVideoSize {
  const PlayerVideoSize({required this.width, required this.height});

  final int width;
  final int height;

  bool get isValid => width > 0 && height > 0;
  bool get isPortrait => isValid && height > width;
  double get aspectRatio => isValid ? width / height : (16.0 / 9.0);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlayerVideoSize &&
          width == other.width &&
          height == other.height;

  @override
  int get hashCode => Object.hash(width, height);
}

/// Returns whether [video] has at least one stream line.
bool hasPlayablePlayerStreams(VideoItem? video) =>
    video != null && video.lines.isNotEmpty;

/// Tracks failed startup lines and picks the next fallback line or terminal error.
class StartupFailoverTracker {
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

/// Formats playback seconds into `mm:ss` or `hh:mm:ss`.
String formatPlaybackTimestamp(
  double totalSeconds, {
  bool alwaysIncludeHours = false,
}) {
  final clamped = totalSeconds.round().clamp(0, 86400);
  final hours = clamped ~/ 3600;
  final mins = (clamped % 3600) ~/ 60;
  final secs = clamped % 60;
  final mm = mins.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0 || alwaysIncludeHours) {
    return '${hours.toString().padLeft(2, '0')}:$mm:$ss';
  }
  return '$mm:$ss';
}

/// Safely clamps [seconds] against [totalSeconds], avoiding `clamp(0.0, total)`
/// when [totalSeconds] is `<= 0` (before duration probe completes).
double clampPlayerSeekSeconds(double seconds, double totalSeconds) =>
    totalSeconds > 0
    ? seconds.clamp(0.0, totalSeconds)
    : math.max(0.0, seconds);

/// Advances a simulated offline playback ticker by one 1s * [speed] step.
({double nextSeconds, bool completed}) advanceOfflinePlaybackTick({
  required double currentSeconds,
  required double totalSeconds,
  required double speed,
}) {
  final advanced = currentSeconds + speed;
  if (totalSeconds > 0 && advanced >= totalSeconds) {
    return (nextSeconds: totalSeconds, completed: true);
  }
  return (nextSeconds: advanced, completed: false);
}

/// Rebindable callback bundle for `PlayerKernelSessionController`.
@immutable
class PlayerKernelCallbacks {
  const PlayerKernelCallbacks({
    required this.onPosition,
    required this.onDuration,
    required this.onBuffer,
    required this.onPlaying,
    required this.onCompleted,
    this.onBuffering,
    this.onBufferingSpeed,
    this.onVideoSize,
    this.onPreparedChanged,
    this.onPendingSeekFlushed,
    this.onAudioExcluded,
    this.onStartupPlaybackFailure,
  });

  final void Function(double seconds) onPosition;
  final void Function(double totalSeconds) onDuration;
  final void Function(double bufferedSeconds) onBuffer;
  final void Function(bool playing) onPlaying;
  final void Function() onCompleted;
  final void Function(bool buffering)? onBuffering;
  final void Function(int? bytesPerSec)? onBufferingSpeed;
  final void Function(PlayerVideoSize size)? onVideoSize;
  final void Function(bool prepared)? onPreparedChanged;
  final void Function(double targetSeconds)? onPendingSeekFlushed;
  final void Function()? onAudioExcluded;
  final void Function(String reason)? onStartupPlaybackFailure;
}

/// Builds [PlayerKernelCallbacks] wired to mounted & seek-ignore guards.
PlayerKernelCallbacks buildPlayerKernelCallbacks({
  required bool Function() isMounted,
  required bool Function() shouldIgnorePosition,
  required ValueChanged<double> onPosition,
  required ValueChanged<double> onDuration,
  required ValueChanged<double> onBuffer,
  required ValueChanged<bool> onPlaying,
  required ValueChanged<bool> onBuffering,
  ValueChanged<int?>? onBufferingSpeed,
  required ValueChanged<PlayerVideoSize> onVideoSize,
  required ValueChanged<bool> onPreparedChanged,
  required ValueChanged<double> onPendingSeekFlushed,
  required VoidCallback onAudioExcluded,
  required VoidCallback onCompleted,
  ValueChanged<String>? onStartupPlaybackFailure,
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
    onBufferingSpeed: onBufferingSpeed == null
        ? null
        : (speed) {
            if (isMounted()) onBufferingSpeed(speed);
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
    onStartupPlaybackFailure: onStartupPlaybackFailure == null
        ? null
        : (reason) {
            if (isMounted()) onStartupPlaybackFailure(reason);
          },
  );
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

const List<String> kPlayerAspectRatioLabels = ['适应', '填充', '16:9', '4:3'];

/// Family parameter identifying a shared player session.
@immutable
class PlayerSessionArgs {
  const PlayerSessionArgs({
    required this.videoId,
    this.localPath = '',
    this.forceOnline = false,
  });

  final String videoId;
  final String localPath;
  final bool forceOnline;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlayerSessionArgs &&
          videoId == other.videoId &&
          localPath == other.localPath &&
          forceOnline == other.forceOnline;

  @override
  int get hashCode => Object.hash(videoId, localPath, forceOnline);
}

enum PlayerHudKind {
  play,
  pause,
  lock,
  unlock,
  seek,
  brightness,
  volume,
  speedBoost,
  quality,
}

@immutable
class PlayerHudState {
  const PlayerHudState({
    required this.kind,
    required this.label,
    this.progress,
  });

  final PlayerHudKind kind;
  final String label;
  final double? progress;
}

/// Lightweight pop payload returned from fullscreen `PlayerPage` so
/// `VideoDetailPage` can navigate if the user switched episodes in fullscreen.
@immutable
class PlayerFullscreenReturnPayload {
  const PlayerFullscreenReturnPayload({
    this.videoId,
    required this.seconds,
    required this.speed,
    required this.aspectIndex,
    this.selectedCdnNode,
    this.selectedQualityId,
    this.isPlaying = false,
  });

  final String? videoId;
  final double seconds;
  final double speed;
  final int aspectIndex;
  final String? selectedCdnNode;
  final String? selectedQualityId;
  final bool isPlaying;
}

/// Immutable state for the unified inline + fullscreen player session.
@immutable
class PlayerSessionState {
  const PlayerSessionState({
    required this.args,
    this.isPlaying = true,
    this.isBuffering = false,
    this.isLocked = false,
    this.showControls = true,
    this.aspectIndex = 0,
    this.playbackSpeed = 1.0,
    this.isLongPressSpeeding = false,
    this.brightness = 0.72,
    this.volume = 0.65,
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
    this.selectedCdnNode,
    this.activeNodeLabel,
    this.softwareBrightnessVeil = false,
    this.accessLock,
    this.playbackError,
    this.availableQualities = const [],
    this.selectedQualityId,
    this.bufferingSpeedBytesPerSec,
    this.resolvedEstimatedBytes,
    this.playbackCompletedSeq = 0,
    this.activeHost,
  });

  final PlayerSessionArgs args;
  final bool isPlaying;
  final bool isBuffering;
  final bool isLocked;
  final bool showControls;
  final bool isLongPressSpeeding;
  final bool hasKernel;
  final bool isPrepared;
  final bool isHorizontalSeeking;
  final bool softwareBrightnessVeil;
  final MediaAccessLock? accessLock;
  final int aspectIndex;
  final double playbackSpeed;
  final double brightness;
  final double volume;
  final double totalSeconds;
  final double currentSeconds;
  final double bufferedSeconds;
  final PlayerVideoSize? videoSize;
  final bool? isLocalFileOverride;
  final double? scrubSeconds;
  final PlayerHudState? hud;
  final String? selectedCdnNode;
  final String? activeNodeLabel;
  final String? playbackError;
  final List<StreamQualityOption> availableQualities;
  final String? selectedQualityId;
  final int? bufferingSpeedBytesPerSec;
  final int? resolvedEstimatedBytes;
  final int playbackCompletedSeq;
  final PlayerViewHost? activeHost;

  StreamQualityOption? get activeQuality {
    if (availableQualities.isEmpty) return null;
    if (selectedQualityId != null) {
      for (final q in availableQualities) {
        if (q.id == selectedQualityId) return q;
      }
    }
    return availableQualities.first;
  }

  bool get isAccessLocked => accessLock != null;
  String? get activeQualityLabel => activeQuality?.label;
  double get videoAspectRatio => (videoSize != null && videoSize!.isValid)
      ? videoSize!.aspectRatio
      : (16.0 / 9.0);
  double get displaySeconds => scrubSeconds ?? currentSeconds;
  bool get isLocalPlayback =>
      isLocalFileOverride ??
      (args.localPath.trim().isNotEmpty && !args.forceOnline);
  String get aspectLabel =>
      kPlayerAspectRatioLabels[aspectIndex % kPlayerAspectRatioLabels.length];
  double get progress =>
      totalSeconds > 0 ? (displaySeconds / totalSeconds).clamp(0.0, 1.0) : 0.0;
  double get bufferedProgress =>
      totalSeconds > 0 ? (bufferedSeconds / totalSeconds).clamp(0.0, 1.0) : 0.0;
  String get formattedCurrent => formatPlaybackTimestamp(displaySeconds);
  String get formattedTotal => formatPlaybackTimestamp(totalSeconds);
  String formattedDurationLabel(String fallbackDuration) {
    if (totalSeconds > 0) return formattedTotal;
    final normalized = DurationFormatter.format(fallbackDuration);
    if (normalized.isNotEmpty) return normalized;
    return fallbackDuration.trim().isNotEmpty
        ? fallbackDuration.trim()
        : '--:--';
  }

  PlayerSessionState copyWith({
    bool? isPlaying,
    bool? isBuffering,
    bool? isLocked,
    bool? showControls,
    int? aspectIndex,
    double? playbackSpeed,
    bool? isLongPressSpeeding,
    double? brightness,
    double? volume,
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
    String? selectedCdnNode,
    String? activeNodeLabel,
    bool clearActiveNodeLabel = false,
    bool? softwareBrightnessVeil,
    MediaAccessLock? accessLock,
    bool clearAccessLock = false,
    String? playbackError,
    bool clearPlaybackError = false,
    List<StreamQualityOption>? availableQualities,
    String? selectedQualityId,
    bool clearSelectedQualityId = false,
    int? bufferingSpeedBytesPerSec,
    bool clearBufferingSpeed = false,
    int? resolvedEstimatedBytes,
    bool clearResolvedEstimatedBytes = false,
    int? playbackCompletedSeq,
    PlayerViewHost? activeHost,
    bool clearActiveHost = false,
  }) {
    return PlayerSessionState(
      args: args,
      isPlaying: isPlaying ?? this.isPlaying,
      isBuffering: isBuffering ?? this.isBuffering,
      isLocked: isLocked ?? this.isLocked,
      showControls: showControls ?? this.showControls,
      aspectIndex: aspectIndex ?? this.aspectIndex,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      isLongPressSpeeding: isLongPressSpeeding ?? this.isLongPressSpeeding,
      brightness: brightness ?? this.brightness,
      volume: volume ?? this.volume,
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
      selectedCdnNode: selectedCdnNode ?? this.selectedCdnNode,
      activeNodeLabel: clearActiveNodeLabel
          ? null
          : (activeNodeLabel ?? this.activeNodeLabel),
      softwareBrightnessVeil:
          softwareBrightnessVeil ?? this.softwareBrightnessVeil,
      accessLock: clearAccessLock ? null : (accessLock ?? this.accessLock),
      playbackError: clearPlaybackError
          ? null
          : (playbackError ?? this.playbackError),
      availableQualities: availableQualities ?? this.availableQualities,
      selectedQualityId: clearSelectedQualityId
          ? null
          : (selectedQualityId ?? this.selectedQualityId),
      bufferingSpeedBytesPerSec: clearBufferingSpeed
          ? null
          : (bufferingSpeedBytesPerSec ?? this.bufferingSpeedBytesPerSec),
      resolvedEstimatedBytes: clearResolvedEstimatedBytes
          ? null
          : (resolvedEstimatedBytes ?? this.resolvedEstimatedBytes),
      playbackCompletedSeq: playbackCompletedSeq ?? this.playbackCompletedSeq,
      activeHost: clearActiveHost ? null : (activeHost ?? this.activeHost),
    );
  }
}

/// Whether a real video kernel may open now, must wait for its surface,
/// or must not open at all. Cold start / session creation without an
/// attached view never opens (and therefore never auto-plays): the open
/// is deferred until a surface mounts, so a process kill followed by a
/// re-entry cannot race decoder init against a missing surface.
enum PlayerOpenGate { openNow, waitForSurface, blockedDisposed }

/// Pure open-gate decision for surface-bound kernels (libmpv/MediaCodec).
PlayerOpenGate resolvePlayerOpenGate({
  required bool surfaceReady,
  required bool disposed,
}) {
  if (disposed) return PlayerOpenGate.blockedDisposed;
  return surfaceReady ? PlayerOpenGate.openNow : PlayerOpenGate.waitForSurface;
}

/// Whether [errorText] from the kernel implicates hardware decoding, in
/// which case the next open must degrade to software decoding instead of
/// retrying the same crashing decoder path.
bool isHwDecFailureError(String errorText) {
  final lower = errorText.toLowerCase();
  return lower.contains('mediacodec') ||
      lower.contains('hwdec') ||
      lower.contains('hardware decoding') ||
      lower.contains('ff_mediacodec');
}

/// Resolves the effective hardware-decoding mode label to hand the kernel.
///
/// - A previous hwdec failure degrades to software (`no`) for the rest of
///   the kernel's life; retrying the crashing path is never attempted.
/// - Without a ready surface, direct-to-surface decoding is unsafe, so
///   software decoding is used if an open proceeds at all.
/// - On Android, `auto-safe` means copy-back MediaCodec
///   (`mediacodec-copy`), which never references the render surface from
///   the decoder; direct `mediacodec` is kept only when explicitly chosen
///   with a ready surface.
/// - Other platforms/modes pass through unchanged.
String resolveSafeHwDecMode({
  required String requestedMode,
  required bool surfaceReady,
  required bool hwDecFailedBefore,
  required bool isAndroid,
}) {
  final mode = requestedMode.trim().toLowerCase();
  if (hwDecFailedBefore) return 'no';
  if (mode.startsWith('no') || mode == 'software') return 'no';
  if (!surfaceReady) return 'no';
  if (isAndroid && (mode == 'auto-safe' || mode == 'auto')) {
    return 'mediacodec-copy';
  }
  return mode.isEmpty ? 'auto-safe' : mode;
}
