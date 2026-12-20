import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

AppStoragePaths _makePaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'),
  logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  defaultDownloadsDir: path.join(dir.path, 'downloads'),
);

Override _loopbackDownloaderOverride() => multiNodeDownloaderProvider.overrideWith((ref) {
  final dl = MultiNodeDownloader(
    downloadDio: ref.watch(networkClientsProvider).downloadDio,
    allowLoopbackForTest: true,
  );
  ref.onDispose(dl.cancelAll);
  return dl;
});

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  throw TimeoutException('Condition not met within $timeout');
}

class _CallbackResolver implements StreamLineResolver {
  _CallbackResolver(this._onResolve);

  final Future<ResolvedStreamResult?> Function(
    VideoStreamLine line,
    CancelToken? cancelToken,
    bool forceRefresh,
  ) _onResolve;

  final List<bool> forceRefreshCalls = [];
  final List<CancelToken?> tokens = [];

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
    tokens.add(cancelToken);
    return _onResolve(line, cancelToken, forceRefresh);
  }
}

class _StubMultiQualitySource extends VideoDataSource {
  _StubMultiQualitySource(this._resolver);

  final StreamLineResolver _resolver;

  @override
  String get id => 'mock_beta';

  @override
  String get displayName => 'StubSource';

  @override
  bool get supportsQualitySelection => true;

  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('mb_');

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
  }) async => null;

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
}

VideoItem _makeVideo({
  required String id,
  required String sourceId,
  required List<VideoStreamLine> lines,
}) => VideoItem(
  id: id,
  title: 'Downloader Polish Test $id',
  barcode: id,
  author: 'Tester',
  viewsCount: 100,
  viewsLabel: '100',
  publishDate: '2026-12-14',
  timestampDaysAgo: 0,
  duration: '05:00',
  sizeLabel: '120 MB',
  resolution: '1080P',
  category: '推荐',
  tags: const [],
  company: 'Studio',
  series: '',
  isVip: false,
  posterSeed: 1,
  namedLines: lines,
  sourceId: sourceId,
);

void main() {
  group('1. Drift overlay protection & UI anti-flicker', () {
    test(
      'active download keeps live speed & phase when Drift pushes speedBps=0 snapshots',
      () async {
        final dir = await Directory.systemTemp.createTemp('zako_v218_overlay_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final releaseFinalChunk = Completer<void>();
        addTearDown(() {
          if (!releaseFinalChunk.isCompleted) releaseFinalChunk.complete();
        });
        final firstChunkSent = Completer<void>();
        final chunkBytes = Uint8List.fromList(List.filled(64 * 1024, 0x42));
        final tailBytes = Uint8List.fromList(List.filled(16 * 1024, 0x43));
        final totalLen = chunkBytes.length + tailBytes.length;

        server.listen((req) async {
          if (req.method == 'HEAD') {
            req.response.statusCode = 200;
            req.response.headers.set('content-type', 'video/mp4');
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              '$totalLen',
            );
            await req.response.close();
            return;
          }
          if (req.headers.value('range') == 'bytes=0-0') {
            req.response.statusCode = 206;
            req.response.headers.set('content-type', 'video/mp4');
            req.response.headers.set('content-range', 'bytes 0-0/$totalLen');
            req.response.add([chunkBytes.first]);
            await req.response.close();
            return;
          }
          req.response.statusCode = 206;
          req.response.headers.set('content-type', 'video/mp4');
          req.response.headers.set(
            'content-range',
            'bytes 0-${totalLen - 1}/$totalLen',
          );
          req.response.headers.set(HttpHeaders.contentLengthHeader, '$totalLen');
          req.response.add(chunkBytes);
          await req.response.flush();
          if (!firstChunkSent.isCompleted) firstChunkSent.complete();
          await releaseFinalChunk.future;
          req.response.add(tailBytes);
          await req.response.close();
        });

        final db = ZakoDatabase.inMemory();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            zakoDatabaseProvider.overrideWithValue(db),
            downloadsRepositoryProvider.overrideWithValue(
              DriftDownloadsRepository(db),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                const AppPreferencesSnapshot(
                  settings: AppSettingsState(downloadThreads: 1),
                ),
              ),
            ),
            liveNetworkModeProvider.overrideWithValue(true),
            storagePathsProvider.overrideWithValue(_makePaths(dir)),
            _loopbackDownloaderOverride(),
          ],
        );
        addTearDown(container.dispose);

        final observedWhileDownloading = <DownloadTask>[];
        container.listen(downloadsStoreProvider, (_, next) {
          final t = next.tasks.firstOrNull;
          if (t != null && t.phase == DownloadTaskPhase.downloading) {
            observedWhileDownloading.add(t);
          }
        });

        final store = container.read(downloadsStoreProvider.notifier);
        final url = 'http://127.0.0.1:${server.port}/stream.mp4';
        store.addDownload(
          _makeVideo(
            id: 'vid_overlay',
            sourceId: 'mock_alpha',
            lines: [VideoStreamLine(name: 'DIRECT', url: url)],
          ),
          selectedQualityUrl: url,
        );

        await firstChunkSent.future;
        await _waitUntil(() => observedWhileDownloading.isNotEmpty);

        // Simulate Drift watch emission carrying default speedBps=0 rows.
        for (var i = 0; i < 3; i++) {
          await db.downloadDao.insertOrUpdate(
            DownloadEntity(
              videoId: 'vid_overlay',
              title: 'Downloader Polish Test vid_overlay',
              savePath: path.join(dir.path, 'downloads', 'vid_overlay.mp4.part'),
              totalBytes: totalLen,
              downloadedBytes: chunkBytes.length,
              status: DownloadEntity.statusDownloading,
              speedBps: 0,
              createdAt: 1000,
              cdnUrlsJson: '["$url"]',
              sourceId: 'mock_alpha',
              quality: '1080P',
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }

        releaseFinalChunk.complete();
        await _waitUntil(() {
          final t = container.read(downloadsStoreProvider).tasks.firstOrNull;
          return t != null && t.isCompleted;
        });

        expect(observedWhileDownloading, isNotEmpty);
        for (final snap in observedWhileDownloading) {
          expect(snap.speedBytesPerSec, greaterThan(0));
          expect(snap.speedLabel, isNot('等待中'));
          expect(snap.speedLabel, isNot('排队等待'));
        }
      },
    );
  });

  group('2. HLS streaming bytes & smoothed speed', () {
    test(
      'reports incremental streaming bytes and non-zero smoothed speed before first segment finishes',
      () async {
        final dir = await Directory.systemTemp.createTemp('zako_v218_hls_stream_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final seg0Chunks = [
          for (var i = 0; i < 6; i++)
            Uint8List.fromList(List.filled(8 * 1024, 0x10 + i)),
        ];
        final seg1Bytes = Uint8List.fromList(List.filled(16 * 1024, 0x22));
        final seg0Completed = Completer<void>();

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          switch (req.uri.path) {
            case '/media.m3u8':
              req.response
                ..statusCode = 200
                ..headers.set('content-type', 'application/vnd.apple.mpegurl')
                ..write(
                  '#EXTM3U\n#EXTINF:5.0,\n/seg0.ts\n#EXTINF:5.0,\n/seg1.ts\n#EXT-X-ENDLIST\n',
                );
              await req.response.close();
            case '/seg0.ts':
              req.response
                ..statusCode = 200
                ..headers.set('content-type', 'video/mp2t');
              for (final chunk in seg0Chunks) {
                req.response.add(chunk);
                await req.response.flush();
                await Future<void>.delayed(const Duration(milliseconds: 90));
              }
              await req.response.close();
              if (!seg0Completed.isCompleted) seg0Completed.complete();
            case '/seg1.ts':
              req.response
                ..statusCode = 200
                ..headers.set('content-type', 'video/mp2t')
                ..add(seg1Bytes);
              await req.response.close();
            default:
              req.response.statusCode = 404;
              await req.response.close();
          }
        });

        final dio = Dio(BaseOptions(validateStatus: (s) => s != null && s < 500));
        addTearDown(() => dio.close(force: true));
        final downloader = MultiNodeDownloader(
          downloadDio: dio,
          allowLoopbackForTest: true,
        );
        final outFile = File(path.join(dir.path, 'hls_stream.mp4'));
        final progressBeforeSeg0Finish = <({int downloaded, int speedBps})>[];
        final completed = Completer<File>();

        await downloader.startDownload(
          videoId: 'mb_hls_stream',
          title: 'HLS Streaming Progress',
          cdnUrls: ['http://127.0.0.1:${server.port}/media.m3u8'],
          outputFile: outFile,
          threadCount: 1,
          sourceId: 'mock_beta',
          onProgress: (downloaded, total, speedBps, _) {
            if (!seg0Completed.isCompleted && downloaded > 0) {
              progressBeforeSeg0Finish.add((
                downloaded: downloaded,
                speedBps: speedBps,
              ));
            }
          },
          onComplete: (f) {
            if (!completed.isCompleted) completed.complete(f);
          },
          onError: (e) {
            if (!completed.isCompleted) completed.completeError(e);
          },
        );

        await completed.future;
        expect(progressBeforeSeg0Finish.length, greaterThanOrEqualTo(2));
        expect(
          progressBeforeSeg0Finish.any((p) => p.speedBps > 0),
          isTrue,
        );
        expect(
          progressBeforeSeg0Finish.last.downloaded,
          greaterThan(progressBeforeSeg0Finish.first.downloaded),
        );
      },
    );
  });

  group('3. Fast-win 6-candidate concurrent resolution', () {
    test(
      'DownloadsStoreNotifier and DownloadProbeService win in 50ms and cancel 5 hanging candidates',
      () async {
        final dir = await Directory.systemTemp.createTemp('zako_v218_fastwin_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final payload = Uint8List.fromList(List.filled(48 * 1024, 0x55));
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          if (req.uri.path == '/fast.mp4') {
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'video/mp4')
              ..headers.set(HttpHeaders.contentLengthHeader, '${payload.length}');
            if (req.method != 'HEAD') req.response.add(payload);
            await req.response.close();
          } else {
            req.response.statusCode = 404;
            await req.response.close();
          }
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final cancelledOthers = Completer<void>();
        var cancelledCount = 0;

        final resolver = _CallbackResolver((line, cancelToken, _) async {
          if (line.url.endsWith('/1')) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            return ResolvedStreamResult(
              url: '$baseUrl/fast.mp4',
              qualities: [
                StreamQualityOption(
                  id: '720p',
                  label: '720P',
                  url: '$baseUrl/fast.mp4',
                  height: 720,
                  estimatedBytes: payload.length,
                ),
              ],
            );
          }
          // Hang until race CancelToken fires.
          await cancelToken?.whenCancel;
          cancelledCount++;
          if (cancelledCount >= 2 && !cancelledOthers.isCompleted) {
            cancelledOthers.complete();
          }
          return null;
        });

        final db = ZakoDatabase.inMemory();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            zakoDatabaseProvider.overrideWithValue(db),
            downloadsRepositoryProvider.overrideWithValue(
              DriftDownloadsRepository(db),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(),
            ),
            liveNetworkModeProvider.overrideWithValue(true),
            storagePathsProvider.overrideWithValue(_makePaths(dir)),
            _loopbackDownloaderOverride(),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([_StubMultiQualitySource(resolver)]),
            ),
          ],
        );
        addTearDown(container.dispose);

        final lines = [
          for (var i = 1; i <= 6; i++)
            VideoStreamLine(
              name: 'STREAM $i',
              url: 'https://embed.example/$i',
              isEmbed: true,
            ),
        ];
        final video = _makeVideo(
          id: 'mb_fastwin',
          sourceId: 'mock_beta',
          lines: lines,
        );

        final probeWatch = Stopwatch()..start();
        final probe = await container
            .read(downloadProbeServiceProvider)
            .probeForDownload(video: video);
        probeWatch.stop();
        expect(probe.resolvedUrl, '$baseUrl/fast.mp4');
        expect(probeWatch.elapsedMilliseconds, lessThan(800));
        await cancelledOthers.future;

        final dlWatch = Stopwatch()..start();
        container
            .read(downloadsStoreProvider.notifier)
            .addDownload(video, qualityLabel: '720P');
        await _waitUntil(() {
          final t = container.read(downloadsStoreProvider).tasks.firstOrNull;
          return t != null && t.isCompleted;
        });
        dlWatch.stop();

        expect(dlWatch.elapsedMilliseconds, lessThan(1500));
        final dlLogs = container.read(logsProvider).map((l) => l.message).toList();
        expect(dlLogs.any((m) => m.contains('Resolving stream:')), isTrue);
        expect(dlLogs.any((m) => m.contains('Resolved stream in ')), isTrue);
      },
    );
  });

  group('4. HLS HTTP 403 self-heal with 05ad0e4 quality resume', () {
    test(
      'auto-refreshes expired HLS playlist on 403, matches 720P quality, reuses segments, and fails cleanly after cap',
      () async {
        final dir = await Directory.systemTemp.createTemp('zako_v218_hls403_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final segBytes = [
          for (var i = 0; i < 4; i++)
            Uint8List.fromList(List.generate(12 * 1024, (j) => (i * 29 + j) % 251)),
        ];
        final segHits720 = <int, int>{0: 0, 1: 0, 2: 0, 3: 0};
        var hit1080Count = 0;
        var forcePersistent403 = false;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final baseUrl = 'http://127.0.0.1:${server.port}';

        server.listen((req) async {
          final p = req.uri.path;
          final tok = req.uri.queryParameters['tok'] ?? 'v1';
          if (p == '/1080.m3u8') {
            hit1080Count++;
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'application/vnd.apple.mpegurl')
              ..write('#EXTM3U\n#EXTINF:5.0,\n/1080_seg0.ts\n#EXT-X-ENDLIST\n');
            await req.response.close();
          } else if (p == '/720.m3u8') {
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'application/vnd.apple.mpegurl')
              ..write(
                '#EXTM3U\n'
                '#EXTINF:5.0,\n/720_seg_0.ts?tok=$tok\n'
                '#EXTINF:5.0,\n/720_seg_1.ts?tok=$tok\n'
                '#EXTINF:5.0,\n/720_seg_2.ts?tok=$tok\n'
                '#EXTINF:5.0,\n/720_seg_3.ts?tok=$tok\n'
                '#EXT-X-ENDLIST\n',
              );
            await req.response.close();
          } else if (p.startsWith('/720_seg_') && p.endsWith('.ts')) {
            final idx = int.parse(p.substring(9, 10));
            if (forcePersistent403 || (idx >= 2 && tok == 'v1')) {
              req.response.statusCode = 403;
              await req.response.close();
              return;
            }
            segHits720[idx] = (segHits720[idx] ?? 0) + 1;
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'video/mp2t')
              ..add(segBytes[idx]);
            await req.response.close();
          } else {
            req.response.statusCode = 404;
            await req.response.close();
          }
        });

        var round = 0;
        final resolver = _CallbackResolver((line, cancelToken, forceRefresh) async {
          round++;
          final tok = round == 1 ? 'v2' : 'v3';
          return ResolvedStreamResult(
            url: '$baseUrl/1080.m3u8?tok=$tok',
            qualities: [
              StreamQualityOption(
                id: '1080p',
                label: '1080P',
                url: '$baseUrl/1080.m3u8?tok=$tok',
                height: 1080,
              ),
              StreamQualityOption(
                id: '720p',
                label: '720P',
                url: '$baseUrl/720.m3u8?tok=$tok',
                height: 720,
              ),
            ],
          );
        });

        final db = ZakoDatabase.inMemory();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            zakoDatabaseProvider.overrideWithValue(db),
            downloadsRepositoryProvider.overrideWithValue(
              DriftDownloadsRepository(db),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                const AppPreferencesSnapshot(
                  settings: AppSettingsState(downloadThreads: 1),
                ),
              ),
            ),
            liveNetworkModeProvider.overrideWithValue(true),
            storagePathsProvider.overrideWithValue(_makePaths(dir)),
            _loopbackDownloaderOverride(),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([_StubMultiQualitySource(resolver)]),
            ),
          ],
        );
        addTearDown(container.dispose);

        final store = container.read(downloadsStoreProvider.notifier);
        store.addDownload(
          _makeVideo(
            id: 'mb_403_heal',
            sourceId: 'mock_beta',
            lines: [
              const VideoStreamLine(
                name: 'STREAM 1',
                url: 'https://beta.example.com/embed/403',
                isEmbed: true,
              ),
            ],
          ),
          qualityLabel: '720P',
          selectedQualityUrl: '$baseUrl/720.m3u8?tok=v1',
        );

        await _waitUntil(() {
          final t = container.read(downloadsStoreProvider).tasks.firstOrNull;
          return t != null && (t.isCompleted || t.isError);
        });

        final done = container.read(downloadsStoreProvider).tasks.first;
        expect(done.isCompleted, isTrue, reason: 'err=${done.errorMessage}');
        expect(done.sourceId, 'mock_beta');
        expect(done.quality, '720P');
        expect(resolver.forceRefreshCalls, [true]);
        expect(hit1080Count, 0);
        expect(segHits720, {0: 1, 1: 1, 2: 1, 3: 1});
        expect(await File(done.savePath).readAsBytes(), [
          for (final s in segBytes) ...s,
        ]);

        // Persistent 403 exceeds max 2 auto-refreshes and transitions to FAILED.
        forcePersistent403 = true;
        resolver.forceRefreshCalls.clear();
        store.addDownload(
          _makeVideo(
            id: 'mb_403_perm',
            sourceId: 'mock_beta',
            lines: [
              const VideoStreamLine(
                name: 'STREAM 1',
                url: 'https://beta.example.com/embed/403perm',
                isEmbed: true,
              ),
            ],
          ),
          qualityLabel: '720P',
          selectedQualityUrl: '$baseUrl/720.m3u8?tok=v1',
        );

        await _waitUntil(() {
          final t = container
              .read(downloadsStoreProvider)
              .tasks
              .where((e) => e.videoId == 'mb_403_perm')
              .firstOrNull;
          return t != null && (t.isCompleted || t.isError);
        });

        final failed = container
            .read(downloadsStoreProvider)
            .tasks
            .firstWhere((e) => e.videoId == 'mb_403_perm');
        expect(failed.status, 'FAILED');
        expect(failed.errorMessage, '链接已失效');
        expect(resolver.forceRefreshCalls, [true, true]);
      },
    );
  });
}
