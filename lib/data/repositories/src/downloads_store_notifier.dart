import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_probe_service.dart';
import 'library_repositories.dart';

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

/// Interactive download queue state.
@immutable
class DownloadsStoreState {
  const DownloadsStoreState({required this.tasks});

  final List<DownloadTask> tasks;
}

/// Manages active, paused, and completed offline download tasks.
class DownloadsStoreNotifier extends Notifier<DownloadsStoreState> {
  final Map<String, int> _launchEpochs = {};
  final Map<String, CancelToken> _resolveTokens = {};

  @override
  DownloadsStoreState build() {
    final repo = ref.watch(downloadsRepositoryProvider);
    final sub = repo.watchTasks()?.listen(
      (tasks) => state = DownloadsStoreState(tasks: tasks),
    );
    ref.onDispose(() {
      sub?.cancel();
      for (final token in _resolveTokens.values) {
        if (!token.isCancelled) token.cancel('Notifier disposed');
      }
      _resolveTokens.clear();
      _launchEpochs.clear();
    });
    return DownloadsStoreState(tasks: repo.loadTasks());
  }

  VideoDataSource? _resolveTaskSource(String videoId, String persistedSourceId) {
    final registry = ref.read(dataSourceRegistryProvider);
    final owned = registry.resolveForVideoId(videoId);
    if (owned != null) return owned;
    final trimmed = persistedSourceId.trim();
    if (trimmed.isNotEmpty) {
      final byId = registry.findById(trimmed);
      if (byId != null) return byId;
    }
    return registry.findById('cosav');
  }

  void _cancelPendingResolve(String videoId) {
    _launchEpochs[videoId] = (_launchEpochs[videoId] ?? 0) + 1;
    final token = _resolveTokens.remove(videoId);
    if (token != null && !token.isCancelled) {
      token.cancel('Download paused or removed');
    }
  }

  void _commit(List<DownloadTask> nextTasks) {
    state = DownloadsStoreState(tasks: nextTasks);
    unawaited(ref.read(downloadsRepositoryProvider).saveTasks(nextTasks));
  }

  void _updateTask(
    String videoId,
    DownloadTask Function(DownloadTask) transform, {
    bool persist = true,
  }) {
    final next = [
      for (final t in state.tasks)
        if (t.videoId == videoId) transform(t) else t,
    ];
    if (persist) {
      _commit(next);
    } else {
      state = DownloadsStoreState(tasks: next);
    }
  }

  void _launchLiveDownload(
    DownloadTask task,
    File outputFile, {
    bool forceRefreshStream = false,
    String? initialSelectedUrl,
    Map<String, String> initialHeaders = const {},
  }) {
    unawaited(
      _launchLiveDownloadAsync(
        task,
        outputFile,
        forceRefreshStream: forceRefreshStream,
        initialSelectedUrl: initialSelectedUrl,
        initialHeaders: initialHeaders,
      ),
    );
  }

  Future<void> _launchLiveDownloadAsync(
    DownloadTask task,
    File outputFile, {
    bool forceRefreshStream = false,
    String? initialSelectedUrl,
    Map<String, String> initialHeaders = const {},
  }) async {
    final epoch = (_launchEpochs[task.videoId] ?? 0) + 1;
    _launchEpochs[task.videoId] = epoch;
    final prevToken = _resolveTokens.remove(task.videoId);
    if (prevToken != null && !prevToken.isCancelled) {
      prevToken.cancel('Superseded by newer download launch');
    }
    final resolveToken = CancelToken();
    _resolveTokens[task.videoId] = resolveToken;

    final logs = ref.read(logsProvider.notifier);
    final downloader = ref.read(multiNodeDownloaderProvider);
    final settings = ref.read(settingsProvider);
    final source = _resolveTaskSource(task.videoId, task.sourceId);
    final effectiveSourceId =
        source?.id ??
        (task.sourceId.trim().isNotEmpty ? task.sourceId.trim() : 'cosav');
    final headers = <String, String>{};
    final cookie = settings.sourceCookies[effectiveSourceId] ?? '';
    if (cookie.isNotEmpty) headers['Cookie'] = cookie;
    final userAgent = settings.sourceUserAgents[effectiveSourceId] ?? '';
    if (userAgent.isNotEmpty) headers['User-Agent'] = userAgent;

    var effectiveUrls = task.cdnUrls;
    if (source != null) {
      for (final entry in source.defaultStreamHeaders.entries) {
        headers.putIfAbsent(entry.key, () => entry.value);
      }
    }
    final resolver = source?.streamResolver;
    final parsedDur = parsePlaybackDurationSeconds(task.duration);
    final durationHint = parsedDur > 0 ? parsedDur : null;
    try {
      if (!forceRefreshStream &&
          initialSelectedUrl != null &&
          isHttpUrl(initialSelectedUrl)) {
        effectiveUrls = [initialSelectedUrl];
        headers.addAll(initialHeaders);
      } else if (resolver != null &&
          effectiveUrls.any(
            (u) => !isDirectMediaUrl(u) || u.toLowerCase().contains('.m3u8'),
          )) {
        final directNonHls = <String>[
          for (final u in effectiveUrls)
            if (isDirectMediaUrl(u) && !u.toLowerCase().contains('.m3u8')) u,
        ];
        String? resolvedHlsUrl;
        Map<String, String> resolvedHlsHeaders = const {};
        String? resolvedDirectUrl;
        Map<String, String> resolvedDirectHeaders = const {};

        for (var i = 0; i < effectiveUrls.length; i++) {
          if (!ref.mounted ||
              _launchEpochs[task.videoId] != epoch ||
              resolveToken.isCancelled) {
            return;
          }
          final url = effectiveUrls[i];
          if (isDirectMediaUrl(url) && !url.toLowerCase().contains('.m3u8')) {
            resolvedDirectUrl = url;
            break;
          }
          final res = await resolver.resolve(
            VideoStreamLine(
              name: 'STREAM ${i + 1}',
              url: url,
              isEmbed: !isDirectMediaUrl(url),
            ),
            cancelToken: resolveToken,
            forceRefresh: forceRefreshStream,
            durationSeconds: durationHint,
          );
          if (res != null) {
            final qualityUrl = selectQualityUrlFromResolved(res, task.quality);
            final chosenUrl = qualityUrl ?? res.url;
            if (!chosenUrl.toLowerCase().contains('.m3u8')) {
              resolvedDirectUrl = chosenUrl;
              resolvedDirectHeaders = res.headers;
              break;
            }
            resolvedHlsUrl ??= chosenUrl;
            resolvedHlsHeaders = res.headers;
            if (qualityUrl != null) break;
          }
        }
        if (!ref.mounted ||
            _launchEpochs[task.videoId] != epoch ||
            resolveToken.isCancelled) {
          return;
        }
        if (resolvedDirectUrl != null) {
          effectiveUrls = [
            resolvedDirectUrl,
            for (final u in directNonHls)
              if (u != resolvedDirectUrl) u,
          ];
          headers.addAll(resolvedDirectHeaders);
        } else if (directNonHls.isNotEmpty) {
          effectiveUrls = directNonHls;
        } else if (resolvedHlsUrl != null) {
          effectiveUrls = [resolvedHlsUrl];
          headers.addAll(resolvedHlsHeaders);
        } else {
          logs.warn(
            'DownloadsStore',
            'Stream resolve failed: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'candidates': effectiveUrls.length})}',
          );
          _updateTask(
            task.videoId,
            (t) => t.copyWith(
              isPaused: false,
              speedLabel: '解析失败',
              status: 'FAILED',
              errorMessage: '解析失败',
              sourceId: effectiveSourceId,
            ),
          );
          return;
        }
      }
    } finally {
      if (identical(_resolveTokens[task.videoId], resolveToken)) {
        _resolveTokens.remove(task.videoId);
      }
    }

    if (!ref.mounted ||
        _launchEpochs[task.videoId] != epoch ||
        resolveToken.isCancelled) {
      return;
    }

    final firstUrl = effectiveUrls.firstOrNull ?? '';
    final streamKind = firstUrl.toLowerCase().contains('.m3u8')
        ? 'hls'
        : 'direct';
    logs.info(
      'DownloadsStore',
      'Starting download: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'stream': streamKind, 'urls': effectiveUrls.length, 'hasHeaders': headers.isNotEmpty, 'headerKeys': headers.keys.join('|')})}',
    );

    var lastPersistEpoch = 0;
    await downloader.startDownload(
      videoId: task.videoId,
      title: task.title,
      cdnUrls: effectiveUrls,
      outputFile: outputFile,
      threadCount: settings.downloadThreads.clamp(1, 32),
      sourceId: effectiveSourceId,
      headers: headers,
      onOptimalThreadsDetected: (optimal) {
        if (!ref.mounted || _launchEpochs[task.videoId] != epoch) return;
        ref
            .read(settingsProvider.notifier)
            .recordOptimalDownloadThreads(effectiveSourceId, optimal);
      },
      onProgress: (downloaded, total, speedBps, _) {
        if (!ref.mounted || _launchEpochs[task.videoId] != epoch) return;
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final persistNow = nowSec > lastPersistEpoch;
        if (persistNow) lastPersistEpoch = nowSec;
        final progress = total > 0 ? (downloaded / total).clamp(0.0, 0.99) : 0.0;
        final sizeLabel = total > 0
            ? '${StorageByteFormatter.formatBytes(downloaded)} / ${StorageByteFormatter.formatBytes(total)}'
            : StorageByteFormatter.formatBytes(downloaded);
        _updateTask(
          task.videoId,
          (t) => t.copyWith(
            progress: progress,
            totalBytes: total,
            downloadedBytes: downloaded,
            sizeLabel: sizeLabel,
            speedLabel: '${StorageByteFormatter.formatBytes(speedBps)}/s',
            isPaused: false,
            status: 'DOWNLOADING',
            errorMessage: '',
            sourceId: effectiveSourceId,
          ),
          persist: persistNow,
        );
      },
      onComplete: (file) {
        if (!ref.mounted || _launchEpochs[task.videoId] != epoch) return;
        final bytes = file.existsSync() ? file.lengthSync() : task.totalBytes;
        logs.info(
          'DownloadsStore',
          'Download complete: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'bytes': bytes, 'path': file.path})}',
        );
        _updateTask(
          task.videoId,
          (t) => t.copyWith(
            progress: 1.0,
            totalBytes: bytes,
            downloadedBytes: bytes,
            sizeLabel: StorageByteFormatter.formatBytes(bytes),
            speedLabel: '已完成',
            isCompleted: true,
            isPaused: false,
            status: 'COMPLETED',
            errorMessage: '',
            savePath: file.path,
            sourceId: effectiveSourceId,
          ),
        );
      },
      onError: (error) {
        if (!ref.mounted || _launchEpochs[task.videoId] != epoch) return;
        final reason = formatDownloadErrorReason(error);
        logs.error(
          'DownloadsStore',
          'Download failed: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'reason': reason, 'errorType': error.runtimeType, 'error': error})}',
        );
        _updateTask(
          task.videoId,
          (t) => t.copyWith(
            isPaused: false,
            speedLabel: reason,
            status: 'FAILED',
            errorMessage: reason,
            sourceId: effectiveSourceId,
          ),
        );
      },
    );
  }

  void togglePause(String videoId) {
    final target = state.tasks.where((t) => t.videoId == videoId).firstOrNull;
    if (target == null || target.isCompleted) return;
    final shouldResume = target.isPaused || target.isError;
    final isLive = ref.read(liveNetworkModeProvider) && target.cdnUrls.any(isHttpUrl);
    if (isLive) {
      if (!shouldResume) {
        _cancelPendingResolve(videoId);
        ref.read(multiNodeDownloaderProvider).pauseDownload(videoId);
        _updateTask(
          videoId,
          (t) => t.copyWith(
            isPaused: true,
            speedLabel: '已暂停',
            status: 'PAUSED',
            errorMessage: '',
          ),
        );
      } else {
        final effectiveSourceId =
            _resolveTaskSource(target.videoId, target.sourceId)?.id ??
            (target.sourceId.trim().isNotEmpty
                ? target.sourceId.trim()
                : 'cosav');
        final rawTarget = File(
          target.savePath.replaceFirst(RegExp(r'\.part$'), ''),
        );
        final safeTarget = resolveSafeDownloadFile(
          rawTarget,
          videoId: target.videoId,
        );
        final resumed = target.copyWith(
          isPaused: false,
          speedLabel: '恢复中...',
          status: 'DOWNLOADING',
          errorMessage: '',
          sourceId: effectiveSourceId,
          savePath: '${safeTarget.path}.part',
        );
        _updateTask(videoId, (_) => resumed);
        _launchLiveDownload(resumed, safeTarget, forceRefreshStream: true);
      }
      return;
    }
    _updateTask(
      videoId,
      (t) => t.copyWith(
        isPaused: !shouldResume,
        speedLabel: !shouldResume ? '已暂停' : '7.2 MB/s',
        status: !shouldResume ? 'PAUSED' : 'DOWNLOADING',
        errorMessage: '',
      ),
    );
  }

  void updateProgress(String videoId, double progress) =>
      _updateTask(videoId, (t) => t.isCompleted ? t : t.copyWith(progress: progress.clamp(0.0, 0.99)));

  void completeTask(String videoId) => _updateTask(
    videoId,
    (t) => t.isCompleted
        ? t
        : t.copyWith(
            progress: 1.0,
            speedLabel: '已完成',
            isCompleted: true,
            isPaused: false,
            savePath: t.savePath.replaceFirst('.part', ''),
          ),
  );

  Future<void> updateTaskSavePath(String videoId, String newSavePath) async =>
      _updateTask(videoId, (t) => t.copyWith(savePath: newSavePath));

  void deleteTasks(Set<String> videoIds) {
    for (final id in videoIds) {
      _cancelPendingResolve(id);
    }
    if (ref.read(liveNetworkModeProvider)) {
      final downloader = ref.read(multiNodeDownloaderProvider);
      for (final id in videoIds) {
        downloader.pauseDownload(id);
      }
    }
    _commit(state.tasks.where((task) => !videoIds.contains(task.videoId)).toList());
  }

  void addDownload(
    VideoItem video, {
    String resolution = '1080P',
    String? qualityLabel,
    String? selectedQualityUrl,
    Map<String, String> extraHeaders = const {},
    int? estimatedBytes,
  }) {
    if (state.tasks.any((t) => t.videoId == video.id)) return;
    final cdnUrls = video.mp4Lines.isNotEmpty
        ? video.mp4Lines
        : (video.videoLines.isNotEmpty
            ? video.videoLines
            : [for (final l in video.namedLines) l.url]);
    final effectiveQuality =
        (qualityLabel != null && qualityLabel.trim().isNotEmpty)
        ? qualityLabel.trim()
        : resolution;
    final liveDownload = ref.read(liveNetworkModeProvider) &&
        (cdnUrls.any(isHttpUrl) ||
            (selectedQualityUrl != null && isHttpUrl(selectedQualityUrl)));
    final effectiveSourceId =
        _resolveTaskSource(video.id, video.sourceId)?.id ??
        (video.sourceId.trim().isNotEmpty ? video.sourceId.trim() : 'cosav');
    final paths = ref.read(storagePathsProvider);
    final fileKey = video.barcode.isNotEmpty ? video.barcode : video.id;
    final targetPath = liveDownload
        ? resolveDownloadTargetPath(
            customDownloadDir: ref.read(settingsProvider).customDownloadDir,
            cacheDir: paths.cacheDir,
            defaultDownloadsDir: paths.defaultDownloadsDir,
            fileKey: fileKey,
          )
        : './data/cache/downloads/${CoverCacheManager.sanitizeVideoId(fileKey)}.mp4';
    final initialTotalBytes =
        (estimatedBytes != null && estimatedBytes > 0) ? estimatedBytes : 0;
    final initialSizeLabel = liveDownload
        ? (initialTotalBytes > 0
              ? '0 B / ${StorageByteFormatter.formatBytes(initialTotalBytes)}'
              : '0 B')
        : '0 MB / ${video.sizeLabel}';
    final task = DownloadTask(
      videoId: video.id,
      title: video.title,
      duration: video.duration,
      sizeLabel: initialSizeLabel,
      savePath: '$targetPath.part',
      resolution: effectiveQuality,
      quality: effectiveQuality,
      progress: liveDownload ? 0.0 : 0.08,
      speedLabel: liveDownload ? '准备中...' : '8.5 MB/s',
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
    );
    _commit([task, ...state.tasks]);
    ref.read(logsProvider.notifier).info(
      'DownloadsStore',
      'Enqueued download: ${formatLogFields({'videoId': video.id, 'sourceId': effectiveSourceId, 'quality': effectiveQuality, 'candidates': cdnUrls.length, 'live': liveDownload})}',
    );
    if (liveDownload) {
      if (isHttpUrl(video.coverUrl)) {
        final settings = ref.read(settingsProvider);
        final coverHeaders = CoverCacheManager.buildRequestHeaders(
          videoId: video.id,
          coverUrl: video.coverUrl,
          sourceCookies: settings.sourceCookies,
          sourceUserAgents: settings.sourceUserAgents,
        );
        unawaited(
          ref.read(coverCacheManagerProvider).ensureCoverPersisted(
            video.id,
            video.coverUrl,
            headers: coverHeaders,
          ),
        );
      }
      _launchLiveDownload(
        task,
        File(targetPath),
        initialSelectedUrl: selectedQualityUrl,
        initialHeaders: extraHeaders,
      );
    }
  }
}

final downloadsStoreProvider =
    NotifierProvider<DownloadsStoreNotifier, DownloadsStoreState>(DownloadsStoreNotifier.new);

/// Derived index of completed downloads with structural equality.
final completedDownloadsProvider = Provider<CompletedDownloadsIndex>((ref) {
  final tasks = ref.watch(downloadsStoreProvider.select((s) => s.tasks));
  return CompletedDownloadsIndex({for (final task in tasks) if (task.isCompleted) task.videoId: task});
});
