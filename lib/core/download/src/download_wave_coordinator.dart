import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'download_chunk_checkpoint.dart';
import 'download_work_stealer.dart';

/// Coordinates chunk worker pool with isolated per-chunk retries, effective
/// concurrency step-down, cooldown-guarded work-stealing, and backoff jitter.
class DownloadWaveCoordinator {
  DownloadWaveCoordinator({
    required this.chunks,
    required this.metaFile,
    required this.totalLength,
    required this.initialThreads,
    required this.minSplitBytes,
    this.minSliceBytes,
    required this.fallbackUrls,
    required this.speedWatch,
    required this.waitForWriteLock,
    required this.isCancelled,
    required this.launchChunk,
    required this.onLog,
    this.onConcurrencyStepDown,
    this.maxChunkRetries = 4,
    this.retryBaseDelay = const Duration(seconds: 1),
    this.maxRetryDelay = const Duration(seconds: 8),
    this.reallocCooldown = DownloadWorkStealer.defaultReallocCooldown,
    this.jitterQuietWindow = DownloadWorkStealer.defaultJitterQuietWindow,
    this.random,
  }) : effectiveThreads = initialThreads.clamp(1, 32);

  final List<DownloadChunk> chunks;
  final File metaFile;
  final int totalLength;
  final int initialThreads;
  final int minSplitBytes;
  final int? minSliceBytes;
  final List<String> fallbackUrls;
  final Stopwatch speedWatch;
  final Future<void> Function() waitForWriteLock;
  final bool Function() isCancelled;
  final Future<void> Function(DownloadChunk chunk) launchChunk;
  final void Function(ZakoLogLevel level, String message) onLog;
  final void Function(String url, int safeThreads)? onConcurrencyStepDown;
  final int maxChunkRetries;
  final Duration retryBaseDelay;
  final Duration maxRetryDelay;
  final Duration reallocCooldown;
  final Duration jitterQuietWindow;
  final math.Random? random;

  int effectiveThreads;
  int activeWorkers = 0;
  double fastestSpeedBps = 0.0;
  int? _lastReallocMs;
  int? _lastStepDownMs;
  int? _lastRetryErrorMs;
  int _concurrencyEpoch = 0;
  int _singleThreadConsecutiveFailures = 0;

  void noteSpeed(double speedBps) {
    if (speedBps > fastestSpeedBps) fastestSpeedBps = speedBps;
  }

  /// Runs the worker wave until all chunks complete, cancel, or exhaust retries.
  Future<int> run() async {
    final pendingQueue = Queue<DownloadChunk>.from([
      for (final c in chunks)
        if (!c.isCompleted) c,
    ]);
    if (pendingQueue.isEmpty || isCancelled()) return effectiveThreads;

    final done = Completer<void>();
    final activeInFlight = <DownloadChunk>{};
    final retryTimers = <DownloadChunk, Timer>{};
    Object? fatalError;
    var isReallocating = false;
    var aborted = false;

    void abortPool(String reason) {
      if (aborted) return;
      aborted = true;
      for (final t in retryTimers.values) {
        t.cancel();
      }
      retryTimers.clear();
      pendingQueue.clear();
      for (final c in List<DownloadChunk>.of(activeInFlight)) {
        final token = c.workerCancelToken;
        if (token != null && !token.isCancelled) token.cancel(reason);
      }
    }

    void checkCompletion() {
      if (done.isCompleted || activeInFlight.isNotEmpty) return;
      if (aborted || isCancelled()) {
        done.complete();
        return;
      }
      if (!isReallocating && pendingQueue.isEmpty && retryTimers.isEmpty) {
        done.complete();
      }
    }

    bool isInReallocGuardWindow(int nowMs) {
      if (_lastReallocMs != null &&
          nowMs - _lastReallocMs! < reallocCooldown.inMilliseconds) {
        return true;
      }
      if (_lastStepDownMs != null &&
          nowMs - _lastStepDownMs! < jitterQuietWindow.inMilliseconds) {
        return true;
      }
      if (_lastRetryErrorMs != null &&
          nowMs - _lastRetryErrorMs! < jitterQuietWindow.inMilliseconds) {
        return true;
      }
      return activeInFlight.any((c) => c.consecutiveRetries > 0);
    }

    late void Function() pumpWorkers;

    Future<void> maybeStealWork({bool force = false}) async {
      if (isCancelled()) {
        abortPool('Cancelled');
        checkCompletion();
        return;
      }
      if (aborted || isReallocating || done.isCompleted) return;
      if (pendingQueue.isNotEmpty || retryTimers.isNotEmpty) return;

      final nowMs = speedWatch.elapsedMilliseconds;
      if (isInReallocGuardWindow(nowMs)) return;

      DownloadWorkStealer.refreshActiveSpeeds(chunks, nowMs);
      for (final c in chunks) {
        noteSpeed(c.currentSpeedBps);
      }
      if (!force && _lastReallocMs == null && nowMs < 250) return;

      if (!DownloadWorkStealer.shouldReallocate(
        chunks: chunks,
        activeChunks: activeInFlight,
        effectiveThreads: effectiveThreads,
        activeWorkers: activeInFlight.length,
        totalLength: totalLength,
        minSplitBytes: minSplitBytes,
        minSliceBytes: minSliceBytes,
        nowMs: nowMs,
        fastestSpeedBps: fastestSpeedBps,
      )) {
        return;
      }

      isReallocating = true;
      try {
        await waitForWriteLock();
        if (aborted || isCancelled()) return;
        await DownloadChunkCheckpoint.saveMeta(metaFile, totalLength, chunks);

        final checkMs = speedWatch.elapsedMilliseconds;
        if (isInReallocGuardWindow(checkMs)) return;

        DownloadWorkStealer.refreshActiveSpeeds(chunks, checkMs);
        if (!DownloadWorkStealer.shouldReallocate(
          chunks: chunks,
          activeChunks: activeInFlight,
          effectiveThreads: effectiveThreads,
          activeWorkers: activeInFlight.length,
          totalLength: totalLength,
          minSplitBytes: minSplitBytes,
          minSliceBytes: minSliceBytes,
          nowMs: checkMs,
          fastestSpeedBps: fastestSpeedBps,
        )) {
          return;
        }

        final steal = DownloadWorkStealer.stealSlowAndStalledChunks(
          chunks: chunks,
          activeChunks: activeInFlight,
          effectiveThreads: effectiveThreads,
          activeWorkers: activeInFlight.length,
          minSplitBytes: minSplitBytes,
          minSliceBytes: minSliceBytes,
          nowMs: checkMs,
          fastestSpeedBps: fastestSpeedBps,
          fallbackUrls: fallbackUrls,
        );
        if (!steal.hasChanges) return;

        _lastReallocMs = checkMs;
        await DownloadChunkCheckpoint.saveMeta(metaFile, totalLength, chunks);
        onLog(
          ZakoLogLevel.info,
          'Reallocated remaining ${steal.stolenBytes} bytes '
          'across ${steal.newChunks.length} threads',
        );
        pendingQueue.addAll(steal.newChunks);
        pumpWorkers();
      } finally {
        isReallocating = false;
        checkCompletion();
      }
    }

    void handleChunkError(DownloadChunk chunk, Object error, int launchEpoch) {
      if (aborted || isCancelled()) return;
      if (error is DioException && CancelToken.isCancel(error)) return;
      if (error is JsSecurityViolationException ||
          (error is DioException && error.error is JsSecurityViolationException)) {
        fatalError ??= error;
        abortPool('Security violation');
        return;
      }

      unawaited(DownloadChunkCheckpoint.saveMeta(metaFile, totalLength, chunks));
      final activeCount = math.max(1, activeInFlight.length);
      final currentEffective = math.min(effectiveThreads, activeCount);
      final nextThreads = DownloadWorkStealer.stepDownEffectiveThreads(
        currentLimit: effectiveThreads,
        activeChunks: activeCount,
      );
      final canStepDown =
          nextThreads < effectiveThreads &&
          DownloadWorkStealer.isConcurrencyRejection(error);
      final retryable =
          DownloadWorkStealer.isRetryableChunkError(error) || canStepDown;
      if (!retryable) {
        fatalError ??= error;
        abortPool('Fatal chunk error');
        return;
      }

      _lastRetryErrorMs = speedWatch.elapsedMilliseconds;
      if (chunk.attemptReceivedBytes > 0) {
        chunk.consecutiveRetries = 0;
        _singleThreadConsecutiveFailures = 0;
      }
      chunk.consecutiveRetries++;
      if (effectiveThreads == 1) {
        _singleThreadConsecutiveFailures++;
      }

      if (canStepDown && launchEpoch == _concurrencyEpoch) {
        final prevThreads = effectiveThreads;
        effectiveThreads = nextThreads;
        _concurrencyEpoch++;
        _singleThreadConsecutiveFailures = 0;
        _lastStepDownMs = speedWatch.elapsedMilliseconds;
        final hostUrl = isHttpUrl(chunk.assignedCdnUrl)
            ? chunk.assignedCdnUrl
            : fallbackUrls.first;
        onConcurrencyStepDown?.call(hostUrl, effectiveThreads);
        if (currentEffective < prevThreads) {
          final threadWord = currentEffective == 1 ? 'thread' : 'threads';
          onLog(
            ZakoLogLevel.warn,
            'Server rejected $currentEffective active $threadWord '
            '(limit $prevThreads); stepping down to $effectiveThreads',
          );
        } else {
          onLog(
            ZakoLogLevel.warn,
            'Server rejected $prevThreads threads; stepping down to $effectiveThreads',
          );
        }
      }

      final exhausted =
          (effectiveThreads == 1 &&
              _singleThreadConsecutiveFailures > maxChunkRetries) ||
          chunk.consecutiveRetries > maxChunkRetries + 8;
      if (exhausted) {
        fatalError ??= error;
        abortPool('Chunk retries exhausted');
        return;
      }

      if (fallbackUrls.length > 1) {
        final cur = fallbackUrls.indexOf(chunk.assignedCdnUrl);
        chunk.assignedCdnUrl =
            fallbackUrls[cur >= 0 ? (cur + 1) % fallbackUrls.length : 1];
      }

      final delayMs = DownloadWorkStealer.computeRetryDelayMs(
        error: error,
        consecutiveRetries: chunk.consecutiveRetries,
        retryBaseDelay: retryBaseDelay,
        maxRetryDelay: maxRetryDelay,
        random: random,
      );
      onLog(
        ZakoLogLevel.warn,
        'Chunk ${chunk.chunkIndex} interrupted '
        '(${DownloadWorkStealer.describeChunkError(error)}), '
        'retrying in ${delayMs}ms (attempt ${chunk.consecutiveRetries}, '
        'threads=$effectiveThreads)',
      );

      retryTimers[chunk]?.cancel();
      late final Timer timer;
      timer = Timer(Duration(milliseconds: delayMs), () {
        if (identical(retryTimers[chunk], timer)) {
          retryTimers.remove(chunk);
        }
        if (!aborted && !isCancelled() && !chunk.isCompleted) {
          pendingQueue.addLast(chunk);
          pumpWorkers();
        }
        checkCompletion();
      });
      retryTimers[chunk] = timer;
    }

    pumpWorkers = () {
      while (!aborted &&
          !isCancelled() &&
          activeInFlight.length < effectiveThreads &&
          pendingQueue.isNotEmpty) {
        final chunk = pendingQueue.removeFirst();
        if (chunk.isCompleted) continue;

        final launchEpoch = _concurrencyEpoch;
        final nowMs = speedWatch.elapsedMilliseconds;
        chunk.attemptReceivedBytes = 0;
        chunk.launchedAtMs = nowMs;
        chunk.windowBytes = 0;
        chunk.lastWindowMs = nowMs;

        activeInFlight.add(chunk);
        activeWorkers = activeInFlight.length;

        unawaited(
          launchChunk(chunk).then(
            (_) {
              DownloadWorkStealer.finalizeChunkSpeed(
                chunk,
                speedWatch.elapsedMilliseconds,
              );
              noteSpeed(chunk.currentSpeedBps);
              if (chunk.isCompleted) {
                chunk.consecutiveRetries = 0;
                _singleThreadConsecutiveFailures = 0;
              }
            },
            onError: (Object error) => handleChunkError(chunk, error, launchEpoch),
          ).whenComplete(() {
            activeInFlight.remove(chunk);
            activeWorkers = activeInFlight.length;
            if (!aborted && !isCancelled()) {
              pumpWorkers();
              if (pendingQueue.isEmpty && retryTimers.isEmpty) {
                unawaited(maybeStealWork(force: true));
              }
            }
            checkCompletion();
          }),
        );
      }
    };

    final timer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => unawaited(maybeStealWork()),
    );
    try {
      pumpWorkers();
      checkCompletion();
      await done.future;
    } finally {
      timer.cancel();
      for (final t in retryTimers.values) {
        t.cancel();
      }
      retryTimers.clear();
    }

    if (!isCancelled() && fatalError != null) {
      throw fatalError!;
    }
    return effectiveThreads;
  }
}
