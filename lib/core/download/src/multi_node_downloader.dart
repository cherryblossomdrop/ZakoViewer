import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'download_artifact_cleanup.dart';
import 'download_chunk_checkpoint.dart';
import 'download_content_validator.dart';
import 'download_migration_helper.dart';
import 'download_security_guard.dart';
import 'download_speed_meter.dart';
import 'download_wave_coordinator.dart';
import 'download_work_stealer.dart';
import 'hls_stream_downloader.dart';

class _ActiveDownloadControl {
  _ActiveDownloadControl(this.cancelToken);

  final CancelToken cancelToken;
  final Set<CancelToken> workerTokens = {};
  bool isPaused = false;

  void cancelAllTokens(String reason) {
    if (!cancelToken.isCancelled) {
      cancelToken.cancel(reason);
    }
    for (final token in List<CancelToken>.of(workerTokens)) {
      if (!token.isCancelled) {
        token.cancel(reason);
      }
    }
  }
}

/// Multi-node HTTP Range downloader with up to 32-thread concurrency, dynamic
/// work-stealing, adaptive thread step-down, and `.meta` breakpoint resumption.
class MultiNodeDownloader {
  MultiNodeDownloader({
    required Dio downloadDio,
    this.onLog,
    this.streamIdleTimeout = const Duration(seconds: 25),
    this.retryBaseDelay = const Duration(seconds: 1),
    this.maxRetryDelay = const Duration(seconds: 8),
    this.maxChunkRetries = 4,
    this.reallocCooldown = DownloadWorkStealer.defaultReallocCooldown,
    this.jitterQuietWindow = DownloadWorkStealer.defaultJitterQuietWindow,
    Duration hostConcurrencyTtl = const Duration(minutes: 20),
    DateTime Function()? clock,
    this.random,
    this.minValidBytes = kDefaultMinValidMediaBytes,
    @visibleForTesting bool allowLoopbackForTest = false,
    @visibleForTesting JsDnsLookup? dnsLookup,
    @visibleForTesting JsSocketConnector? socketConnector,
  }) : _dio = downloadDio,
       _securityGuard = DownloadSecurityGuard(
         allowLoopbackForTest: allowLoopbackForTest,
         dnsLookup: dnsLookup,
         socketConnector: socketConnector,
       ),
       _hostConcurrencyCache = HostConcurrencyCache(ttl: hostConcurrencyTtl, clock: clock);

  static const String _tag = 'MultiNodeDownloader';
  static const int ioChunkSize = 64 * 1024;

  final Dio _dio;
  final DownloadSecurityGuard _securityGuard;
  final DownloaderDiagnosticLogger? onLog;
  final Duration streamIdleTimeout;
  final Duration retryBaseDelay;
  final Duration maxRetryDelay;
  final int maxChunkRetries;
  final Duration reallocCooldown;
  final Duration jitterQuietWindow;
  final HostConcurrencyCache _hostConcurrencyCache;
  final math.Random? random;
  final int minValidBytes;
  final Map<String, _ActiveDownloadControl> _active = {};

  /// Returns the cached non-expired safe concurrency cap for [url], if any.
  int? cachedSafeThreadsForUrl(String url) => _hostConcurrencyCache.lookup(url);

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  /// Pauses an active download, retaining `.part` and `.meta` for resumption.
  void pauseDownload(String videoId) {
    final control = _active[videoId];
    if (control == null) return;
    control.isPaused = true;
    control.cancelAllTokens('Paused by user');
  }

  /// Cancels all active downloads on teardown.
  void cancelAll() {
    for (final control in _active.values) {
      control.isPaused = true;
      control.cancelAllTokens('Downloader disposed');
    }
    _active.clear();
  }

  /// Starts or resumes a multi-node concurrent Range download into [outputFile].
  Future<void> startDownload({
    required String videoId,
    required String title,
    required List<String> cdnUrls,
    required File outputFile,
    int threadCount = 16,
    String sourceId = '',
    Map<String, String> headers = const {},
    int minSplitBytes = DownloadWorkStealer.defaultMinSplitBytes,
    String targetQuality = '',
    int? durationSeconds,
    int initialEstimatedBytes = 0,
    void Function(int optimalThreads)? onOptimalThreadsDetected,
    required DownloaderProgressCallback onProgress,
    required DownloaderCompleteCallback onComplete,
    required DownloaderErrorCallback onError,
  }) async {
    final List<String> validUrls;
    final Map<String, String> safeHeaders;
    final File safeOutput;
    try {
      final prepared = _securityGuard.prepareDownload(
        cdnUrls: cdnUrls, headers: headers, outputFile: outputFile, videoId: videoId,
      );
      validUrls = prepared.urls;
      safeHeaders = prepared.headers;
      safeOutput = resolveSafeDownloadFile(prepared.safeOutput, videoId: videoId);
    } catch (e) {
      _log(ZakoLogLevel.warn, 'Security blocked download ($videoId): $e');
      onError(e);
      return;
    }

    pauseDownload(videoId);
    final control = _ActiveDownloadControl(CancelToken());
    _active[videoId] = control;
    final partFile = File('${safeOutput.path}.part');
    final metaFile = File('${safeOutput.path}.meta');
    RandomAccessFile? raf;
    final guarded = _securityGuard.createGuardedDio(_dio);
    final activeDio = guarded.dio;

    try {
      await safeOutput.parent.create(recursive: true);
      final probe = await DownloadChunkCheckpoint.probeServer(
        activeDio, validUrls.first, control.cancelToken,
        headers: safeHeaders, securityGuard: _securityGuard,
      );
      if (control.isPaused) return;
      final isHls = isHlsPlaylistUrl(validUrls.first) || isHlsContentType(probe.contentType);
      _log(ZakoLogLevel.info, 'Probe ${formatLogFields({'videoId': videoId, 'sourceId': sourceId, 'stream': isHls ? 'hls' : 'direct', 'status': probe.statusCode, 'contentType': probe.contentType, 'contentLength': probe.totalLength, 'range': probe.supportsRange, 'hasHeaders': safeHeaders.isNotEmpty})}');

      if (isHls) {
        final hlsBytes = await HlsStreamDownloader(
          dio: activeDio, onLog: onLog, streamIdleTimeout: streamIdleTimeout,
          minValidBytes: minValidBytes, securityGuard: _securityGuard,
        ).download(
          videoId: videoId, playlistUrl: validUrls.first, outputFile: safeOutput, partFile: partFile,
          headers: safeHeaders, threadCount: threadCount, cancelToken: control.cancelToken,
          isCancelled: () => control.isPaused || control.cancelToken.isCancelled, onProgress: onProgress,
          targetQuality: targetQuality, durationSeconds: durationSeconds,
          initialEstimatedBytes: initialEstimatedBytes,
        );
        // A positive result means the merged file was validated and renamed
        // into place; report it even if a pause landed during the merge.
        if (hlsBytes > 0 && safeOutput.existsSync() && safeOutput.lengthSync() > 0) {
          onOptimalThreadsDetected?.call(threadCount.clamp(1, HlsStreamDownloader.defaultMaxWorkers));
          cleanupCompletedDownloadArtifacts(safeOutput, videoId: videoId, onWarn: (m) => _log(ZakoLogLevel.warn, m));
          onComplete(safeOutput);
        }
        return;
      }

      validateDirectResponse(statusCode: probe.statusCode, contentType: probe.contentType, url: validUrls.first);

      if (!probe.supportsRange || probe.totalLength <= 0) {
        final singleBytes = await _downloadSingleStream(
          dio: activeDio, videoId: videoId, url: validUrls.first, outputFile: safeOutput,
          partFile: partFile, expectedTotal: probe.totalLength, headers: safeHeaders,
          threadCount: threadCount, control: control, onProgress: onProgress,
          targetQuality: targetQuality, durationSeconds: durationSeconds,
          initialEstimatedBytes: initialEstimatedBytes,
        );
        if (singleBytes > 0 && safeOutput.existsSync() && safeOutput.lengthSync() > 0) {
          onOptimalThreadsDetected?.call(1);
          cleanupCompletedDownloadArtifacts(safeOutput, videoId: videoId, onWarn: (m) => _log(ZakoLogLevel.warn, m));
          onComplete(safeOutput);
        }
        return;
      }

      final requestedThreads = threadCount.clamp(1, 32);
      final initialThreads = _hostConcurrencyCache.resolveInitialThreads(validUrls, requestedThreads);
      if (initialThreads < requestedThreads) {
        final hostLabel = HostConcurrencyCache.hostKeyForUrl(validUrls.first) ?? 'host';
        _log(ZakoLogLevel.info, 'Applying cached safe concurrency $initialThreads threads (requested $requestedThreads) for $hostLabel');
      }
      final totalLength = probe.totalLength;
      final chunks = await DownloadChunkCheckpoint.loadOrCreateChunks(
        metaFile: metaFile, partFile: partFile, totalLength: totalLength,
        threadCount: initialThreads, cdnUrls: validUrls,
        onInfoLog: (msg) => _log(ZakoLogLevel.info, msg),
      );

      if (!await partFile.exists()) await partFile.create(recursive: true);
      final activeRaf = await partFile.open(mode: FileMode.append);
      raf = activeRaf;
      if (await activeRaf.length() != totalLength) await activeRaf.truncate(totalLength);

      var writeLock = Future<void>.value();
      Future<(int, bool)> flushChunkSlice(DownloadChunk chunk, Uint8List bytes) {
        final next = writeLock.then((_) async {
          final remaining = chunk.totalBytes - chunk.downloadedBytes;
          if (remaining <= 0) return (0, true);
          final slice = bytes.length > remaining ? Uint8List.sublistView(bytes, 0, remaining) : bytes;
          await activeRaf.setPosition(chunk.startByte + chunk.downloadedBytes);
          await activeRaf.writeFrom(slice);
          chunk.downloadedBytes += slice.length;
          return (slice.length, chunk.isCompleted);
        });
        writeLock = next.then((_) {}, onError: (_) {});
        return next;
      }

      final speedWatch = Stopwatch()..start();
      final speedMeter = DownloadSpeedMeter();
      var lastPersistMs = 0;
      var lastReportMs = 0;
      var emittedLiveBytes = false;
      late final DownloadWaveCoordinator coordinator;

      int currentDownloaded() => chunks.fold<int>(0, (sum, c) => sum + c.downloadedBytes);

      void emitProgress({bool force = false}) {
        final nowMs = speedWatch.elapsedMilliseconds;
        final downloaded = currentDownloaded().clamp(0, totalLength);
        final firstLive = !emittedLiveBytes && downloaded > 0;
        if (!force && !firstLive && nowMs - lastReportMs < 200) return;
        if (firstLive) emittedLiveBytes = true;
        lastReportMs = nowMs;
        onProgress(downloaded, totalLength, speedMeter.currentSpeedBps(nowMs), math.max(1, coordinator.activeWorkers));
      }

      coordinator = DownloadWaveCoordinator(
        chunks: chunks,
        metaFile: metaFile,
        totalLength: totalLength,
        initialThreads: initialThreads,
        minSplitBytes: minSplitBytes,
        fallbackUrls: validUrls,
        speedWatch: speedWatch,
        waitForWriteLock: () => writeLock,
        isCancelled: () => control.isPaused || control.cancelToken.isCancelled,
        maxChunkRetries: maxChunkRetries,
        retryBaseDelay: retryBaseDelay,
        maxRetryDelay: maxRetryDelay,
        reallocCooldown: reallocCooldown,
        jitterQuietWindow: jitterQuietWindow,
        random: random,
        onConcurrencyStepDown: _hostConcurrencyCache.recordStepDown,
        onLog: _log,
        launchChunk: (chunk) => _downloadChunk(
          dio: activeDio,
          chunk: chunk,
          fallbackUrls: validUrls,
          headers: safeHeaders,
          control: control,
          flushChunkSlice: flushChunkSlice,
          onBytesFlushed: (count) async {
            final nowMs = speedWatch.elapsedMilliseconds;
            speedMeter.recordBytes(count, nowMs);
            final speed =
                DownloadWorkStealer.recordChunkBytes(chunk, count, nowMs);
            coordinator.noteSpeed(speed);
            if (nowMs - lastPersistMs >= 400) {
              lastPersistMs = nowMs;
              await DownloadChunkCheckpoint.saveMeta(
                metaFile,
                totalLength,
                chunks,
              );
            }
            emitProgress();
          },
        ),
      );

      emitProgress(force: true);
      final int finalThreads;
      try {
        finalThreads = await coordinator.run();
      } finally {
        await writeLock;
        chunks.removeWhere((c) => c.totalBytes <= 0);
        try {
          await DownloadChunkCheckpoint.saveMeta(metaFile, totalLength, chunks);
        } catch (_) {}
      }

      final downloadedTotal = currentDownloaded();
      // All bytes on disk: finalize below even if a pause landed meanwhile.
      if ((control.isPaused || control.cancelToken.isCancelled) &&
          downloadedTotal < totalLength) {
        return;
      }
      if (downloadedTotal < totalLength) {
        throw StateError(
          'Incomplete download for $title ($sourceId): '
          '$downloadedTotal / $totalLength',
        );
      }

      await raf.flush();
      await raf.close();
      raf = null;
      await validateDownloadedMediaFile(partFile, minBytes: minValidBytes);
      emitProgress(force: true);
      if (await safeOutput.exists()) await safeOutput.delete();
      await partFile.rename(safeOutput.path);
      if (await metaFile.exists()) await metaFile.delete();
      cleanupCompletedDownloadArtifacts(safeOutput, videoId: videoId, onWarn: (m) => _log(ZakoLogLevel.warn, m));
      onOptimalThreadsDetected?.call(finalThreads);
      _log(ZakoLogLevel.info, 'Completed download: ${safeOutput.path} ($downloadedTotal bytes)');
      onComplete(safeOutput);
    } on InvalidDownloadContentException catch (e) {
      try { await raf?.close(); } catch (_) {}
      raf = null;
      await cleanupDirtyDownloadFiles([partFile, metaFile]);
      _log(ZakoLogLevel.error, 'Validation failed ($videoId): $e');
      onError(e);
    } on DioException catch (e) {
      try { await raf?.close(); } catch (_) {}
      raf = null;
      if (control.isPaused || CancelToken.isCancel(e)) {
        _log(ZakoLogLevel.info, 'Paused download: $videoId');
        return;
      }
      _log(ZakoLogLevel.error, 'Download failed ($videoId): ${DownloadWorkStealer.describeChunkError(e)}');
      onError(e);
    } catch (e) {
      try { await raf?.close(); } catch (_) {}
      raf = null;
      if (control.isPaused) return;
      _log(ZakoLogLevel.error, 'Download error ($videoId): $e');
      onError(e);
    } finally {
      try { await raf?.close(); } catch (_) {}
      if (guarded.ownsDio) activeDio.close(force: true);
      if (identical(_active[videoId], control)) _active.remove(videoId);
    }
  }

  Future<void> _downloadChunk({
    required Dio dio,
    required DownloadChunk chunk,
    required List<String> fallbackUrls,
    required Map<String, String> headers,
    required _ActiveDownloadControl control,
    required Future<(int, bool)> Function(DownloadChunk chunk, Uint8List bytes)
        flushChunkSlice,
    required Future<void> Function(int count) onBytesFlushed,
  }) async {
    var url = fallbackUrls[chunk.chunkIndex % fallbackUrls.length];
    if (isHttpUrl(chunk.assignedCdnUrl)) {
      try {
        url = _securityGuard.validateUrl(chunk.assignedCdnUrl).toString();
      } catch (_) {}
    }
    final rangeStart = chunk.nextByte;
    if (rangeStart > chunk.endByte) return;

    final workerToken = CancelToken();
    chunk.workerCancelToken = workerToken;
    control.workerTokens.add(workerToken);

    try {
      if (control.isPaused || control.cancelToken.isCancelled) return;
      final requestHeaders = {
        ...headers,
        'Range': 'bytes=$rangeStart-${chunk.endByte}',
      };
      if (chunk.consecutiveRetries > 0) {
        requestHeaders.putIfAbsent('Connection', () => 'close');
      }
      final res = await _securityGuard.sendGuarded<ResponseBody>(
        dio: dio,
        method: 'GET',
        url: url,
        responseType: ResponseType.stream,
        headers: requestHeaders,
        cancelToken: workerToken,
      );
      final resp = res.response;
      final statusCode = resp.statusCode ?? 0;
      if (statusCode != 206 && statusCode != 200) {
        throw DioException(
          requestOptions: resp.requestOptions,
          response: Response(
            requestOptions: resp.requestOptions,
            statusCode: statusCode,
            headers: resp.headers,
          ),
          type: DioExceptionType.badResponse,
          message: 'Unexpected chunk HTTP $statusCode',
        );
      }

      final body = resp.data;
      if (body == null) return;

      final buffer = BytesBuilder(copy: false);
      final flushWatch = Stopwatch()..start();
      var lastFlushMs = 0;

      Future<bool> flushPendingBuffer() async {
        if (buffer.isEmpty) return chunk.isCompleted;
        final bytes = buffer.takeBytes();
        final (written, completed) = await flushChunkSlice(chunk, bytes);
        if (written > 0) {
          await onBytesFlushed(written);
        }
        return completed;
      }

      try {
        await for (final packet in body.stream.timeout(streamIdleTimeout)) {
          if (control.isPaused ||
              control.cancelToken.isCancelled ||
              workerToken.isCancelled) {
            break;
          }
          buffer.add(packet);
          final nowMs = flushWatch.elapsedMilliseconds;
          if (buffer.length >= ioChunkSize ||
              (buffer.isNotEmpty && nowMs - lastFlushMs >= 200)) {
            lastFlushMs = nowMs;
            final completed = await flushPendingBuffer();
            if (completed) {
              if (!workerToken.isCancelled) {
                workerToken.cancel('Chunk range completed');
              }
              break;
            }
          }
        }
      } on TimeoutException {
        if (!control.isPaused && !control.cancelToken.isCancelled) {
          await flushPendingBuffer();
        }
        if (!workerToken.isCancelled) {
          workerToken.cancel('Chunk stream idle timeout');
        }
        throw DioException.receiveTimeout(
          timeout: streamIdleTimeout,
          requestOptions: resp.requestOptions,
        );
      } catch (e) {
        if (!control.isPaused && !control.cancelToken.isCancelled) {
          await flushPendingBuffer();
        }
        if (e is DioException &&
            CancelToken.isCancel(e) &&
            workerToken.isCancelled &&
            !control.isPaused &&
            !control.cancelToken.isCancelled) {
          return;
        }
        rethrow;
      }

      if (!control.isPaused &&
          !control.cancelToken.isCancelled &&
          !workerToken.isCancelled) {
        await flushPendingBuffer();
        if (!chunk.isCompleted) {
          throw HttpException(
            'Stream closed prematurely (${chunk.remainingBytes} bytes left)',
          );
        }
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) &&
          workerToken.isCancelled &&
          !control.isPaused &&
          !control.cancelToken.isCancelled) {
        return;
      }
      rethrow;
    } finally {
      control.workerTokens.remove(workerToken);
      if (identical(chunk.workerCancelToken, workerToken)) {
        chunk.workerCancelToken = null;
      }
    }
  }

  /// Returns validated output bytes, or 0 when paused before finalizing.
  Future<int> _downloadSingleStream({
    required Dio dio,
    required String videoId, required String url, required File outputFile,
    required File partFile, required int expectedTotal, required Map<String, String> headers,
    required int threadCount, required _ActiveDownloadControl control,
    required DownloaderProgressCallback onProgress,
    String targetQuality = '', int? durationSeconds, int initialEstimatedBytes = 0,
  }) async {
    final res = await _securityGuard.sendGuarded<ResponseBody>(
      dio: dio, method: 'GET', url: url, responseType: ResponseType.stream,
      headers: headers, cancelToken: control.cancelToken,
    );
    final resp = res.response;
    final contentType = resp.headers.value('content-type') ?? '';
    if (isHlsContentType(contentType)) {
      await resp.data?.stream.drain<void>().catchError((_) {});
      return HlsStreamDownloader(
        dio: dio, onLog: onLog, streamIdleTimeout: streamIdleTimeout,
        minValidBytes: minValidBytes, securityGuard: _securityGuard,
      ).download(
        videoId: videoId, playlistUrl: res.finalUrl.toString(), outputFile: outputFile, partFile: partFile,
        headers: headers, threadCount: threadCount, cancelToken: control.cancelToken,
        isCancelled: () => control.isPaused || control.cancelToken.isCancelled, onProgress: onProgress,
        targetQuality: targetQuality, durationSeconds: durationSeconds,
        initialEstimatedBytes: initialEstimatedBytes,
      );
    }
    validateDirectResponse(statusCode: resp.statusCode, contentType: contentType, url: url);
    final body = resp.data;
    if (body == null) throw StateError('Empty stream response');

    final sink = partFile.openWrite();
    var downloaded = 0;
    final total = expectedTotal > 0
        ? expectedTotal
        : (int.tryParse(resp.headers.value('content-length') ?? '') ?? 0);
    final watch = Stopwatch()..start();
    final speedMeter = DownloadSpeedMeter();
    var lastReportMs = -250;
    try {
      try {
        await for (final packet in body.stream.timeout(streamIdleTimeout)) {
          if (control.isPaused || control.cancelToken.isCancelled) break;
          sink.add(packet);
          downloaded += packet.length;
          final nowMs = watch.elapsedMilliseconds;
          speedMeter.recordBytes(packet.length, nowMs);
          if (nowMs - lastReportMs >= 250) {
            lastReportMs = nowMs;
            onProgress(downloaded, total, speedMeter.currentSpeedBps(nowMs), 1);
          }
        }
      } on TimeoutException {
        throw DioException.receiveTimeout(timeout: streamIdleTimeout, requestOptions: resp.requestOptions);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    final receivedAll = total > 0 && downloaded >= total;
    if ((control.isPaused || control.cancelToken.isCancelled) && !receivedAll) return 0;
    onProgress(downloaded, total, speedMeter.currentSpeedBps(watch.elapsedMilliseconds), 1);
    final verified = await validateDownloadedMediaFile(partFile, minBytes: minValidBytes);
    if (await outputFile.exists()) await outputFile.delete();
    await partFile.rename(outputFile.path);
    _log(ZakoLogLevel.info, 'Completed single-stream download ($videoId): $verified bytes');
    return verified;
  }
}

/// Provides the shared [MultiNodeDownloader] wired to `downloadDio`.
final multiNodeDownloaderProvider = Provider<MultiNodeDownloader>((ref) {
  final clients = ref.watch(networkClientsProvider);
  final logs = ref.read(logsProvider.notifier);
  final downloader = MultiNodeDownloader(
    downloadDio: clients.downloadDio,
    onLog: (level, tag, message) {
      switch (level) {
        case ZakoLogLevel.debug:
          logs.debug(tag, message);
        case ZakoLogLevel.info:
          logs.info(tag, message);
        case ZakoLogLevel.warn:
          logs.warn(tag, message);
        case ZakoLogLevel.error:
        case ZakoLogLevel.fatal:
          logs.error(tag, message);
      }
    },
  );
  ref.onDispose(downloader.cancelAll);
  return downloader;
});
