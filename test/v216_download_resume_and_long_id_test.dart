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
  Future<VideoPageResult> getFeed({
    int page = 1, int limit = 20, String category = '', String sort = '',
    Map<String, Object?> filters = const {}, VideoEntityFilter? entityFilter,
    String keyword = '', CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async => null;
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
  _StubHlsSource(this.resolver, {this.detailUrlsOf});
  final StreamLineResolver resolver;
  final List<String> Function()? detailUrlsOf;
  @override
  String get id => 'mock_hls';
  @override
  String get displayName => 'Mock HLS';
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('mhls_');
  @override
  StreamLineResolver? get streamResolver => resolver;
  @override
  Future<VideoPageResult> getFeed({
    int page = 1, int limit = 20, String category = '', String sort = '',
    Map<String, Object?> filters = const {}, VideoEntityFilter? entityFilter,
    String keyword = '', CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async {
    final urls = detailUrlsOf?.call() ?? const <String>[];
    return VideoItem(
      id: id, title: 'Mock HLS Resume Test', subtitle: 'Tester',
      publishDate: '2026-12-14', duration: '10:00', posterSeed: 1,
      sourceId: 'mock_hls',
      lines: [
        for (var i = 0; i < urls.length; i++)
          VideoStreamLine(name: 'STREAM ${i + 1}', url: urls[i], isDirect: false),
      ],
    );
  }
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
  id: id, title: 'Mock HLS Resume Test', subtitle: 'Tester', publishDate: '2026-12-14',
  duration: '10:00', posterSeed: 1,
  lines: [VideoStreamLine(name: 'STREAM 1', url: embedUrl, isDirect: false)],
  sourceId: 'mock_hls',);

AppStoragePaths _makePaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'),
  logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  defaultDownloadsDir: path.join(dir.path, 'downloads'),
);

Future<(HttpServer, String)> _serveTwoSegHls(String name) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    if (req.uri.path == '/$name.m3u8') {
      req.response
        ..statusCode = 200
        ..headers.set('content-type', 'application/vnd.apple.mpegurl')
        ..write('#EXTM3U\n#EXTINF:5.0,\n/${name}_0.ts\n#EXTINF:5.0,\n/${name}_1.ts\n#EXT-X-ENDLIST\n');
    } else if (req.uri.path.startsWith('/${name}_')) {
      req.response
        ..statusCode = 200
        ..add(Uint8List.fromList(List.filled(20 * 1024, 0x41)));
    } else {
      req.response.statusCode = 404;
    }
    await req.response.close();
  });
  return (server, 'http://127.0.0.1:${server.port}');
}

ProviderContainer _makeDownloadContainer({
  required ZakoDatabase db,
  required Directory dir,
  required StreamLineResolver resolver,
  List<String> Function()? detailUrlsOf,
}) => ProviderContainer(
  overrides: [
    zakoDatabaseProvider.overrideWithValue(db),
    downloadsRepositoryProvider.overrideWithValue(DriftDownloadsRepository(db)),
    appPreferencesStoreProvider.overrideWithValue(
      InMemoryAppPreferencesStore(
        const AppPreferencesSnapshot(
          settings: AppSettingsState(activeSourceId: 'mock_alpha', downloadThreads: 1),
        ),
      ),
    ),
    liveNetworkModeProvider.overrideWithValue(true),
    storagePathsProvider.overrideWithValue(_makePaths(dir)),
    multiNodeDownloaderProvider.overrideWith((ref) {
      final dl = MultiNodeDownloader(
        downloadDio: ref.watch(networkClientsProvider).downloadDio,
        allowLoopbackForTest: true,
        onLog: (level, tag, msg) =>
            ref.read(logsProvider.notifier).appendLog(level.label, tag, msg),
      );
      ref.onDispose(dl.cancelAll);
      return dl;
    }),
    dataSourceRegistryProvider.overrideWithValue(
      DataSourceRegistry([_StubAlphaSource(), _StubHlsSource(resolver, detailUrlsOf: detailUrlsOf)]),
    ),
  ],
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

  group('3. Pause/completion race & already-complete resume', () {
    test('pause landing after every HLS segment is on disk still completes', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hls_race_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      const segCount = 240;
      const segSize = 128 * 1024;
      var segHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final baseUrl = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        if (req.uri.path == '/race.m3u8') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n${[for (var i = 0; i < segCount; i++) '#EXTINF:5.0,\n/race_seg_$i.ts\n'].join()}#EXT-X-ENDLIST\n');
        } else {
          segHits++;
          req.response..statusCode = 200..add(Uint8List(segSize));
        }
        await req.response.close();
      });
      final outFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_race_vid.mp4')),
        videoId: 'mhls_race_vid',
      );
      final tmpDir = resolveHlsTempDirectory(outFile, videoId: 'mhls_race_vid');
      await tmpDir.create(recursive: true);
      final segPayload = Uint8List.fromList(List.filled(segSize, 0x2A));
      for (var i = 0; i < segCount; i++) {
        await File(path.join(tmpDir.path, 'seg_${i.toString().padLeft(6, '0')}.bin'))
            .writeAsBytes(segPayload);
      }
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_race_vid', title: 'Race Test', savePath: '${outFile.path}.part',
        totalBytes: segCount * segSize, downloadedBytes: segCount * segSize,
        status: DownloadEntity.statusPaused, createdAt: 1000,
        cdnUrlsJson: '["https://media.example.com/embed/?id=race"]', sourceId: 'mock_hls',
      ));
      final resolver = _CountingHlsResolver(
        (line, cancelToken, forceRefresh) async =>
            ResolvedStreamResult(url: '$baseUrl/race.m3u8'),
      );
      final container = _makeDownloadContainer(db: db, dir: dir, resolver: resolver);
      addTearDown(container.dispose);
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.isNotEmpty);
      container.read(downloadsStoreProvider.notifier).togglePause('mhls_race_vid');
      // Pause exactly when the plan is ready and merging is starting: the
      // completion that lands afterwards must win over the paused state.
      await _waitUntil(() => container.read(logsProvider).any(
            (l) => l.message.contains('HLS plan ready') &&
                l.message.contains('resumedSegments=$segCount'),
          ));
      container.read(downloadsStoreProvider.notifier).togglePause('mhls_race_vid');
      await _waitUntil(
        () => container.read(downloadsStoreProvider).tasks.first.isCompleted,
      );
      final done = container.read(downloadsStoreProvider).tasks.first;
      expect(done.status, 'COMPLETED');
      expect(done.isPaused, isFalse);
      expect(done.phase, DownloadTaskPhase.completed);
      expect(segHits, 0);
      expect(await File(done.savePath).length(), segCount * segSize);
    });

    test('resume marks an already-complete file done without refetching, half file does not qualify', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hls_done_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      var serverHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final baseUrl = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        serverHits++;
        req.response.statusCode = 404;
        await req.response.close();
      });
      final doneFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_done_vid.mp4')),
        videoId: 'mhls_done_vid',
      );
      final halfFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_half_vid.mp4')),
        videoId: 'mhls_half_vid',
      );
      await doneFile.parent.create(recursive: true);
      final payload = Uint8List.fromList(List.filled(96 * 1024, 0x33));
      await doneFile.writeAsBytes(payload);
      await halfFile.writeAsBytes(Uint8List.fromList(List.filled(48 * 1024, 0x44)));
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      // Orphaned state: file landed complete, but the record still says
      // paused with a much smaller downloaded count from a later resume.
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_done_vid', title: 'Done Test', savePath: '${doneFile.path}.part',
        totalBytes: payload.length, downloadedBytes: 12 * 1024,
        status: DownloadEntity.statusPaused, createdAt: 1000,
        cdnUrlsJson: '["https://media.example.com/embed/?id=done"]', sourceId: 'mock_hls',
      ));
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_half_vid', title: 'Half Test', savePath: '${halfFile.path}.part',
        totalBytes: 96 * 1024, downloadedBytes: 48 * 1024,
        status: DownloadEntity.statusPaused, createdAt: 1001,
        cdnUrlsJson: '["https://media.example.com/embed/?id=half"]', sourceId: 'mock_hls',
      ));
      final resolver = _CountingHlsResolver(
        (line, cancelToken, forceRefresh) async =>
            ResolvedStreamResult(url: '$baseUrl/missing.m3u8'),
      );
      final container = _makeDownloadContainer(db: db, dir: dir, resolver: resolver);
      addTearDown(container.dispose);
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.length == 2);
      container.read(downloadsStoreProvider.notifier).togglePause('mhls_done_vid');
      final done = container.read(downloadsStoreProvider).tasks
          .firstWhere((t) => t.videoId == 'mhls_done_vid');
      expect(done.isCompleted, isTrue);
      expect(done.status, 'COMPLETED');
      expect(done.savePath, doneFile.path);
      expect(done.downloadedBytes, payload.length);
      expect(resolver.forceRefreshCalls, isEmpty);
      expect(serverHits, 0);
      // A half-sized final file must not be mistaken for a complete one.
      container.read(downloadsStoreProvider.notifier).togglePause('mhls_half_vid');
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks
          .firstWhere((t) => t.videoId == 'mhls_half_vid').isError);
      final half = container.read(downloadsStoreProvider).tasks
          .firstWhere((t) => t.videoId == 'mhls_half_vid');
      expect(half.isCompleted, isFalse);
      expect(resolver.forceRefreshCalls, isNotEmpty);
    });

    test('resume keeps completed segment count and leaves connecting at plan-ready', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hls_keep_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      const segSize = 20 * 1024;
      final segHits = <int, int>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final baseUrl = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        final p = req.uri.path;
        if (p == '/keep.m3u8') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n${[for (var i = 0; i < 5; i++) '#EXTINF:5.0,\n/keep_seg_$i.ts\n'].join()}#EXT-X-ENDLIST\n');
        } else {
          final idx = int.parse(p.substring(10, 11));
          segHits[idx] = (segHits[idx] ?? 0) + 1;
          req.response..statusCode = 200
            ..add(Uint8List.fromList(List.filled(segSize, 0x50 + idx)));
        }
        await req.response.close();
      });
      final outFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_keep_vid.mp4')),
        videoId: 'mhls_keep_vid',
      );
      final tmpDir = resolveHlsTempDirectory(outFile, videoId: 'mhls_keep_vid');
      await tmpDir.create(recursive: true);
      for (var i = 0; i < 3; i++) {
        await File(path.join(tmpDir.path, 'seg_${i.toString().padLeft(6, '0')}.bin'))
            .writeAsBytes(Uint8List.fromList(List.filled(segSize, 0x50 + i)));
      }
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_keep_vid', title: 'Keep Test', savePath: '${outFile.path}.part',
        totalBytes: 5 * segSize, downloadedBytes: 3 * segSize,
        status: DownloadEntity.statusPaused, createdAt: 1000,
        cdnUrlsJson: '["https://media.example.com/embed/?id=keep"]', sourceId: 'mock_hls',
      ));
      final resolver = _CountingHlsResolver(
        (line, cancelToken, forceRefresh) async =>
            ResolvedStreamResult(url: '$baseUrl/keep.m3u8'),
      );
      final container = _makeDownloadContainer(db: db, dir: dir, resolver: resolver);
      addTearDown(container.dispose);
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.isNotEmpty);
      final snapshots = <DownloadTask>[];
      container.listen(downloadsStoreProvider, (_, next) {
        if (next.tasks.isNotEmpty) snapshots.add(next.tasks.first);
      });
      container.read(downloadsStoreProvider.notifier).togglePause('mhls_keep_vid');
      await _waitUntil(
        () => container.read(downloadsStoreProvider).tasks.first.isCompleted,
      );
      expect(segHits[0] ?? 0, 0);
      expect(segHits[1] ?? 0, 0);
      expect(segHits[2] ?? 0, 0);
      expect(segHits[3], 1);
      expect(segHits[4], 1);
      final planLog = container.read(logsProvider)
          .where((l) => l.message.contains('HLS plan ready')).single.message;
      expect(planLog, contains('resumedSegments=3'));
      expect(
        snapshots.any((t) => t.speedLabel == '正在校验已下载分片…'),
        isTrue,
        reason: 'resume verification must not be labelled as connecting',
      );
      expect(
        snapshots.any((t) =>
            t.downloadedBytes >= 3 * segSize &&
            t.phase == DownloadTaskPhase.downloading),
        isTrue,
      );
      expect(await outFile.length(), 5 * segSize);
    });
  });

  group('4. Empty-candidate repair/resume launch & restored-file reconcile', () {
    test('repair of a completed record with no candidate lines refreshes detail then downloads', () async {
      final dir = await Directory.systemTemp.createTemp('zako_repair_empty_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      final (server, baseUrl) = await _serveTwoSegHls('fresh');
      addTearDown(() => server.close(force: true));
      final outFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_repair_vid.mp4')),
        videoId: 'mhls_repair_vid',
      );
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      // Old completed record: file lost, candidate lines never persisted.
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_repair_vid', title: 'Repair Test', savePath: outFile.path,
        totalBytes: 40 * 1024, downloadedBytes: 40 * 1024,
        status: DownloadEntity.statusCompleted, createdAt: 1000,
        cdnUrlsJson: '[]', sourceId: 'mock_hls',
      ));
      final resolver = _CountingHlsResolver(
        (line, cancelToken, forceRefresh) async =>
            ResolvedStreamResult(url: '$baseUrl/fresh.m3u8'),
      );
      final container = _makeDownloadContainer(
        db: db, dir: dir, resolver: resolver,
        detailUrlsOf: () => ['https://media.example.com/embed/?id=repair'],
      );
      addTearDown(container.dispose);
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.isNotEmpty);
      expect(container.read(downloadsStoreProvider).tasks.first.cdnUrls, isEmpty);
      final repaired = container.read(downloadsStoreProvider.notifier)
          .repairMissingDownloads({'mhls_repair_vid'});
      expect(repaired, 1);
      await _waitUntil(
        () => container.read(downloadsStoreProvider).tasks.first.isCompleted,
      );
      final done = container.read(downloadsStoreProvider).tasks.first;
      expect(done.status, 'COMPLETED');
      expect(done.cdnUrls, isNotEmpty);
      // Repair adopts the title-based file name (206 naming), migrating
      // away from the legacy id-named target.
      expect(path.basename(done.savePath), 'Repair Test.mp4');
      expect(await File(done.savePath).length(), 40 * 1024);
      expect(await outFile.exists(), isFalse);
      expect(
        container.read(logsProvider).any(
          (l) => l.message.contains('Refreshing stale candidate lines via getVideoDetail'),
        ),
        isTrue,
      );
      expect(
        container.read(logsProvider).any(
          (l) => l.message.contains('Starting download') && l.message.contains('urls=0'),
        ),
        isFalse,
      );
    });

    test('resume after failure with empty lines really launches, fails honestly, then completes', () async {
      final dir = await Directory.systemTemp.createTemp('zako_resume_empty_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      final (server, baseUrl) = await _serveTwoSegHls('again');
      addTearDown(() => server.close(force: true));
      final outFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_again_vid.mp4')),
        videoId: 'mhls_again_vid',
      );
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_again_vid', title: 'Again Test',
        savePath: '${outFile.path}.part', totalBytes: 40 * 1024,
        status: DownloadEntity.statusFailed, errorMessage: '旧失败',
        createdAt: 1000, cdnUrlsJson: '[]', sourceId: 'mock_hls',
      ));
      var detailUrls = <String>[];
      final resolver = _CountingHlsResolver(
        (line, cancelToken, forceRefresh) async =>
            ResolvedStreamResult(url: '$baseUrl/again.m3u8'),
      );
      final container = _makeDownloadContainer(
        db: db, dir: dir, resolver: resolver,
        detailUrlsOf: () => detailUrls,
      );
      addTearDown(container.dispose);
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.isNotEmpty);
      // Detail yields no lines yet: resume must launch and fail honestly,
      // never sit in a launcher-less queued/downloading state.
      container.read(downloadsStoreProvider.notifier).togglePause('mhls_again_vid');
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.first
          .errorMessage.contains('无可用线路'));
      final failed = container.read(downloadsStoreProvider).tasks.first;
      expect(failed.isError, isTrue);
      expect(failed.status, 'FAILED');
      expect(failed.phase, DownloadTaskPhase.failed);
      expect(resolver.forceRefreshCalls, isEmpty);
      // Lines available now: the next resume really downloads to done.
      detailUrls = ['https://media.example.com/embed/?id=again'];
      container.read(downloadsStoreProvider.notifier).togglePause('mhls_again_vid');
      await _waitUntil(
        () => container.read(downloadsStoreProvider).tasks.first.isCompleted,
      );
      expect(await outFile.length(), 40 * 1024);
      expect(resolver.forceRefreshCalls, [true]);
    });

    test('scan reconciles a restored complete file for a stuck non-completed task', () async {
      final dir = await Directory.systemTemp.createTemp('zako_scan_restore_');
      addTearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });
      final restoredFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_restored_vid.mp4')),
        videoId: 'mhls_restored_vid',
      );
      final halfFile = resolveSafeDownloadFile(
        File(path.join(dir.path, 'downloads', 'mhls_halfscan_vid.mp4')),
        videoId: 'mhls_halfscan_vid',
      );
      await restoredFile.parent.create(recursive: true);
      await restoredFile.writeAsBytes(Uint8List.fromList(List.filled(40 * 1024, 0x42)));
      await halfFile.writeAsBytes(Uint8List.fromList(List.filled(20 * 1024, 0x43)));
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      // Repair failed and left the task downloading with a .part path;
      // the user then moved the complete file back to its final path.
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_restored_vid', title: 'Restored Test',
        savePath: '${restoredFile.path}.part', totalBytes: 40 * 1024,
        downloadedBytes: 0, status: DownloadEntity.statusDownloading, createdAt: 1000,
        cdnUrlsJson: '[]', sourceId: 'mock_hls',
      ));
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'mhls_halfscan_vid', title: 'Half Scan Test',
        savePath: '${halfFile.path}.part', totalBytes: 40 * 1024,
        downloadedBytes: 20 * 1024, status: DownloadEntity.statusPaused,
        createdAt: 1001, cdnUrlsJson: '[]', sourceId: 'mock_hls',
      ));
      final resolver = _CountingHlsResolver(
        (line, cancelToken, forceRefresh) async => null,
      );
      final container = _makeDownloadContainer(db: db, dir: dir, resolver: resolver);
      addTearDown(container.dispose);
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.length == 2);
      final missing = await container.read(missingDownloadScanProvider.notifier).scan();
      expect(missing, isEmpty);
      final tasks = container.read(downloadsStoreProvider).tasks;
      final restored = tasks.firstWhere((t) => t.videoId == 'mhls_restored_vid');
      expect(restored.isCompleted, isTrue);
      expect(restored.status, 'COMPLETED');
      expect(restored.savePath, restoredFile.path);
      expect(restored.downloadedBytes, 40 * 1024);
      expect(container.read(missingDownloadScanProvider).missingVideoIds, isEmpty);
      // A half-sized final file must not reconcile.
      final half = tasks.firstWhere((t) => t.videoId == 'mhls_halfscan_vid');
      expect(half.isCompleted, isFalse);
      expect(resolver.forceRefreshCalls, isEmpty);
    });
  });
}
