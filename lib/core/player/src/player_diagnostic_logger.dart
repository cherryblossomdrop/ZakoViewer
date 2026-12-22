import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'player_history_helper.dart';

/// Structured log event emitted by a playback engine such as `libmpv`.
@immutable
class PlayerKernelLogEntry {
  const PlayerKernelLogEntry({
    required this.prefix,
    required this.level,
    required this.text,
  });

  final String prefix;
  final String level;
  final String text;
}

/// Optional diagnostic stream interface implemented by live playback kernels
/// without breaking minimal headless test fakes that only implement `PlayerKernel`.
abstract interface class PlayerKernelDiagnostics {
  Stream<String> get errorStream;
  Stream<PlayerKernelLogEntry> get logStream;
}

/// Tracks playback lifecycle milestones (`open`, `firstFrame`, buffering `stall`
/// / `stallRecovered`, `libmpv` warn/error rate-limited forwarding, and hardware
/// decoding fallback warnings) for a single player session.
class PlayerSessionDiagnosticTracker {
  PlayerSessionDiagnosticTracker({
    required this.sessionId,
    required this.videoId,
    this.onLog,
    this.onStartupPlaybackFailure,
    this.startup403Threshold = 3,
    this.stallThreshold = const Duration(seconds: 5),
    this.stallRepeatInterval = const Duration(seconds: 15),
    String engineTag = 'Libmpv',
    DateTime Function()? clock,
    LogBurstRateLimiter? mpvLimiter,
  }) : _engineTag = engineTag,
       _engineLimiterKey = engineTag.toLowerCase(),
       _clock = clock ?? DateTime.now,
       _mpvLimiter =
           mpvLimiter ??
           LogBurstRateLimiter(
             window: const Duration(seconds: 10),
             maxPerWindow: 12,
             clock: clock,
           );

  static const String _kKernelTag = 'PlayerKernel';

  static final RegExp _kHttp403Re = RegExp(
    r'(?:http\s+error\s+403|server\s+returned\s+403|403\s+forbidden|status\s*=\s*403|\bhttp\s+403\b)',
    caseSensitive: false,
  );

  final String sessionId;
  final String videoId;
  final PlayerDiagnosticLogger? onLog;
  final void Function(String reason)? onStartupPlaybackFailure;
  final int startup403Threshold;
  final Duration stallThreshold;
  final Duration stallRepeatInterval;
  final DateTime Function() _clock;
  final LogBurstRateLimiter _mpvLimiter;
  String _engineTag;
  String _engineLimiterKey;

  void setEngineTag(String tag) {
    final normalized = tag.trim();
    if (normalized.isEmpty) return;
    _engineTag = normalized;
    _engineLimiterKey = normalized.toLowerCase();
  }

  DateTime? _openStartedAt;
  bool _hasFirstFrame = false;
  int _consecutiveStartup403Count = 0;
  bool _startupFailureTriggered = false;
  DateTime? _bufferingStartedAt;
  DateTime? _lastStallLoggedAt;
  bool _stallReported = false;
  Timer? _stallTimer;
  double _positionSeconds = 0.0;
  double _bufferedSeconds = 0.0;
  double _durationSeconds = 0.0;
  bool _disposed = false;

  bool get hasFirstFrame => _hasFirstFrame;
  bool get isStallReported => _stallReported;

  void _emit(ZakoLogLevel level, String tag, String message) {
    if (_disposed) return;
    onLog?.call(level, tag, redactLogMessage(message));
  }

  /// Records a structured `PlayerKernel: open` event with only safe host info
  /// and header names (never header values or secret query strings).
  void onOpen({
    required String sourceId,
    required String streamType,
    required bool isLocalFile,
    required bool usesProxy,
    required String proxyReason,
    required String targetUriOrPath,
    required Map<String, String> headers,
    required String hwDecMode,
    required bool autoPlay,
    String engineId = 'libmpv',
    String? lineName,
    String? qualityLabel,
  }) {
    _cancelStallTimer();
    _openStartedAt = _clock();
    _hasFirstFrame = false;
    _consecutiveStartup403Count = 0;
    _startupFailureTriggered = false;
    _bufferingStartedAt = null;
    _lastStallLoggedAt = null;
    _stallReported = false;
    final host = isLocalFile ? 'local' : extractLogHost(targetUriOrPath);
    final headerKeys = headers.keys.join('|');
    final reqCtx = HttpDiagnosticFormatter.extractRequestContextFields(
      requestHeaders: headers,
      includeHasFlags: false,
      useRefererHostOnly: true,
    );
    _emit(
      ZakoLogLevel.info,
      _kKernelTag,
      'open: ${formatLogFields({'session': sessionId, 'videoId': videoId, 'sourceId': sourceId, 'engine': engineId, 'line': lineName ?? '', 'quality': qualityLabel ?? '', 'host': host, 'streamType': streamType, 'headerKeys': headerKeys, ...reqCtx, 'hwdec': hwDecMode, 'isLocal': isLocalFile, 'proxy': usesProxy, 'proxyReason': proxyReason, 'autoPlay': autoPlay})}',
    );
  }

  void updateMetrics({
    double? positionSeconds,
    double? bufferedSeconds,
    double? durationSeconds,
  }) {
    if (positionSeconds != null) _positionSeconds = positionSeconds;
    if (bufferedSeconds != null) _bufferedSeconds = bufferedSeconds;
    if (durationSeconds != null && durationSeconds > 0) {
      _durationSeconds = durationSeconds;
    }
  }

  /// Records the first rendered video frame / playback progression once per open.
  void onFirstFrameCandidate({double? positionSeconds}) {
    if (positionSeconds != null) _positionSeconds = positionSeconds;
    if (_hasFirstFrame || _openStartedAt == null) return;
    _hasFirstFrame = true;
    _consecutiveStartup403Count = 0;
    _startupFailureTriggered = false;
    final elapsedMs = _clock().difference(_openStartedAt!).inMilliseconds;
    _emit(
      ZakoLogLevel.info,
      _kKernelTag,
      'firstFrame: ${formatLogFields({'session': sessionId, 'videoId': videoId, 'elapsedMs': elapsedMs < 0 ? 0 : elapsedMs, 'posMs': (_positionSeconds * 1000).round()})}',
    );
  }

  /// Tracks continuous buffering duration, logging `stall` after [stallThreshold]
  /// (and at most every [stallRepeatInterval] thereafter) and `stallRecovered`
  /// when buffering ends.
  void onBufferingChanged(bool buffering) {
    final now = _clock();
    if (buffering) {
      if (_bufferingStartedAt == null) {
        _bufferingStartedAt = now;
        _stallReported = false;
        _lastStallLoggedAt = null;
        _scheduleStallCheck(stallThreshold);
      } else {
        evaluateStall(now: now);
      }
      return;
    }

    _cancelStallTimer();
    final startedAt = _bufferingStartedAt;
    _bufferingStartedAt = null;
    if (_stallReported && startedAt != null) {
      final stalledMs = now.difference(startedAt).inMilliseconds;
      _emit(
        ZakoLogLevel.info,
        _kKernelTag,
        'stallRecovered: ${formatLogFields({'session': sessionId, 'videoId': videoId, 'stalledMs': stalledMs, 'posMs': (_positionSeconds * 1000).round(), 'bufferedMs': (_bufferedSeconds * 1000).round()})}',
      );
    }
    _stallReported = false;
    _lastStallLoggedAt = null;
  }

  /// Evaluates whether the active buffering episode should emit a `stall` log
  /// at [now]. Exposed for deterministic pure-Dart unit tests with fake clocks.
  void evaluateStall({DateTime? now}) {
    if (_disposed || _bufferingStartedAt == null) return;
    final current = now ?? _clock();
    final stalledDuration = current.difference(_bufferingStartedAt!);
    final shouldEmit = !_stallReported
        ? stalledDuration >= stallThreshold
        : (_lastStallLoggedAt != null &&
              current.difference(_lastStallLoggedAt!) >= stallRepeatInterval);
    if (!shouldEmit) return;

    _stallReported = true;
    _lastStallLoggedAt = current;
    _emit(
      ZakoLogLevel.warn,
      _kKernelTag,
      'stall: ${formatLogFields({'session': sessionId, 'videoId': videoId, 'posMs': (_positionSeconds * 1000).round(), 'bufferedMs': (_bufferedSeconds * 1000).round(), 'hasFirstFrame': _hasFirstFrame, 'durationMs': (_durationSeconds * 1000).round(), 'stalledMs': stalledDuration.inMilliseconds})}',
    );
    _scheduleStallCheck(stallRepeatInterval);
  }

  void _scheduleStallCheck(Duration delay) {
    _cancelStallTimer();
    if (_disposed || _bufferingStartedAt == null) return;
    _stallTimer = Timer(delay, () {
      if (!_disposed && _bufferingStartedAt != null) {
        evaluateStall();
      }
    });
  }

  void _cancelStallTimer() {
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  void onKernelError(String rawError) {
    final trimmed = rawError.trim();
    if (trimmed.isEmpty) return;
    _emit(
      ZakoLogLevel.error,
      _kKernelTag,
      'kernelError: ${formatLogFields({'session': sessionId, 'videoId': videoId, 'error': trimmed})}',
    );
    _inspectStartupFailure(trimmed);
  }

  /// Reports an HLS proxy segment HTTP response status for startup failover tracking.
  void reportProxySegmentStatus(int statusCode, int consecutive403) {
    if (_disposed || _hasFirstFrame || _startupFailureTriggered) return;
    if (statusCode >= 200 && statusCode < 300) {
      _consecutiveStartup403Count = 0;
      return;
    }
    if (statusCode == 403 && consecutive403 >= startup403Threshold) {
      _triggerStartupFailure('proxy_segment_403_x$consecutive403');
    }
  }

  void _inspectStartupFailure(String text) {
    if (_disposed || _hasFirstFrame || _startupFailureTriggered) return;
    final lower = text.toLowerCase();
    if (lower.contains('failed to open')) {
      _triggerStartupFailure('failed_to_open');
      return;
    }
    if (_kHttp403Re.hasMatch(text)) {
      _consecutiveStartup403Count++;
      if (_consecutiveStartup403Count >= startup403Threshold) {
        _triggerStartupFailure('hls_segment_403_x$_consecutiveStartup403Count');
      }
    }
  }

  void _triggerStartupFailure(String reason) {
    if (_disposed || _hasFirstFrame || _startupFailureTriggered) return;
    _startupFailureTriggered = true;
    _emit(
      ZakoLogLevel.warn,
      _kKernelTag,
      'startupFailure: ${formatLogFields({'session': sessionId, 'videoId': videoId, 'reason': reason})}',
    );
    onStartupPlaybackFailure?.call(reason);
  }

  void onHwDecFailure(String hwDecMode, Object error) {
    _emit(
      ZakoLogLevel.warn,
      _kKernelTag,
      'hwdecFallback: ${formatLogFields({'session': sessionId, 'videoId': videoId, 'mode': hwDecMode, 'errorType': error.runtimeType, 'error': error})}',
    );
  }

  /// Filters `libmpv` logs to `warn`/`error`/`fatal`, detects hwdec fallbacks,
  /// and applies burst rate limiting before forwarding.
  void onKernelLog(PlayerKernelLogEntry entry) {
    final normalizedLevel = entry.level.trim().toLowerCase();
    final isError = normalizedLevel == 'error' || normalizedLevel == 'fatal';
    final isWarn = normalizedLevel == 'warn' || normalizedLevel == 'warning';
    if (!isError && !isWarn) return;

    final rawText = entry.text.trim();
    if (rawText.isEmpty) return;
    final lower = rawText.toLowerCase();
    final isHwDecFallback =
        lower.contains('hwdec') &&
        (lower.contains('fallback') || lower.contains('failed'));
    final level = isHwDecFallback
        ? ZakoLogLevel.warn
        : (isError ? ZakoLogLevel.error : ZakoLogLevel.warn);
    final prefix = entry.prefix.trim();
    final msg = prefix.isEmpty ? rawText : '[$prefix] ${redactLogMessage(rawText)}';

    final accepted = _mpvLimiter.accept(
      sourceKey: _engineLimiterKey,
      level: level.label,
      tag: _engineTag,
      message: msg,
    );
    for (final item in accepted) {
      _emit(ZakoLogLevel.fromLabel(item.level), item.tag, item.message);
    }
    _inspectStartupFailure(rawText);
  }

  /// Flushes any suppressed engine log burst summary before teardown.
  void flushPending() {
    for (final item in _mpvLimiter.flushPending(sourceKey: _engineLimiterKey)) {
      _emit(ZakoLogLevel.fromLabel(item.level), item.tag, item.message);
    }
  }

  void dispose() {
    flushPending();
    _disposed = true;
    _cancelStallTimer();
    _mpvLimiter.reset();
  }
}
