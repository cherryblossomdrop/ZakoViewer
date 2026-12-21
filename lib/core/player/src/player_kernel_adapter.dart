import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'local_stream_proxy.dart';
import 'media_kit_player_kernel.dart';
import 'playback_source_coordinator.dart';
import 'player_diagnostic_logger.dart';
import 'player_history_helper.dart';
import 'player_session_models.dart';
import 'player_video_surface.dart';

export 'media_kit_player_kernel.dart'
    show MediaKitPlayerKernel, PlayerKernel, PlayerKernelFactory;
export 'player_diagnostic_logger.dart'
    show
        PlayerKernelDiagnostics,
        PlayerKernelLogEntry,
        PlayerSessionDiagnosticTracker;
export 'player_history_helper.dart'
    show
        PlayerDiagnosticLogger,
        persistWatchHistoryProgress,
        resolveSavedPlaybackSeconds;
export 'player_session_models.dart';

/// Shared lifecycle controller binding a [PlayerKernel] to a Riverpod notifier.
/// Supports ownership transfer across inline/fullscreen handoff, unprepared-seek
/// deferral, generation/disposed safety guards, and single-active audio exclusion.
class PlayerKernelSessionController implements AudioExcludableSession {
  PlayerKernelSessionController({
    required PlayerKernel kernel,
    required this._streamProxy,
    required this._videoId,
    PlayerKernelCallbacks? callbacks,
    this._owner,
    this._coordinator,
    this.onLog,
    void Function(double seconds)? onPosition,
    void Function(double totalSeconds)? onDuration,
    void Function(double bufferedSeconds)? onBuffer,
    void Function(bool playing)? onPlaying,
    void Function()? onCompleted,
    void Function(bool buffering)? onBuffering,
  }) : _kernel = kernel,
       sessionId = 'session_${++_nextSessionSeq}' {
    _callbacks = callbacks ??
        ((onPosition != null &&
                onDuration != null &&
                onBuffer != null &&
                onPlaying != null &&
                onCompleted != null)
            ? PlayerKernelCallbacks(
                onPosition: onPosition,
                onDuration: onDuration,
                onBuffer: onBuffer,
                onPlaying: onPlaying,
                onCompleted: onCompleted,
                onBuffering: onBuffering,
              )
            : null);
    _coordinator?.registerAudioSession(this);
    Future.microtask(() {
      if (!_disposed) {
        _log(
          ZakoLogLevel.info,
          'create: ${formatLogFields({'session': sessionId, 'videoId': _videoId})}',
        );
      }
    });
    _diagnostics = PlayerSessionDiagnosticTracker(
      sessionId: sessionId,
      videoId: _videoId,
      onLog: onLog,
      onStartupPlaybackFailure: (reason) =>
          _callbacks?.onStartupPlaybackFailure?.call(reason),
    );
    _subs.addAll([
      kernel.positionStream.listen(_handlePosition),
      kernel.durationStream.listen(_handleDuration),
      kernel.bufferStream.listen(_handleBuffer),
      kernel.playingStream.listen(_handlePlaying),
      kernel.bufferingStream.listen(_handleBuffering),
      kernel.bufferingSpeedStream.listen(_handleBufferingSpeed),
      kernel.completedStream.listen((completed) {
        if (completed) _callbacks?.onCompleted();
      }),
      kernel.videoSizeStream.listen(_handleVideoSize),
      if (kernel is PlayerKernelDiagnostics) ...[
        (kernel as PlayerKernelDiagnostics).errorStream.listen(
          _diagnostics.onKernelError,
        ),
        (kernel as PlayerKernelDiagnostics).logStream.listen(
          _diagnostics.onKernelLog,
        ),
      ],
    ]);
  }

  static const String _tag = 'PlayerKernel';
  static int _nextSessionSeq = 0;

  @override
  final String sessionId;
  PlayerKernel? _kernel;
  final LocalStreamProxy _streamProxy;
  final String _videoId;
  final PlaybackSessionRegistry? _coordinator;
  final PlayerDiagnosticLogger? onLog;
  late final PlayerSessionDiagnosticTracker _diagnostics;
  final List<StreamSubscription<dynamic>> _subs = [];
  PlayerKernelCallbacks? _callbacks;
  Object? _owner;

  bool _disposed = false;
  int _openGeneration = 0;
  bool _audioExcluded = false;
  bool _usesProxy = false;
  bool _proxyListenerAttached = false;
  bool _opened = false;
  bool _openCompleted = false;
  bool _hasValidDuration = false;
  bool _isBuffering = false;
  bool _hasMediaProgress = false;
  bool _isPrepared = false;
  bool _isPlaying = false;
  bool? isLocalFile;
  String? activeNodeLabel;
  double? _pendingSeekSeconds;
  double _probedDurationSeconds = 0.0;
  double _bufferedSeconds = 0.0;
  double playbackRate = 1.0;
  int? _bufferingSpeedBytesPerSec;
  PlayerVideoSize? _videoSize;

  bool get isDisposed => _disposed;
  bool get hasOpened => _opened;
  bool get isPrepared => _isPrepared;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;
  double get bufferedSeconds => _bufferedSeconds;
  int? get bufferingSpeedBytesPerSec => _bufferingSpeedBytesPerSec;
  PlayerVideoSize? get videoSize => _videoSize;
  PlayerVideoHandle? get videoController => _kernel?.videoController;

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  bool isOwnedBy(Object owner) => _owner == null || identical(_owner, owner);

  void transferOwnership(Object newOwner) {
    _owner = newOwner;
  }

  void attachCallbacks(Object owner, PlayerKernelCallbacks callbacks) {
    _owner = owner;
    _callbacks = callbacks;
  }

  void detachCallbacks(Object owner) {
    if (identical(_owner, owner)) {
      _callbacks = null;
    }
  }

  void _handlePosition(Duration pos) {
    final sec = pos.inMilliseconds / 1000.0;
    _diagnostics.updateMetrics(positionSeconds: sec);
    if (sec > 0) {
      _hasMediaProgress = true;
      _diagnostics.onFirstFrameCandidate(positionSeconds: sec);
      _tryMarkPrepared();
    }
    if (!_isPrepared && _pendingSeekSeconds != null) {
      return;
    }
    _callbacks?.onPosition(sec);
  }

  void _handleDuration(Duration dur) {
    final sec = dur.inMilliseconds / 1000.0;
    if (sec <= 0 ||
        isSuspiciousDurationCollapse(
          probedSeconds: sec,
          knownSeconds: _probedDurationSeconds,
        )) {
      return;
    }
    _probedDurationSeconds = sec;
    _hasValidDuration = true;
    _diagnostics.updateMetrics(durationSeconds: sec);
    _callbacks?.onDuration(sec);
    _tryMarkPrepared();
  }

  void _handleBuffer(Duration buf) {
    final sec = buf.inMilliseconds / 1000.0;
    _bufferedSeconds = sec;
    _diagnostics.updateMetrics(bufferedSeconds: sec);
    if (sec > 0) {
      _hasMediaProgress = true;
      _tryMarkPrepared();
    }
    _callbacks?.onBuffer(sec);
  }

  void _handlePlaying(bool playing) {
    _isPlaying = playing;
    if (playing) {
      _coordinator?.claimActivePlayback(sessionId);
    }
    _callbacks?.onPlaying(playing);
  }

  void _handleBuffering(bool buffering) {
    _isBuffering = buffering;
    _diagnostics.onBufferingChanged(buffering);
    _callbacks?.onBuffering?.call(buffering);
    if (!buffering) {
      _bufferingSpeedBytesPerSec = null;
      _callbacks?.onBufferingSpeed?.call(null);
      _tryMarkPrepared();
    }
  }

  void _handleBufferingSpeed(int? bytesPerSec) {
    _bufferingSpeedBytesPerSec = bytesPerSec;
    _callbacks?.onBufferingSpeed?.call(bytesPerSec);
  }

  void _handleVideoSize(PlayerVideoSize size) {
    if (!size.isValid) return;
    _videoSize = size;
    _hasMediaProgress = true;
    _diagnostics.onFirstFrameCandidate();
    _callbacks?.onVideoSize?.call(size);
    _tryMarkPrepared();
  }

  void _tryMarkPrepared() {
    if (_isPrepared || !_openCompleted || !_hasValidDuration) return;
    if (_isBuffering && !_hasMediaProgress) return;
    _isPrepared = true;
    _callbacks?.onPreparedChanged?.call(true);
    final pending = _pendingSeekSeconds;
    if (pending != null) {
      _pendingSeekSeconds = null;
      final clamped = _probedDurationSeconds > 0
          ? pending.clamp(0.0, _probedDurationSeconds)
          : math.max(0.0, pending);
      _callbacks?.onPendingSeekFlushed?.call(clamped);
      unawaited(
        _kernel?.seek(Duration(milliseconds: (clamped * 1000).round())),
      );
    }
  }

  Future<bool> openResolvedSource({
    required ResolvedPlaybackSource? source,
    required String hwDecMode,
    required bool autoPlay,
    double? resumeSeconds,
    String sourceId = '',
    String? qualityLabel,
  }) async {
    final kernel = _kernel;
    if (_disposed || kernel == null || source == null) return false;
    final gen = ++_openGeneration;
    _audioExcluded = false;
    _opened = true;
    _usesProxy = source.usesProxy;
    _openCompleted = false;
    _hasValidDuration = false;
    _isBuffering = false;
    _bufferingSpeedBytesPerSec = null;
    _hasMediaProgress = false;
    _isPrepared = false;
    _probedDurationSeconds = 0.0;
    _videoSize = null;
    _pendingSeekSeconds =
        (resumeSeconds != null && resumeSeconds > 0) ? resumeSeconds : null;
    isLocalFile = source.isLocalFile;
    activeNodeLabel = source.selectedNode?.name;
    _isPlaying = autoPlay;
    final streamType = source.isLocalFile
        ? 'local'
        : ((source.uriOrPath.toLowerCase().contains('.m3u8') ||
                (source.selectedNode?.url.toLowerCase().contains('.m3u8') ?? false))
            ? 'hls'
            : 'direct');
    _detachProxyListener();
    if (_usesProxy && !source.isLocalFile) {
      _streamProxy.addSegmentStatusListener(
        _videoId,
        _diagnostics.reportProxySegmentStatus,
      );
      _proxyListenerAttached = true;
    }
    final targetForHost = source.selectedNode?.url.isNotEmpty == true
        ? source.selectedNode!.url
        : source.uriOrPath;
    final proxyReason = source.proxyReason.isNotEmpty
        ? source.proxyReason
        : (source.isLocalFile
              ? 'local_file'
              : (source.usesProxy ? 'proxy_enabled' : 'direct_enabled'));
    _diagnostics.onOpen(
      sourceId: sourceId,
      streamType: streamType,
      isLocalFile: source.isLocalFile,
      usesProxy: source.usesProxy,
      proxyReason: proxyReason,
      targetUriOrPath: targetForHost,
      headers: source.headers,
      hwDecMode: hwDecMode,
      autoPlay: autoPlay,
      lineName: source.selectedNode?.name,
      qualityLabel: qualityLabel ?? source.qualities.firstOrNull?.label,
    );
    if (autoPlay) {
      _coordinator?.claimActivePlayback(sessionId);
    }
    try {
      await kernel.setHardwareDecoding(hwDecMode);
    } catch (e) {
      _diagnostics.onHwDecFailure(hwDecMode, e);
    }
    if (_disposed || _kernel == null || gen != _openGeneration) {
      _log(
        ZakoLogLevel.warn,
        'Discarded stale pre-open kernel: ${formatLogFields({'session': sessionId, 'videoId': _videoId, 'disposed': _disposed})}',
      );
      if (_disposed) {
        unawaited(kernel.pause());
        unawaited(kernel.dispose());
      }
      return false;
    }
    try {
      await kernel.open(
        source.uriOrPath,
        headers: source.headers,
        autoPlay: autoPlay && !_audioExcluded,
      );
    } catch (e) {
      _diagnostics.onKernelError('open failed (${e.runtimeType}): $e');
      rethrow;
    }
    if (_disposed || _kernel == null || gen != _openGeneration) {
      _log(
        ZakoLogLevel.warn,
        'Discarded late kernel.open: ${formatLogFields({'session': sessionId, 'videoId': _videoId, 'disposed': _disposed})}',
      );
      unawaited(kernel.pause());
      if (_disposed) {
        unawaited(kernel.dispose());
      }
      return false;
    }
    if (_audioExcluded) {
      _isPlaying = false;
      unawaited(kernel.pause());
      _log(
        ZakoLogLevel.info,
        'Paused late open due to audio preemption: ${formatLogFields({'session': sessionId, 'videoId': _videoId})}',
      );
    }
    _openCompleted = true;
    _tryMarkPrepared();
    return true;
  }

  void _detachProxyListener() {
    if (!_proxyListenerAttached) return;
    _proxyListenerAttached = false;
    _streamProxy.removeSegmentStatusListener(
      _videoId,
      _diagnostics.reportProxySegmentStatus,
    );
  }

  void resetOpenedFlag() {
    _openGeneration++;
    _detachProxyListener();
    _opened = false;
    _openCompleted = false;
    _hasValidDuration = false;
    _isPrepared = false;
    _hasMediaProgress = false;
    _bufferingSpeedBytesPerSec = null;
    _pendingSeekSeconds = null;
    _callbacks?.onPreparedChanged?.call(false);
  }

  void play() {
    if (_disposed || _kernel == null) return;
    _audioExcluded = false;
    _isPlaying = true;
    _coordinator?.claimActivePlayback(sessionId);
    unawaited(_kernel?.play());
  }

  void pause() {
    _isPlaying = false;
    unawaited(_kernel?.pause());
  }

  @override
  void pauseByAudioExclusion() {
    _audioExcluded = true;
    final wasPlaying = _isPlaying;
    _isPlaying = false;
    unawaited(_kernel?.pause());
    _log(
      ZakoLogLevel.info,
      'audioPreempt: ${formatLogFields({'session': sessionId, 'videoId': _videoId, 'wasPlaying': wasPlaying})}',
    );
    if (wasPlaying) {
      _callbacks?.onAudioExcluded?.call();
    }
  }

  void seekSeconds(double seconds) {
    final safe = math.max(0.0, seconds);
    if (!_isPrepared) {
      _pendingSeekSeconds = safe;
      return;
    }
    _pendingSeekSeconds = null;
    final clamped = _probedDurationSeconds > 0
        ? safe.clamp(0.0, _probedDurationSeconds)
        : safe;
    unawaited(_kernel?.seek(Duration(milliseconds: (clamped * 1000).round())));
  }

  void setRate(double rate) {
    playbackRate = rate;
    unawaited(_kernel?.setRate(rate));
  }

  void setVolume(double volume) => unawaited(_kernel?.setVolume(volume));
  void setHardwareDecoding(String mode) => unawaited(
    _kernel?.setHardwareDecoding(mode).catchError(
      (Object e) => _diagnostics.onHwDecFailure(mode, e),
    ),
  );

  Future<void> dispose({String reason = 'dispose'}) async {
    if (_disposed) return;
    _disposed = true;
    _openGeneration++;
    _detachProxyListener();
    _diagnostics.dispose();
    _coordinator?.unregisterSession(sessionId);
    _callbacks = null;
    _owner = null;
    final subs = List<StreamSubscription<dynamic>>.of(_subs);
    _subs.clear();
    final kernel = _kernel;
    _kernel = null;
    if (_usesProxy) {
      _streamProxy.stopSession(_videoId);
    }
    _log(
      ZakoLogLevel.info,
      'dispose: ${formatLogFields({'session': sessionId, 'videoId': _videoId, 'reason': reason})}',
    );
    await Future.wait([
      for (final sub in subs) sub.cancel(),
      if (kernel != null)
        () async {
          try {
            await kernel.pause();
          } catch (_) {}
          await kernel.dispose();
        }(),
    ]);
  }
}

/// Lazy player kernel factory; `null` by default so widget tests stay hermetic
/// and never load native `libmpv` libraries. Overridden in production `main.dart`.
final playerKernelFactoryProvider = Provider<PlayerKernelFactory?>(
  (ref) => null,
);
