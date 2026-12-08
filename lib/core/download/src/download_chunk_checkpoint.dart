import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../../logger/zako_logger.dart';

/// Byte-range slice assigned to one worker during multi-node download.
class DownloadChunk {
  DownloadChunk({
    required this.chunkIndex,
    required this.startByte,
    required this.endByte,
    this.downloadedBytes = 0,
    this.assignedCdnUrl = '',
    this.windowBytes = 0,
    this.lastWindowMs = 0,
    this.currentSpeedBps = 0,
    this.workerCancelToken,
  });

  final int chunkIndex;
  final int startByte;
  int endByte;
  int downloadedBytes;
  String assignedCdnUrl;
  int windowBytes;
  int lastWindowMs;
  double currentSpeedBps;
  CancelToken? workerCancelToken;

  int get totalBytes => (endByte - startByte + 1).clamp(0, 1 << 62);
  int get remainingBytes => (totalBytes - downloadedBytes).clamp(0, 1 << 62);
  bool get isCompleted => downloadedBytes >= totalBytes;
  int get nextByte => startByte + downloadedBytes;
}

typedef DownloaderProgressCallback =
    void Function(int downloadedBytes, int totalBytes, int speedBps, int activeNodes);
typedef DownloaderCompleteCallback = void Function(File file);
typedef DownloaderErrorCallback = void Function(Object error);
typedef DownloaderDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Server capability probe result for Range-supported multi-node downloads.
class DownloadProbeResult {
  const DownloadProbeResult({
    required this.totalLength,
    required this.supportsRange,
  });

  final int totalLength;
  final bool supportsRange;
}

/// Range probing and `.meta` breakpoint checkpoint helpers for [MultiNodeDownloader].
class DownloadChunkCheckpoint {
  const DownloadChunkCheckpoint._();

  static final Map<String, Future<void>> _metaWriteChains = {};
  static int _tmpCounter = 0;

  /// Probes [url] via HEAD and a `bytes=0-0` fallback GET to determine length and Range support.
  static Future<DownloadProbeResult> probeServer(
    Dio dio,
    String url,
    CancelToken cancelToken, {
    Map<String, String> headers = const {},
  }) async {
    var totalLength = -1;
    var supportsRange = false;

    try {
      final headResp = await dio.head<void>(
        url,
        cancelToken: cancelToken,
        options: headers.isEmpty ? null : Options(headers: headers),
      );
      final respHeaders = headResp.headers;
      totalLength =
          int.tryParse(respHeaders.value('content-length') ?? '') ?? -1;
      final acceptRanges =
          (respHeaders.value('accept-ranges') ?? '').toLowerCase();
      supportsRange = acceptRanges.contains('bytes');
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
    }

    if (!supportsRange || totalLength <= 0) {
      try {
        final rangeResp = await dio.get<ResponseBody>(
          url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: {...headers, 'Range': 'bytes=0-0'},
          ),
        );
        await rangeResp.data?.stream.drain<void>().catchError((_) {});
        if (rangeResp.statusCode == 206) {
          supportsRange = true;
          final contentRange = rangeResp.headers.value('content-range') ?? '';
          final slashIdx = contentRange.lastIndexOf('/');
          if (slashIdx != -1) {
            final parsed = int.tryParse(
              contentRange.substring(slashIdx + 1).trim(),
            );
            if (parsed != null && parsed > 0) {
              totalLength = parsed;
            }
          }
        } else if (totalLength <= 0) {
          totalLength =
              int.tryParse(rangeResp.headers.value('content-length') ?? '') ??
              -1;
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
      }
    }

    return DownloadProbeResult(
      totalLength: totalLength,
      supportsRange: supportsRange,
    );
  }

  /// Restores existing chunk checkpoints from [metaFile] or initializes new slices.
  static Future<List<DownloadChunk>> loadOrCreateChunks({
    required File metaFile,
    required File partFile,
    required int totalLength,
    required int threadCount,
    required List<String> cdnUrls,
    void Function(String message)? onInfoLog,
  }) async {
    if (await partFile.exists() && await metaFile.exists()) {
      final resumed = await readMeta(metaFile, totalLength);
      if (resumed != null && resumed.isNotEmpty) {
        onInfoLog?.call('Resuming ${resumed.length} chunks from ${metaFile.path}');
        return resumed;
      }
    }

    final count = math.min(math.max(1, threadCount), totalLength);
    final chunkSize = totalLength ~/ count;
    final chunks = <DownloadChunk>[];
    for (var i = 0; i < count; i++) {
      final start = i * chunkSize;
      final end = (i == count - 1) ? totalLength - 1 : ((i + 1) * chunkSize) - 1;
      chunks.add(
        DownloadChunk(
          chunkIndex: i,
          startByte: start,
          endByte: end,
          assignedCdnUrl: cdnUrls[i % cdnUrls.length],
        ),
      );
    }
    await saveMeta(metaFile, totalLength, chunks);
    return chunks;
  }

  /// Parses `.meta` checkpoint lines and verifies total byte length matches [expectedTotal].
  static Future<List<DownloadChunk>?> readMeta(
    File metaFile,
    int expectedTotal,
  ) async {
    try {
      final lines = await metaFile.readAsLines();
      if (lines.isEmpty) return null;
      final header = lines.first.split(':');
      if (header.length < 3 || header[0] != 'TOTAL') return null;
      final total = int.tryParse(header[1]);
      if (total != expectedTotal) return null;

      final chunks = <DownloadChunk>[];
      for (var i = 1; i < lines.length; i++) {
        final line = lines[i].trim();
        if (line.isEmpty) continue;
        final parts = line.split(':');
        if (parts.length < 4) continue;
        final idx = int.tryParse(parts[0]);
        final start = int.tryParse(parts[1]);
        final end = int.tryParse(parts[2]);
        final downloaded = int.tryParse(parts[3]) ?? 0;
        if (idx == null || start == null || end == null) continue;
        final url = parts.length >= 5 ? parts.sublist(4).join(':') : '';
        chunks.add(
          DownloadChunk(
            chunkIndex: idx,
            startByte: start,
            endByte: end,
            downloadedBytes: downloaded,
            assignedCdnUrl: url,
          ),
        );
      }
      return chunks.isEmpty ? null : chunks;
    } catch (_) {
      return null;
    }
  }

  /// Atomically writes chunk progress checkpoints to [metaFile] via a `.tmp` staging file.
  static Future<void> saveMeta(
    File metaFile,
    int totalLength,
    List<DownloadChunk> chunks,
  ) {
    final key = metaFile.absolute.path;
    final prev = _metaWriteChains[key] ?? Future<void>.value();
    final next = prev.catchError((_) {}).then((_) async {
      final buf = StringBuffer()..writeln('TOTAL:$totalLength:${chunks.length}');
      for (final c in chunks) {
        buf.writeln(
          '${c.chunkIndex}:${c.startByte}:${c.endByte}:${c.downloadedBytes}:${c.assignedCdnUrl}',
        );
      }
      final payload = buf.toString();
      final tmpFile = File('${metaFile.path}.${++_tmpCounter}.tmp');
      await tmpFile.writeAsString(payload, flush: true);
      try {
        if (await metaFile.exists()) {
          await metaFile.delete();
        }
        await tmpFile.rename(metaFile.path);
      } on FileSystemException {
        await metaFile.writeAsString(payload, flush: true);
        if (await tmpFile.exists()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
      }
    });
    _metaWriteChains[key] = next;
    return next.whenComplete(() {
      if (identical(_metaWriteChains[key], next)) {
        _metaWriteChains.remove(key);
      }
    });
  }

  /// Preserves completed chunks (and completed prefixes of partial chunks),
  /// coalesces adjacent incomplete intervals, and re-slices them into up to
  /// [nextThreads] chunks after a server concurrency rejection.
  static List<DownloadChunk> coalesceAndResliceIncomplete({
    required List<DownloadChunk> chunks,
    required int nextThreads,
    required List<String> fallbackUrls,
  }) {
    final completed = <DownloadChunk>[];
    final rawIntervals = <(int, int)>[];

    for (final chunk in chunks) {
      if (chunk.isCompleted) {
        completed.add(chunk);
        continue;
      }
      if (chunk.downloadedBytes > 0) {
        completed.add(
          DownloadChunk(
            chunkIndex: chunk.chunkIndex,
            startByte: chunk.startByte,
            endByte: chunk.nextByte - 1,
            downloadedBytes: chunk.downloadedBytes,
            assignedCdnUrl: chunk.assignedCdnUrl,
            currentSpeedBps: chunk.currentSpeedBps,
          ),
        );
      }
      if (chunk.nextByte <= chunk.endByte) {
        rawIntervals.add((chunk.nextByte, chunk.endByte));
      }
    }

    if (rawIntervals.isEmpty) {
      chunks
        ..clear()
        ..addAll(completed);
      return const [];
    }

    rawIntervals.sort((a, b) => a.$1.compareTo(b.$1));
    final merged = <(int, int)>[];
    for (final interval in rawIntervals) {
      if (merged.isEmpty || merged.last.$2 + 1 < interval.$1) {
        merged.add(interval);
      } else {
        final prev = merged.last;
        merged[merged.length - 1] = (prev.$1, math.max(prev.$2, interval.$2));
      }
    }

    final totalRemaining = merged.fold<int>(0, (s, r) => s + (r.$2 - r.$1 + 1));
    final nextIndexStart =
        completed.fold<int>(-1, (m, c) => math.max(m, c.chunkIndex)) + 1;
    final newIncomplete = partitionByteRanges(
      ranges: merged,
      targetSlices: math.min(math.max(1, nextThreads), totalRemaining),
      startChunkIndex: nextIndexStart,
      fallbackUrls: fallbackUrls,
    );

    chunks
      ..clear()
      ..addAll(completed)
      ..addAll(newIncomplete);
    return newIncomplete;
  }

  /// Partitions [ranges] evenly into up to [targetSlices] [DownloadChunk] items.
  static List<DownloadChunk> partitionByteRanges({
    required List<(int, int)> ranges,
    required int targetSlices,
    required int startChunkIndex,
    required List<String> fallbackUrls,
  }) {
    if (ranges.isEmpty || targetSlices <= 0) return const [];
    final counts = List<int>.filled(ranges.length, 1);
    final lengths = [for (final r in ranges) r.$2 - r.$1 + 1];

    if (ranges.length < targetSlices) {
      var remainingToAssign = targetSlices - ranges.length;
      while (remainingToAssign > 0) {
        var bestIdx = -1;
        var bestRatio = -1.0;
        for (var i = 0; i < ranges.length; i++) {
          if (counts[i] >= lengths[i]) continue;
          final ratio = lengths[i] / counts[i];
          if (ratio > bestRatio) {
            bestRatio = ratio;
            bestIdx = i;
          }
        }
        if (bestIdx == -1) break;
        counts[bestIdx]++;
        remainingToAssign--;
      }
    }

    final result = <DownloadChunk>[];
    var chunkIdx = startChunkIndex;
    for (var i = 0; i < ranges.length; i++) {
      final rLen = lengths[i];
      final slices = counts[i];
      final baseSize = rLen ~/ slices;
      final extra = rLen % slices;
      var cursor = ranges[i].$1;
      for (var s = 0; s < slices; s++) {
        final len = baseSize + (s < extra ? 1 : 0);
        if (len <= 0) continue;
        result.add(
          DownloadChunk(
            chunkIndex: chunkIdx,
            startByte: cursor,
            endByte: cursor + len - 1,
            assignedCdnUrl: fallbackUrls[chunkIdx % fallbackUrls.length],
          ),
        );
        cursor += len;
        chunkIdx++;
      }
    }
    return result;
  }
}
