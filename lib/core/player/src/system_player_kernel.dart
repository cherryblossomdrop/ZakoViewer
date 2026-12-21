import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

import 'media_kit_player_kernel.dart';
import 'player_diagnostic_logger.dart';
import 'player_security_guard.dart';
import 'player_session_models.dart';
import 'player_video_surface.dart';

/// Immutable snapshot extracted from a [SystemVideoControllerAdapter].
@immutable
class SystemVideoSnapshot {
  const SystemVideoSnapshot({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.bufferedEnd = Duration.zero,
    this.isPlaying = false,
    this.isBuffering = false,
    this.isInitialized = false,
    this.isCompleted = false,
    this.width = 0,
    this.height = 0,
    this.hasError = false,
    this.errorDescription,
  });

  final Duration position;
  final Duration duration;
  final Duration bufferedEnd;
  final bool isPlaying;
  final bool isBuffering;
  final bool isInitialized;
  final bool isCompleted;
  final int width;
  final int height;
  final bool hasError;
  final String? errorDescription;
}

/// Pure-Dart wrapper around [VideoPlayerController] enabling hermetic unit tests.
abstract interface class SystemVideoControllerAdapter {
  SystemVideoSnapshot get snapshot;
  Object? get surfaceHandle;
  void addListener(VoidCallback listener);
  void removeListener(VoidCallback listener);
  Future<void> initialize();
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setPlaybackSpeed(double speed);
  Future<void> setVolume(double volumeZeroToOne);
  Future<void> dispose();
}

/// Factory creating a [SystemVideoControllerAdapter] for a validated target.
typedef SystemVideoControllerFactory =
    SystemVideoControllerAdapter Function(ValidatedPlaybackTarget target);

/// Reactive opaque handle allowing `PlayerVideoSurface` to detach before an old
/// [VideoPlayerController] is disposed during re-open or engine swap while
/// preserving zero-reload inline/fullscreen handoff.
class SystemPlayerVideoHandle {
  final ValueNotifier<VideoPlayerController?> controllerListenable =
      ValueNotifier<VideoPlayerController?>(null);
  bool _disposed = false;

  void update(VideoPlayerController? next) {
    if (_disposed || identical(controllerListenable.value, next)) return;
    controllerListenable.value = next;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    controllerListenable.value = null;
    controllerListenable.dispose();
  }
}

class _VideoPlayerControllerAdapter implements SystemVideoControllerAdapter {
  _VideoPlayerControllerAdapter(this._controller);

  final VideoPlayerController _controller;

  @override
  SystemVideoSnapshot get snapshot {
    final value = _controller.value;
    var bufferedEnd = Duration.zero;
    for (final range in value.buffered) {
      if (range.end > bufferedEnd) bufferedEnd = range.end;
    }
    final size = value.size;
    return SystemVideoSnapshot(
      position: value.position,
      duration: value.duration,
      bufferedEnd: bufferedEnd,
      isPlaying: value.isPlaying,
      isBuffering: value.isBuffering,
      isInitialized: value.isInitialized,
      isCompleted: value.isCompleted,
      width: size.width.isFinite ? size.width.round() : 0,
      height: size.height.isFinite ? size.height.round() : 0,
      hasError: value.hasError,
      errorDescription: value.errorDescription,
    );
  }

  @override
  Object? get surfaceHandle => _controller;

  @override
  void addListener(VoidCallback listener) => _controller.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _controller.removeListener(listener);

  @override
  Future<void> initialize() => _controller.initialize();

  @override
  Future<void> play() => _controller.play();

  @override
  Future<void> pause() => _controller.pause();

  @override
  Future<void> seekTo(Duration position) => _controller.seekTo(position);

  @override
  Future<void> setPlaybackSpeed(double speed) =>
      _controller.setPlaybackSpeed(speed);

  @override
  Future<void> setVolume(double volumeZeroToOne) =>
      _controller.setVolume(volumeZeroToOne);

  @override
  Future<void> dispose() => _controller.dispose();
}

SystemVideoControllerAdapter _defaultSystemVideoControllerFactory(
  ValidatedPlaybackTarget target,
) {
  final options = VideoPlayerOptions(mixWithOthers: false);
  final controller = target.isLocalFile
      ? VideoPlayerController.file(
          File(target.target),
          videoPlayerOptions: options,
        )
      : VideoPlayerController.networkUrl(
          Uri.parse(target.target),
          httpHeaders: target.kind == PlaybackTargetKind.localProxy
              ? const <String, String>{}
              : target.headers,
          videoPlayerOptions: options,
        );
  return _VideoPlayerControllerAdapter(controller);
}

/// Android system playback kernel backed by official `video_player`
/// (Media3 ExoPlayer). Only instantiate on Android.
class SystemPlayerKernel implements PlayerKernel, PlayerKernelDiagnostics {
  SystemPlayerKernel({
    SystemVideoControllerFactory? controllerFactory,
    @visibleForTesting this._allowLoopbackForTest = false,
    @visibleForTesting this._requireExistingLocalFile = true,
  }) : _controllerFactory =
           controllerFactory ?? _defaultSystemVideoControllerFactory;

  static const String kEngineId = 'system_exoplayer';
  static const String kLogTag = 'SystemPlayer';
  static const Duration kMinStartResumePosition = Duration(seconds: 3);

  /// Normalizes incoming volume (`0.0..1.0` contract or legacy `0..100` scale)
  /// to `video_player`'s clamped `0.0..1.0` range.
  static double normalizeVolumeToUnit(double volume) {
    if (!volume.isFinite || volume <= 0.0) return 0.0;
    if (volume <= 1.0) return volume;
    return (volume / 100.0).clamp(0.0, 1.0);
  }

  final SystemVideoControllerFactory _controllerFactory;
  final bool _allowLoopbackForTest;
  final bool _requireExistingLocalFile;

  final SystemPlayerVideoHandle _videoHandle = SystemPlayerVideoHandle();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durationController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _bufferController =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();
  final StreamController<bool> _bufferingController =
      StreamController<bool>.broadcast();
  final StreamController<int?> _bufferingSpeedController =
      StreamController<int?>.broadcast();
  final StreamController<bool> _completedController =
      StreamController<bool>.broadcast();
  final StreamController<PlayerVideoSize> _videoSizeController =
      StreamController<PlayerVideoSize>.broadcast();
  final StreamController<String> _errorController =
      StreamController<String>.broadcast();
  final StreamController<PlayerKernelLogEntry> _logController =
      StreamController<PlayerKernelLogEntry>.broadcast();

  SystemVideoControllerAdapter? _activeAdapter;
  bool _disposed = false;
  int _openGeneration = 0;

  double _playbackRate = 1.0;
  double _volumeZeroToOne = 1.0;
  bool _hasExplicitVolume = false;

  Duration? _lastPosition;
  Duration? _lastDuration;
  Duration? _lastBuffered;
  bool? _lastPlaying;
  bool? _lastBuffering;
  bool? _lastCompleted;
  PlayerVideoSize? _lastVideoSize;
  String? _lastError;

  @override
  Stream<Duration> get positionStream => _positionController.stream;
  @override
  Stream<Duration> get durationStream => _durationController.stream;
  @override
  Stream<Duration> get bufferStream => _bufferController.stream;
  @override
  Stream<bool> get playingStream => _playingController.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingController.stream;
  @override
  Stream<int?> get bufferingSpeedStream => _bufferingSpeedController.stream;
  @override
  Stream<bool> get completedStream => _completedController.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => _videoSizeController.stream;
  @override
  Stream<String> get errorStream => _errorController.stream;
  @override
  Stream<PlayerKernelLogEntry> get logStream => _logController.stream;

  @override
  PlayerVideoHandle? get videoController {
    final handle = _activeAdapter?.surfaceHandle;
    if (handle == null) return null;
    if (handle is VideoPlayerController) return _videoHandle;
    return handle;
  }

  void _resetSnapshotCache() {
    _lastPosition = null;
    _lastDuration = null;
    _lastBuffered = null;
    _lastPlaying = null;
    _lastBuffering = null;
    _lastCompleted = null;
    _lastVideoSize = null;
    _lastError = null;
  }

  void _emitError(String rawMessage) {
    final trimmed = rawMessage.trim();
    if (trimmed.isEmpty || _disposed) return;
    if (!_errorController.isClosed) _errorController.add(trimmed);
    if (!_logController.isClosed) {
      _logController.add(
        PlayerKernelLogEntry(
          prefix: 'exoplayer',
          level: 'error',
          text: trimmed,
        ),
      );
    }
  }

  void _handleAdapterChanged() {
    if (_disposed) return;
    final adapter = _activeAdapter;
    if (adapter == null) return;
    _syncFromSnapshot(adapter.snapshot);
  }

  void _syncFromSnapshot(SystemVideoSnapshot snap) {
    if (_disposed) return;

    if (snap.position != _lastPosition && !_positionController.isClosed) {
      _lastPosition = snap.position;
      _positionController.add(snap.position);
    }
    if (snap.isInitialized &&
        snap.duration > Duration.zero &&
        snap.duration != _lastDuration &&
        !_durationController.isClosed) {
      _lastDuration = snap.duration;
      _durationController.add(snap.duration);
    }
    if (snap.bufferedEnd != _lastBuffered && !_bufferController.isClosed) {
      _lastBuffered = snap.bufferedEnd;
      _bufferController.add(snap.bufferedEnd);
    }
    if (snap.isPlaying != _lastPlaying && !_playingController.isClosed) {
      _lastPlaying = snap.isPlaying;
      _playingController.add(snap.isPlaying);
    }
    if (snap.isBuffering != _lastBuffering && !_bufferingController.isClosed) {
      _lastBuffering = snap.isBuffering;
      _bufferingController.add(snap.isBuffering);
      if (!snap.isBuffering && !_bufferingSpeedController.isClosed) {
        _bufferingSpeedController.add(null);
      }
    }
    if (snap.isCompleted != _lastCompleted) {
      _lastCompleted = snap.isCompleted;
      if (snap.isCompleted && !_completedController.isClosed) {
        _completedController.add(true);
      }
    }
    if (snap.isInitialized && snap.width > 0 && snap.height > 0) {
      final nextSize = PlayerVideoSize(width: snap.width, height: snap.height);
      if (nextSize != _lastVideoSize && !_videoSizeController.isClosed) {
        _lastVideoSize = nextSize;
        _videoSizeController.add(nextSize);
      }
    }
    if (snap.hasError) {
      final desc = (snap.errorDescription ?? '').trim();
      if (desc.isNotEmpty && desc != _lastError) {
        _lastError = desc;
        _emitError(desc);
      }
    } else {
      _lastError = null;
    }
  }

  Future<void> _releaseActiveAdapter() async {
    final prev = _activeAdapter;
    _activeAdapter = null;
    _videoHandle.update(null);
    _resetSnapshotCache();
    if (prev == null) return;
    prev.removeListener(_handleAdapterChanged);
    try {
      await prev.pause();
    } catch (_) {}
    try {
      await prev.dispose();
    } catch (_) {}
  }

  @override
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
  }) async {
    if (_disposed) return;
    final validated = PlayerSecurityGuard.validatePlaybackTarget(
      uriOrPath,
      headers: headers,
      allowLoopbackForTest: _allowLoopbackForTest,
      requireExistingLocalFile: _requireExistingLocalFile,
    );
    final gen = ++_openGeneration;
    await _releaseActiveAdapter();
    if (_disposed || gen != _openGeneration) return;

    final adapter = _controllerFactory(validated);
    adapter.addListener(_handleAdapterChanged);
    _activeAdapter = adapter;
    final rawHandle = adapter.surfaceHandle;
    if (rawHandle is VideoPlayerController) {
      _videoHandle.update(rawHandle);
    }

    try {
      await adapter.initialize();
    } catch (e) {
      _emitError('${e.runtimeType}: $e');
      if (identical(_activeAdapter, adapter)) {
        await _releaseActiveAdapter();
      } else {
        adapter.removeListener(_handleAdapterChanged);
        try {
          await adapter.dispose();
        } catch (_) {}
      }
      rethrow;
    }

    if (_disposed || gen != _openGeneration || !identical(_activeAdapter, adapter)) {
      if (identical(_activeAdapter, adapter)) {
        await _releaseActiveAdapter();
      } else {
        adapter.removeListener(_handleAdapterChanged);
        try {
          await adapter.dispose();
        } catch (_) {}
      }
      return;
    }

    _syncFromSnapshot(adapter.snapshot);
    if ((_playbackRate - 1.0).abs() > 0.001) {
      await adapter.setPlaybackSpeed(_playbackRate);
    }
    if (_hasExplicitVolume) {
      await adapter.setVolume(_volumeZeroToOne);
    }
    if (initialPosition != null && initialPosition >= kMinStartResumePosition) {
      final dur = adapter.snapshot.duration;
      final target = (dur > Duration.zero && initialPosition > dur)
          ? dur
          : initialPosition;
      await adapter.seekTo(target);
      if (_disposed || gen != _openGeneration || !identical(_activeAdapter, adapter)) {
        return;
      }
      _syncFromSnapshot(adapter.snapshot);
    }

    if (autoPlay) {
      await adapter.play();
      if (_disposed || gen != _openGeneration || !identical(_activeAdapter, adapter)) {
        if (_disposed) {
          try {
            await adapter.pause();
          } catch (_) {}
          try {
            await adapter.dispose();
          } catch (_) {}
        }
        return;
      }
    } else if (adapter.snapshot.isPlaying) {
      await adapter.pause();
    }
    _syncFromSnapshot(adapter.snapshot);
  }

  @override
  Future<void> play() async {
    if (_disposed) return;
    await _activeAdapter?.play();
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    await _activeAdapter?.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed) return;
    final clamped = position < Duration.zero ? Duration.zero : position;
    await _activeAdapter?.seekTo(clamped);
  }

  @override
  Future<void> setRate(double rate) async {
    if (_disposed) return;
    final clamped = rate.isFinite ? rate.clamp(0.25, 4.0) : 1.0;
    _playbackRate = clamped;
    await _activeAdapter?.setPlaybackSpeed(clamped);
  }

  @override
  Future<void> setVolume(double volumeZeroToOne) async {
    if (_disposed) return;
    final normalized = normalizeVolumeToUnit(volumeZeroToOne);
    _volumeZeroToOne = normalized;
    _hasExplicitVolume = true;
    await _activeAdapter?.setVolume(normalized);
  }

  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {
    // Android Media3 ExoPlayer manages hardware codec selection automatically.
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _openGeneration++;
    await _releaseActiveAdapter();
    _videoHandle.dispose();
    await Future.wait([
      _positionController.close(),
      _durationController.close(),
      _bufferController.close(),
      _playingController.close(),
      _bufferingController.close(),
      _bufferingSpeedController.close(),
      _completedController.close(),
      _videoSizeController.close(),
      _errorController.close(),
      _logController.close(),
    ]);
  }
}
