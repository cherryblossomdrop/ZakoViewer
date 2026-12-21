import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:zako_viewer/data/repositories/src/download_line_backoff.dart';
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

VideoItem _makeVideo(String id, List<String> lines) => VideoItem(
  id: id,
  title: 'Failover $id',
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
      VideoStreamLine(name: 'STREAM ${i + 1}', url: lines[i], isEmbed: true),
  ],
  sourceId: 'video.failover',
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

class _MapResolver implements StreamLineResolver {
  _MapResolver(this._onResolve);

  final Future<ResolvedStreamResult?> Function(
    VideoStreamLine line,
    bool forceRefresh,
  )
  _onResolve;
  final List<String> calledUrls = [];

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) {
    calledUrls.add(line.url);
    return _onResolve(line, forceRefresh);
  }
}

class _FailoverSource extends VideoDataSource {
  _FailoverSource({required this._resolver, this._onDetail});

  final StreamLineResolver _resolver;
  final Future<VideoItem?> Function(String videoId)? _onDetail;
  int detailCallCount = 0;

  @override
  String get id => 'video.failover';

  @override
  String get displayName => 'Failover Source';

  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('fo_');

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
    return _onDetail?.call(id);
  }

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
}

class _ScriptedDownloader extends MultiNodeDownloader {
  _ScriptedDownloader(this._onStart) : super(downloadDio: Dio());

  final Future<void> Function(
    String url,
    File outputFile,
    void Function(int downloaded, int total, int speedBps, int activeNodes)
    onProgress,
    void Function(File file) onComplete,
    void Function(Object error) onError,
  )
  _onStart;
  final List<String> startedUrls = [];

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
    required void Function(int, int, int, int) onProgress,
    required void Function(File) onComplete,
    required void Function(Object) onError,
  }) async {
    final first = cdnUrls.first;
    startedUrls.add(first);
    await _onStart(first, outputFile, onProgress, onComplete, onError);
  }

  @override
  void pauseDownload(String videoId) {}
}

DioException _httpError(int status, String url, {String? contentType}) {
  final req = RequestOptions(path: url);
  final headers = Headers();
  if (contentType != null) headers.set('content-type', contentType);
  return DioException.badResponse(
    statusCode: status,
    requestOptions: req,
    response: Response(
      requestOptions: req,
      statusCode: status,
      headers: headers,
    ),
  );
}

ProviderContainer _makeContainer({
  required Directory dir,
  required _FailoverSource source,
  required MultiNodeDownloader downloader,
  List<DownloadTask> seedTasks = const [],
}) => ProviderContainer(
  overrides: [
    downloadsRepositoryProvider.overrideWithValue(
      InMemoryDownloadsRepository(seedTasks: seedTasks),
    ),
    liveNetworkModeProvider.overrideWithValue(true),
    storagePathsProvider.overrideWithValue(_testPaths(dir)),
    dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
    multiNodeDownloaderProvider.overrideWithValue(downloader),
    appPreferencesStoreProvider.overrideWithValue(
      InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
    ),
  ],
);

void main() {
  group('DownloadLineBackoffTracker & error classifier', () {
    test('expires entries after TTL and resets when all lines excluded', () {
      var now = DateTime.utc(2026, 12, 20, 12, 0, 0);
      final tracker = DownloadLineBackoffTracker(
        ttl: const Duration(minutes: 5),
        clock: () => now,
      );
      const lines = [
        VideoStreamLine(name: 'STREAM 1', url: 'https://Example.COM/a#frag'),
        VideoStreamLine(name: 'STREAM 2', url: 'https://example.com/b'),
      ];

      tracker.recordFailure(
        't1',
        lineName: 'STREAM 1',
        candidateUrl: 'https://example.com/a',
      );
      final first = tracker.filterCandidates('t1', lines);
      expect(first.resetAll, isFalse);
      expect(first.eligible.map((e) => e.name), ['STREAM 2']);
      expect(first.excluded.map((e) => e.name), ['STREAM 1']);

      tracker.recordFailure(
        't1',
        lineName: 'STREAM 2',
        candidateUrl: 'https://example.com/b',
      );
      final allReset = tracker.filterCandidates('t1', lines);
      expect(allReset.resetAll, isTrue);
      expect(allReset.eligible.length, 2);

      tracker.recordFailure(
        't1',
        lineName: 'STREAM 1',
        candidateUrl: 'https://example.com/a',
      );
      now = now.add(const Duration(minutes: 5, seconds: 1));
      final afterTtl = tracker.filterCandidates('t1', lines);
      expect(afterTtl.excluded, isEmpty);
      expect(afterTtl.eligible.length, 2);
    });

    test('classifies 403/404/410 and HTML pages while excluding security errors', () {
      expect(isFailoverEligibleDownloadError(_httpError(403, 'https://example.com/a')), isTrue);
      expect(isFailoverEligibleDownloadError(_httpError(404, 'https://example.com/a')), isTrue);
      expect(isFailoverEligibleDownloadError(_httpError(410, 'https://example.com/a')), isTrue);
      expect(
        isFailoverEligibleDownloadError(
          _httpError(200, 'https://example.com/a', contentType: 'text/html; charset=utf-8'),
        ),
        isTrue,
      );
      expect(
        isFailoverEligibleDownloadError(
          const InvalidDownloadContentException('链接返回无效网页', detail: 'ct=text/html'),
        ),
        isTrue,
      );
      expect(
        isFailoverEligibleDownloadError(
          const CloudflareChallengeException(
            sourceId: 'video.failover',
            targetUrl: 'https://example.com/cf',
          ),
        ),
        isFalse,
      );
      expect(
        isFailoverEligibleDownloadError(
          const JsSandboxException(code: 'PLUGIN_QUARANTINED', message: 'quarantined'),
        ),
        isFalse,
      );
      expect(
        isFailoverEligibleDownloadError(
          const JsSandboxException(code: 'EXECUTOR_QUARANTINED', message: 'crashed'),
        ),
        isFalse,
      );
    });
  });

  group('DownloadsStore automatic line backoff & failover', () {
    test('fast bad line (403) does not starve slow healthy line (200) via loopback server', () async {
      final dir = Directory.systemTemp.createTempSync('zako_fo_fastbad_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final payload = Uint8List.fromList(List.generate(48 * 1024, (i) => i % 251));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var badHits = 0;
      var goodHits = 0;
      var badResolveStarts = 0;
      final lineOrder = <String>[];
      server.listen((req) async {
        if (req.uri.path == '/bad.mp4') {
          badHits++;
          if (req.method == 'HEAD') badResolveStarts++;
          lineOrder.add('bad:${req.method}');
          req.response.statusCode = 403;
          await req.response.close();
          return;
        }
        if (req.uri.path == '/good.mp4') {
          goodHits++;
          lineOrder.add('good:${req.method}');
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'video/mp4')
            ..headers.set(HttpHeaders.contentLengthHeader, '${payload.length}');
          if (req.method != 'HEAD') req.response.add(payload);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      final resolver = _MapResolver((line, _) async {
        if (line.url.endsWith('/a')) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return ResolvedStreamResult(url: '$baseUrl/bad.mp4');
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return ResolvedStreamResult(url: '$baseUrl/good.mp4');
      });
      final source = _FailoverSource(resolver: resolver);
      final dl = MultiNodeDownloader(
        downloadDio: Dio(),
        allowLoopbackForTest: true,
        minValidBytes: 32 * 1024,
      );
      addTearDown(dl.cancelAll);
      final container = _makeContainer(dir: dir, source: source, downloader: dl);
      addTearDown(container.dispose);

      container.read(downloadsStoreProvider.notifier).addDownload(
        _makeVideo('fo_fastbad', const ['https://example.com/embed/a', 'https://example.com/embed/b']),
      );
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.single.isCompleted);

      final done = container.read(downloadsStoreProvider).tasks.single;
      expect(done.isCompleted, isTrue);
      // probeServer sends HEAD + optional Range 0-0 GET fallback once per launch.
      expect(badResolveStarts, 1);
      expect(badHits, lessThanOrEqualTo(2));
      expect(goodHits, greaterThanOrEqualTo(1));
      expect(
        lineOrder.lastIndexWhere((e) => e.startsWith('bad:')),
        lessThan(lineOrder.indexWhere((e) => e.startsWith('good:'))),
      );
      expect(await File(done.savePath).readAsBytes(), payload);
      final logs = container.read(logsProvider).map((r) => r.message).join('\n');
      expect(logs, contains('excludedLine=STREAM 1'));
      expect(logs, contains('remainingCandidates=1'));
    });

    test('chains multi-line auto-backoff (403 -> 403 -> HTML/404 -> 200) and honors cap=3 across manual retry', () async {
      final dir = Directory.systemTemp.createTempSync('zako_fo_multi_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final resolver = _MapResolver((line, _) async {
        final suffix = line.url.split('/').last;
        return ResolvedStreamResult(url: 'https://cdn.example.com/stream/$suffix.m3u8');
      });
      final source = _FailoverSource(resolver: resolver);
      final downloader = _ScriptedDownloader((url, outFile, _, onComplete, onError) async {
        if (url.endsWith('/1.m3u8') || url.endsWith('/2.m3u8') || url.endsWith('/3.m3u8')) {
          onError(_httpError(403, url));
          return;
        }
        if (url.endsWith('/4.m3u8')) {
          onError(const InvalidDownloadContentException('链接返回无效网页', detail: 'ct=text/html'));
          return;
        }
        outFile.parent.createSync(recursive: true);
        outFile.writeAsBytesSync(const [1, 2, 3, 4]);
        onComplete(outFile);
      });
      final container = _makeContainer(dir: dir, source: source, downloader: downloader);
      addTearDown(container.dispose);

      // 3-line chain finishes in a single addDownload click.
      container.read(downloadsStoreProvider.notifier).addDownload(
        _makeVideo('fo_three', const [
          'https://example.com/embed/1',
          'https://example.com/embed/2',
          'https://example.com/embed/5',
        ]),
      );
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_three').isCompleted);
      expect(downloader.startedUrls, [
        'https://cdn.example.com/stream/1.m3u8',
        'https://cdn.example.com/stream/2.m3u8',
        'https://cdn.example.com/stream/5.m3u8',
      ]);

      // 5-line chain stops after cap=3 switches, then manual retry skips 1..4 and hits 5.
      downloader.startedUrls.clear();
      container.read(downloadsStoreProvider.notifier).addDownload(
        _makeVideo('fo_cap', const [
          'https://example.com/embed/1',
          'https://example.com/embed/2',
          'https://example.com/embed/3',
          'https://example.com/embed/4',
          'https://example.com/embed/5',
        ]),
      );
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_cap').isError);
      expect(downloader.startedUrls.length, 4);

      downloader.startedUrls.clear();
      container.read(downloadsStoreProvider.notifier).togglePause('fo_cap');
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_cap').isCompleted);
      expect(downloader.startedUrls, ['https://cdn.example.com/stream/5.m3u8']);
    });

    test('all candidates 403 triggers 1x detail refresh, clears backoff on failure, and re-probes cleanly on manual retry', () async {
      final dir = Directory.systemTemp.createTempSync('zako_fo_all403_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      var failAll = true;
      var returnFreshLine = false;
      final resolver = _MapResolver((line, _) async {
        final suffix = line.url.split('/').last;
        return ResolvedStreamResult(url: 'https://cdn.example.com/all/$suffix.m3u8');
      });
      final source = _FailoverSource(
        resolver: resolver,
        onDetail: (id) async => returnFreshLine
            ? _makeVideo(id, const ['https://example.com/embed/fresh'])
            : _makeVideo(id, const ['https://example.com/embed/a', 'https://example.com/embed/b']),
      );
      final downloader = _ScriptedDownloader((url, outFile, _, onComplete, onError) async {
        if (failAll && !url.endsWith('/fresh.m3u8')) {
          onError(_httpError(403, url));
          return;
        }
        outFile.parent.createSync(recursive: true);
        outFile.writeAsBytesSync(const [7, 8, 9]);
        onComplete(outFile);
      });
      final container = _makeContainer(dir: dir, source: source, downloader: downloader);
      addTearDown(container.dispose);

      // Subcase A: all fail and detail has no newer URL -> terminal FAILED + backoff cleared.
      container.read(downloadsStoreProvider.notifier).addDownload(
        _makeVideo('fo_exhaust', const ['https://example.com/embed/a', 'https://example.com/embed/b']),
      );
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_exhaust').isError);
      final failed = container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_exhaust');
      expect(failed.errorMessage, '链接已失效');
      expect(source.detailCallCount, 1);

      // Flip server back to healthy and retry manually -> starts fresh without stuck exclusions.
      failAll = false;
      container.read(downloadsStoreProvider.notifier).togglePause('fo_exhaust');
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_exhaust').isCompleted);

      // Subcase B: all fail -> 1x detail returns fresh healthy line -> succeeds in same round.
      failAll = true;
      returnFreshLine = true;
      source.detailCallCount = 0;
      container.read(downloadsStoreProvider.notifier).addDownload(
        _makeVideo('fo_detail_ok', const ['https://example.com/embed/a', 'https://example.com/embed/b']),
      );
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_detail_ok').isCompleted);
      expect(source.detailCallCount, 1);
      expect(
        container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == 'fo_detail_ok').cdnUrls,
        ['https://example.com/embed/fresh'],
      );
    });

    test('short-circuits PLUGIN_QUARANTINED, EXECUTOR_QUARANTINED, and CloudflareChallengeException without blind retries', () async {
      final dir = Directory.systemTemp.createTempSync('zako_fo_short_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final scenarios = <({String id, Object err, String expectedMsg, bool expectChallenge})>[
        (
          id: 'fo_pq',
          err: const JsSandboxException(code: 'PLUGIN_QUARANTINED', message: 'plugin halted'),
          expectedMsg: '插件已熔断',
          expectChallenge: false,
        ),
        (
          id: 'fo_eq',
          err: const JsSandboxException(code: 'EXECUTOR_QUARANTINED', message: 'executor halted'),
          expectedMsg: '插件已熔断',
          expectChallenge: false,
        ),
        (
          id: 'fo_cf',
          err: const CloudflareChallengeException(
            sourceId: 'video.failover',
            targetUrl: 'https://example.com/cf',
            allowedDomains: ['example.com'],
          ),
          expectedMsg: '需人机验证',
          expectChallenge: true,
        ),
      ];

      for (final sc in scenarios) {
        final resolver = _MapResolver((line, _) async {
          final suffix = line.url.split('/').last;
          return ResolvedStreamResult(url: 'https://cdn.example.com/s/$suffix.m3u8');
        });
        final source = _FailoverSource(resolver: resolver);
        final downloader = _ScriptedDownloader((url, _, _, _, onError) async {
          if (url.endsWith('/1.m3u8')) {
            onError(_httpError(403, url));
            return;
          }
          onError(sc.err);
        });
        final container = _makeContainer(dir: dir, source: source, downloader: downloader);
        try {
          container.read(downloadsStoreProvider.notifier).addDownload(
            _makeVideo(sc.id, const [
              'https://example.com/embed/1',
              'https://example.com/embed/2',
              'https://example.com/embed/3',
            ]),
          );
          await _waitUntil(() => container.read(downloadsStoreProvider).tasks.single.isError);
          final task = container.read(downloadsStoreProvider).tasks.single;
          expect(task.errorMessage, sc.expectedMsg);
          expect(downloader.startedUrls, [
            'https://cdn.example.com/s/1.m3u8',
            'https://cdn.example.com/s/2.m3u8',
          ]);
          expect(source.detailCallCount, 0);
          expect(
            container.read(downloadsStoreProvider).pendingChallenge != null,
            sc.expectChallenge,
          );
        } finally {
          container.dispose();
        }
      }
    });
  });
}
