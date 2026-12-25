import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'download_chunk_checkpoint.dart';
import 'download_content_validator.dart';
import 'download_path_resolver.dart';
import 'download_security_guard.dart';
import 'download_speed_meter.dart';
import 'hls_fetch_client.dart';
import 'hls_playlist_parser.dart';

/// Downloads HLS (`.m3u8`) streams by resolving Master/Media playlists, fetching
/// segments concurrently with resume support, decrypting AES-128 in a background
/// [Isolate], merging into [outputFile], and verifying media bytes.
class HlsStreamDownloader {
  HlsStreamDownloader({
    required this.dio,
    this.onLog,
    this.streamIdleTimeout = const Duration(seconds: 25),
    this.minValidBytes = kDefaultMinValidMediaBytes,
    this.maxWorkers = defaultMaxWorkers,
    this.progressReportInterval = const Duration(milliseconds: 500),
    this.retryBaseDelay = const Duration(milliseconds: 500),
    this.securityGuard = const DownloadSecurityGuard(),
  });

  static const String _tag = 'HlsStreamDownloader';
  static const int defaultMaxWorkers = 4;

  final Dio dio;
  final DownloaderDiagnosticLogger? onLog;
  final Duration streamIdleTimeout;
  final int minValidBytes;
  final int maxWorkers;
  final Duration progressReportInterval;
  final Duration retryBaseDelay;
  final DownloadSecurityGuard securityGuard;

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  late final HlsFetchClient _fetchClient = HlsFetchClient(
    dio: dio,
    securityGuard: securityGuard,
    streamIdleTimeout: streamIdleTimeout,
    retryBaseDelay: retryBaseDelay,
    onLog: onLog,
  );

  /// Downloads [playlistUrl] into [outputFile] using [partFile] and a temp segment dir.
  Future<int> download({
    required String videoId,
    required String playlistUrl,
    required File outputFile,
    required File partFile,
    required Map<String, String> headers,
    required int threadCount,
    required CancelToken cancelToken,
    required bool Function() isCancelled,
    required DownloaderProgressCallback onProgress,
    int initialEstimatedBytes = 0,
    String targetQuality = '',
    int? durationSeconds,
  }) async {
    final safeOutput = resolveSafeDownloadFile(outputFile, videoId: videoId);
    final tmpDir = resolveHlsTempDirectory(safeOutput, videoId: videoId);
    var reachedMergeStage = false;
    final sessionToken = CancelToken();
    unawaited(
      cancelToken.whenCancel.then((e) {
        if (!sessionToken.isCancelled) {
          sessionToken.cancel(e.error ?? 'Parent download cancelled');
        }
      }),
    );
    bool isEffectivelyCancelled() =>
        isCancelled() || cancelToken.isCancelled || sessionToken.isCancelled;
    try {
      final resolvedMedia = await _fetchClient.resolveMediaPlaylist(
        playlistUrl: playlistUrl,
        headers: headers,
        cancelToken: sessionToken,
        targetQuality: targetQuality,
      );
      if (isEffectivelyCancelled()) return 0;

      final plan = HlsPlaylistParser.parseMediaPlaylist(
        baseUrl: resolvedMedia.url,
        content: resolvedMedia.body,
      );
      if (plan.segments.isEmpty) {
        throw const InvalidDownloadContentException(
          'HLS 线路无可用分片',
          detail: 'Empty HLS media playlist',
        );
      }

      final workers = threadCount.clamp(1, math.max<int>(1, maxWorkers)).toInt();
      final hasEncryption = plan.segments.any(
        (s) => s.keySpec != null && s.keySpec!.method == 'AES-128',
      );
      await tmpDir.create(recursive: true);

      final planSignature =
          'SEGMENTS:${plan.segments.length}:init=${plan.initMapUrl != null ? 1 : 0}:enc=${hasEncryption ? 1 : 0}';
      final planMetaFile = File(path.join(tmpDir.path, 'plan.meta'));
      if (await planMetaFile.exists()) {
        final prevSignature = (await planMetaFile.readAsString()).trim();
        if (prevSignature.isNotEmpty && prevSignature != planSignature) {
          await _clearStaleSegmentFiles(tmpDir);
        }
      }
      await _writeBytesAtomic(planMetaFile, Uint8List.fromList(planSignature.codeUnits));

      final keyBytesByUri = <String, Uint8List>{};
      for (final seg in plan.segments) {
        final spec = seg.keySpec;
        if (spec != null &&
            spec.method == 'AES-128' &&
            !keyBytesByUri.containsKey(spec.keyUri)) {
          keyBytesByUri[spec.keyUri] = await _fetchClient.fetchBytes(
            spec.keyUri,
            headers: headers,
            cancelToken: sessionToken,
            label: 'AES key',
          );
        }
        if (isEffectivelyCancelled()) return 0;
      }

      String? initFilePath;
      if (plan.initMapUrl != null) {
        final initFile = File(path.join(tmpDir.path, 'init.bin'));
        if (!await initFile.exists() || await initFile.length() == 0) {
          final bytes = await _fetchClient.fetchBytes(
            plan.initMapUrl!,
            headers: headers,
            cancelToken: sessionToken,
            label: 'init map',
          );
          await _writeBytesAtomic(initFile, bytes);
        }
        initFilePath = initFile.path;
      }
      if (isEffectivelyCancelled()) return 0;

      final totalSegments = plan.segments.length;
      final segmentPaths = List<String>.filled(totalSegments, '');
      final pendingIndices = <int>[];
      var completedSegments = 0;
      var downloadedBytes = 0;
      var inFlightBytes = 0;
      // One directory listing instead of two serially awaited filesystem
      // calls per segment: with thousands of resumed segments the old scan
      // alone kept the task in the connecting state for many seconds.
      final existingSegmentBytes = <int, int>{};
      try {
        for (final entity in tmpDir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          final match = RegExp(r'^seg_(\d+)\.bin$')
              .firstMatch(path.basename(entity.path));
          if (match == null) continue;
          final index = int.tryParse(match.group(1)!);
          if (index == null || index >= totalSegments) continue;
          final length = entity.lengthSync();
          if (length > 0) existingSegmentBytes[index] = length;
        }
      } catch (_) {
        // Unreadable temp dir: fall through and refetch every segment.
      }
      for (var i = 0; i < totalSegments; i++) {
        segmentPaths[i] = path.join(
          tmpDir.path,
          'seg_${i.toString().padLeft(6, '0')}.bin',
        );
        final existingLen = existingSegmentBytes[i] ?? 0;
        if (existingLen > 0) {
          downloadedBytes += existingLen;
          completedSegments++;
        } else {
          pendingIndices.add(i);
        }
      }

      _log(
        ZakoLogLevel.info,
        'HLS plan ready: ${formatLogFields({'videoId': videoId, 'segments': totalSegments, 'resumedSegments': completedSegments, 'resumedBytes': downloadedBytes, 'encrypted': hasEncryption, 'hasInitMap': plan.initMapUrl != null, 'workers': workers})}',
      );

      final watch = Stopwatch()..start();
      final speedMeter = DownloadSpeedMeter();
      final double effectiveDurationSec = plan.totalDurationSec > 0
          ? plan.totalDurationSec
          : (durationSeconds != null && durationSeconds > 0
                ? durationSeconds.toDouble()
                : 0.0);
      final int derivedEstimateBytes =
          (initialEstimatedBytes <= 0 &&
              (resolvedMedia.variantBandwidth ?? 0) > 0 &&
              effectiveDurationSec > 0)
          ? ((resolvedMedia.variantBandwidth! * effectiveDurationSec) / 8.0)
                .round()
          : initialEstimatedBytes;
      final totalEstimator = HlsTotalBytesEstimator(
        initialEstimateBytes: derivedEstimateBytes,
      );
      final reportIntervalMs = math.max(100, progressReportInterval.inMilliseconds);
      var lastReportMs = -reportIntervalMs;
      var emittedFirstLiveChunk = false;
      var lastReportedCompletedSegments = completedSegments;

      void emitProgress({bool force = false}) {
        if (isEffectivelyCancelled()) return;
        final nowMs = watch.elapsedMilliseconds;
        final effectiveDownloaded = downloadedBytes + inFlightBytes;
        final firstLive = !emittedFirstLiveChunk && inFlightBytes > 0;
        final segmentFinished = completedSegments > lastReportedCompletedSegments;
        if (!force &&
            !firstLive &&
            !segmentFinished &&
            nowMs - lastReportMs < reportIntervalMs) {
          return;
        }
        if (firstLive) emittedFirstLiveChunk = true;
        if (segmentFinished) lastReportedCompletedSegments = completedSegments;
        lastReportMs = nowMs;
        final speedBps = speedMeter.currentSpeedBps(nowMs);
        final estimatedTotal = totalEstimator.update(
          completedSegments: completedSegments,
          completedBytes: downloadedBytes,
          totalSegments: totalSegments,
          effectiveDownloadedBytes: effectiveDownloaded,
        );
        onProgress(effectiveDownloaded, estimatedTotal, speedBps, workers);
      }

      emitProgress(force: true);

      var pendingCursor = 0;
      Object? firstError;
      Future<void> runWorker() async {
        while (!isEffectivelyCancelled() && firstError == null) {
          final pos = pendingCursor++;
          if (pos >= pendingIndices.length) break;
          final idx = pendingIndices[pos];
          final seg = plan.segments[idx];
          final segFile = File(segmentPaths[idx]);
          try {
            final bytes = await _fetchClient.fetchSegmentWithRetry(
              seg.url,
              headers: headers,
              cancelToken: sessionToken,
              isCancelled: isEffectivelyCancelled,
              onChunkBytes: (count) {
                inFlightBytes += count;
                speedMeter.recordBytes(count, watch.elapsedMilliseconds);
                emitProgress();
              },
              onAttemptRollback: (rollbackCount) {
                inFlightBytes = math.max(0, inFlightBytes - rollbackCount);
              },
            );
            if (bytes.isEmpty) return;
            // A fully fetched segment is persisted even when the user
            // paused while it was in flight, so resume keeps its count
            // instead of refetching it.
            await _writeBytesAtomic(segFile, bytes);
            inFlightBytes = math.max(0, inFlightBytes - bytes.length);
            downloadedBytes += bytes.length;
            completedSegments++;
            emitProgress();
          } catch (e) {
            if (isCancelled() || cancelToken.isCancelled) return;
            if (e is DioException &&
                CancelToken.isCancel(e) &&
                firstError != null) {
              return;
            }
            firstError ??= e;
            if (!sessionToken.isCancelled) {
              sessionToken.cancel('HLS worker failed');
            }
            return;
          }
        }
      }

      if (pendingIndices.isNotEmpty) {
        final periodicTimer = Timer.periodic(
          progressReportInterval,
          (_) => emitProgress(force: true),
        );
        try {
          await Future.wait([
            for (var i = 0; i < math.min(workers, pendingIndices.length); i++)
              runWorker(),
          ]);
        } finally {
          periodicTimer.cancel();
        }
      }

      // Completion wins over a late pause: once every segment is on disk,
      // merging proceeds even if cancellation arrived meanwhile, so the
      // finished file is reported instead of being orphaned as paused
      // with its segment directory deleted.
      if ((isCancelled() || cancelToken.isCancelled) &&
          completedSegments < totalSegments) {
        return 0;
      }
      if (firstError != null && completedSegments < totalSegments) {
        throw firstError!;
      }

      emitProgress(force: true);

      final mergeSpecs = <Map<String, Object?>>[
        for (var i = 0; i < totalSegments; i++)
          {
            'path': segmentPaths[i],
            'key': plan.segments[i].keySpec?.method == 'AES-128'
                ? keyBytesByUri[plan.segments[i].keySpec!.keyUri]
                : null,
            'iv': plan.segments[i].keySpec?.method == 'AES-128'
                ? (plan.segments[i].keySpec!.explicitIv ??
                      HlsPlaylistParser.sequenceIv(plan.segments[i].sequence))
                : null,
          },
      ];

      reachedMergeStage = true;
      final mergeStats = await HlsPlaylistParser.mergeAndDecryptInIsolate(
        initPath: initFilePath,
        segments: mergeSpecs,
        partPath: partFile.path,
      );

      final verifiedLength = await validateDownloadedMediaFile(
        partFile,
        minBytes: minValidBytes,
      );

      if (await safeOutput.exists()) {
        await safeOutput.delete();
      }
      await partFile.rename(safeOutput.path);
      await _deleteDirectorySafe(tmpDir);

      _log(
        ZakoLogLevel.info,
        'HLS download completed: ${formatLogFields({'videoId': videoId, 'segments': totalSegments, 'bytes': verifiedLength, 'tsPreambleStripped': mergeStats.strippedSegments, 'tsPreambleBytes': mergeStats.strippedBytes, 'path': safeOutput.path})}',
      );
      return verifiedLength;
    } on InvalidDownloadContentException catch (e) {
      _log(ZakoLogLevel.warn, 'HLS invalid content: ${formatLogFields({'videoId': videoId, 'reason': e.detail.isNotEmpty ? e.detail : e.reason})}');
      await cleanupDirtyDownloadFiles([partFile]);
      if (reachedMergeStage) await _deleteDirectorySafe(tmpDir);
      rethrow;
    } on JsSecurityViolationException catch (e) {
      _log(ZakoLogLevel.warn, 'HLS security violation: ${formatLogFields({'videoId': videoId, 'code': e.code, 'error': e.message})}');
      await cleanupDirtyDownloadFiles([partFile]);
      await _deleteDirectorySafe(tmpDir);
      rethrow;
    } catch (e) {
      if (reachedMergeStage && !isCancelled() && !(e is DioException && CancelToken.isCancel(e))) {
        _log(ZakoLogLevel.error, 'HLS merge/write failed: ${formatLogFields({'videoId': videoId, 'errorType': e.runtimeType, 'error': e})}');
      }
      if (!isCancelled() && !(e is DioException && CancelToken.isCancel(e))) await cleanupDirtyDownloadFiles([partFile]);
      rethrow;
    }
  }


  static Future<void> _writeBytesAtomic(File target, Uint8List bytes) async {
    final tmpFile = File('${target.path}.tmp');
    await tmpFile.writeAsBytes(bytes, flush: true);
    try {
      if (await target.exists()) {
        await target.delete();
      }
      await tmpFile.rename(target.path);
    } on FileSystemException {
      await target.writeAsBytes(bytes, flush: true);
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
    }
  }

  static Future<void> _clearStaleSegmentFiles(Directory tmpDir) async {
    try {
      if (!await tmpDir.exists()) return;
      await for (final entity in tmpDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = path.basename(entity.path);
        if (name == 'init.bin' ||
            name.endsWith('.tmp') ||
            (name.startsWith('seg_') && name.endsWith('.bin'))) {
          try { await entity.delete(); } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static Future<void> _deleteDirectorySafe(Directory dir) async {
    try { if (await dir.exists()) await dir.delete(recursive: true); } catch (_) {}
  }
}
