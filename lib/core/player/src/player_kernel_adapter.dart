import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'local_stream_proxy.dart';
import 'playback_source_coordinator.dart';
import 'player_session_models.dart';
import 'player_video_surface.dart';

export 'player_session_models.dart';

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
  Stream<PlayerVideoSize> get videoSizeStream;
  PlayerVideoHandle? get videoController;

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
    _widthSub = _player.stream.width.listen((w) {
      _lastWidth = w;
      _emitVideoSize();
    });
    _heightSub = _player.stream.height.listen((h) {
      _lastHeight = h;
      _emitVideoSize();
    });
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
  final StreamController<PlayerVideoSize> _videoSizeController =
      StreamController<PlayerVideoSize>.broadcast();
  StreamSubscription<int?>? _widthSub;
  StreamSubscription<int?>? _heightSub;
  int? _lastWidth;
  int? _lastHeight;
  PlayerVideoSize? _lastEmittedSize;
  Future<void>? _configureFuture;
  bool _disposed = false;

  void _emitVideoSize() {
    if (_disposed) return;
    final w = _lastWidth ?? 0;
    final h = _lastHeight ?? 0;
    if (w <= 0 || h <= 0) return;
    final next = PlayerVideoSize(width: w, height: h);
    if (next == _lastEmittedSize) return;
    _lastEmittedSize = next;
    _videoSizeController.add(next);
  }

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
  Stream<PlayerVideoSize> get videoSizeStream => _videoSizeController.stream;
  @override
  PlayerVideoHandle? get videoController => _controller;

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
    await _widthSub?.cancel();
    await _heightSub?.cancel();
    await _videoSizeController.close();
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

/// Rebindable callback bundle for [PlayerKernelSessionController].
@immutable
class PlayerKernelCallbacks {
  const PlayerKernelCallbacks({
    required this.onPosition,
    required this.onDuration,
    required this.onBuffer,
    required this.onPlaying,
    required this.onCompleted,
    this.onBuffering,
    this.onVideoSize,
    this.onPreparedChanged,
    this.onPendingSeekFlushed,
    this.onAudioExcluded,
  });

  final void Function(double seconds) onPosition;
  final void Function(double totalSeconds) onDuration;
  final void Function(double bufferedSeconds) onBuffer;
  final void Function(bool playing) onPlaying;
  final void Function() onCompleted;
  final void Function(bool buffering)? onBuffering;
  final void Function(PlayerVideoSize size)? onVideoSize;
  final void Function(bool prepared)? onPreparedChanged;
  final void Function(double targetSeconds)? onPendingSeekFlushed;
  final void Function()? onAudioExcluded;
}

/// Shared lifecycle controller binding a [PlayerKernel] to a Riverpod notifier.
/// Supports ownership transfer across inline/fullscreen handoff, unprepared-seek
/// deferral, and single-active audio coordination.
class PlayerKernelSessionController implements AudioExcludableSession {
  PlayerKernelSessionController({
    required PlayerKernel kernel,
    required this._streamProxy,
    required this._videoId,
    PlayerKernelCallbacks? callbacks,
    this._owner,
    this._coordinator,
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
    _subs.addAll([
      kernel.positionStream.listen(_handlePosition),
      kernel.durationStream.listen(_handleDuration),
      kernel.bufferStream.listen(_handleBuffer),
      kernel.playingStream.listen(_handlePlaying),
      kernel.bufferingStream.listen(_handleBuffering),
      kernel.completedStream.listen((completed) {
        if (completed) _callbacks?.onCompleted();
      }),
      kernel.videoSizeStream.listen(_handleVideoSize),
    ]);
  }

  static int _nextSessionSeq = 0;

  @override
  final String sessionId;
  PlayerKernel? _kernel;
  final LocalStreamProxy _streamProxy;
  final String _videoId;
  final PlaybackSessionRegistry? _coordinator;
  final List<StreamSubscription<dynamic>> _subs = [];
  PlayerKernelCallbacks? _callbacks;
  Object? _owner;

  bool _usesProxy = false;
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
  double _currentPositionSeconds = 0.0;
  double _probedDurationSeconds = 0.0;
  double _bufferedSeconds = 0.0;
  double playbackRate = 1.0;
  PlayerVideoSize? _videoSize;

  bool get isAttached => _kernel != null;
  bool get hasOpened => _opened;
  bool get isPrepared => _isPrepared;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;
  double? get pendingSeekSeconds => _pendingSeekSeconds;
  double get currentPositionSeconds => _currentPositionSeconds;
  double get probedDurationSeconds => _probedDurationSeconds;
  double get bufferedSeconds => _bufferedSeconds;
  PlayerVideoSize? get videoSize => _videoSize;
  PlayerVideoHandle? get videoController => _kernel?.videoController;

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
    if (sec > 0) {
      _hasMediaProgress = true;
      _tryMarkPrepared();
    }
    if (!_isPrepared && _pendingSeekSeconds != null) {
      return;
    }
    _currentPositionSeconds = sec;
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
    _callbacks?.onDuration(sec);
    _tryMarkPrepared();
  }

  void _handleBuffer(Duration buf) {
    final sec = buf.inMilliseconds / 1000.0;
    _bufferedSeconds = sec;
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
    _callbacks?.onBuffering?.call(buffering);
    if (!buffering) {
      _tryMarkPrepared();
    }
  }

  void _handleVideoSize(PlayerVideoSize size) {
    if (!size.isValid) return;
    _videoSize = size;
    _hasMediaProgress = true;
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
      _currentPositionSeconds = clamped;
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
  }) async {
    final kernel = _kernel;
    if (kernel == null || source == null) return false;
    _opened = true;
    _usesProxy = source.usesProxy;
    _openCompleted = false;
    _hasValidDuration = false;
    _isBuffering = false;
    _hasMediaProgress = false;
    _isPrepared = false;
    _probedDurationSeconds = 0.0;
    _videoSize = null;
    _pendingSeekSeconds =
        (resumeSeconds != null && resumeSeconds > 0) ? resumeSeconds : null;
    isLocalFile = source.isLocalFile;
    activeNodeLabel = source.selectedNode?.name;
    _isPlaying = autoPlay;
    if (autoPlay) {
      _coordinator?.claimActivePlayback(sessionId);
    }
    await kernel.setHardwareDecoding(hwDecMode);
    if (_kernel == null) return false;
    await kernel.open(
      source.uriOrPath,
      headers: source.headers,
      autoPlay: autoPlay,
    );
    if (_kernel == null) return false;
    _openCompleted = true;
    _tryMarkPrepared();
    return true;
  }

  void resetOpenedFlag() {
    _opened = false;
    _openCompleted = false;
    _hasValidDuration = false;
    _isPrepared = false;
    _hasMediaProgress = false;
    _pendingSeekSeconds = null;
    _callbacks?.onPreparedChanged?.call(false);
  }

  void play() {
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
    if (!_isPlaying) return;
    _isPlaying = false;
    unawaited(_kernel?.pause());
    _callbacks?.onAudioExcluded?.call();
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
    _currentPositionSeconds = clamped;
    unawaited(_kernel?.seek(Duration(milliseconds: (clamped * 1000).round())));
  }

  void setRate(double rate) {
    playbackRate = rate;
    unawaited(_kernel?.setRate(rate));
  }

  void setVolume(double volume) => unawaited(_kernel?.setVolume(volume));
  void setHardwareDecoding(String mode) =>
      unawaited(_kernel?.setHardwareDecoding(mode));

  Future<void> dispose() async {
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
    await Future.wait([
      for (final sub in subs) sub.cancel(),
      if (kernel != null) kernel.dispose(),
    ]);
  }
}

/// Lazy player kernel factory; `null` by default so widget tests stay hermetic
/// and never load native `libmpv` libraries. Overridden in production `main.dart`.
final playerKernelFactoryProvider = Provider<PlayerKernelFactory?>(
  (ref) => null,
);
