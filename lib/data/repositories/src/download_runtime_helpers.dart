import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_probe_service.dart';

/// Maps a download exception to a concise, human-readable Chinese interruption reason.
String formatDownloadErrorReason(Object error) {
  if (error is InvalidDownloadContentException) return error.reason;
  if (error is TimeoutException) return '连接超时';
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (status == 401 || status == 403 || status == 404 || status == 410) {
      return '链接已失效';
    }
    if (status == 429 || status == 503) return '服务器限流';
    if (status != null && status >= 500) return '服务器异常';
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.transformTimeout:
        return '连接超时';
      case DioExceptionType.connectionError:
        return '网络中断';
      case DioExceptionType.badCertificate:
        return '证书异常';
      case DioExceptionType.badResponse:
        return '服务器异常';
      case DioExceptionType.cancel:
      case DioExceptionType.unknown:
        if (error.error is TimeoutException) return '连接超时';
        if (error.error is SocketException ||
            error.error is HttpException ||
            error.error is TlsException) {
          return '网络中断';
        }
        return '下载失败';
    }
  }
  if (error is SocketException ||
      error is HttpException ||
      error is TlsException) {
    return '网络中断';
  }
  return '下载失败';
}

/// Builds base request headers for a download from persisted cookies, UA, and source defaults.
Map<String, String> buildSourceBaseHeaders({
  required AppSettingsState settings,
  required String sourceId,
  required VideoDataSource? source,
}) {
  final headers = <String, String>{};
  final cookie = settings.sourceCookies[sourceId] ?? '';
  if (cookie.isNotEmpty) headers['Cookie'] = cookie;
  final ua = settings.sourceUserAgents[sourceId] ?? '';
  if (ua.isNotEmpty) headers['User-Agent'] = ua;
  if (source != null) {
    for (final entry in source.defaultStreamHeaders.entries) {
      headers.putIfAbsent(entry.key, () => entry.value);
    }
  }
  return headers;
}

/// Resolves the authoritative [VideoDataSource] for [videoId] and [persistedSourceId].
VideoDataSource? resolveDownloadVideoSource(
  DataSourceRegistry registry,
  String videoId,
  String persistedSourceId,
) {
  final owned = registry.resolveForVideoId(videoId);
  if (owned != null) return owned;
  final trimmed = persistedSourceId.trim();
  if (trimmed.isNotEmpty) {
    final byId = registry.findById(trimmed);
    if (byId != null) return byId;
  }
  return registry.findById('cosav');
}

/// Creates a newly enqueued [DownloadTask] along with its initial [DownloadLiveOverlay].
({DownloadTask task, DownloadLiveOverlay? overlay}) buildEnqueuedDownloadTask({
  required VideoItem video,
  required String effectiveQuality,
  required bool liveDownload,
  required String effectiveSourceId,
  required String targetPath,
  required List<String> cdnUrls,
  required int? estimatedBytes,
  required String? selectedQualityUrl,
}) {
  final initialTotalBytes =
      (estimatedBytes != null && estimatedBytes > 0) ? estimatedBytes : 0;
  final initialSizeLabel = liveDownload
      ? (initialTotalBytes > 0
            ? '0 B / ${StorageByteFormatter.formatBytes(initialTotalBytes)}'
            : '0 B')
      : '0 MB / ${video.sizeLabel}';
  final needsResolve =
      liveDownload &&
      !(selectedQualityUrl != null && isHttpUrl(selectedQualityUrl)) &&
      cdnUrls.any(
        (u) => !isDirectMediaUrl(u) || u.toLowerCase().contains('.m3u8'),
      );
  final initialPhase = !liveDownload
      ? DownloadTaskPhase.queued
      : (needsResolve
            ? DownloadTaskPhase.resolving
            : DownloadTaskPhase.connecting);
  final initialSpeedLabel = !liveDownload
      ? '8.5 MB/s'
      : (needsResolve ? '正在解析下载地址…' : '正在连接…');
  final task = DownloadTask(
    videoId: video.id,
    title: video.title,
    duration: video.duration,
    sizeLabel: initialSizeLabel,
    savePath: '$targetPath.part',
    resolution: effectiveQuality,
    quality: effectiveQuality,
    progress: liveDownload ? 0.0 : 0.08,
    speedLabel: initialSpeedLabel,
    isCompleted: false,
    isPaused: false,
    posterSeed: video.posterSeed,
    coverUrl: video.coverUrl,
    author: video.author,
    viewsLabel: video.viewsLabel,
    totalBytes: initialTotalBytes,
    status: liveDownload ? 'DOWNLOADING' : 'PENDING',
    cdnUrls: cdnUrls,
    sourceId: effectiveSourceId,
    phase: initialPhase,
  );
  final overlay = liveDownload
      ? DownloadLiveOverlay(
          phase: initialPhase,
          downloadedBytes: 0,
          totalBytes: initialTotalBytes,
          progress: 0.0,
          speedBytesPerSec: 0,
          sizeLabel: initialSizeLabel,
          speedLabel: initialSpeedLabel,
        )
      : null;
  return (task: task, overlay: overlay);
}

/// Result produced by [resolveStreamLineFastWin].
class FastWinResolvedStream {
  const FastWinResolvedStream({
    required this.line,
    required this.resolved,
    required this.selectedUrl,
    required this.matchedQuality,
    required this.isDirectMp4,
    required this.elapsedMs,
  });

  final VideoStreamLine line;
  final ResolvedStreamResult resolved;
  final String selectedUrl;
  final bool matchedQuality;
  final bool isDirectMp4;
  final int elapsedMs;
}

/// In-memory live execution overlay kept for active downloads so periodic
/// Drift snapshots cannot wipe real-time speed, bytes, or phase back to zero.
class DownloadLiveOverlay {
  const DownloadLiveOverlay({
    required this.phase,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.progress,
    required this.speedBytesPerSec,
    required this.sizeLabel,
    required this.speedLabel,
  });

  final DownloadTaskPhase phase;
  final int downloadedBytes;
  final int totalBytes;
  final double progress;
  final int speedBytesPerSec;
  final String sizeLabel;
  final String speedLabel;

  DownloadLiveOverlay copyWith({
    DownloadTaskPhase? phase,
    int? downloadedBytes,
    int? totalBytes,
    double? progress,
    int? speedBytesPerSec,
    String? sizeLabel,
    String? speedLabel,
  }) {
    return DownloadLiveOverlay(
      phase: phase ?? this.phase,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      progress: progress ?? this.progress,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      sizeLabel: sizeLabel ?? this.sizeLabel,
      speedLabel: speedLabel ?? this.speedLabel,
    );
  }
}

/// Formats live throughput for active downloading tasks without returning
/// stale placeholder text such as `等待中`.
String formatDownloadSpeedLabel(int speedBytesPerSec) {
  if (speedBytesPerSec <= 0) return '0 KB/s';
  return '${StorageByteFormatter.formatBytes(speedBytesPerSec)}/s';
}

/// Returns `true` when [error] represents an HTTP 403 expiration / refusal.
bool isHttp403DownloadError(Object error) {
  if (error is DioException && error.response?.statusCode == 403) {
    return true;
  }
  if (error is InvalidDownloadContentException &&
      error.detail.contains('HTTP 403')) {
    return true;
  }
  return false;
}

/// Builds ordered [VideoStreamLine] candidates, placing [preferredNode] first.
List<VideoStreamLine> buildOrderedCandidateLines(
  List<String> urls, {
  String preferredNode = '',
}) {
  final preferred = preferredNode.trim();
  final lines = <VideoStreamLine>[];
  final seen = <String>{};
  for (var i = 0; i < urls.length; i++) {
    final url = urls[i].trim();
    if (url.isEmpty || !seen.add(url)) continue;
    lines.add(
      VideoStreamLine(
        name: 'STREAM ${i + 1}',
        url: url,
        isEmbed: !isDirectMediaUrl(url),
      ),
    );
  }
  if (preferred.isEmpty) return lines;
  return [
    for (final l in lines)
      if (l.name == preferred || l.url == preferred) l,
    for (final l in lines)
      if (l.name != preferred && l.url != preferred) l,
  ];
}

/// Merges persisted database [dbTasks] with active in-memory [overlays] so
/// SQLite `speedBps = 0` emissions never overwrite live speed or phase.
List<DownloadTask> mergeDbTasksWithLiveOverlays(
  List<DownloadTask> dbTasks,
  Map<String, DownloadLiveOverlay> overlays,
) {
  if (overlays.isEmpty) return dbTasks;
  return [
    for (final task in dbTasks)
      if (!task.isCompleted && overlays.containsKey(task.videoId))
        _applyOverlay(task, overlays[task.videoId]!)
      else
        task,
  ];
}

DownloadTask _applyOverlay(DownloadTask task, DownloadLiveOverlay overlay) {
  final downloaded = overlay.downloadedBytes > 0
      ? overlay.downloadedBytes
      : task.downloadedBytes;
  final total = overlay.totalBytes > 0 ? overlay.totalBytes : task.totalBytes;
  final progress = overlay.progress > 0 ? overlay.progress : task.progress;
  final sizeLabel = overlay.sizeLabel.isNotEmpty
      ? overlay.sizeLabel
      : task.sizeLabel;
  return task.copyWith(
    phase: overlay.phase,
    speedBytesPerSec: overlay.speedBytesPerSec,
    speedLabel: overlay.speedLabel,
    downloadedBytes: downloaded,
    totalBytes: total,
    progress: progress,
    sizeLabel: sizeLabel,
    status: 'DOWNLOADING',
    isPaused: false,
    errorMessage: '',
  );
}

/// Resolves candidate stream [lines] in staggered concurrent waves and wins
/// immediately on the first valid stream, cancelling all remaining in-flight
/// resolve requests via a shared [CancelToken].
Future<FastWinResolvedStream?> resolveStreamLineFastWin({
  required List<VideoStreamLine> lines,
  required StreamLineResolver resolver,
  String targetQuality = '',
  bool forceRefresh = false,
  int? durationSeconds,
  CancelToken? cancelToken,
  int waveSize = 3,
  Duration waveStagger = const Duration(milliseconds: 800),
}) async {
  final watch = Stopwatch()..start();
  if (cancelToken?.isCancelled == true || lines.isEmpty) return null;

  for (final line in lines) {
    final isDirectMp4 =
        !line.isEmbed &&
        isDirectMediaUrl(line.url) &&
        !line.url.toLowerCase().contains('.m3u8');
    if (isDirectMp4 && isHttpUrl(line.url)) {
      return FastWinResolvedStream(
        line: line,
        resolved: ResolvedStreamResult(url: line.url, headers: line.headers),
        selectedUrl: line.url,
        matchedQuality: false,
        isDirectMp4: true,
        elapsedMs: watch.elapsedMilliseconds,
      );
    }
  }

  final effectiveWaveSize = waveSize.clamp(1, lines.length);
  final waves = <List<VideoStreamLine>>[
    for (var i = 0; i < lines.length; i += effectiveWaveSize)
      lines.sublist(i, (i + effectiveWaveSize).clamp(0, lines.length)),
  ];

  final raceToken = CancelToken();
  final winner = Completer<FastWinResolvedStream?>();
  final timers = <Timer>[];
  final launchedWaves = <int>{};
  var remainingTotal = lines.length;

  void cancelTimers() {
    for (final t in timers) {
      t.cancel();
    }
    timers.clear();
  }

  void abortRace() {
    if (!raceToken.isCancelled) raceToken.cancel('Parent resolve cancelled');
    cancelTimers();
    if (!winner.isCompleted) winner.complete(null);
  }

  if (cancelToken != null) {
    unawaited(cancelToken.whenCancel.then((_) => abortRace()));
  }

  late void Function(int waveIdx) launchWave;

  void finishAttempt({
    required int waveRemainingBump,
    required bool waveDone,
    required int waveIdx,
    FastWinResolvedStream? candidate,
  }) {
    if (candidate != null &&
        cancelToken?.isCancelled != true &&
        !winner.isCompleted) {
      winner.complete(candidate);
      if (!raceToken.isCancelled) raceToken.cancel('Stream fast-win');
      cancelTimers();
      return;
    }
    remainingTotal -= waveRemainingBump;
    if (remainingTotal <= 0 && !winner.isCompleted) {
      winner.complete(null);
      return;
    }
    if (waveDone && !winner.isCompleted && waveIdx + 1 < waves.length) {
      launchWave(waveIdx + 1);
    }
  }

  launchWave = (int waveIdx) {
    if (!launchedWaves.add(waveIdx) ||
        winner.isCompleted ||
        raceToken.isCancelled ||
        cancelToken?.isCancelled == true) {
      return;
    }
    final waveLines = waves[waveIdx];
    var wavePending = waveLines.length;
    for (final line in waveLines) {
      unawaited(() async {
        FastWinResolvedStream? candidate;
        if (!winner.isCompleted &&
            !raceToken.isCancelled &&
            cancelToken?.isCancelled != true) {
          try {
            final res = await resolver.resolve(
              line,
              cancelToken: raceToken,
              forceRefresh: forceRefresh,
              durationSeconds: durationSeconds,
            );
            if (res != null &&
                !winner.isCompleted &&
                cancelToken?.isCancelled != true) {
              final qualityUrl = targetQuality.trim().isNotEmpty
                  ? selectQualityUrlFromResolved(res, targetQuality)
                  : null;
              final chosenUrl =
                  (qualityUrl != null && isHttpUrl(qualityUrl))
                  ? qualityUrl
                  : res.url;
              if (isHttpUrl(chosenUrl)) {
                candidate = FastWinResolvedStream(
                  line: line,
                  resolved: res,
                  selectedUrl: chosenUrl,
                  matchedQuality: qualityUrl != null,
                  isDirectMp4: !chosenUrl.toLowerCase().contains('.m3u8'),
                  elapsedMs: watch.elapsedMilliseconds,
                );
              }
            }
          } catch (_) {
            candidate = null;
          }
        }
        wavePending--;
        finishAttempt(
          waveRemainingBump: 1,
          waveDone: wavePending == 0,
          waveIdx: waveIdx,
          candidate: candidate,
        );
      }());
    }
  };

  launchWave(0);
  for (var w = 1; w < waves.length; w++) {
    final waveIdx = w;
    timers.add(Timer(waveStagger * w, () => launchWave(waveIdx)));
  }

  try {
    return await winner.future;
  } finally {
    cancelTimers();
    if (!raceToken.isCancelled) raceToken.cancel('Fast-win resolve finished');
  }
}
