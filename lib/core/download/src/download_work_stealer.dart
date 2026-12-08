import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../../logger/zako_logger.dart';
import 'download_chunk_checkpoint.dart';

/// Result returned when slow or stalled chunks are split for idle workers.
class WorkStealResult {
  const WorkStealResult({
    required this.newChunks,
    required this.stolenBytes,
  });

  final List<DownloadChunk> newChunks;
  final int stolenBytes;

  bool get hasChanges => newChunks.isNotEmpty && stolenBytes > 0;
}

/// Dynamic progress/speed-disparity work-stealer and adaptive concurrency
/// step-down helpers for [MultiNodeDownloader].
class DownloadWorkStealer {
  const DownloadWorkStealer._();

  static const int stallThresholdMs = 1500;
  static const int speedWindowMs = 250;
  static const double slowSpeedRatio = 0.4;
  static const double remainingDisparityRatio = 0.15;

  /// Returns `true` when [error] represents server concurrency throttling or
  /// connection refusal/reset eligible for adaptive thread step-down.
  static bool isConcurrencyRejection(Object error) {
    if (error is DioException) {
      if (CancelToken.isCancel(error)) return false;
      final status = error.response?.statusCode;
      if (status == 429 || status == 503 || status == 403) return true;
      if (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.connectionTimeout) {
        return true;
      }
      final inner = error.error;
      return inner is SocketException || inner is HttpException;
    }
    return error is SocketException || error is HttpException;
  }

  /// Steps down concurrency along `32 -> 16 -> 8 -> 4 -> 2 -> 1`.
  static int stepDownThreads(int currentThreads) =>
      currentThreads > 16 ? 16 : math.max(1, currentThreads ~/ 2);

  /// Updates [chunk]'s windowed speed estimate after flushing [count] bytes.
  static double recordChunkBytes(DownloadChunk chunk, int count, int nowMs) {
    chunk.windowBytes += count;
    if (chunk.lastWindowMs <= 0) {
      chunk.lastWindowMs = nowMs;
      return chunk.currentSpeedBps;
    }
    final dtMs = nowMs - chunk.lastWindowMs;
    if (dtMs >= speedWindowMs) {
      chunk.currentSpeedBps = chunk.windowBytes * 1000.0 / dtMs;
      chunk.windowBytes = 0;
      chunk.lastWindowMs = nowMs;
    }
    return chunk.currentSpeedBps;
  }

  /// Finalizes [chunk]'s speed estimate when it completes before a full window.
  static void finalizeChunkSpeed(DownloadChunk chunk, int nowMs) {
    if (chunk.windowBytes <= 0) return;
    final dtMs = math.max(1, nowMs - chunk.lastWindowMs);
    final measured = chunk.windowBytes * 1000.0 / dtMs;
    if (measured > chunk.currentSpeedBps) chunk.currentSpeedBps = measured;
    chunk.windowBytes = 0;
    chunk.lastWindowMs = nowMs;
  }

  /// Refreshes per-chunk speed windows during monitoring ticks.
  static void refreshActiveSpeeds(List<DownloadChunk> chunks, int nowMs) {
    for (final chunk in chunks) {
      if (chunk.isCompleted || chunk.lastWindowMs <= 0) continue;
      final dtMs = nowMs - chunk.lastWindowMs;
      if (chunk.windowBytes == 0 && dtMs > stallThresholdMs) {
        chunk.currentSpeedBps = 0;
      } else if (chunk.windowBytes > 0 && dtMs >= speedWindowMs) {
        chunk.currentSpeedBps = chunk.windowBytes * 1000.0 / dtMs;
        chunk.windowBytes = 0;
        chunk.lastWindowMs = nowMs;
      }
    }
  }

  /// Returns `true` when [chunk] has produced zero bytes for over 1500ms.
  static bool isChunkStalled(DownloadChunk chunk, int nowMs) {
    return !chunk.isCompleted &&
        chunk.lastWindowMs > 0 &&
        chunk.currentSpeedBps <= 1 &&
        (nowMs - chunk.lastWindowMs) > stallThresholdMs;
  }

  /// Evaluates whether idle workers should steal bytes from slow/stalled chunks.
  static bool shouldReallocate({
    required List<DownloadChunk> chunks,
    required int effectiveThreads,
    required int activeWorkers,
    required int totalLength,
    required int minSplitBytes,
    required int nowMs,
    required double fastestSpeedBps,
  }) {
    final idleWorkers = effectiveThreads - activeWorkers;
    final completedChunks = chunks.where((c) => c.isCompleted).length;
    if (idleWorkers <= 0 ||
        (completedChunks == 0 && activeWorkers >= effectiveThreads)) {
      return false;
    }

    final splittable = [
      for (final c in chunks)
        if (!c.isCompleted && c.remainingBytes >= minSplitBytes) c,
    ];
    if (splittable.isEmpty) return false;

    final totalRemaining = chunks.fold<int>(0, (s, c) => s + c.remainingBytes);
    final remainingRatio = totalLength > 0 ? totalRemaining / totalLength : 0.0;
    if (idleWorkers > 0 && remainingRatio >= remainingDisparityRatio) {
      return true;
    }

    if (fastestSpeedBps > 0 &&
        splittable.any(
          (c) =>
              c.currentSpeedBps > 0 &&
              c.currentSpeedBps < fastestSpeedBps * slowSpeedRatio,
        )) {
      return true;
    }

    return completedChunks > 0 &&
        splittable.any((c) => isChunkStalled(c, nowMs));
  }

  /// Splits slow/stalled chunks in-place and returns newly appended slices.
  static WorkStealResult stealSlowAndStalledChunks({
    required List<DownloadChunk> chunks,
    required int effectiveThreads,
    required int activeWorkers,
    required int minSplitBytes,
    required int nowMs,
    required double fastestSpeedBps,
    required List<String> fallbackUrls,
  }) {
    final splittable = [
      for (final c in chunks)
        if (!c.isCompleted && c.remainingBytes >= minSplitBytes) c,
    ];
    if (splittable.isEmpty) {
      return const WorkStealResult(newChunks: [], stolenBytes: 0);
    }

    final stalled = <DownloadChunk>[];
    final slow = <DownloadChunk>[];
    for (final chunk in splittable) {
      if (isChunkStalled(chunk, nowMs)) {
        stalled.add(chunk);
      } else if (fastestSpeedBps > 0 &&
          chunk.currentSpeedBps > 0 &&
          chunk.currentSpeedBps < fastestSpeedBps * slowSpeedRatio) {
        slow.add(chunk);
      }
    }
    if (stalled.isEmpty && slow.isEmpty) {
      splittable.sort((a, b) => b.remainingBytes.compareTo(a.remainingBytes));
      slow.addAll(splittable);
    }

    final idleWorkers = math.max(0, effectiveThreads - activeWorkers);
    final availableSlots = idleWorkers + stalled.length;
    if (availableSlots <= 0) {
      return const WorkStealResult(newChunks: [], stolenBytes: 0);
    }

    final ranges = <(int, int)>[];
    for (final chunk in stalled) {
      final token = chunk.workerCancelToken;
      if (token != null && !token.isCancelled) {
        token.cancel('Stalled chunk reallocated');
      }
      final oldNext = chunk.nextByte;
      final oldEnd = chunk.endByte;
      chunk.endByte = oldNext - 1;
      if (oldNext <= oldEnd) ranges.add((oldNext, oldEnd));
    }

    for (final chunk in slow) {
      final oldNext = chunk.nextByte;
      final oldEnd = chunk.endByte;
      final rem = oldEnd - oldNext + 1;
      if (rem < 2) continue;
      final shares = 1 + math.max(1, availableSlots ~/ slow.length);
      final keepShare = (rem ~/ shares).clamp(1, rem - 1);
      final newEnd = oldNext + keepShare - 1;
      chunk.endByte = newEnd;
      if (newEnd + 1 <= oldEnd) ranges.add((newEnd + 1, oldEnd));
    }

    final stolenBytes = ranges.fold<int>(0, (s, r) => s + (r.$2 - r.$1 + 1));
    if (stolenBytes <= 0) {
      return const WorkStealResult(newChunks: [], stolenBytes: 0);
    }

    final nextIndexStart =
        chunks.fold<int>(-1, (m, c) => math.max(m, c.chunkIndex)) + 1;
    final newChunks = DownloadChunkCheckpoint.partitionByteRanges(
      ranges: ranges,
      targetSlices: math.min(availableSlots, stolenBytes),
      startChunkIndex: nextIndexStart,
      fallbackUrls: fallbackUrls,
    );
    chunks.addAll(newChunks);
    return WorkStealResult(newChunks: newChunks, stolenBytes: stolenBytes);
  }
}

/// Coordinates chunk worker waves with work-stealing and adaptive step-down.
class DownloadWaveCoordinator {
  DownloadWaveCoordinator({
    required this.chunks,
    required this.metaFile,
    required this.totalLength,
    required this.initialThreads,
    required this.minSplitBytes,
    required this.fallbackUrls,
    required this.speedWatch,
    required this.waitForWriteLock,
    required this.isCancelled,
    required this.launchChunk,
    required this.onLog,
  }) : effectiveThreads = initialThreads.clamp(1, 32);

  final List<DownloadChunk> chunks;
  final File metaFile;
  final int totalLength;
  final int initialThreads;
  final int minSplitBytes;
  final List<String> fallbackUrls;
  final Stopwatch speedWatch;
  final Future<void> Function() waitForWriteLock;
  final bool Function() isCancelled;
  final Future<void> Function(DownloadChunk chunk) launchChunk;
  final void Function(ZakoLogLevel level, String message) onLog;

  int effectiveThreads;
  int activeWorkers = 0;
  double fastestSpeedBps = 0.0;
  int _lastReallocMs = 0;

  void noteSpeed(double speedBps) {
    if (speedBps > fastestSpeedBps) fastestSpeedBps = speedBps;
  }

  Future<int> run() async {
    while (!isCancelled()) {
      final queue = [for (final c in chunks) if (!c.isCompleted) c];
      if (queue.isEmpty) break;

      final waveDone = Completer<void>();
      final activeInFlight = <DownloadChunk>{};
      final launched = <DownloadChunk>{};
      Object? waveFatalError;
      Object? waveRejectionError;
      var isReallocating = false;
      var waveAborting = false;

      void cancelWaveWorkers(String reason) {
        waveAborting = true;
        for (final c in List<DownloadChunk>.of(activeInFlight)) {
          final token = c.workerCancelToken;
          if (token != null && !token.isCancelled) token.cancel(reason);
        }
      }

      void checkWaveCompletion() {
        if (waveDone.isCompleted || isReallocating || activeInFlight.isNotEmpty) {
          return;
        }
        final hasPending = !waveAborting &&
            !isCancelled() &&
            queue.any((c) => !c.isCompleted && !launched.contains(c));
        if (!hasPending) waveDone.complete();
      }

      late void Function() pumpWorkers;

      Future<void> maybeStealWork({bool force = false}) async {
        if (waveAborting || isReallocating || isCancelled() || waveDone.isCompleted) {
          return;
        }
        final nowMs = speedWatch.elapsedMilliseconds;
        DownloadWorkStealer.refreshActiveSpeeds(chunks, nowMs);
        for (final c in chunks) {
          noteSpeed(c.currentSpeedBps);
        }
        if (!force && nowMs - _lastReallocMs < 250) return;
        if (!DownloadWorkStealer.shouldReallocate(
          chunks: chunks,
          effectiveThreads: effectiveThreads,
          activeWorkers: activeInFlight.length,
          totalLength: totalLength,
          minSplitBytes: minSplitBytes,
          nowMs: nowMs,
          fastestSpeedBps: fastestSpeedBps,
        )) {
          return;
        }

        isReallocating = true;
        try {
          await waitForWriteLock();
          if (waveAborting || isCancelled()) return;
          await DownloadChunkCheckpoint.saveMeta(metaFile, totalLength, chunks);

          final checkMs = speedWatch.elapsedMilliseconds;
          DownloadWorkStealer.refreshActiveSpeeds(chunks, checkMs);
          if (!DownloadWorkStealer.shouldReallocate(
            chunks: chunks,
            effectiveThreads: effectiveThreads,
            activeWorkers: activeInFlight.length,
            totalLength: totalLength,
            minSplitBytes: minSplitBytes,
            nowMs: checkMs,
            fastestSpeedBps: fastestSpeedBps,
          )) {
            return;
          }

          final steal = DownloadWorkStealer.stealSlowAndStalledChunks(
            chunks: chunks,
            effectiveThreads: effectiveThreads,
            activeWorkers: activeInFlight.length,
            minSplitBytes: minSplitBytes,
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
          queue.addAll(steal.newChunks);
          pumpWorkers();
        } finally {
          isReallocating = false;
          checkWaveCompletion();
        }
      }

      pumpWorkers = () {
        while (!waveAborting &&
            !isCancelled() &&
            activeInFlight.length < effectiveThreads) {
          DownloadChunk? nextChunk;
          for (final c in queue) {
            if (!c.isCompleted && !launched.contains(c)) {
              nextChunk = c;
              break;
            }
          }
          if (nextChunk == null) break;

          final chunk = nextChunk;
          launched.add(chunk);
          activeInFlight.add(chunk);
          activeWorkers = activeInFlight.length;
          chunk.windowBytes = 0;
          chunk.lastWindowMs = speedWatch.elapsedMilliseconds;

          unawaited(
            launchChunk(chunk).then(
              (_) {
                DownloadWorkStealer.finalizeChunkSpeed(
                  chunk,
                  speedWatch.elapsedMilliseconds,
                );
                noteSpeed(chunk.currentSpeedBps);
              },
              onError: (Object error) {
                if (isCancelled()) return;
                if (error is DioException &&
                    CancelToken.isCancel(error) &&
                    (chunk.workerCancelToken?.isCancelled ?? false)) {
                  return;
                }
                if (effectiveThreads > 1 &&
                    DownloadWorkStealer.isConcurrencyRejection(error)) {
                  waveRejectionError ??= error;
                  cancelWaveWorkers('Concurrency rejection step-down');
                  return;
                }
                waveFatalError ??= error;
                cancelWaveWorkers('Chunk error');
              },
            ).whenComplete(() {
              activeInFlight.remove(chunk);
              activeWorkers = activeInFlight.length;
              if (!waveAborting && !isCancelled()) {
                pumpWorkers();
                unawaited(maybeStealWork(force: true));
              }
              checkWaveCompletion();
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
        checkWaveCompletion();
        await waveDone.future;
      } finally {
        timer.cancel();
      }

      if (isCancelled()) break;

      if (waveRejectionError != null && effectiveThreads > 1) {
        await waitForWriteLock();
        await DownloadChunkCheckpoint.saveMeta(metaFile, totalLength, chunks);
        final prevThreads = effectiveThreads;
        final nextThreads = DownloadWorkStealer.stepDownThreads(prevThreads);
        DownloadChunkCheckpoint.coalesceAndResliceIncomplete(
          chunks: chunks,
          nextThreads: nextThreads,
          fallbackUrls: fallbackUrls,
        );
        effectiveThreads = nextThreads;
        await DownloadChunkCheckpoint.saveMeta(metaFile, totalLength, chunks);
        onLog(
          ZakoLogLevel.warn,
          'Server rejected $prevThreads threads; stepping down to $nextThreads',
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
        continue;
      }

      if (waveFatalError != null) throw waveFatalError!;
    }
    return effectiveThreads;
  }
}
