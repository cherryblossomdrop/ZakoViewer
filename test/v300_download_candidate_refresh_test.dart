import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

AppStoragePaths _testPaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'),
  logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  defaultDownloadsDir: path.join(dir.path, 'downloads'),
  pluginsDir: path.join(dir.path, 'plugins'),
);

VideoItem _makeVideo(
  String id, {
  required List<String> lines,
  String sourceId = 'video.refresh',
}) => VideoItem(
  id: id,
  title: 'Refresh Test $id',
  barcode: id,
  author: 'Tester',
  viewsCount: 1,
  viewsLabel: '1',
  publishDate: '2026-12-20',
  timestampDaysAgo: 0,
  duration: '01:00',
  sizeLabel: '10 MB',
  resolution: '1080P',
  category: '推荐',
  tags: const [],
  company: 'Studio',
  series: '',
  isVip: false,
  posterSeed: 1,
  namedLines: [
    for (var i = 0; i < lines.length; i++)
      VideoStreamLine(name: 'LINE ${i + 1}', url: lines[i], isEmbed: true),
  ],
  sourceId: sourceId,
);

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  throw TimeoutException('Condition not met within $timeout');
}

class _RecordingFakeDownloader extends MultiNodeDownloader {
  _RecordingFakeDownloader() : super(downloadDio: Dio());

  final List<List<String>> startedUrlLists = [];

  @override
  Future<void> startDownload({
    required String videoId,
    required String title,
    required List<String> cdnUrls,
    required File outputFile,
    int threadCount = 16,
    String sourceId = '',
    Map<String, String> headers = const {},
    int minSplitBytes = 2 * 1024 * 1024,
    String targetQuality = '',
    int? durationSeconds,
    int initialEstimatedBytes = 0,
    void Function(int optimalThreads)? onOptimalThreadsDetected,
    required void Function(
      int downloadedBytes,
      int totalBytes,
      int speedBps,
      int activeNodes,
    )
    onProgress,
    required void Function(File completedFile) onComplete,
    required void Function(Object error) onError,
  }) async {
    startedUrlLists.add(List<String>.from(cdnUrls));
    outputFile.parent.createSync(recursive: true);
    outputFile.writeAsBytesSync(const [1, 2, 3, 4]);
    onComplete(outputFile);
  }

  @override
  void pauseDownload(String videoId) {}
}

class _CallbackResolver implements StreamLineResolver {
  _CallbackResolver(this._onResolve);

  final Future<ResolvedStreamResult?> Function(
    VideoStreamLine line,
    bool forceRefresh,
  )
  _onResolve;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) => _onResolve(line, forceRefresh);
}

class _RefreshableVideoSource extends VideoDataSource {
  _RefreshableVideoSource({
    required this._id,
    required this._resolver,
    required this._onDetail,
  });

  final String _id;
  final StreamLineResolver _resolver;
  final Future<VideoItem?> Function(String videoId) _onDetail;
  int detailCallCount = 0;

  @override
  String get id => _id;

  @override
  String get displayName => 'Refreshable $_id';

  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('rf_');

  @override
  StreamLineResolver? get streamResolver => _resolver;

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async =>
      const [];

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    detailCallCount++;
    return _onDetail(id);
  }

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
}

void main() {
  group('DownloadsStore stale candidate auto-refresh', () {
    test(
      'forceRefresh=true refreshes stale lines via getVideoDetail once, persists them, and completes',
      () async {
        final dir = Directory.systemTemp.createTempSync('zako_rf_ok_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        final downloader = _RecordingFakeDownloader();
        final staleUrl = 'https://example.com/embed/stale';
        final freshUrl = 'https://example.com/embed/fresh';
        final freshStreamUrl = 'https://cdn.example.com/hls/fresh.m3u8';
        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            DownloadTask(
              videoId: 'rf_1',
              title: 'Stale Task',
              duration: '01:00',
              sizeLabel: '0 B',
              savePath: path.join(dir.path, 'downloads', 'rf_1.mp4.part'),
              resolution: '1080P',
              progress: 0.0,
              speedLabel: '解析失败（无可用线路）',
              isCompleted: false,
              isPaused: false,
              posterSeed: 1,
              status: 'FAILED',
              errorMessage: '解析失败（无可用线路）',
              cdnUrls: [staleUrl],
              sourceId: 'video.refresh',
              phase: DownloadTaskPhase.failed,
            ),
          ],
        );
        final resolver = _CallbackResolver((line, forceRefresh) async {
          if (line.url == freshUrl && forceRefresh) {
            return ResolvedStreamResult(url: freshStreamUrl);
          }
          return null;
        });
        final source = _RefreshableVideoSource(
          id: 'video.refresh',
          resolver: resolver,
          onDetail: (id) async => _makeVideo(id, lines: [freshUrl]),
        );

        final container = ProviderContainer(
          overrides: [
            downloadsRepositoryProvider.overrideWithValue(repo),
            liveNetworkModeProvider.overrideWithValue(true),
            storagePathsProvider.overrideWithValue(_testPaths(dir)),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([source]),
            ),
            multiNodeDownloaderProvider.overrideWithValue(downloader),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(downloadsStoreProvider.notifier).togglePause('rf_1');
        await _waitUntil(() {
          final t = container.read(downloadsStoreProvider).tasks.single;
          return t.isCompleted;
        });

        final task = container.read(downloadsStoreProvider).tasks.single;
        expect(source.detailCallCount, 1);
        expect(task.cdnUrls, [freshUrl]);
        expect(downloader.startedUrlLists, [
          [freshStreamUrl],
        ]);
        expect(repo.loadTasks().single.cdnUrls, [freshUrl]);
        final infoLogs = container
            .read(logsProvider)
            .where((r) => r.tag == 'DownloadsStore' && r.level == 'INFO')
            .map((r) => r.message)
            .join('\n');
        expect(infoLogs, contains('Refreshing stale candidate lines via getVideoDetail'));
        expect(infoLogs, contains('Updated download candidate lines from detail'));
      },
    );

    test(
      'forceRefresh=true refreshes at most once when refreshed lines still fail',
      () async {
        final dir = Directory.systemTemp.createTempSync('zako_rf_once_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            DownloadTask(
              videoId: 'rf_2',
              title: 'Still Broken',
              duration: '01:00',
              sizeLabel: '0 B',
              savePath: path.join(dir.path, 'downloads', 'rf_2.mp4.part'),
              resolution: '1080P',
              progress: 0.0,
              speedLabel: '已暂停',
              isCompleted: false,
              isPaused: true,
              posterSeed: 2,
              status: 'PAUSED',
              cdnUrls: const ['https://example.com/embed/old'],
              sourceId: 'video.refresh',
              phase: DownloadTaskPhase.paused,
            ),
          ],
        );
        final source = _RefreshableVideoSource(
          id: 'video.refresh',
          resolver: _CallbackResolver((_, _) async => null),
          onDetail: (id) async =>
              _makeVideo(id, lines: const ['https://example.com/embed/new_dead']),
        );

        final container = ProviderContainer(
          overrides: [
            downloadsRepositoryProvider.overrideWithValue(repo),
            liveNetworkModeProvider.overrideWithValue(true),
            storagePathsProvider.overrideWithValue(_testPaths(dir)),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([source]),
            ),
            multiNodeDownloaderProvider.overrideWithValue(
              _RecordingFakeDownloader(),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(downloadsStoreProvider.notifier).togglePause('rf_2');
        await _waitUntil(() {
          final t = container.read(downloadsStoreProvider).tasks.single;
          return t.isError;
        });

        final task = container.read(downloadsStoreProvider).tasks.single;
        expect(source.detailCallCount, 1);
        expect(task.cdnUrls, ['https://example.com/embed/new_dead']);
        expect(task.errorMessage, '解析失败（无可用线路）');
      },
    );

    test(
      'does not call getVideoDetail on CloudflareChallengeException or PLUGIN_QUARANTINED',
      () async {
        final dir = Directory.systemTemp.createTempSync('zako_rf_skip_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        Object errorToThrow = const CloudflareChallengeException(
          sourceId: 'video.refresh',
          targetUrl: 'https://example.com/cf',
          allowedDomains: ['example.com'],
        );
        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            DownloadTask(
              videoId: 'rf_cf',
              title: 'Challenge Task',
              duration: '01:00',
              sizeLabel: '0 B',
              savePath: path.join(dir.path, 'downloads', 'rf_cf.mp4.part'),
              resolution: '1080P',
              progress: 0.0,
              speedLabel: '已暂停',
              isCompleted: false,
              isPaused: true,
              posterSeed: 3,
              status: 'PAUSED',
              cdnUrls: const ['https://example.com/embed/cf'],
              sourceId: 'video.refresh',
              phase: DownloadTaskPhase.paused,
            ),
            DownloadTask(
              videoId: 'rf_q',
              title: 'Quarantined Task',
              duration: '01:00',
              sizeLabel: '0 B',
              savePath: path.join(dir.path, 'downloads', 'rf_q.mp4.part'),
              resolution: '1080P',
              progress: 0.0,
              speedLabel: '已暂停',
              isCompleted: false,
              isPaused: true,
              posterSeed: 4,
              status: 'PAUSED',
              cdnUrls: const ['https://example.com/embed/q'],
              sourceId: 'video.refresh',
              phase: DownloadTaskPhase.paused,
            ),
          ],
        );
        final source = _RefreshableVideoSource(
          id: 'video.refresh',
          resolver: _CallbackResolver((_, _) async => throw errorToThrow),
          onDetail: (id) async =>
              _makeVideo(id, lines: const ['https://example.com/embed/never']),
        );

        final container = ProviderContainer(
          overrides: [
            downloadsRepositoryProvider.overrideWithValue(repo),
            liveNetworkModeProvider.overrideWithValue(true),
            storagePathsProvider.overrideWithValue(_testPaths(dir)),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([source]),
            ),
            multiNodeDownloaderProvider.overrideWithValue(
              _RecordingFakeDownloader(),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
            ),
          ],
        );
        addTearDown(container.dispose);

        final store = container.read(downloadsStoreProvider.notifier);
        store.togglePause('rf_cf');
        await _waitUntil(() {
          final t = container
              .read(downloadsStoreProvider)
              .tasks
              .firstWhere((e) => e.videoId == 'rf_cf');
          return t.isError;
        });
        expect(source.detailCallCount, 0);
        expect(
          container.read(downloadsStoreProvider).pendingChallenge?.videoId,
          'rf_cf',
        );
        expect(
          container
              .read(downloadsStoreProvider)
              .tasks
              .firstWhere((e) => e.videoId == 'rf_cf')
              .errorMessage,
          '需人机验证',
        );

        errorToThrow = const JsPluginCircuitOpenException(
          pluginId: 'video.refresh',
          failureCount: 3,
        );
        store.togglePause('rf_q');
        await _waitUntil(() {
          final t = container
              .read(downloadsStoreProvider)
              .tasks
              .firstWhere((e) => e.videoId == 'rf_q');
          return t.isError;
        });
        expect(source.detailCallCount, 0);
        expect(
          container
              .read(downloadsStoreProvider)
              .tasks
              .firstWhere((e) => e.videoId == 'rf_q')
              .errorMessage,
          '插件已熔断',
        );
      },
    );

    test(
      'addDownload (forceRefresh=false) does not trigger fallback getVideoDetail',
      () async {
        final dir = Directory.systemTemp.createTempSync('zako_rf_noforce_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        final source = _RefreshableVideoSource(
          id: 'video.refresh',
          resolver: _CallbackResolver((_, _) async => null),
          onDetail: (id) async =>
              _makeVideo(id, lines: const ['https://example.com/embed/fresh']),
        );

        final container = ProviderContainer(
          overrides: [
            downloadsRepositoryProvider.overrideWithValue(
              InMemoryDownloadsRepository(seedTasks: const []),
            ),
            liveNetworkModeProvider.overrideWithValue(true),
            storagePathsProvider.overrideWithValue(_testPaths(dir)),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([source]),
            ),
            multiNodeDownloaderProvider.overrideWithValue(
              _RecordingFakeDownloader(),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(downloadsStoreProvider.notifier).addDownload(
          _makeVideo('rf_add', lines: const ['https://example.com/embed/old']),
        );
        await _waitUntil(() {
          final t = container.read(downloadsStoreProvider).tasks.single;
          return t.isError;
        });

        expect(source.detailCallCount, 0);
        expect(
          container.read(downloadsStoreProvider).tasks.single.errorMessage,
          '解析失败（无可用线路）',
        );
      },
    );
  });
}
