import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'download_chunk_checkpoint.dart';
import 'download_content_validator.dart';
import 'download_migration_helper.dart';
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
  });

  static const String _tag = 'HlsStreamDownloader';

  final Dio dio;
  final DownloaderDiagnosticLogger? onLog;
  final Duration streamIdleTimeout;
  final int minValidBytes;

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
  }) async {
    final safeOutput = resolveSafeDownloadFile(outputFile, videoId: videoId);
    final tmpDir = resolveHlsTempDirectory(safeOutput, videoId: videoId);
    var reachedMergeStage = false;
    try {
      final resolvedMedia = await _resolveMediaPlaylist(
        playlistUrl: playlistUrl,
        headers: headers,
        cancelToken: cancelToken,
      );
      if (isCancelled()) return 0;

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

      final workers = threadCount.clamp(1, 8);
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
      await _writeBytesAtomic(
        planMetaFile,
        Uint8List.fromList(planSignature.codeUnits),
      );

      final keyBytesByUri = <String, Uint8List>{};
      for (final seg in plan.segments) {
        final spec = seg.keySpec;
        if (spec != null &&
            spec.method == 'AES-128' &&
            !keyBytesByUri.containsKey(spec.keyUri)) {
          keyBytesByUri[spec.keyUri] = await _fetchBytes(
            spec.keyUri,
            headers: headers,
            cancelToken: cancelToken,
            label: 'AES key',
          );
        }
        if (isCancelled()) return 0;
      }

      String? initFilePath;
      if (plan.initMapUrl != null) {
        final initFile = File(path.join(tmpDir.path, 'init.bin'));
        if (!await initFile.exists() || await initFile.length() == 0) {
          final bytes = await _fetchBytes(
            plan.initMapUrl!,
            headers: headers,
            cancelToken: cancelToken,
            label: 'init map',
          );
          await _writeBytesAtomic(initFile, bytes);
        }
        initFilePath = initFile.path;
      }
      if (isCancelled()) return 0;

      final totalSegments = plan.segments.length;
      final segmentPaths = List<String>.filled(totalSegments, '');
      final pendingIndices = <int>[];
      var completedSegments = 0;
      var downloadedBytes = 0;
      var sessionBytes = 0;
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
        'HLS plan ready: ${formatLogFields({
          'videoId': videoId,
          'segments': totalSegments,
          'resumedSegments': completedSegments,
          'resumedBytes': downloadedBytes,
          'encrypted': hasEncryption,
          'hasInitMap': plan.initMapUrl != null,
          'workers': workers,
        })}',
      );

      final watch = Stopwatch()..start();
      var lastReportMs = 0;

      void emitProgress({bool force = false}) {
        final nowMs = watch.elapsedMilliseconds;
        if (!force && nowMs - lastReportMs < 200) return;
        lastReportMs = nowMs;
        final elapsedSec = math.max(1, nowMs) / 1000.0;
        final speedBps = (sessionBytes / elapsedSec).round();
        final estimatedTotal = completedSegments > 0
            ? math.max(
                downloadedBytes,
                ((downloadedBytes / completedSegments) * totalSegments).round(),
              )
            : 0;
        onProgress(downloadedBytes, estimatedTotal, speedBps, workers);
      }

      emitProgress(force: true);

      var pendingCursor = 0;
      Object? firstError;
      Future<void> runWorker() async {
        while (!isCancelled() && firstError == null) {
          final pos = pendingCursor++;
          if (pos >= pendingIndices.length) break;
          final idx = pendingIndices[pos];
          final seg = plan.segments[idx];
          final segFile = File(segmentPaths[idx]);
          try {
            final bytes = await _fetchSegmentWithRetry(
              seg.url,
              headers: headers,
              cancelToken: cancelToken,
              isCancelled: isCancelled,
            );
            if (isCancelled()) return;
            await _writeBytesAtomic(segFile, bytes);
            downloadedBytes += bytes.length;
            sessionBytes += bytes.length;
            completedSegments++;
            emitProgress();
          } catch (e) {
            if (isCancelled() || (e is DioException && CancelToken.isCancel(e))) {
              return;
            }
            firstError ??= e;
            return;
          }
        }
      }

      if (pendingIndices.isNotEmpty) {
        await Future.wait([
          for (var i = 0; i < math.min(workers, pendingIndices.length); i++)
            runWorker(),
        ]);
      }

      if (isCancelled()) return 0;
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
      await HlsPlaylistParser.mergeAndDecryptInIsolate(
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
        'HLS download completed: ${formatLogFields({
          'videoId': videoId,
          'segments': totalSegments,
          'bytes': verifiedLength,
          'path': safeOutput.path,
        })}',
      );
      return verifiedLength;
    } on InvalidDownloadContentException {
      await cleanupDirtyDownloadFiles([partFile]);
      if (reachedMergeStage) {
        await _deleteDirectorySafe(tmpDir);
      }
      rethrow;
    } catch (e) {
      if (!isCancelled() && !(e is DioException && CancelToken.isCancel(e))) {
        await cleanupDirtyDownloadFiles([partFile]);
      }
      rethrow;
    }
  }

  Future<({String url, String body})> _resolveMediaPlaylist({
    required String playlistUrl,
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    var currentUrl = playlistUrl;
    for (var depth = 0; depth < 3; depth++) {
      final text = await _fetchPlaylistText(
        currentUrl,
        headers: headers,
        cancelToken: cancelToken,
      );
      if (!text.contains('#EXT-X-STREAM-INF')) {
        return (url: currentUrl, body: text);
      }
      final variant = HlsPlaylistParser.selectBestVariantUrl(currentUrl, text);
      if (variant == null) {
        throw const InvalidDownloadContentException(
          'HLS 主列表无可用线路',
          detail: 'No variant URL found in master playlist',
        );
      }
      currentUrl = variant;
    }
    throw const InvalidDownloadContentException(
      'HLS 重定向层级过深',
      detail: 'Exceeded master playlist depth',
    );
  }

  Future<String> _fetchPlaylistText(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    final resp = await dio.get<String>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        headers: headers.isEmpty ? null : headers,
        receiveTimeout: streamIdleTimeout,
      ),
    );
    final status = resp.statusCode ?? 0;
    final contentType = resp.headers.value('content-type') ?? '';
    if (status < 200 || status >= 400) {
      validateDirectResponse(
        statusCode: status,
        contentType: contentType,
        url: url,
      );
    }
    final text = resp.data ?? '';
    if (!text.trimLeft().startsWith('#EXTM3U')) {
      throw InvalidDownloadContentException(
        isHtmlOrErrorContentType(contentType) ? '链接返回无效网页' : 'HLS 列表无效',
        detail: 'Expected #EXTM3U from $url (status=$status, ct=$contentType)',
      );
    }
    return text;
  }

  Future<Uint8List> _fetchSegmentWithRetry(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required bool Function() isCancelled,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (isCancelled()) return Uint8List(0);
      try {
        return await _fetchBytes(
          url,
          headers: headers,
          cancelToken: cancelToken,
          label: 'segment',
        );
      } catch (e) {
        if (isCancelled() || (e is DioException && CancelToken.isCancel(e))) {
          rethrow;
        }
        lastError = e;
        if (attempt < 2) {
          await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
        }
      }
    }
    throw lastError ?? StateError('Segment fetch failed');
  }

  Future<Uint8List> _fetchBytes(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required String label,
  }) async {
    final resp = await dio.get<List<int>>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.bytes,
        headers: headers.isEmpty ? null : headers,
        receiveTimeout: streamIdleTimeout,
      ),
    );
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
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static Future<void> _deleteDirectorySafe(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}
