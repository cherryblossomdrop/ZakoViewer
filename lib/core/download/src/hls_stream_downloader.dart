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
import 'download_migration_helper.dart';
import 'download_security_guard.dart';
import 'download_speed_meter.dart';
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
      final resolvedMedia = await _resolveMediaPlaylist(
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
          keyBytesByUri[spec.keyUri] = await _fetchBytes(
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
          final bytes = await _fetchBytes(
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
      for (var i = 0; i < totalSegments; i++) {
        final segFile = File(
          path.join(tmpDir.path, 'seg_${i.toString().padLeft(6, '0')}.bin'),
        );
        segmentPaths[i] = segFile.path;
        if (await segFile.exists()) {
          final existingLen = await segFile.length();
          if (existingLen > 0) {
            downloadedBytes += existingLen;
            completedSegments++;
            continue;
          }
        }
        pendingIndices.add(i);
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
            final bytes = await _fetchSegmentWithRetry(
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
            if (isEffectivelyCancelled()) {
              inFlightBytes = math.max(0, inFlightBytes - bytes.length);
              return;
            }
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

      if (isCancelled() || cancelToken.isCancelled) return 0;
      if (firstError != null) {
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

  Future<({String url, String body, int? variantBandwidth})> _resolveMediaPlaylist({
    required String playlistUrl,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    String targetQuality = '',
  }) async {
    var currentUrl = playlistUrl;
    int? selectedBandwidth;
    for (var depth = 0; depth < 3; depth++) {
      final fetched = await _fetchPlaylistText(currentUrl, headers: headers, cancelToken: cancelToken);
      if (!fetched.body.contains('#EXT-X-STREAM-INF')) {
        return (
          url: fetched.url,
          body: fetched.body,
          variantBandwidth: selectedBandwidth,
        );
      }
      final variant = HlsPlaylistParser.selectVariantForQuality(
        fetched.url,
        fetched.body,
        targetQuality: targetQuality,
      );
      if (variant == null) {
        throw const InvalidDownloadContentException('HLS 主列表无可用线路', detail: 'No variant URL found in master playlist');
      }
      if (variant.bandwidth > 0) selectedBandwidth = variant.bandwidth;
      currentUrl = variant.url;
    }
    throw const InvalidDownloadContentException('HLS 重定向层级过深', detail: 'Exceeded master playlist depth');
  }

  Future<({String url, String body})> _fetchPlaylistText(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    final res = await securityGuard.sendGuarded<String>(
      dio: dio, method: 'GET', url: url, responseType: ResponseType.plain,
      headers: headers, cancelToken: cancelToken, receiveTimeout: streamIdleTimeout,
    );
    final resp = res.response;
    final finalUrl = res.finalUrl;
    final status = resp.statusCode ?? 0;
    final contentType = resp.headers.value('content-type') ?? '';
    if (status == 401 || status == 403 || status == 410) {
      throw DioException.badResponse(
        statusCode: status, requestOptions: resp.requestOptions,
        response: Response(requestOptions: resp.requestOptions, statusCode: status, headers: resp.headers),
      );
    }
    if (status < 200 || status >= 400) {
      validateDirectResponse(statusCode: status, contentType: contentType, url: finalUrl.toString());
    }
    final text = resp.data ?? '';
    if (!text.trimLeft().startsWith('#EXTM3U')) {
      throw InvalidDownloadContentException(
        isHtmlOrErrorContentType(contentType) ? '链接返回无效网页' : 'HLS 列表无效',
        detail: 'Expected #EXTM3U from $finalUrl (status=$status, ct=$contentType)',
      );
    }
    securityGuard.auditPlaylistContent(text, finalUrl);
    return (url: finalUrl.toString(), body: text);
  }

  static int? _httpStatusOf(Object error) =>
      error is DioException ? error.response?.statusCode : null;

  Future<Uint8List> _fetchSegmentWithRetry(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required bool Function() isCancelled,
    required void Function(int chunkBytes) onChunkBytes,
    required void Function(int rollbackBytes) onAttemptRollback,
  }) async {
    Object? lastError;
    var maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (isCancelled()) return Uint8List(0);
      try {
        return await _fetchSegmentStream(
          url,
          headers: headers,
          cancelToken: cancelToken,
          isCancelled: isCancelled,
          onChunkBytes: onChunkBytes,
          onAttemptRollback: onAttemptRollback,
        );
      } catch (e) {
        if (e is JsSecurityViolationException ||
            isCancelled() ||
            (e is DioException && CancelToken.isCancel(e))) {
          rethrow;
        }
        if (e is DioException && e.error is JsSecurityViolationException) {
          throw e.error! as JsSecurityViolationException;
        }
        final status = _httpStatusOf(e);
        // Fail fast on expired/unauthorized links so outer coordinator can refresh playlist.
        if (status == 401 || status == 403 || status == 410) {
          rethrow;
        }
        lastError = e;
        final isRateLimit = status == 429 || status == 503;
        if (isRateLimit) maxAttempts = 4;
        if (attempt + 1 < maxAttempts) {
          final delayMs = isRateLimit
              ? math.min(5000, retryBaseDelay.inMilliseconds * (1 << attempt))
              : retryBaseDelay.inMilliseconds * (attempt + 1);
          await Future<void>.delayed(Duration(milliseconds: delayMs));
        }
      }
    }
    _log(
      ZakoLogLevel.warn,
      'HLS segment retries exhausted: ${formatLogFields({'attempts': maxAttempts, 'host': extractLogHost(url), 'status': _httpStatusOf(lastError ?? Object()) ?? 0, 'errorType': lastError?.runtimeType})}',
    );
    throw lastError ?? StateError('Segment fetch failed');
  }

  Future<Uint8List> _fetchSegmentStream(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required bool Function() isCancelled,
    required void Function(int chunkBytes) onChunkBytes,
    required void Function(int rollbackBytes) onAttemptRollback,
  }) async {
    final res = await securityGuard.sendGuarded<ResponseBody>(
      dio: dio,
      method: 'GET',
      url: url,
      responseType: ResponseType.stream,
      headers: headers,
      cancelToken: cancelToken,
      receiveTimeout: streamIdleTimeout,
    );
    final resp = res.response;
    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 400) {
      await resp.data?.stream.drain<void>().catchError((_) {});
      throw DioException.badResponse(
        statusCode: status,
        requestOptions: resp.requestOptions,
        response: Response(
          requestOptions: resp.requestOptions,
          statusCode: status,
          headers: resp.headers,
        ),
      );
    }
    final body = resp.data;
    if (body == null) {
      throw HttpException('Empty HLS segment response from $url');
    }

    final builder = BytesBuilder(copy: false);
    var receivedInAttempt = 0;
    try {
      await for (final packet in body.stream.timeout(streamIdleTimeout)) {
        if (isCancelled()) {
          if (receivedInAttempt > 0) {
            onAttemptRollback(receivedInAttempt);
            receivedInAttempt = 0;
          }
          return Uint8List(0);
        }
        if (packet.isEmpty) continue;
        builder.add(packet);
        receivedInAttempt += packet.length;
        onChunkBytes(packet.length);
      }
    } on TimeoutException {
      if (receivedInAttempt > 0) {
        onAttemptRollback(receivedInAttempt);
        receivedInAttempt = 0;
      }
      throw DioException.receiveTimeout(
        timeout: streamIdleTimeout,
        requestOptions: resp.requestOptions,
      );
    } catch (_) {
      if (receivedInAttempt > 0) {
        onAttemptRollback(receivedInAttempt);
        receivedInAttempt = 0;
      }
      rethrow;
    }

    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      throw HttpException('Empty HLS segment response from $url');
    }
    return bytes;
  }

  Future<Uint8List> _fetchBytes(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required String label,
  }) async {
    final res = await securityGuard.sendGuarded<List<int>>(
      dio: dio,
      method: 'GET',
      url: url,
      responseType: ResponseType.bytes,
      headers: headers,
      cancelToken: cancelToken,
      receiveTimeout: streamIdleTimeout,
    );
    final resp = res.response;
    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 400) {
      throw DioException.badResponse(
        statusCode: status,
        requestOptions: resp.requestOptions,
        response: Response(
          requestOptions: resp.requestOptions,
          statusCode: status,
          headers: resp.headers,
        ),
      );
    }
    final data = resp.data;
    if (data == null || data.isEmpty) {
      throw HttpException('Empty HLS $label response from $url');
    }
    return Uint8List.fromList(data);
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
