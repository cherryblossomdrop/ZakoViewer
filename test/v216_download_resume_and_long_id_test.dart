import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

class _StubAlphaSource extends VideoDataSource {
  @override
  String get id => 'mock_alpha';
  @override
  String get displayName => 'Mock Alpha';
  @override
  Map<String, String> get defaultStreamHeaders => const {'Referer': 'https://alpha.example/'};
  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async => const [];
  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1, String order = '', String keyword = '',
    String channel = '', String tags = '', int limit = 20, CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async => null;
  @override
  Future<VideoPageResult> searchVideos(String keyword, {int page = 1, CancelToken? cancelToken}) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

class _CountingHlsResolver implements StreamLineResolver {
  _CountingHlsResolver(this.onResolve);
  final Future<ResolvedStreamResult?> Function(VideoStreamLine, CancelToken?, bool) onResolve;
  final List<bool> forceRefreshCalls = [];
  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;
  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) {
    forceRefreshCalls.add(forceRefresh);
    return onResolve(line, cancelToken, forceRefresh);
  }
}

class _StubHlsSource extends VideoDataSource {
  _StubHlsSource(this.resolver);
  final StreamLineResolver resolver;
  @override
  String get id => 'mock_hls';
  @override
  String get displayName => 'Mock HLS';
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('mhls_');
  @override
  StreamLineResolver? get streamResolver => resolver;
  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async => const [];
  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1, String order = '', String keyword = '',
    String channel = '', String tags = '', int limit = 20, CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async => null;
  @override
  Future<VideoPageResult> searchVideos(String keyword, {int page = 1, CancelToken? cancelToken}) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

Future<void> _waitUntil(bool Function() predicate, {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  throw TimeoutException('Condition not met within $timeout');
}

VideoItem _makeHlsVideo(String id, String embedUrl) => VideoItem(
  id: id, title: 'Mock HLS Resume Test', barcode: id, author: 'Tester',
  viewsCount: 100, viewsLabel: '100', publishDate: '2026-12-14', timestampDaysAgo: 0,
  duration: '10:00', sizeLabel: '100 MB', resolution: '1080P', category: '推荐',
  tags: const [], company: 'Studio', series: '', isVip: false, posterSeed: 1,
  namedLines: [VideoStreamLine(name: 'STREAM 1', url: embedUrl, isEmbed: true)],
  sourceId: 'mock_hls',
);

AppStoragePaths _makePaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'),
  logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  defaultDownloadsDir: path.join(dir.path, 'downloads'),
);

void main() {
  group('1. Plugin download pause/resume & retry sourceId + HLS reuse', () {
    test('preserves sourceId=mock_hls across activeSource=mock_alpha & restart, refreshes token, and reuses segments', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hls_resume_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });

      final segBytes = [
        for (var i = 0; i < 4; i++)
          Uint8List.fromList(List.generate(12 * 1024, (j) => (i * 41 + j) % 251)),
      ];
      final segHits = <int, int>{0: 0, 1: 0, 2: 0, 3: 0};
      final firstTwoReady = Completer<void>();
      final releaseRemaining = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((req) async {
        final p = req.uri.path;
        if (p == '/master.m3u8') {
          final tok = req.uri.queryParameters['tok'] ?? 'v1';
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000\n/media.m3u8?tok=$tok\n');
          await req.response.close();
        } else if (p == '/media.m3u8') {
          final tok = req.uri.queryParameters['tok'] ?? 'v1';
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write(
              '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:0\n'
              '#EXTINF:5.0,\n/seg_0.ts?tok=$tok\n#EXTINF:5.0,\n/seg_1.ts?tok=$tok\n'
              '#EXTINF:5.0,\n/seg_2.ts?tok=$tok\n#EXTINF:5.0,\n/seg_3.ts?tok=$tok\n#EXT-X-ENDLIST\n',
            );
          await req.response.close();
        } else if (p.startsWith('/seg_') && p.endsWith('.ts')) {
          final idx = int.parse(p.substring(5, 6));
          if (idx >= 2 && !releaseRemaining.isCompleted) {
            await releaseRemaining.future;
            if (req.uri.queryParameters['tok'] == 'v1') {
              req.response.statusCode = 499;
              await req.response.close();
              return;
            }
          }
          segHits[idx] = (segHits[idx] ?? 0) + 1;
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'video/mp2t')
            ..add(segBytes[idx]);
          await req.response.close();
          if (segHits[0]! >= 1 && segHits[1]! >= 1 && !firstTwoReady.isCompleted) {
            firstTwoReady.complete();
          }
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      });

      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final paths = _makePaths(dir);
      final prefsStore = InMemoryAppPreferencesStore(
        const AppPreferencesSnapshot(
          settings: AppSettingsState(activeSourceId: 'mock_alpha', downloadThreads: 1),
        ),
      );

      var resolveRound = 0;
      final resolver = _CountingHlsResolver((line, cancelToken, forceRefresh) async {
        resolveRound++;
        return ResolvedStreamResult(
          url: '$baseUrl/master.m3u8?tok=v$resolveRound',
          headers: const {'User-Agent': 'ZakoTestUA/1.0', 'Referer': 'https://embed.example/', 'Origin': 'https://embed.example'},
        );
      });

      final videoId = 'mhls_b64_${base64Url.encode(utf8.encode('https://media.example.com/sample/'))}';
      final container1 = ProviderContainer(
        overrides: [
          zakoDatabaseProvider.overrideWithValue(db),
          downloadsRepositoryProvider.overrideWithValue(DriftDownloadsRepository(db)),
          appPreferencesStoreProvider.overrideWithValue(prefsStore),
          liveNetworkModeProvider.overrideWithValue(true),
          storagePathsProvider.overrideWithValue(paths),
          multiNodeDownloaderProvider.overrideWith(
            (ref) {
              final dl = MultiNodeDownloader(
                downloadDio: ref.watch(networkClientsProvider).downloadDio,
                allowLoopbackForTest: true,
                onLog: (level, tag, msg) => ref.read(logsProvider.notifier).appendLog(level.label, tag, msg),
              );
              ref.onDispose(dl.cancelAll);
              return dl;
            },
          ),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([_StubAlphaSource(), _StubHlsSource(resolver)]),
          ),
        ],
      );

      final store1 = container1.read(downloadsStoreProvider.notifier);
      expect(container1.read(settingsProvider).activeSourceId, 'mock_alpha');
      store1.addDownload(_makeHlsVideo(videoId, 'https://media.example.com/embed/?id=test123'));
      await firstTwoReady.future;
      await Future<void>.delayed(const Duration(milliseconds: 120));

      store1.togglePause(videoId);
      await _waitUntil(() {
        final t = container1.read(downloadsStoreProvider).tasks.firstOrNull;
        return t != null && t.isPaused && t.status == 'PAUSED';
      });
      await Future<void>.delayed(const Duration(milliseconds: 150));
      container1.dispose();

      final container2 = ProviderContainer(
        overrides: [
          zakoDatabaseProvider.overrideWithValue(db),
          downloadsRepositoryProvider.overrideWithValue(DriftDownloadsRepository(db)),
          appPreferencesStoreProvider.overrideWithValue(prefsStore),
          liveNetworkModeProvider.overrideWithValue(true),
          storagePathsProvider.overrideWithValue(paths),
          multiNodeDownloaderProvider.overrideWith(
            (ref) {
              final dl = MultiNodeDownloader(
                downloadDio: ref.watch(networkClientsProvider).downloadDio,
                allowLoopbackForTest: true,
                onLog: (level, tag, msg) => ref.read(logsProvider.notifier).appendLog(level.label, tag, msg),
              );
              ref.onDispose(dl.cancelAll);
              return dl;
            },
          ),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([_StubAlphaSource(), _StubHlsSource(resolver)]),
          ),
        ],
      );
      addTearDown(container2.dispose);

      await _waitUntil(() => container2.read(downloadsStoreProvider).tasks.isNotEmpty);
      final reloaded = container2.read(downloadsStoreProvider).tasks.first;
      expect(reloaded.sourceId, 'mock_hls');
      expect(reloaded.isPaused, isTrue);

      final resumedSnapshots = <int>[];
      container2.listen(
        downloadsStoreProvider,
        (_, next) {
          final t = next.tasks.firstOrNull;
          if (t != null && !t.isPaused && t.downloadedBytes > 0) {
            resumedSnapshots.add(t.downloadedBytes);
          }
        },
      );

      releaseRemaining.complete();
      container2.read(downloadsStoreProvider.notifier).togglePause(videoId);
      await _waitUntil(() {
        final t = container2.read(downloadsStoreProvider).tasks.firstOrNull;
        return t != null && (t.isCompleted || t.isError);
      });

      final done = container2.read(downloadsStoreProvider).tasks.first;
      expect(done.isCompleted, isTrue, reason: 'status=${done.status}, err=${done.errorMessage}');
      expect(done.sourceId, 'mock_hls');
      expect(resolver.forceRefreshCalls, [false, true]);
      expect(segHits[0], 1);
      expect(segHits[1], 1);
      expect(segHits[2], 1);
      expect(segHits[3], 1);
      expect(resumedSnapshots.first, greaterThanOrEqualTo(segBytes[0].length + segBytes[1].length));

      final dlLogs = container2.read(logsProvider)
          .where((l) => l.tag == 'DownloadsStore' && l.message.contains('Starting download'))
          .map((l) => l.message)
          .toList();
      expect(dlLogs.single, contains('sourceId=mock_hls'));
      expect(dlLogs.single, contains('stream=hls'));
      expect(dlLogs.single, isNot(contains('sourceId=mock_alpha')));

      final hlsPlanLog = container2.read(logsProvider)
          .where((l) => l.tag == 'HlsStreamDownloader' && l.message.contains('HLS plan ready'))
          .single.message;
      expect(hlsPlanLog, contains('resumedSegments=2'));
      expect(await File(done.savePath).readAsBytes(), [for (final s in segBytes) ...s]);
    });

    test('preserves partial HLS segments on transient playlist HTML failure and completes on retry', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hls_retry_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });

      final seg0 = Uint8List.fromList(List.filled(20 * 1024, 0x11));
      final seg1 = Uint8List.fromList(List.filled(20 * 1024, 0x22));
      var seg0Hits = 0;
      var returnHtmlPlaylist = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((req) async {
        switch (req.uri.path) {
          case '/bad.m3u8':
            if (returnHtmlPlaylist) {
              req.response
                ..statusCode = 200
                ..headers.set('content-type', 'text/html; charset=utf-8')
                ..write('<html>Expired token</html>');
            } else {
              req.response
                ..statusCode = 200
                ..headers.set('content-type', 'application/vnd.apple.mpegurl')
                ..write('#EXTM3U\n#EXTINF:5.0,\n/seg0.ts\n#EXTINF:5.0,\n/seg1.ts\n#EXT-X-ENDLIST\n');
            }
          case '/seg0.ts':
            seg0Hits++;
            req.response..statusCode = 200..add(seg0);
          case '/seg1.ts':
            req.response..statusCode = 200..add(seg1);
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final outFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_retry_vid.mp4')),
        videoId: 'mhls_retry_vid',
      );
      final tmpDir = resolveHlsTempDirectory(outFile, videoId: 'mhls_retry_vid');
      await tmpDir.create(recursive: true);
      await File(path.join(tmpDir.path, 'seg_000000.bin')).writeAsBytes(seg0);

      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      await db.downloadDao.insertOrUpdate(
        DownloadEntity(
          videoId: 'mhls_retry_vid', title: 'Retry Test', savePath: '${outFile.path}.part',
          status: DownloadEntity.statusFailed, errorMessage: '链接返回无效网页', createdAt: 1000,
          cdnUrlsJson: '["https://media.example.com/embed/?id=retry"]', sourceId: '',
        ),
      );

      var resolveCount = 0;
      final resolver = _CountingHlsResolver((line, cancelToken, forceRefresh) async {
        resolveCount++;
        returnHtmlPlaylist = resolveCount == 1;
        return ResolvedStreamResult(
          url: '$baseUrl/bad.m3u8?try=$resolveCount',
          headers: const {'Referer': 'https://embed.example/'},
        );
      });

      final container = ProviderContainer(
        overrides: [
          zakoDatabaseProvider.overrideWithValue(db),
          downloadsRepositoryProvider.overrideWithValue(DriftDownloadsRepository(db)),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(settings: AppSettingsState(activeSourceId: 'mock_alpha')),
            ),
          ),
          liveNetworkModeProvider.overrideWithValue(true),
          storagePathsProvider.overrideWithValue(_makePaths(dir)),
          multiNodeDownloaderProvider.overrideWith(
            (ref) {
              final dl = MultiNodeDownloader(
                downloadDio: ref.watch(networkClientsProvider).downloadDio,
                allowLoopbackForTest: true,
                onLog: (level, tag, msg) => ref.read(logsProvider.notifier).appendLog(level.label, tag, msg),
              );
              ref.onDispose(dl.cancelAll);
              return dl;
            },
          ),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([_StubAlphaSource(), _StubHlsSource(resolver)]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.isNotEmpty);
      expect(container.read(downloadsStoreProvider).tasks.first.sourceId, isEmpty);

      container.read(downloadsStoreProvider.notifier).togglePause('mhls_retry_vid');
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.first.isError);
      expect(container.read(downloadsStoreProvider).tasks.first.sourceId, 'mock_hls');
      expect(await File(path.join(tmpDir.path, 'seg_000000.bin')).exists(), isTrue);

      container.read(downloadsStoreProvider.notifier).togglePause('mhls_retry_vid');
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.first.isCompleted);

      expect(resolver.forceRefreshCalls, [true, true]);
      expect(seg0Hits, 0);
      expect(await outFile.readAsBytes(), [...seg0, ...seg1]);
    });
  });

  group('2. Overlong 300-char videoId safe filenames (<120B) & zero FileSystemException', () {
    test('CoverCacheManager keeps short IDs unchanged, hashes 300-char IDs, and avoids uncaught errors', () async {
      final dir = await Directory.systemTemp.createTemp('zako_cover_long_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });

      final longIdA = 'mhls_b64_${'A' * 291}';
      final longIdB = 'mhls_b64_${'A' * 290}B';
      expect(longIdA.length, 300);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final payload = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
      server.listen((req) async {
        req.response..statusCode = 200..headers.set('content-type', 'image/jpeg')..add(payload);
        await req.response.close();
      });

      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final manager = CoverCacheManager(
        cacheDir: path.join(dir.path, 'cache'),
        coverDio: dio,
        allowLoopbackForTest: true,
      );

      expect(path.basename(manager.getCoverFile('123456').path), '123456.jpg');
      expect(path.basename(manager.getCoverFile('mhls_short_slug').path), 'mhls_short_slug.jpg');

      final longFileA = manager.getCoverFile(longIdA);
      final longFileB = manager.getCoverFile(longIdB);
      expect(path.basename(longFileA.path).length, lessThan(120));
      expect('${path.basename(longFileA.path)}.tmp'.length, lessThan(120));
      expect(longFileA.path, isNot(longFileB.path));

      final saved = await manager.ensureCoverPersisted(longIdA, 'http://127.0.0.1:${server.port}/cover.jpg');
      expect(saved, isNotNull);
      expect(await saved!.readAsBytes(), payload);
      expect((await manager.findExistingCover(longIdA))?.path, saved.path);

      final blockerFile = File(path.join(dir.path, 'not_a_dir'));
      await blockerFile.writeAsString('block');
      final badManager = CoverCacheManager(
        cacheDir: blockerFile.path,
        coverDio: dio,
        allowLoopbackForTest: true,
      );
      Object? uncaught;
      await runZonedGuarded(
        () async => expect(await badManager.ensureCoverPersisted(longIdA, 'http://127.0.0.1:${server.port}/cover.jpg'), isNull),
        (err, _) => uncaught = err,
      );
      expect(uncaught, isNull);
    });

    test('Direct Range & HLS downloaders normalize 300-char videoId paths (<120B) with zero FileSystemException', () async {
      final dir = await Directory.systemTemp.createTemp('zako_dl_long_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });

      final longId = 'mhls_b64_${'X' * 291}';
      expect(longId.length, 300);

      final targetPath = resolveDownloadTargetPath(
        customDownloadDir: '', cacheDir: path.join(dir.path, 'cache'),
        defaultDownloadsDir: path.join(dir.path, 'downloads'), fileKey: longId,
      );
      expect(path.basename(targetPath).length, lessThan(120));

      final rawLongOut = File(path.join(dir.path, 'downloads', '$longId.mp4'));
      expect(path.basename(resolveSafeDownloadFile(rawLongOut, videoId: longId).path).length, lessThan(120));
      expect(path.basename(resolveHlsTempDirectory(rawLongOut, videoId: longId).path).length, lessThan(120));

      final shortOut = File(path.join(dir.path, 'downloads', 'vid_12345.mp4'));
      expect(resolveSafeDownloadFile(shortOut, videoId: '12345').path, shortOut.path);

      final directPayload = Uint8List.fromList(List.generate(64 * 1024, (i) => i % 251));
      final hlsSeg = Uint8List.fromList(List.generate(40 * 1024, (i) => (i + 7) % 251));

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/direct.mp4') {
          final range = req.headers.value('range');
          if (req.method == 'HEAD') {
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'video/mp4')
              ..headers.set('accept-ranges', 'bytes')
              ..headers.set('content-length', directPayload.length);
          } else if (range != null && range.startsWith('bytes=')) {
            final parts = range.substring(6).split('-');
            final start = int.parse(parts[0]);
            final end = parts[1].isEmpty ? directPayload.length - 1 : int.parse(parts[1]);
            req.response
              ..statusCode = 206
              ..headers.set('content-type', 'video/mp4')
              ..headers.set('content-range', 'bytes $start-$end/${directPayload.length}')
              ..headers.set('content-length', end - start + 1)
              ..add(directPayload.sublist(start, end + 1));
          } else {
            req.response..statusCode = 200..headers.set('content-type', 'video/mp4')..add(directPayload);
          }
        } else if (req.uri.path == '/long.m3u8') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXTINF:5.0,\n/long_seg.ts\n#EXT-X-ENDLIST\n');
        } else if (req.uri.path == '/long_seg.ts') {
          req.response..statusCode = 200..add(hlsSeg);
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final dio = Dio(BaseOptions(validateStatus: (s) => s != null && s < 500));
      addTearDown(() => dio.close(force: true));
      final downloader = MultiNodeDownloader(
        downloadDio: dio,
        allowLoopbackForTest: true,
      );
      final base = 'http://127.0.0.1:${server.port}';

      File? directCompleted;
      await downloader.startDownload(
        videoId: longId, title: 'Long Direct', cdnUrls: ['$base/direct.mp4'],
        outputFile: rawLongOut, threadCount: 2,
        onProgress: (_, _, _, _) {}, onComplete: (f) => directCompleted = f,
        onError: (e) => fail('Direct long ID download failed: $e'),
      );
      expect(directCompleted, isNotNull);
      expect(path.basename(directCompleted!.path).length, lessThan(120));
      expect(await directCompleted!.readAsBytes(), directPayload);

      File? hlsCompleted;
      await downloader.startDownload(
        videoId: longId, title: 'Long HLS', cdnUrls: ['$base/long.m3u8'],
        outputFile: File(path.join(dir.path, 'downloads', '${longId}_hls.mp4')), threadCount: 2,
        onProgress: (_, _, _, _) {}, onComplete: (f) => hlsCompleted = f,
        onError: (e) => fail('HLS long ID download failed: $e'),
      );
      expect(hlsCompleted, isNotNull);
      expect(path.basename(hlsCompleted!.path).length, lessThan(120));
      expect(await hlsCompleted!.readAsBytes(), hlsSeg);
    });
  });
}
