import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'download_chunk_checkpoint.dart';

/// Result returned when slow or stalled chunks are split for idle workers.
class WorkStealResult {
  const WorkStealResult({required this.newChunks, required this.stolenBytes});

  final List<DownloadChunk> newChunks;
  final int stolenBytes;

  bool get hasChanges => newChunks.isNotEmpty && stolenBytes > 0;
}

class _HostConcurrencyEntry {
  const _HostConcurrencyEntry({
    required this.safeThreads,
    required this.recordedAt,
  });

  final int safeThreads;
  final DateTime recordedAt;
}

/// In-process per-CDN-host cache of the last safe concurrency discovered
/// after adaptive step-down, bounded by [ttl].
class HostConcurrencyCache {
  HostConcurrencyCache({
    this.ttl = const Duration(minutes: 20),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration ttl;
  final DateTime Function() _clock;
  final Map<String, _HostConcurrencyEntry> _entries = {};

  /// Normalizes [url] to a host key, preserving non-default ports so local
  /// test servers on distinct ports stay isolated while real CDN hosts unify.
  static String? hostKeyForUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase();
    final isDefaultPort =
        !uri.hasPort ||
        (uri.scheme == 'http' && uri.port == 80) ||
        (uri.scheme == 'https' && uri.port == 443);
    return isDefaultPort ? host : '$host:${uri.port}';
  }

  /// Returns the non-expired safe concurrency cap for [url], or `null`.
  int? lookup(String url) {
    final key = hostKeyForUrl(url);
    if (key == null) return null;
    final entry = _entries[key];
    if (entry == null) return null;
    if (_clock().difference(entry.recordedAt) > ttl) {
      _entries.remove(key);
      return null;
    }
    return entry.safeThreads;
  }

  /// Resolves initial concurrency by capping [requestedThreads] with any
  /// non-expired cached safe concurrency across [urls].
  int resolveInitialThreads(List<String> urls, int requestedThreads) {
    var effective = requestedThreads.clamp(1, 32);
    for (final url in urls) {
      final cached = lookup(url);
      if (cached != null && cached < effective) {
        effective = cached;
      }
    }
    return effective;
  }

  /// Records a stepped-down [safeThreads] cap for [url]'s host.
  void recordStepDown(String url, int safeThreads) {
    final key = hostKeyForUrl(url);
    if (key == null) return;
    final clamped = safeThreads.clamp(1, 32);
    final existing = lookup(url);
    final nextSafe = existing == null ? clamped : math.min(existing, clamped);
    _entries[key] = _HostConcurrencyEntry(
      safeThreads: nextSafe,
      recordedAt: _clock(),
    );
  }

  /// Clears all cached host concurrency entries.
  void clear() => _entries.clear();
}

/// Dynamic progress/speed-disparity work-stealer, adaptive concurrency
/// step-down, backoff, and error formatting helpers for [MultiNodeDownloader].
class DownloadWorkStealer {
  const DownloadWorkStealer._();

  static const int defaultMinSplitBytes = 2 * 1024 * 1024;
  static const int defaultMinSliceBytes = 1 * 1024 * 1024;
  static const Duration defaultReallocCooldown = Duration(seconds: 6);
  static const Duration defaultJitterQuietWindow = Duration(seconds: 8);

  static const int stallThresholdMs = 1500;
  static const int initialTtfbGraceMs = 10000;
  static const int speedWindowMs = 250;
  static const double slowSpeedRatio = 0.4;
  static const double remainingDisparityRatio = 0.15;

  static final math.Random _defaultRandom = math.Random();

  /// Resolves the minimum per-slice byte floor scaled from [minSplitBytes].
  static int effectiveMinSliceBytes(int minSplitBytes, {int? minSliceBytes}) {
    if (minSliceBytes != null && minSliceBytes > 0) return minSliceBytes;
    return math.max(1, minSplitBytes ~/ 2);
  }

  /// Returns `true` when [error] is a timeout or stalled-stream failure.
  static bool isTimeoutOrStallError(Object error) {
    if (error is TimeoutException) return true;
    if (error is DioException) {
      if (CancelToken.isCancel(error)) return false;
      if (error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return true;
      }
      return error.error is TimeoutException;
    }
    return false;
  }

  /// Returns `true` when [error] represents server concurrency throttling,
  /// silent timeout/tarpitting, or connection refusal/reset eligible for
  /// adaptive thread step-down.
  static bool isConcurrencyRejection(Object error) {
    if (isTimeoutOrStallError(error)) return true;
    if (error is DioException) {
      if (CancelToken.isCancel(error)) return false;
      final status = error.response?.statusCode;
      if (status == 429 || status == 503 || status == 403) return true;
      if (error.type == DioExceptionType.connectionError) return true;
      final inner = error.error;
      return inner is SocketException ||
          inner is HttpException ||
          inner is TlsException;
    }
    return error is SocketException ||
        error is HttpException ||
        error is TlsException;
  }

  /// Returns `true` when a failed chunk can be retried after isolating the error.
  static bool isRetryableChunkError(Object error) {
    if (isTimeoutOrStallError(error)) return true;
    if (error is DioException) {
      if (CancelToken.isCancel(error)) return false;
      final status = error.response?.statusCode;
      if (status == 408 ||
          status == 429 ||
          status == 502 ||
          status == 503 ||
          status == 504) {
        return true;
      }
      if (status != null && status >= 400 && status < 500) {
        return false;
      }
      if (error.type == DioExceptionType.connectionError) return true;
      final inner = error.error;
      return inner is SocketException ||
          inner is HttpException ||
          inner is TlsException;
    }
    return error is SocketException ||
        error is HttpException ||
        error is TlsException;
  }

  /// Returns `true` when [error] is a timeout, connection error, or socket/HTTP reset.
  static bool isTimeoutOrResetError(Object error) {
    if (isTimeoutOrStallError(error)) return true;
    if (error is DioException) {
      if (CancelToken.isCancel(error)) return false;
      if (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.unknown) {
        return true;
      }
      final inner = error.error;
      return inner is SocketException ||
          inner is HttpException ||
          inner is TlsException;
    }
    return error is SocketException ||
        error is HttpException ||
        error is TlsException;
  }

  /// Unified step-down: halve both the limit rung and the real effective
  /// concurrency `min(currentLimit, activeChunks)`, taking the smaller.
  ///
  /// Full-flight rejections keep the classic rungs (16 -> 8 -> 4) because
  /// the effective half is rounded up, so a chunk finishing just before
  /// the rejection (15 active of 16) still lands on 8, never a skipped
  /// rung. Tail-end rejections step straight to the halved effective
  /// concurrency instead of a phantom limit half: 2 active under a limit
  /// of 16 steps to 1, and a lone stalled chunk under a limit of 8 steps
  /// to 1. The recorded safe concurrency therefore always reflects the
  /// concurrency the server actually rejected.
  static int stepDownEffectiveThreads({
    required int currentLimit,
    required int activeChunks,
  }) {
    final clampedLimit = currentLimit.clamp(1, 32);
    final effective = math.min(clampedLimit, math.max(1, activeChunks));
    final halvedEffective = (effective + 1) ~/ 2;
    return math.max(1, math.min(clampedLimit ~/ 2, halvedEffective));
  }

  /// Computes exponential retry delay with bounded random jitter for timeouts
  /// and socket resets.
  static int computeRetryDelayMs({
    required Object error,
    required int consecutiveRetries,
    required Duration retryBaseDelay,
    required Duration maxRetryDelay,
    math.Random? random,
  }) {
    final exp = math.min(6, math.max(0, consecutiveRetries - 1));
    final maxMs = math.max(1, maxRetryDelay.inMilliseconds);
    final rawBaseMs = math.max(1, retryBaseDelay.inMilliseconds) * (1 << exp);
    final baseMs = math.min(maxMs, rawBaseMs);
    if (!isTimeoutOrResetError(error)) {
      return baseMs;
    }
    final rng = random ?? _defaultRandom;
    if (baseMs >= maxMs) {
      final floorMs = math.max(1, (maxMs * 0.85).round());
      final span = maxMs - floorMs;
      return span <= 0 ? maxMs : floorMs + rng.nextInt(span + 1);
    }
    final jitterMax = math.max(1, (baseMs * 0.25).round());
    return math.min(maxMs, baseMs + rng.nextInt(jitterMax + 1));
  }

  static String _summarizeInnerError(Object inner) {
    String raw;
    if (inner is SocketException) {
      final osMsg = inner.osError?.message.trim() ?? '';
      final msg = inner.message.trim();
      if (msg.isNotEmpty && osMsg.isNotEmpty && !msg.contains(osMsg)) {
        raw = '$msg ($osMsg)';
      } else {
        raw = msg.isNotEmpty ? msg : (osMsg.isNotEmpty ? osMsg : '$inner');
      }
    } else if (inner is HttpException) {
      raw = inner.message.trim().isNotEmpty ? inner.message : '$inner';
    } else if (inner is TlsException) {
      final osMsg = inner.osError?.message.trim() ?? '';
      final msg = inner.message.trim();
      raw = msg.isNotEmpty ? msg : (osMsg.isNotEmpty ? osMsg : '$inner');
    } else {
      raw = inner.toString();
      final prefix = '${inner.runtimeType}:';
      if (raw.startsWith(prefix)) {
        raw = raw.substring(prefix.length);
      }
    }
    final compact = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= 160) return compact;
    return '${compact.substring(0, 157)}...';
  }

  /// Formats [error] concisely for diagnostic logs, surfacing underlying
  /// exception types and reasons on [DioExceptionType.unknown].
  static String describeChunkError(Object error) {
    if (error is DioException) {
      final status = error.response?.statusCode;
      final inner = error.error;
      if (error.type == DioExceptionType.unknown) {
        if (inner != null) {
          final summary = _summarizeInnerError(inner);
          return summary.isEmpty
              ? 'unknown: ${inner.runtimeType}'
              : 'unknown: ${inner.runtimeType}: $summary';
        }
        final msg = (error.message ?? '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        return msg.isEmpty ? 'unknown' : 'unknown: $msg';
      }
      if (status != null) {
        return '${error.type.name} HTTP $status';
      }
      if (inner != null &&
          (error.type == DioExceptionType.connectionError ||
              error.type == DioExceptionType.receiveTimeout)) {
        final summary = _summarizeInnerError(inner);
        return summary.isEmpty
            ? '${error.type.name}: ${inner.runtimeType}'
            : '${error.type.name}: ${inner.runtimeType}: $summary';
      }
      return error.type.name;
    }
    final summary = _summarizeInnerError(error);
    return summary.isEmpty
        ? '${error.runtimeType}'
        : '${error.runtimeType}: $summary';
  }

  /// Updates [chunk]'s windowed speed estimate after flushing [count] bytes.
  static double recordChunkBytes(DownloadChunk chunk, int count, int nowMs) {
    chunk.attemptReceivedBytes += count;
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

  /// Returns `true` when [chunk] has stalled beyond the TTFB grace or mid-stream threshold.
  static bool isChunkStalled(DownloadChunk chunk, int nowMs) {
    if (chunk.isCompleted || chunk.lastWindowMs <= 0) return false;
    if (chunk.attemptReceivedBytes <= 0) {
      return chunk.launchedAtMs > 0 &&
          (nowMs - chunk.launchedAtMs) > initialTtfbGraceMs;
    }
    return chunk.currentSpeedBps <= 1 &&
        (nowMs - chunk.lastWindowMs) > stallThresholdMs;
  }

  /// Evaluates whether idle workers should steal bytes from active slow/stalled chunks.
  static bool shouldReallocate({
    required List<DownloadChunk> chunks,
    required Set<DownloadChunk> activeChunks,
    required int effectiveThreads,
    required int activeWorkers,
    required int totalLength,
    required int minSplitBytes,
    int? minSliceBytes,
    required int nowMs,
    required double fastestSpeedBps,
  }) {
    final idleWorkers = effectiveThreads - activeWorkers;
    final completedChunks = chunks.where((c) => c.isCompleted).length;
    if (idleWorkers <= 0 ||
        (completedChunks == 0 && activeWorkers >= effectiveThreads)) {
      return false;
    }

    final sliceFloor = effectiveMinSliceBytes(
      minSplitBytes,
      minSliceBytes: minSliceBytes,
    );
    final effectiveMinSplit = math.max(minSplitBytes, sliceFloor * 2);

    final splittable = [
      for (final c in activeChunks)
        if (!c.isCompleted && c.remainingBytes >= effectiveMinSplit) c,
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

  /// Splits active slow/stalled chunks in-place, compacts completed/ghost spans,
  /// and returns newly appended slices bounded by available slots and [sliceFloor].
  static WorkStealResult stealSlowAndStalledChunks({
    required List<DownloadChunk> chunks,
    required Set<DownloadChunk> activeChunks,
    required int effectiveThreads,
    required int activeWorkers,
    required int minSplitBytes,
    int? minSliceBytes,
    required int nowMs,
    required double fastestSpeedBps,
    required List<String> fallbackUrls,
  }) {
    final sliceFloor = effectiveMinSliceBytes(
      minSplitBytes,
      minSliceBytes: minSliceBytes,
    );
    final effectiveMinSplit = math.max(minSplitBytes, sliceFloor * 2);

    final splittable = [
      for (final c in activeChunks)
        if (!c.isCompleted && c.remainingBytes >= effectiveMinSplit) c,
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
    } else {
      slow.sort((a, b) => b.remainingBytes.compareTo(a.remainingBytes));
    }

    final idleWorkers = math.max(0, effectiveThreads - activeWorkers);
    final availableSlots = idleWorkers + stalled.length;
    if (availableSlots <= 0) {
      return const WorkStealResult(newChunks: [], stolenBytes: 0);
    }

    final slotsForSlow = math.max(0, availableSlots - stalled.length);
    final slowToSplit = slotsForSlow <= 0
        ? const <DownloadChunk>[]
        : slow.take(slotsForSlow).toList();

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

    for (final chunk in slowToSplit) {
      final oldNext = chunk.nextByte;
      final oldEnd = chunk.endByte;
      final rem = oldEnd - oldNext + 1;
      final maxTotalParts = rem ~/ sliceFloor;
      if (maxTotalParts < 2) continue;
      final perChunkSlots = math.max(1, slotsForSlow ~/ slowToSplit.length);
      final shares = math.min(maxTotalParts, 1 + perChunkSlots);
      if (shares < 2) continue;
      final keepShare = (rem ~/ shares).clamp(sliceFloor, rem - sliceFloor);
      final newEnd = oldNext + keepShare - 1;
      chunk.endByte = newEnd;
      if (newEnd + 1 <= oldEnd) ranges.add((newEnd + 1, oldEnd));
    }

    final stolenBytes = ranges.fold<int>(0, (s, r) => s + (r.$2 - r.$1 + 1));
    final maxSlicesByBytes = stolenBytes ~/ sliceFloor;
    final targetSlices = math.min(availableSlots, maxSlicesByBytes);
    if (stolenBytes <= 0 ||
        targetSlices <= 0 ||
        (stolenBytes ~/ targetSlices) < sliceFloor) {
      return const WorkStealResult(newChunks: [], stolenBytes: 0);
    }

    final nextIndexStart =
        chunks.fold<int>(-1, (m, c) => math.max(m, c.chunkIndex)) + 1;
    final newChunks = DownloadChunkCheckpoint.partitionByteRanges(
      ranges: ranges,
      targetSlices: targetSlices,
      startChunkIndex: nextIndexStart,
      fallbackUrls: fallbackUrls,
    );
    chunks.addAll(newChunks);
    DownloadChunkCheckpoint.compactInPlace(chunks, activeChunks: activeChunks);
    return WorkStealResult(newChunks: newChunks, stolenBytes: stolenBytes);
  }
}
