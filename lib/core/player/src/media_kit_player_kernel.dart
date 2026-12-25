import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:zako_viewer/core/network/network_api.dart';

import 'player_diagnostic_logger.dart';
import 'player_security_guard.dart';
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
  Stream<int?> get bufferingSpeedStream;
  Stream<bool> get completedStream;
  Stream<PlayerVideoSize> get videoSizeStream;
  PlayerVideoHandle? get videoController;

  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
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
class MediaKitPlayerKernel implements PlayerKernel, PlayerKernelDiagnostics {
  MediaKitPlayerKernel() {
    ensureInitialized();
    _player = Player(configuration: buildPlayerConfiguration());
    _controller = VideoController(_player);
    PlayerSurfaceReadyRegistry.register(_controller, _onSurfaceReady);
    _widthSub = _player.stream.width.listen((w) {
      _lastWidth = w;
      _emitVideoSize();
    });
    _heightSub = _player.stream.height.listen((h) {
      _lastHeight = h;
      _emitVideoSize();
    });
    _bufferingSub = _player.stream.buffering.listen((buffering) {
      if (!buffering) {
        _resetBufferingSpeed();
      }
    });
    _errorSub = _player.stream.error.listen((err) {
      if (isHwDecFailureError(err)) _degradeToSoftwareDecoding(err);
      if (!_disposed && !_errorController.isClosed) {
        _errorController.add(err);
      }
    });
    _logSub = _player.stream.log.listen((log) {
      if (!_disposed && !_logController.isClosed) {
        _logController.add(
          PlayerKernelLogEntry(
            prefix: log.prefix,
            level: log.level,
            text: log.text,
          ),
        );
      }
    });
    _configureFuture = _applyLowLatencyProperties();
  }

  static const String kRemoteProtocolWhitelist = 'http,https,tcp,tls,crypto';
  static const String kLocalProtocolWhitelist = 'file';
  static const Duration kMinStartResumePosition = Duration(seconds: 3);

  static bool _initialized = false;

  static void ensureInitialized() {
    if (_initialized) return;
    MediaKit.ensureInitialized();
    _initialized = true;
  }

  /// Validates and normalizes an open target before handing it to `libmpv`.
  static ValidatedPlaybackTarget sanitizeOpenRequest(
    String uriOrPath, {
    Map<String, String> headers = const {},
    @visibleForTesting bool allowLoopbackForTest = false,
    @visibleForTesting bool requireExistingLocalFile = true,
  }) {
    return PlayerSecurityGuard.validatePlaybackTarget(
      uriOrPath,
      headers: headers,
      allowLoopbackForTest: allowLoopbackForTest,
      requireExistingLocalFile: requireExistingLocalFile,
    );
  }

  /// Returns a [PlayerConfiguration] compatible with stripped `libmpv` builds
  /// that omit the Lua OSC script (`osc: true` avoids `media_kit`'s invalid
  /// `_setProperty('osc', 'no')` call while `osd-level: 0` disables OSD).
  static PlayerConfiguration buildPlayerConfiguration() =>
      const PlayerConfiguration(osc: true, logLevel: MPVLogLevel.warn);

  /// Returns baseline `libmpv` startup properties with properly bracket-quoted
  /// `lavf-o` option lists and without the unsupported `osc` property.
  static Map<String, String> buildLowLatencyProperties() => const {
    'ytdl': 'no',
    'load-scripts': 'no',
    'osd-level': '0',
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
        'reconnect=1,reconnect_streamed=1,reconnect_at_eof=0,reconnect_delay_max=2,protocol_whitelist=[$kRemoteProtocolWhitelist]',
    'demuxer-lavf-o':
        'reconnect_at_eof=0,seg_max_retry=5,strict=experimental,allowed_extensions=ALL,protocol_whitelist=[$kRemoteProtocolWhitelist]',
  };

  /// Computes `libmpv` protocol whitelist options for remote vs offline playback.
  ///
  /// Comma-separated `protocol_whitelist` values MUST be wrapped in `[...]`
  /// for `libmpv` option-list parsing; otherwise libmpv splits on `,` and logs
  /// `[cplayer] Expected '=' and a value.`
  static Map<String, String> buildProtocolProperties({
    required bool isLocalFile,
    bool isLocalProxy = false,
  }) {
    if (isLocalFile) {
      return const {
        'stream-lavf-o': 'protocol_whitelist=$kLocalProtocolWhitelist',
        'demuxer-lavf-o': 'protocol_whitelist=$kLocalProtocolWhitelist',
      };
    }
    if (isLocalProxy) {
      return const {
        'stream-lavf-o':
            'reconnect=0,reconnect_streamed=0,reconnect_at_eof=0,protocol_whitelist=[$kRemoteProtocolWhitelist]',
        'demuxer-lavf-o':
            'reconnect=0,reconnect_streamed=0,reconnect_at_eof=0,seg_max_retry=3,strict=experimental,allowed_extensions=ALL,protocol_whitelist=[$kRemoteProtocolWhitelist]',
      };
    }
    return const {
      'stream-lavf-o':
          'reconnect=1,reconnect_streamed=1,reconnect_at_eof=0,reconnect_delay_max=2,protocol_whitelist=[$kRemoteProtocolWhitelist]',
      'demuxer-lavf-o':
          'reconnect_at_eof=0,seg_max_retry=5,strict=experimental,allowed_extensions=ALL,protocol_whitelist=[$kRemoteProtocolWhitelist]',
    };
  }

  /// Formats a valid `libmpv` `start` property for initial resume playback,
  /// returning `'none'` when below [kMinStartResumePosition] so prior opens
  /// never leak stale offsets into the same session.
  static String formatStartProperty(Duration? initialPosition) {
    if (initialPosition == null || initialPosition < kMinStartResumePosition) {
      return 'none';
    }
    final ms = initialPosition.inMilliseconds;
    return ms % 1000 == 0
        ? '+${ms ~/ 1000}'
        : '+${(ms / 1000.0).toStringAsFixed(3)}';
  }

  /// Resolves `libmpv`'s `http-proxy` property for remote streams while ALWAYS
  /// clearing it for offline files and loopback [LocalStreamProxy] sessions.
  static Map<String, String> buildProxyProperties({
    required bool isLocalFile,
    bool isLocalProxy = false,
    String? targetUrl,
    NetworkProxyConfig? proxyConfig,
    Map<String, String>? proxyEnvironmentForTest,
  }) {
    if (isLocalFile || isLocalProxy) {
      return const {'http-proxy': ''};
    }
    final uri = targetUrl == null ? null : Uri.tryParse(targetUrl.trim());
    if (uri == null || uri.host.isEmpty) {
      return const {'http-proxy': ''};
    }
    final proxyUrl = NetworkProxyRuntime.resolveExternalHttpProxyUrl(
      uri,
      proxyConfig ?? NetworkProxyRuntime.current,
      environmentOverride: proxyEnvironmentForTest,
    );
    return {'http-proxy': proxyUrl};
  }

  /// Combines protocol whitelist options, `http-proxy` routing, and `start`
  /// resume property applied before invoking `libmpv`'s `open`.
  static Map<String, String> buildOpenProperties({
    required bool isLocalFile,
    bool isLocalProxy = false,
    Duration? initialPosition,
    String? targetUrl,
    NetworkProxyConfig? proxyConfig,
    Map<String, String>? proxyEnvironmentForTest,
  }) => {
    ...buildProtocolProperties(
      isLocalFile: isLocalFile,
      isLocalProxy: isLocalProxy,
    ),
    ...buildProxyProperties(
      isLocalFile: isLocalFile,
      isLocalProxy: isLocalProxy,
      targetUrl: targetUrl,
      proxyConfig: proxyConfig,
      proxyEnvironmentForTest: proxyEnvironmentForTest,
    ),
    'start': formatStartProperty(initialPosition),
  };

  /// Splits outgoing HTTP headers so `User-Agent` and `Referer` map to native
  /// `libmpv` properties (`user-agent` / `referrer`) while remaining headers go
  /// through `Media.httpHeaders`.
  static ({
    String userAgent,
    String? referrer,
    Map<String, String> extraHeaders,
  })
  splitMpvHeaders(Map<String, String> headers) {
    var userAgent = kDefaultNetworkUserAgent;
    String? referrer;
    final extra = <String, String>{};
    for (final entry in headers.entries) {
      final k = entry.key.trim();
      final v = entry.value.trim();
      if (k.isEmpty || v.isEmpty) continue;
      final lower = k.toLowerCase();
      if (lower == 'user-agent') {
        userAgent = v;
      } else if (lower == 'referer' || lower == 'referrer') {
        referrer = v;
      } else {
        extra[k] = v;
      }
    }
    return (userAgent: userAgent, referrer: referrer, extraHeaders: extra);
  }

  late final Player _player;
  late final VideoController _controller;
  final StreamController<PlayerVideoSize> _videoSizeController =
      StreamController<PlayerVideoSize>.broadcast();
  final StreamController<int?> _bufferingSpeedController =
      StreamController<int?>.broadcast();
  final StreamController<String> _errorController =
      StreamController<String>.broadcast();
  final StreamController<PlayerKernelLogEntry> _logController =
      StreamController<PlayerKernelLogEntry>.broadcast();
  StreamSubscription<int?>? _widthSub;
  StreamSubscription<int?>? _heightSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<PlayerLog>? _logSub;
  Timer? _speedThrottleTimer;
  DateTime? _lastSpeedEmitAt;
  int? _pendingSpeed;
  bool _hasPendingSpeed = false;
  int? _lastEmittedSpeed;
  int? _lastWidth;
  int? _lastHeight;
  PlayerVideoSize? _lastEmittedSize;
  Future<void>? _configureFuture;
  bool _disposed = false;
  bool _observingCacheSpeed = false;
  bool _surfaceReady = false;
  bool _hwDecFailed = false;
  String _requestedHwDecMode = 'auto-safe';
  Completer<void>? _surfaceReadyCompleter;

  void _onSurfaceReady() {
    _surfaceReady = true;
    final completer = _surfaceReadyCompleter;
    _surfaceReadyCompleter = null;
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  /// Waits until the surface mounts (or the kernel is disposed). A
  /// session created without a view therefore never opens/auto-plays.
  Future<void> _waitForSurface() async {
    final gate = resolvePlayerOpenGate(
      surfaceReady: _surfaceReady,
      disposed: _disposed,
    );
    if (gate != PlayerOpenGate.waitForSurface) return;
    _surfaceReadyCompleter ??= Completer<void>();
    await _surfaceReadyCompleter!.future;
  }

  void _degradeToSoftwareDecoding(String reason) {
    if (_hwDecFailed) return;
    _hwDecFailed = true;
    if (!_logController.isClosed) {
      _logController.add(
        PlayerKernelLogEntry(
          prefix: 'hwdec',
          level: 'warn',
          text: 'Hardware decoding failed, degrading to software: $reason',
        ),
      );
    }
    final platform = _player.platform;
    if (!_disposed && platform is NativePlayer) {
      unawaited(platform.setProperty('hwdec', 'no').catchError((_) {}));
    }
  }

  String get _effectiveHwDecMode => resolveSafeHwDecMode(
    requestedMode: _requestedHwDecMode,
    surfaceReady: _surfaceReady,
    hwDecFailedBefore: _hwDecFailed,
    isAndroid: defaultTargetPlatform == TargetPlatform.android,
  );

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
      final props = buildLowLatencyProperties();
      for (final entry in props.entries) {
        if (_disposed) return;
        await platform.setProperty(entry.key, entry.value);
      }
      if (_disposed) return;
      await platform.observeProperty('cache-speed', (raw) async {
        _handleCacheSpeedRaw(raw);
      });
      _observingCacheSpeed = true;
    } catch (e) {
      if (!_disposed && !_logController.isClosed) {
        _logController.add(
          PlayerKernelLogEntry(
            prefix: 'properties',
            level: 'warn',
            text: 'Failed to apply libmpv properties: ${e.runtimeType}: $e',
          ),
        );
      }
    }
  }

  void _handleCacheSpeedRaw(String raw) {
    if (_disposed) return;
    final parsed = double.tryParse(raw.trim());
    final speed = (parsed != null && parsed.isFinite && parsed > 0)
        ? parsed.round()
        : null;
    final now = DateTime.now();
    final last = _lastSpeedEmitAt;
    if (last == null ||
        now.difference(last) >= const Duration(milliseconds: 450)) {
      _speedThrottleTimer?.cancel();
      _speedThrottleTimer = null;
      _hasPendingSpeed = false;
      _lastSpeedEmitAt = now;
      _emitBufferingSpeed(speed);
      return;
    }
    _pendingSpeed = speed;
    _hasPendingSpeed = true;
    _speedThrottleTimer ??= Timer(const Duration(milliseconds: 450), () {
      _speedThrottleTimer = null;
      if (_disposed || !_hasPendingSpeed) return;
      final pending = _pendingSpeed;
      _hasPendingSpeed = false;
      _lastSpeedEmitAt = DateTime.now();
      _emitBufferingSpeed(pending);
    });
  }

  void _emitBufferingSpeed(int? speed) {
    if (_disposed || _bufferingSpeedController.isClosed) return;
    if (_lastEmittedSpeed == speed) return;
    _lastEmittedSpeed = speed;
    _bufferingSpeedController.add(speed);
  }

  void _resetBufferingSpeed() {
    _speedThrottleTimer?.cancel();
    _speedThrottleTimer = null;
    _hasPendingSpeed = false;
    _lastSpeedEmitAt = null;
    _emitBufferingSpeed(null);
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
  Stream<int?> get bufferingSpeedStream => _bufferingSpeedController.stream;
  @override
  Stream<bool> get completedStream => _player.stream.completed;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => _videoSizeController.stream;
  @override
  Stream<String> get errorStream => _errorController.stream;
  @override
  Stream<PlayerKernelLogEntry> get logStream => _logController.stream;
  @override
  PlayerVideoHandle? get videoController => _controller;

  @override
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
  }) async {
    if (_disposed) return;
    final validated = sanitizeOpenRequest(uriOrPath, headers: headers);
    await _configureFuture;
    if (_disposed) return;
    // Decoder init must never race a missing render surface.
    await _waitForSurface();
    if (_disposed) return;
    final platformForHwDec = _player.platform;
    if (platformForHwDec is NativePlayer) {
      try {
        await platformForHwDec.setProperty(
          'hwdec',
          mapHwDecModeToMpv(_effectiveHwDecMode),
        );
      } catch (e) {
        _degradeToSoftwareDecoding('$e');
      }
    }
    if (_disposed) return;
    final platform = _player.platform;
    Map<String, String>? mediaHeaders = validated.headers.isEmpty
        ? null
        : validated.headers;
    if (platform is NativePlayer) {
      final openProps = buildOpenProperties(
        isLocalFile: validated.isLocalFile,
        isLocalProxy: validated.kind == PlaybackTargetKind.localProxy,
        initialPosition: initialPosition,
        targetUrl: validated.target,
      );
      for (final entry in openProps.entries) {
        if (_disposed) return;
        await platform.setProperty(entry.key, entry.value);
      }
      if (!validated.isLocalFile) {
        final split = splitMpvHeaders(validated.headers);
        await platform.setProperty('user-agent', split.userAgent);
        await platform.setProperty('referrer', split.referrer ?? '');
        mediaHeaders = split.extraHeaders.isEmpty ? null : split.extraHeaders;
      } else {
        mediaHeaders = null;
      }
    }
    if (_disposed) return;
    await _player.open(
      Media(validated.target, httpHeaders: mediaHeaders),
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
    _requestedHwDecMode = hwDecMode;
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty(
        'hwdec',
        mapHwDecModeToMpv(_effectiveHwDecMode),
      );
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    PlayerSurfaceReadyRegistry.unregister(_controller);
    _onSurfaceReady();
    _speedThrottleTimer?.cancel();
    _speedThrottleTimer = null;
    _hasPendingSpeed = false;
    await _widthSub?.cancel();
    await _heightSub?.cancel();
    await _bufferingSub?.cancel();
    await _errorSub?.cancel();
    await _logSub?.cancel();
    final platform = _player.platform;
    if (_observingCacheSpeed && platform is NativePlayer) {
      _observingCacheSpeed = false;
      try {
        await platform.unobserveProperty(
          'cache-speed',
          waitForInitialization: false,
        );
      } catch (_) {}
    }
    await _videoSizeController.close();
    await _bufferingSpeedController.close();
    await _errorController.close();
    await _logController.close();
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
