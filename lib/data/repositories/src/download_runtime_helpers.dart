import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_probe_service.dart';
import 'download_resolve_diagnostics.dart';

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
  return null;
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
      : '0 MB';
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
    author: video.subtitle,
    viewsLabel: video.badges.join(' · '),
    totalBytes: initialTotalBytes,
    status: liveDownload ? 'DOWNLOADING' : 'PENDING',
    cdnUrls: cdnUrls,
    sourceId: effectiveSourceId,
    isNsfw: video.isNsfw,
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
    this.selectedHeaders = const {},
    required this.matchedQuality,
    required this.isDirectMp4,
    required this.elapsedMs,
  });

  final VideoStreamLine line;
  final ResolvedStreamResult resolved;
  final String selectedUrl;
  final Map<String, String> selectedHeaders;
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
    this.lastLineName,
  });

  final DownloadTaskPhase phase;
  final int downloadedBytes;
  final int totalBytes;
  final double progress;
  final int speedBytesPerSec;
  final String sizeLabel;
  final String speedLabel;
  final String? lastLineName;

  DownloadLiveOverlay copyWith({
    DownloadTaskPhase? phase,
    int? downloadedBytes,
    int? totalBytes,
    double? progress,
    int? speedBytesPerSec,
    String? sizeLabel,
    String? speedLabel,
    String? lastLineName,
    bool clearLastLineName = false,
  }) {
    return DownloadLiveOverlay(
      phase: phase ?? this.phase,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      progress: progress ?? this.progress,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      sizeLabel: sizeLabel ?? this.sizeLabel,
      speedLabel: speedLabel ?? this.speedLabel,
      lastLineName: clearLastLineName
          ? null
          : (lastLineName ?? this.lastLineName),
    );
  }
}

/// Formats live throughput for active downloading tasks without returning
/// stale placeholder text such as `等待中`.
String formatDownloadSpeedLabel(int speedBytesPerSec) {
  if (speedBytesPerSec <= 0) return '0 KB/s';
  return '${StorageByteFormatter.formatBytes(speedBytesPerSec)}/s';
}

/// Computes normalized progress overlay values for an active download tick.
({
  DownloadTaskPhase phase,
  int speedBps,
  int totalBytes,
  double progress,
  String sizeLabel,
  String speedLabel,
})
computeDownloadProgressMetrics({
  required bool hasEnteredDownloading,
  required int downloaded,
  required int reportedTotal,
  required int fallbackTotal,
  required int speedBps,
}) {
  final phase = hasEnteredDownloading
      ? DownloadTaskPhase.downloading
      : DownloadTaskPhase.connecting;
  final effectiveTotal = reportedTotal > 0 ? reportedTotal : fallbackTotal;
  final progress = effectiveTotal > 0
      ? (downloaded / effectiveTotal).clamp(0.0, 0.99)
      : 0.0;
  final sizeLabel = effectiveTotal > 0
      ? '${StorageByteFormatter.formatBytes(downloaded)} / ${StorageByteFormatter.formatBytes(effectiveTotal)}'
      : StorageByteFormatter.formatBytes(downloaded);
  final speedLabel = phase == DownloadTaskPhase.downloading
      ? formatDownloadSpeedLabel(speedBps)
      : '正在连接…';
  return (
    phase: phase,
    speedBps: phase == DownloadTaskPhase.downloading ? speedBps : 0,
    totalBytes: effectiveTotal,
    progress: progress,
    sizeLabel: sizeLabel,
    speedLabel: speedLabel,
  );
}

/// Builds a completed [DownloadTask] snapshot once the output file is ready.
DownloadTask buildCompletedDownloadTask(
  DownloadTask task, {
  required String filePath,
  required int bytes,
  required String sourceId,
  String? lastLineName,
}) => task.copyWith(
  phase: DownloadTaskPhase.completed,
  speedBytesPerSec: 0,
  progress: 1.0,
  totalBytes: bytes,
  downloadedBytes: bytes,
  sizeLabel: StorageByteFormatter.formatBytes(bytes),
  speedLabel: '已完成',
  isCompleted: true,
  isPaused: false,
  status: 'COMPLETED',
  errorMessage: '',
  savePath: filePath,
  sourceId: sourceId,
  lastLineName: lastLineName ?? task.lastLineName,
);

/// Returns `true` when a final (non-`.part`) output file of [fileBytes] is
/// consistent with the task's recorded sizes, so it can be trusted as the
/// already-finished download instead of being fetched again. The final path
/// is only produced by renaming a validated `.part`, so existence is strong
/// evidence; size checks guard against a stale file at the same path:
/// within 5% of [totalBytes] (exact for direct downloads; HLS totals are
/// segment-sum estimates and merging may strip preamble/padding, so exact
/// equality is wrong), exactly [downloadedBytes] when no total was
/// recorded, or near it once it reached the total. Half files never qualify.
bool isRecordedDownloadFileComplete({
  required int fileBytes,
  required int downloadedBytes,
  required int totalBytes,
}) {
  if (fileBytes <= 0) return false;
  if (totalBytes > 0) {
    if ((fileBytes - totalBytes).abs() <= totalBytes * 0.05) return true;
    return downloadedBytes >= totalBytes * 0.98 &&
        fileBytes >= downloadedBytes * 0.95 &&
        fileBytes <= downloadedBytes * 1.05;
  }
  return downloadedBytes > 0 && fileBytes == downloadedBytes;
}

/// Byte length of [file] when it already holds the complete download for a
/// task with the recorded sizes, otherwise 0. Callers must pass the final
/// output path, never the `.part` staging path.
int recordedCompleteFileBytes(
  File file, {
  required int downloadedBytes,
  required int totalBytes,
}) {
  try {
    if (!file.existsSync()) return 0;
    final bytes = file.lengthSync();
    final complete = isRecordedDownloadFileComplete(
      fileBytes: bytes, downloadedBytes: downloadedBytes, totalBytes: totalBytes);
    return complete ? bytes : 0;
  } catch (_) {
    return 0;
  }
}

/// Builds a failed [DownloadTask] snapshot with a concise interruption reason.
DownloadTask buildFailedDownloadTask(
  DownloadTask task, {
  required String reason,
  required String sourceId,
}) => task.copyWith(
  phase: DownloadTaskPhase.failed,
  speedBytesPerSec: 0,
  isPaused: false,
  speedLabel: reason,
  status: 'FAILED',
  errorMessage: reason,
  sourceId: sourceId,
);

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
        isDirect: isDirectMediaUrl(url),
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
    lastLineName: overlay.lastLineName ?? task.lastLineName,
  );
}

/// Outcome returned by [resolveStreamLineFastWin], retaining structured failure
/// diagnostics when every candidate fails or triggers a human challenge.
class FastWinResolveOutcome {
  const FastWinResolveOutcome({this.stream, this.failure});

  final FastWinResolvedStream? stream;
  final StreamResolveFailureSummary? failure;
}

/// Resolves candidate stream [lines] in staggered concurrent waves and wins
/// immediately on the first valid stream, cancelling all remaining in-flight
/// resolve requests via a shared [CancelToken].
Future<FastWinResolveOutcome> resolveStreamLineFastWin({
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
  if (cancelToken?.isCancelled == true || lines.isEmpty) {
    return FastWinResolveOutcome(
      failure: classifyStreamResolveFailure(
        candidateCount: lines.length,
        errors: const [],
      ),
    );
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
  final errors = <Object>[];
  CloudflareChallengeException? firstChallenge;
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
    bool shortCircuit = false,
  }) {
    if (candidate != null &&
        cancelToken?.isCancelled != true &&
        !winner.isCompleted) {
      winner.complete(candidate);
      if (!raceToken.isCancelled) raceToken.cancel('Stream fast-win');
      cancelTimers();
      return;
    }
    if (shortCircuit && !winner.isCompleted) {
      winner.complete(null);
      if (!raceToken.isCancelled) raceToken.cancel('Stream resolve short-circuited');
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
        var shouldShortCircuit = false;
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
              final qualityOpt = targetQuality.trim().isNotEmpty
                  ? selectQualityOptionFromResolved(res, targetQuality)
                  : null;
              final qualityUrl = qualityOpt?.url;
              final chosenUrl =
                  (qualityUrl != null && isHttpUrl(qualityUrl))
                  ? qualityUrl
                  : res.url;
              final mergedHeaders = Map<String, String>.unmodifiable({
                ...res.headers,
                if (qualityOpt != null) ...qualityOpt.headers,
              });
              if (isHttpUrl(chosenUrl)) {
                candidate = FastWinResolvedStream(
                  line: line,
                  resolved: res,
                  selectedUrl: chosenUrl,
                  selectedHeaders: mergedHeaders,
                  matchedQuality: qualityUrl != null,
                  isDirectMp4: !chosenUrl.toLowerCase().contains('.m3u8'),
                  elapsedMs: watch.elapsedMilliseconds,
                );
              }
            }
          } on CloudflareChallengeException catch (e) {
            firstChallenge ??= e;
            errors.add(e);
            shouldShortCircuit = true;
          } on JsSandboxException catch (e) {
            errors.add(e);
            if (isJsPluginQuarantineError(e)) {
              shouldShortCircuit = true;
            }
          } catch (e) {
            if (!isRequestCancelledError(e)) {
              errors.add(e);
            }
            candidate = null;
          }
        }
        wavePending--;
        finishAttempt(
          waveRemainingBump: 1,
          waveDone: wavePending == 0,
          waveIdx: waveIdx,
          candidate: candidate,
          shortCircuit: shouldShortCircuit,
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
    final stream = await winner.future;
    if (stream != null) {
      return FastWinResolveOutcome(stream: stream);
    }
    return FastWinResolveOutcome(
      failure: classifyStreamResolveFailure(
        candidateCount: lines.length,
        errors: errors,
        challenge: firstChallenge,
      ),
    );
  } finally {
    cancelTimers();
    if (!raceToken.isCancelled) raceToken.cancel('Fast-win resolve finished');
  }
}
