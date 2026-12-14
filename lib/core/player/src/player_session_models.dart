import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';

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
  bool get isLandscape => !isPortrait;
  double get aspectRatio => isValid ? width / height : (16.0 / 9.0);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlayerVideoSize && width == other.width && height == other.height;

  @override
  int get hashCode => Object.hash(width, height);
}

/// Returns `true` when [probedSeconds] is invalid or suspiciously shorter
/// than an established [knownSeconds] duration (e.g., partial stream collapse).
bool isSuspiciousDurationCollapse({
  required double probedSeconds,
  required double knownSeconds,
}) {
  if (!probedSeconds.isFinite || probedSeconds <= 0) return true;
  if (knownSeconds >= 30.0 &&
      probedSeconds < math.max(15.0, knownSeconds * 0.20)) {
    return true;
  }
  return false;
}

/// Parses `mm:ss`, `hh:mm:ss`, or numeric seconds into integer seconds,
/// returning [fallbackSeconds] (default `0`) when empty or invalid.
int parsePlaybackDurationSeconds(String duration, {int fallbackSeconds = 0}) {
  final trimmed = duration.trim();
  if (trimmed.isEmpty) return fallbackSeconds;
  final parts = trimmed.split(':');
  if (parts.length == 2 || parts.length == 3) {
    final nums = [for (final p in parts) int.tryParse(p.trim())];
    if (nums.every((n) => n != null)) {
      final total = parts.length == 2
          ? nums[0]! * 60 + nums[1]!
          : nums[0]! * 3600 + nums[1]! * 60 + nums[2]!;
      return total > 0 ? total : fallbackSeconds;
    }
  }
  final secs = double.tryParse(trimmed);
  return (secs != null && secs > 0) ? secs.round() : fallbackSeconds;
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

/// Family parameter identifying a player session.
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

enum PlayerHudKind { play, pause, lock, unlock, seek, brightness, volume, speedBoost }

@immutable
class PlayerHudState {
  const PlayerHudState({required this.kind, required this.label, this.progress});

  final PlayerHudKind kind;
  final String label;
  final double? progress;
}

/// Snapshot returned from fullscreen `PlayerPage` to `VideoDetailNotifier`.
@immutable
class PlayerFullscreenReturnPayload {
  const PlayerFullscreenReturnPayload({
    this.videoId,
    required this.seconds,
    required this.speed,
    required this.aspectIndex,
    this.selectedCdnNode,
    this.isPlaying = false,
  });

  final String? videoId;
  final double seconds;
  final double speed;
  final int aspectIndex;
  final String? selectedCdnNode;
  final bool isPlaying;
}

/// Immutable state for an active fullscreen player session.
@immutable
class PlayerSessionState {
  const PlayerSessionState({
    required this.args, this.isPlaying = true, this.isBuffering = false,
    this.isLocked = false, this.showControls = true, this.aspectIndex = 0,
    this.playbackSpeed = 1.0, this.isLongPressSpeeding = false,
    this.brightness = 0.72, this.volume = 0.65,
    required this.totalSeconds, required this.currentSeconds,
    this.bufferedSeconds = 0.0, this.hasKernel = false, this.isPrepared = false,
    this.videoSize, this.isLocalFileOverride,
    this.scrubSeconds, this.isHorizontalSeeking = false, this.hud,
    this.selectedCdnNode, this.activeNodeLabel, this.softwareBrightnessVeil = false,
    this.isVipLocked = false, this.playbackError,
  });

  final PlayerSessionArgs args;
  final bool isPlaying, isBuffering, isLocked, showControls, isLongPressSpeeding,
      hasKernel, isPrepared, isHorizontalSeeking, softwareBrightnessVeil, isVipLocked;
  final int aspectIndex;
  final double playbackSpeed, brightness, volume, totalSeconds, currentSeconds,
      bufferedSeconds;
  final PlayerVideoSize? videoSize;
  final bool? isLocalFileOverride;
  final double? scrubSeconds;
  final PlayerHudState? hud;
  final String? selectedCdnNode, activeNodeLabel, playbackError;

  double get videoAspectRatio =>
      (videoSize != null && videoSize!.isValid) ? videoSize!.aspectRatio : (16.0 / 9.0);
  double get displaySeconds => scrubSeconds ?? currentSeconds;
  bool get isLocalPlayback => isLocalFileOverride ?? (args.localPath.trim().isNotEmpty && !args.forceOnline);
  String get aspectLabel => kPlayerAspectRatioLabels[aspectIndex % kPlayerAspectRatioLabels.length];
  double get progress => totalSeconds > 0 ? (displaySeconds / totalSeconds).clamp(0.0, 1.0) : 0.0;
  double get bufferedProgress => totalSeconds > 0 ? (bufferedSeconds / totalSeconds).clamp(0.0, 1.0) : 0.0;
  String get formattedCurrent => formatPlaybackTimestamp(displaySeconds);
  String get formattedTotal => formatPlaybackTimestamp(totalSeconds);
  String formattedDurationLabel(String fallbackDuration) => totalSeconds > 0
      ? formattedTotal
      : (fallbackDuration.trim().isNotEmpty ? fallbackDuration.trim() : '--:--');

  PlayerSessionState copyWith({
    bool? isPlaying, bool? isBuffering, bool? isLocked, bool? showControls,
    int? aspectIndex, double? playbackSpeed, bool? isLongPressSpeeding,
    double? brightness, double? volume, double? totalSeconds,
    double? currentSeconds, double? bufferedSeconds, bool? hasKernel, bool? isPrepared,
    PlayerVideoSize? videoSize, bool? isLocalFileOverride, double? scrubSeconds, bool clearScrub = false,
    bool? isHorizontalSeeking, PlayerHudState? hud, bool clearHud = false,
    String? selectedCdnNode, String? activeNodeLabel, bool clearActiveNodeLabel = false,
    bool? softwareBrightnessVeil, bool? isVipLocked, String? playbackError, bool clearPlaybackError = false,
  }) {
    return PlayerSessionState(
      args: args, isPlaying: isPlaying ?? this.isPlaying,
      isBuffering: isBuffering ?? this.isBuffering, isLocked: isLocked ?? this.isLocked,
      showControls: showControls ?? this.showControls, aspectIndex: aspectIndex ?? this.aspectIndex,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      isLongPressSpeeding: isLongPressSpeeding ?? this.isLongPressSpeeding,
      brightness: brightness ?? this.brightness, volume: volume ?? this.volume,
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
      activeNodeLabel: clearActiveNodeLabel ? null : (activeNodeLabel ?? this.activeNodeLabel),
      softwareBrightnessVeil: softwareBrightnessVeil ?? this.softwareBrightnessVeil,
      isVipLocked: isVipLocked ?? this.isVipLocked,
      playbackError: clearPlaybackError ? null : (playbackError ?? this.playbackError),
    );
  }
}
