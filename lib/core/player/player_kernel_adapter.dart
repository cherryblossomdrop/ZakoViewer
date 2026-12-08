import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../data/models/library_models.dart';
import '../../data/models/video_models.dart';
import '../../data/repositories/library_notifiers.dart';
import '../../data/repositories/library_repositories.dart';
import 'local_stream_proxy.dart';
import 'playback_source_coordinator.dart';

/// Factory signature used by [playerKernelFactoryProvider] for lazy creation.
typedef PlayerKernelFactory = PlayerKernel Function();

/// Pure-Dart playback engine contract decoupling UI/notifiers from `media_kit`.
abstract interface class PlayerKernel {
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<Duration> get bufferStream;
  Stream<bool> get playingStream;
  Stream<bool> get bufferingStream;
  Stream<bool> get completedStream;
  VideoController? get videoController;

  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true});
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);
  Future<void> setVolume(double volumeZeroToOne);
  Future<void> setHardwareDecoding(String hwDecMode);
  Future<void> dispose();
}

/// Lazy `media_kit` (`libmpv`) kernel implementation.
///
/// Calls `MediaKit.ensureInitialized()` on first instantiation so app cold start
/// and headless widget tests pay zero native library load cost.
class MediaKitPlayerKernel implements PlayerKernel {
  MediaKitPlayerKernel() {
    ensureInitialized();
    _player = Player();
    _controller = VideoController(_player);
    _configureFuture = _applyLowLatencyProperties();
  }

  static bool _initialized = false;

  static void ensureInitialized() {
    if (_initialized) return;
    MediaKit.ensureInitialized();
    _initialized = true;
  }

  late final Player _player;
  late final VideoController _controller;
  Future<void>? _configureFuture;
  bool _disposed = false;

  Future<void> _applyLowLatencyProperties() async {
    try {
      final platform = _player.platform;
      if (platform is! NativePlayer) return;
      const props = <String, String>{
        'ytdl': 'no',
        'tls-verify': 'no',
        'network-timeout': '10',
        'demuxer-lavf-probesize': '524288',
        'demuxer-lavf-analyzeduration': '1',
        'cache': 'yes',
        'cache-secs': '60',
        'demuxer-max-bytes': '67108864',
        'demuxer-readahead-secs': '20',
        'cache-pause-initial': 'no',
        'cache-pause-wait': '0.3',
        'vd-lavc-fast': 'yes',
        'vd-lavc-dr': 'yes',
        'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=2',
      };
      for (final entry in props.entries) {
        if (_disposed) return;
        await platform.setProperty(entry.key, entry.value);
      }
    } catch (_) {}
  }

  @override
  Stream<Duration> get positionStream => _player.stream.position;
  @override
  Stream<Duration> get durationStream => _player.stream.duration;
  @override
  Stream<Duration> get bufferStream => _player.stream.buffer;
  @override
  Stream<bool> get playingStream => _player.stream.playing;
  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;
  @override
  Stream<bool> get completedStream => _player.stream.completed;
  @override
  VideoController? get videoController => _controller;

  @override
  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true}) async {
    if (_disposed) return;
    await _configureFuture;
    if (_disposed) return;
    await _player.open(Media(uriOrPath, httpHeaders: headers.isEmpty ? null : headers), play: autoPlay);
  }

  @override
  Future<void> play() async { if (!_disposed) await _player.play(); }
  @override
  Future<void> pause() async { if (!_disposed) await _player.pause(); }
  @override
  Future<void> seek(Duration position) async { if (!_disposed) await _player.seek(position); }
  @override
  Future<void> setRate(double rate) async { if (!_disposed) await _player.setRate(rate); }
  @override
  Future<void> setVolume(double volumeZeroToOne) async {
    if (!_disposed) await _player.setVolume(volumeZeroToOne.clamp(0.0, 1.0) * 100.0);
  }

  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {
    if (_disposed) return;
    final platform = _player.platform;
    if (platform is NativePlayer) await platform.setProperty('hwdec', mapHwDecModeToMpv(hwDecMode));
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _player.dispose();
  }

  /// Maps UI setting labels to libmpv `--hwdec` option values.
  static String mapHwDecModeToMpv(String mode) {
    final trimmed = mode.trim().toLowerCase();
    if (trimmed.startsWith('no') || trimmed == 'software') return 'no';
    const supported = <String>{'auto-safe', 'mediacodec', 'mediacodec-copy', 'd3d11va', 'd3d11va-copy'};
    return supported.contains(trimmed) ? trimmed : 'auto-safe';
  }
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

/// Returns a saved resume position in seconds if [WatchHistoryEntry.playbackPositionMs] > 1000
/// and not already near the end of the video.
double? resolveSavedPlaybackSeconds({
  required String videoId,
  required List<WatchHistoryEntry> storeEntries,
  required List<WatchHistoryEntry> repoEntries,
  required double maxSeconds,
}) {
  final match =
      storeEntries.where((e) => e.videoId == videoId && e.playbackPositionMs > 0).firstOrNull ??
      repoEntries.where((e) => e.videoId == videoId && e.playbackPositionMs > 0).firstOrNull;
  if (match == null || match.playbackPositionMs <= 1000) return null;
  final seconds = match.playbackPositionMs / 1000.0;
  if (maxSeconds > 5 && seconds >= maxSeconds - 3.0) return null;
  return maxSeconds > 0 ? seconds.clamp(0.0, maxSeconds) : seconds;
}

/// Persists `playbackPositionMs`, `totalDurationMs`, `duration`, and `isVip`
/// into watch history repository (and [watchHistoryNotifier] when not disposing).
void persistWatchHistoryProgress({
  required bool incognitoMode,
  required VideoItem? video,
  required double positionSeconds,
  required double totalSeconds,
  WatchHistoryStoreNotifier? watchHistoryNotifier,
  required List<WatchHistoryEntry> currentEntries,
  required HistoryRepository historyRepository,
}) {
  if (incognitoMode || video == null) return;
  final posMs = (positionSeconds * 1000).round().clamp(0, 86400000);
  final totalMs = (totalSeconds * 1000).round().clamp(0, 86400000);
  final label = formatPlaybackTimestamp(positionSeconds);

  watchHistoryNotifier?.recordWatch(video, progressLabel: label);

  final updatedEntry = WatchHistoryEntry(
    videoId: video.id,
    title: video.title,
    duration: video.duration,
    progressLabel: label,
    dayBucket: '今天',
    watchedAt: '刚刚',
    posterSeed: video.posterSeed,
    coverUrl: video.coverUrl,
    isVip: video.isVip,
    playbackPositionMs: posMs,
    totalDurationMs: totalMs,
  );
  final nextEntries = [
    updatedEntry,
    for (final entry in currentEntries)
      if (entry.videoId != video.id) entry,
  ];
  unawaited(historyRepository.saveEntries(nextEntries));
}

/// Shared lifecycle controller binding a [PlayerKernel] to a Riverpod notifier.
class PlayerKernelSessionController {
  PlayerKernelSessionController({
    required PlayerKernel kernel,
    required this._streamProxy,
    required this._videoId,
    required void Function(double seconds) onPosition,
    required void Function(double totalSeconds) onDuration,
    required void Function(double bufferedSeconds) onBuffer,
    required void Function(bool playing) onPlaying,
    required void Function() onCompleted,
    void Function(bool buffering)? onBuffering,
  }) : _kernel = kernel {
    _subs.addAll([
      kernel.positionStream.listen((pos) => onPosition(pos.inMilliseconds / 1000.0)),
      kernel.durationStream.listen((dur) {
        if (dur.inMilliseconds > 0) onDuration(dur.inMilliseconds / 1000.0);
      }),
      kernel.bufferStream.listen((buf) => onBuffer(buf.inMilliseconds / 1000.0)),
      kernel.playingStream.listen(onPlaying),
      if (onBuffering != null) kernel.bufferingStream.listen(onBuffering),
      kernel.completedStream.listen((completed) {
        if (completed) onCompleted();
      }),
    ]);
  }

  PlayerKernel? _kernel;
  final LocalStreamProxy _streamProxy;
  final String _videoId;
  final List<StreamSubscription<dynamic>> _subs = [];
  bool _usesProxy = false;
  bool _opened = false;

  bool get isAttached => _kernel != null;
  bool get hasOpened => _opened;
  VideoController? get videoController => _kernel?.videoController;

  Future<bool> openResolvedSource({
    required ResolvedPlaybackSource? source,
    required String hwDecMode,
    required bool autoPlay,
    double? resumeSeconds,
  }) async {
    final kernel = _kernel;
    if (kernel == null || source == null) return false;
    _opened = true;
    _usesProxy = source.usesProxy;
    await kernel.setHardwareDecoding(hwDecMode);
    if (_kernel == null) return false;
    await kernel.open(
      source.uriOrPath,
      headers: source.headers,
      autoPlay: autoPlay,
    );
    if (_kernel != null && resumeSeconds != null && resumeSeconds > 0) {
      await kernel.seek(Duration(milliseconds: (resumeSeconds * 1000).round()));
    }
    return true;
  }

  void resetOpenedFlag() => _opened = false;
  void play() => unawaited(_kernel?.play());
  void pause() => unawaited(_kernel?.pause());
  void seekSeconds(double seconds) =>
      unawaited(_kernel?.seek(Duration(milliseconds: (seconds * 1000).round())));
  void setRate(double rate) => unawaited(_kernel?.setRate(rate));
  void setVolume(double volume) => unawaited(_kernel?.setVolume(volume));
  void setHardwareDecoding(String mode) =>
      unawaited(_kernel?.setHardwareDecoding(mode));

  Future<void> dispose() async {
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    final kernel = _kernel;
    _kernel = null;
    if (kernel != null) {
      await kernel.dispose();
    }
    if (_usesProxy) {
      _streamProxy.stopSession(_videoId);
    }
  }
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

/// Snapshot returned from fullscreen [PlayerPage] to [VideoDetailNotifier].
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
    this.bufferedSeconds = 0.0, this.hasKernel = false, this.isLocalFileOverride,
    this.scrubSeconds, this.isHorizontalSeeking = false, this.hud,
    this.selectedCdnNode, this.activeNodeLabel, this.softwareBrightnessVeil = false,
    this.isVipLocked = false, this.playbackError,
  });

  final PlayerSessionArgs args;
  final bool isPlaying, isBuffering, isLocked, showControls, isLongPressSpeeding,
      hasKernel, isHorizontalSeeking, softwareBrightnessVeil, isVipLocked;
  final int aspectIndex;
  final double playbackSpeed, brightness, volume, totalSeconds, currentSeconds,
      bufferedSeconds;
  final bool? isLocalFileOverride;
  final double? scrubSeconds;
  final PlayerHudState? hud;
  final String? selectedCdnNode, activeNodeLabel, playbackError;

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
    double? currentSeconds, double? bufferedSeconds, bool? hasKernel,
    bool? isLocalFileOverride, double? scrubSeconds, bool clearScrub = false,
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
