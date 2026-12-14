import 'dart:async';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'player_session_models.dart';
import 'player_video_surface.dart';

/// Factory signature used by `playerKernelFactoryProvider` for lazy creation.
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

  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
  });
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
        'stream-lavf-o':
            'reconnect=1,reconnect_streamed=1,reconnect_delay_max=2',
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
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
  }) async {
    if (_disposed) return;
    await _configureFuture;
    if (_disposed) return;
    await _player.open(
      Media(uriOrPath, httpHeaders: headers.isEmpty ? null : headers),
      play: autoPlay,
    );
    if (_disposed) {
      try {
        await _player.stop();
      } catch (_) {}
      try {
        await _player.dispose();
      } catch (_) {}
    }
  }

  @override
  Future<void> play() async {
    if (!_disposed) await _player.play();
  }

  @override
  Future<void> pause() async {
    if (!_disposed) await _player.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    if (!_disposed) await _player.seek(position);
  }

  @override
  Future<void> setRate(double rate) async {
    if (!_disposed) await _player.setRate(rate);
  }

  @override
  Future<void> setVolume(double volumeZeroToOne) async {
    if (!_disposed) {
      await _player.setVolume(volumeZeroToOne.clamp(0.0, 1.0) * 100.0);
    }
  }

  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {
    if (_disposed) return;
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty('hwdec', mapHwDecModeToMpv(hwDecMode));
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _widthSub?.cancel();
    await _heightSub?.cancel();
    await _videoSizeController.close();
    try {
      await _player.stop();
    } catch (_) {}
    await _player.dispose();
  }

  /// Maps UI setting labels to libmpv `--hwdec` option values.
  static String mapHwDecModeToMpv(String mode) {
    final trimmed = mode.trim().toLowerCase();
    if (trimmed.startsWith('no') || trimmed == 'software') return 'no';
    const supported = <String>{
      'auto-safe',
      'mediacodec',
      'mediacodec-copy',
      'd3d11va',
      'd3d11va-copy',
    };
    return supported.contains(trimmed) ? trimmed : 'auto-safe';
  }
}
