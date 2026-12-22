import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/download/src/download_security_guard.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';

class _MockHttpVideoSource extends VideoDataSource {
  _MockHttpVideoSource({required this.dio, required this.baseUrl});

  final Dio dio;
  final String baseUrl;

  @override
  String get id => 'mock_video';

  @override
  String get displayName => 'Mock Video';

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async {
    final resp = await dio.get<String>(
      '$baseUrl/video/recommend',
      cancelToken: cancelToken,
    );
    final decoded = jsonDecode(resp.data!) as List<dynamic>;
    return [
      for (final raw in decoded.whereType<Map<String, dynamic>>())
        VideoItem(
          id: raw['id'] as String,
          title: raw['title'] as String,
          barcode: raw['id'] as String,
          author: 'Author',
          viewsCount: int.tryParse('${raw['viewnumber'] ?? 0}') ?? 0,
          viewsLabel: '${raw['viewnumber'] ?? 0}',
          publishDate: '${raw['adddate'] ?? ''}',
          timestampDaysAgo: 1,
          duration: '03:05',
          sizeLabel: '',
          resolution: '1080P',
          category: '推荐',
          tags: const ['Test'],
          company: '',
          series: '',
          isVip: false,
          posterSeed: 1,
          coverUrl: '${raw['photo'] ?? ''}',
          sourceId: id,
        ),
    ];
  }

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final resp = await dio.get<String>(
      '$baseUrl/video/lists',
      queryParameters: {
        'page': page,
        'limit': limit,
        if (order.isNotEmpty) 'order': order,
        if (keyword.isNotEmpty) 'kw': keyword,
      },
      cancelToken: cancelToken,
    );
    final decoded = jsonDecode(resp.data!) as Map<String, dynamic>;
    final list = (decoded['list'] as List<dynamic>).whereType<Map<String, dynamic>>();
    final items = [
      for (final raw in list)
        VideoItem(
          id: raw['id'] as String,
          title: raw['title'] as String,
          barcode: raw['id'] as String,
          author: '',
          viewsCount: int.tryParse('${raw['hits'] ?? 0}') ?? 0,
          viewsLabel: '${raw['hits'] ?? 0}',
          publishDate: '',
          timestampDaysAgo: 0,
          duration: '${raw['duration'] ?? ''}',
          sizeLabel: '',
          resolution: '1080P',
          category: '推荐',
          tags: const [],
          company: '',
          series: '',
          isVip: raw['is_vip'] == true,
          posterSeed: 1,
          sourceId: id,
        ),
    ];
    return VideoPageResult(
      items: items,
      totalCount: decoded['totalCnt'] as int? ?? items.length,
      page: page,
      pageSize: limit,
    );
  }

  @override
  Future<VideoItem?> getVideoDetail(String videoId, {CancelToken? cancelToken}) async {
    final resp = await dio.get<String>(
      '$baseUrl/video/detail',
      queryParameters: {'id': videoId},
      cancelToken: cancelToken,
    );
    if (resp.statusCode == 429) {
      throw const DataSourceException(429, '请求过于频繁');
    }
    final decoded = jsonDecode(resp.data!) as Map<String, dynamic>;
    if (decoded['code'] != null && decoded['code'] != 200) {
      throw DataSourceException(decoded['code'] as int, decoded['msg'] as String);
    }
    return VideoItem(
      id: decoded['id'] as String,
      title: decoded['title'] as String,
      barcode: decoded['id'] as String,
      author: 'Author',
      viewsCount: 12500,
      viewsLabel: '12.5K',
      publishDate: '2026-11-20',
      timestampDaysAgo: 1,
      duration: '05:20',
      sizeLabel: '',
      resolution: '1080P',
      category: '推荐',
      tags: const [],
      company: '',
      series: '',
      isVip: false,
      posterSeed: 1,
      sourceId: id,
      videoLines: List<String>.from(decoded['video_url'] as List),
      mp4Lines: List<String>.from(decoded['video_url_mp4'] as List),
      comments: const [
        CommentItem(author: '观众A', date: '2026-11-26', content: '画质很清晰'),
      ],
      relatedVideos: const [
        VideoItem(
          id: 'mv_303', title: '关联推荐视频', barcode: 'mv_303', author: '',
          viewsCount: 0, viewsLabel: '', publishDate: '', timestampDaysAgo: 0,
          duration: '02:30', sizeLabel: '', resolution: '1080P', category: '推荐',
          tags: [], company: '', series: '', isVip: false, posterSeed: 2,
          sourceId: 'mock_video',
        ),
      ],
    );
  }

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) => getVideoLists(page: page, keyword: keyword, cancelToken: cancelToken);
}

(int, int)? _parseRangeHeader(String? header, int totalLength) {
  if (header == null || !header.startsWith('bytes=')) return null;
  final parts = header.substring(6).split('-');
  if (parts.length != 2) return null;
  final start = int.tryParse(parts[0]) ?? 0;
  final end = parts[1].isEmpty
      ? totalLength - 1
      : (int.tryParse(parts[1]) ?? (totalLength - 1)).clamp(0, totalLength - 1);
  return (start, end);
}

void main() {
  group('VideoDataSource & Live Home/Detail integration', () {
    test('loads paginated endpoints, surfaces errors, and wires into Home/Detail notifiers', () async {
      String? capturedListsQuery;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/video/recommend') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode([
              {
                'id': 'mv101',
                'title': '推荐示例作品',
                'photo': 'https://img.example.com/101.jpg',
                'duration': '185',
                'viewnumber': '12500',
                'adddate': '2026-11-20',
              },
            ]));
        } else if (req.uri.path == '/video/lists') {
          capturedListsQuery = req.uri.query;
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'totalCnt': 42,
              'page': 2,
              'list': [
                {
                  'id': 'mv202',
                  'title': '第2页搜索结果',
                  'duration': '04:10',
                  'hits': 8800,
                  'is_vip': true,
                },
              ],
            }));
        } else if (req.uri.path == '/video/detail') {
          final reqId = req.uri.queryParameters['id'] ?? 'mv101';
          if (reqId == 'ratelimit') {
            req.response.statusCode = 429;
          } else if (reqId == 'bizerr') {
            req.response
              ..statusCode = 200
              ..write(jsonEncode({'code': 5001, 'msg': '参数校验失败'}));
          } else {
            req.response
              ..statusCode = 200
              ..write(jsonEncode({
                'id': reqId,
                'title': '推荐示例作品完整详情',
                'video_url': ['https://cdn1.example.com/a.m3u8'],
                'video_url_mp4': ['https://cdn2.example.com/a.mp4'],
              }));
          }
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final bundle = NetworkClientBundle();
      addTearDown(() => bundle.close(force: true));
      bundle.apiDio.options.validateStatus = (s) => s != null && s < 500;
      final baseUrl = 'http://127.0.0.1:${server.port}';
      final dataSource = _MockHttpVideoSource(dio: bundle.apiDio, baseUrl: baseUrl);

      final rec = await dataSource.getRecommend();
      expect(rec.length, 1);
      expect(rec.first.id, 'mv101');
      expect(rec.first.duration, '03:05');

      final listPage = await dataSource.getVideoLists(
        page: 2,
        order: 'mr',
        keyword: 'Demo',
        limit: 30,
      );
      expect(capturedListsQuery, contains('page=2'));
      expect(capturedListsQuery, contains('limit=30'));
      expect(capturedListsQuery, contains('order=mr'));
      expect(capturedListsQuery, contains('kw=Demo'));
      expect(listPage.page, 2);
      expect(listPage.totalCount, 42);
      expect(listPage.items.single.isVip, isTrue);

      await expectLater(
        dataSource.getVideoDetail('ratelimit'),
        throwsA(isA<DataSourceException>().having((e) => e.code, 'code', 429)),
      );
      await expectLater(
        dataSource.getVideoDetail('bizerr'),
        throwsA(isA<DataSourceException>().having((e) => e.message, 'message', '参数校验失败')),
      );

      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([dataSource])),
          activeContentSourceProvider.overrideWith((ref) {
            final activeId = ref.watch(settingsProvider.select((s) => s.activeSourceId));
            if (activeId == 'mock_video') {
              return const ActiveContentSource(
                kind: ActiveContentSourceKind.video,
                sourceId: 'mock_video',
                displayName: 'Mock Video',
                isJsPlugin: true,
              );
            }
            return const ActiveContentSource.none();
          }),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(homeFeedProvider).status, HomeFeedStatus.dataSourceDisabled);
      container.read(settingsProvider.notifier).setActiveSourceId('mock_video');
      await container.read(homeFeedProvider.notifier).refreshLiveFeed();

      final homeState = container.read(homeFeedProvider);
      expect(homeState.status, HomeFeedStatus.ready);
      expect(homeState.remoteItems.map((e) => e.id), ['mv101']);
      expect(container.read(videosByIdProvider)['mv101'], isNotNull);

      final detailSub = container.listen(videoDetailSessionProvider('mv101'), (_, _) {});
      addTearDown(detailSub.close);
      await container.read(videoDetailSessionProvider('mv101').notifier).refreshRemoteDetail();

      final enriched = container.read(videosByIdProvider)['mv101']!;
      expect(enriched.mp4Lines, ['https://cdn2.example.com/a.mp4']);
      expect(enriched.comments.single.content, '画质很清晰');
      expect(container.read(relatedVideosProvider('mv101')).single.id, 'mv_303');
    });
  });

  group('CdnSpeedTester, CdnSmartRouter & CdnProbeNotifier', () {
    test('probes Range 512KB concurrently and auto-selects fastest node', () async {
      final probeBytes = Uint8List.fromList(List.generate(512 * 1024, (i) => i % 251));
      String? seenRange;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        seenRange = req.headers.value('Range');
        final range = _parseRangeHeader(seenRange, probeBytes.length) ?? (0, probeBytes.length - 1);
        final slice = probeBytes.sublist(range.$1, range.$2 + 1);
        req.response
          ..statusCode = 206
          ..headers.set('Content-Range', 'bytes ${range.$1}-${range.$2}/${probeBytes.length}')
          ..headers.set('Content-Length', slice.length);
        if (req.uri.path == '/slow') {
          const step = 64 * 1024;
          for (var offset = 0; offset < slice.length; offset += step) {
            final end = (offset + step).clamp(0, slice.length);
            req.response.add(slice.sublist(offset, end));
            await req.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        } else {
          req.response.add(slice);
        }
        await req.response.close();
      });

      final base = 'http://127.0.0.1:${server.port}';
      final bundle = NetworkClientBundle();
      addTearDown(() => bundle.close(force: true));

      final router = CdnSmartRouter(
        speedTester: CdnSpeedTester(
          dio: bundle.speedTestDio,
          allowLoopbackForTest: true,
        ),
      );
      final best = await router.autoSelectFastestNode(['$base/slow', '$base/fast']);
      expect(seenRange, 'bytes=0-524287');
      expect(best.testSuccess, isTrue);
      expect(best.url, '$base/fast');
      expect(router.nodes.first.url, '$base/fast');

      final container = ProviderContainer(
        overrides: [
          networkClientsProvider.overrideWithValue(bundle),
          cdnSmartRouterProvider.overrideWithValue(
            CdnSmartRouter(
              speedTester: CdnSpeedTester(
                dio: bundle.speedTestDio,
                allowLoopbackForTest: true,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final sub = container.listen(cdnProbeProvider, (_, _) {});
      addTearDown(sub.close);

      await container.read(cdnProbeProvider.notifier).runSpeedTest(
        isLocalPlayback: false,
        candidateUrls: ['$base/slow', '$base/fast'],
      );
      final probeState = container.read(cdnProbeProvider);
      expect(probeState.isTesting, isFalse);
      expect(probeState.nodes.first.url, '$base/fast');
      expect(container.read(settingsProvider).preferredCdnNode, probeState.nodes.first.name);
    });
  });

  group('MultiNodeDownloader, DownloadMigrationHelper & CoverCacheManager', () {
    test('downloads via 206 Range chunks, pauses to .meta, resumes, migrates & caches covers', () async {
      final payload = Uint8List.fromList(List.generate(384 * 1024, (i) => (i * 7) % 256));
      final coverBytes = Uint8List.fromList([
        0xFF, 0xD8, 0xFF, 0xE0,
        ...List.generate(2044, (i) => i % 255),
      ]);
      var rangeHits = 0;
      var pauseTriggerFired = false;
      final pauseGate = Completer<void>();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/cover.jpg') {
          req.response
            ..statusCode = 200
            ..headers.set('Content-Length', coverBytes.length)
            ..add(coverBytes);
          await req.response.close();
          return;
        }
        if (req.method == 'HEAD') {
          req.response
            ..statusCode = 200
            ..headers.set('Content-Length', payload.length)
            ..headers.set('Accept-Ranges', 'bytes');
          await req.response.close();
          return;
        }
        final range = _parseRangeHeader(req.headers.value('Range'), payload.length);
        if (range != null) {
          rangeHits++;
          final slice = payload.sublist(range.$1, range.$2 + 1);
          req.response
            ..statusCode = 206
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.set('Content-Range', 'bytes ${range.$1}-${range.$2}/${payload.length}')
            ..headers.set('Content-Length', slice.length);
          if (!pauseTriggerFired && slice.length > 65536) {
            pauseTriggerFired = true;
            req.response.add(slice.sublist(0, 65536));
            await req.response.flush();
            if (!pauseGate.isCompleted) pauseGate.complete();
            await Future<void>.delayed(const Duration(milliseconds: 250));
            try {
              req.response.add(slice.sublist(65536));
              await req.response.close();
            } catch (_) {}
            return;
          }
          req.response.add(slice);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final tempRoot = await Directory.systemTemp.createTemp('zako_batch3_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final cacheDir = path.join(tempRoot.path, 'cache');
      final dirA = path.join(tempRoot.path, 'downloads_a');
      final dirB = path.join(tempRoot.path, 'downloads_b');
      final outFile = File(path.join(dirA, 'vid_01.mp4'));
      final base = 'http://127.0.0.1:${server.port}';

      final bundle = NetworkClientBundle();
      addTearDown(() => bundle.close(force: true));
      final downloader = MultiNodeDownloader(
        downloadDio: bundle.downloadDio,
        allowLoopbackForTest: true,
      );

      final firstRun = downloader.startDownload(
        videoId: 'vid_01',
        title: '测试视频',
        cdnUrls: ['$base/video.mp4', '$base/video.mp4?node=2'],
        outputFile: outFile,
        threadCount: 4,
        onProgress: (_, _, _, _) {},
        onComplete: (_) {},
        onError: (e) => fail('Unexpected error on paused run: $e'),
      );
      await pauseGate.future;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      downloader.pauseDownload('vid_01');
      await firstRun;

      final partFile = File('${outFile.path}.part');
      final metaFile = File('${outFile.path}.meta');
      expect(await partFile.exists(), isTrue);
      expect(await metaFile.exists(), isTrue);
      expect(await metaFile.readAsString(), startsWith('TOTAL:${payload.length}:4'));

      final completed = Completer<File>();
      await downloader.startDownload(
        videoId: 'vid_01',
        title: '测试视频',
        cdnUrls: ['$base/video.mp4', '$base/video.mp4?node=2'],
        outputFile: outFile,
        threadCount: 4,
        onProgress: (_, _, _, _) {},
        onComplete: (f) => completed.complete(f),
        onError: (e) => completed.completeError(e),
      );
      final finalFile = await completed.future;
      expect(rangeHits, greaterThanOrEqualTo(4));
      expect(await finalFile.exists(), isTrue);
      expect(await metaFile.exists(), isFalse);
      expect(await finalFile.readAsBytes(), payload);

      final coverMgr = CoverCacheManager(
        cacheDir: cacheDir,
        coverDio: bundle.coverDio,
        allowLoopbackForTest: true,
      );
      final coverFile = await coverMgr.ensureCoverPersisted('vid_01', '$base/cover.jpg');
      expect(coverFile, isNotNull);
      expect(await coverMgr.hasValidCover('vid_01'), isTrue);
      expect(await coverMgr.computeCacheBytes(), coverBytes.length);
      expect(StorageByteFormatter.formatBytes(coverBytes.length), '2.0 KB');

      final mp4InsideCache = File(path.join(cacheDir, 'keep.mp4'))..writeAsBytesSync([1, 2, 3]);
      await coverMgr.clearCacheDirectory();
      expect(await coverMgr.computeCacheBytes(), 0);
      expect(await mp4InsideCache.exists(), isTrue);

      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final repo = DriftDownloadsRepository(db);
      final initialTask = DownloadTask(
        videoId: 'vid_01',
        title: '测试视频',
        duration: '01:00',
        sizeLabel: '384 KB',
        savePath: outFile.path,
        resolution: '1080P',
        progress: 1.0,
        speedLabel: '已完成',
        isCompleted: true,
        isPaused: false,
        posterSeed: 0,
      );
      await repo.saveTasks([initialTask]);

      final container = ProviderContainer(
        overrides: [
          zakoDatabaseProvider.overrideWithValue(db),
          downloadsRepositoryProvider.overrideWithValue(repo),
          storagePathsProvider.overrideWithValue(
            AppStoragePaths(rootDir: tempRoot.path, dbDir: tempRoot.path, cacheDir: cacheDir, logsDir: tempRoot.path, configDir: tempRoot.path),
          ),
        ],
      );
      addTearDown(container.dispose);

      final helper = DownloadMigrationHelper(database: db);
      final result = await helper.migrateDirectory(
        oldPath: dirA,
        newPath: dirB,
        tasks: [initialTask],
        onUpdateSavePath: (_, _) async {},
        onUpdateDownloadDir: (d) async =>
            container.read(settingsProvider.notifier).setCustomDownloadDir(d),
      );
      expect(result.successCount, 1);
      expect(result.totalCount, 1);
      final migratedFile = File(path.join(dirB, 'vid_01.mp4'));
      expect(await migratedFile.exists(), isTrue);
      expect(await migratedFile.readAsBytes(), payload);
      expect(await outFile.exists(), isFalse);
      expect(container.read(settingsProvider).customDownloadDir, path.normalize(dirB));
      final dbTasks = await db.downloadDao.getAll();
      expect(dbTasks.single.savePath, migratedFile.path);
    });

    test('CoverCacheManager merges declarative headers with item > source > default precedence and strips forbidden headers', () async {
      final merged = CoverCacheManager.buildRequestHeaders(
        videoId: 'v1',
        coverUrl: 'https://cdn.example.com/cover.jpg',
        sourceId: 'src_a',
        sourceCookies: const {'src_a': 'host_cookie=1'},
        sourceUserAgents: const {'src_a': 'ClearanceUA/1.0'},
        sourceDefaultCoverHeaders: const {
          'referer': 'https://source.example.com/',
          'Origin': 'https://source.example.com',
          'Cookie': 'evil=1',
          'Authorization': 'Bearer drop',
          'Host': 'spoof.example.com',
        },
        itemCoverHeaders: const {
          'Referer': 'https://item.example.com/',
          'Accept': 'image/avif,*/*',
          'Cookie': 'item_evil=1',
        },
      );
      expect(merged['Referer'], 'https://item.example.com/');
      expect(merged['Origin'], 'https://source.example.com');
      expect(merged['Accept'], 'image/avif,*/*');
      expect(merged['User-Agent'], 'ClearanceUA/1.0');
      expect(merged['Cookie'], 'host_cookie=1');
      expect(merged.containsKey('Authorization'), isFalse);
      expect(merged.containsKey('Host'), isFalse);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final seenHeaders = <String, String>{};
      final jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(64, 1)]);
      server.listen((req) async {
        req.headers.forEach((k, v) => seenHeaders[k.toLowerCase()] = v.join(','));
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('image', 'jpeg');
        req.response.add(jpegBytes);
        await req.response.close();
      });

      final tempRoot = await Directory.systemTemp.createTemp('zako_cover_hdr_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final bundle = NetworkClientBundle();
      addTearDown(bundle.close);
      final coverMgr = CoverCacheManager(
        cacheDir: tempRoot.path,
        coverDio: bundle.coverDio,
        allowLoopbackForTest: true,
      );
      final file = await coverMgr.ensureCoverPersisted(
        CoverCacheManager.galleryCacheKey('http://127.0.0.1:${server.port}/g1.jpg'),
        'http://127.0.0.1:${server.port}/g1.jpg',
        headers: merged,
      );
      expect(file, isNotNull);
      expect(seenHeaders['referer'], 'https://item.example.com/');
      expect(seenHeaders['origin'], 'https://source.example.com');
      expect(seenHeaders['accept'], 'image/avif,*/*');
    });
  });

  group('Canonical HTTP/1.1 proxy, CONNECT tunnel & strict Host-first WAF e2e', () {
    tearDown(NetworkProxyRuntime.resetForTest);

    Future<List<String>> readHeadLines(Socket socket, List<int> remainder) async {
      final buf = <int>[];
      await for (final chunk in socket) {
        for (var idx = 0; idx < chunk.length; idx++) {
          buf.add(chunk[idx]);
          final n = buf.length;
          if (n >= 4 && buf[n - 4] == 13 && buf[n - 3] == 10 && buf[n - 2] == 13 && buf[n - 1] == 10) {
            if (idx + 1 < chunk.length) remainder.addAll(chunk.sublist(idx + 1));
            return utf8.decode(buf.sublist(0, n - 4)).split('\r\n');
          }
        }
      }
      return const [];
    }

    test('proxy sends absolute-form HTTP and CONNECT tunnel with ClientHello 0x16, blocking SSRF & literal Fake-IP', () async {
      final proxySrv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(proxySrv.close);
      final seenRequests = <List<String>>[];
      var sawTlsClientHello = false;
      proxySrv.listen((socket) async {
        final iter = StreamIterator<Uint8List>(socket);
        try {
          final buf = <int>[];
          final extra = <int>[];
          List<String> lines = const [];
          while (await iter.moveNext()) {
            final chunk = iter.current;
            var found = false;
            for (var idx = 0; idx < chunk.length; idx++) {
              buf.add(chunk[idx]);
              final n = buf.length;
              if (n >= 4 && buf[n - 4] == 13 && buf[n - 3] == 10 && buf[n - 2] == 13 && buf[n - 1] == 10) {
                if (idx + 1 < chunk.length) extra.addAll(chunk.sublist(idx + 1));
                lines = utf8.decode(buf.sublist(0, n - 4)).split('\r\n');
                found = true;
                break;
              }
            }
            if (found) break;
          }
          if (lines.isEmpty) return;
          seenRequests.add(lines);
          if (lines[0].startsWith('CONNECT ')) {
            socket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
            await socket.flush();
            if (extra.isNotEmpty) {
              sawTlsClientHello = extra[0] == 0x16;
            } else {
              while (await iter.moveNext()) {
                if (iter.current.isNotEmpty) {
                  sawTlsClientHello = iter.current[0] == 0x16;
                  break;
                }
              }
            }
          } else {
            socket.write('HTTP/1.1 200 OK\r\nContent-Length: 9\r\nConnection: close\r\n\r\nproxied!');
            socket.write('!');
            await socket.flush();
          }
        } catch (_) {
        } finally {
          await iter.cancel();
          socket.destroy();
        }
      });

      final proxyCfg = NetworkProxyConfig.custom(
        host: '127.0.0.1',
        port: proxySrv.port,
        username: 'u1',
        password: 'p1',
      );
      final client = JsNetworkGuard.createPinnedCanonicalClient(proxyConfig: proxyCfg);
      addTearDown(() => client.close(force: true));

      final httpRes = await client.send(method: 'GET', uri: Uri.parse('http://example.com/item'));
      final httpBody = utf8.decode(await httpRes.stream.fold<List<int>>([], (a, b) => a..addAll(b)));
      expect(httpRes.statusCode, 200);
      expect(httpBody, 'proxied!!');
      expect(seenRequests[0][0], 'GET http://example.com/item HTTP/1.1');
      expect(seenRequests[0][1], 'Host: example.com');
      expect(seenRequests[0].any((l) => l.startsWith('Proxy-Authorization: Basic ')), isTrue);

      await expectLater(
        client.send(method: 'GET', uri: Uri.parse('https://example.com/secure'), connectTimeout: const Duration(seconds: 2)),
        throwsA(anything),
      );
      expect(seenRequests[1][0], 'CONNECT example.com:443 HTTP/1.1');
      expect(seenRequests[1][1], 'Host: example.com:443');
      expect(seenRequests[1].any((l) => l.startsWith('Proxy-Authorization: Basic ')), isTrue);
      expect(sawTlsClientHello, isTrue);

      for (final blocked in ['http://10.0.0.1/a', 'http://192.168.1.1/a', 'http://169.254.169.254/latest']) {
        await expectLater(
          client.send(method: 'GET', uri: Uri.parse(blocked)),
          throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'SSRF_BLOCKED')),
        );
      }

      final directClient = JsNetworkGuard.createPinnedCanonicalClient(proxyConfig: const NetworkProxyConfig.direct());
      addTearDown(() => directClient.close(force: true));
      await expectLater(
        directClient.send(method: 'GET', uri: Uri.parse('http://198.18.1.54/fake')),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'DNS_REBINDING_BLOCKED')),
      );
    });

    test('strict Host-first WAF server returns 200 for proxy, CDN router, cover cache, download guard, and JS guard', () async {
      final jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(64, 7)]);
      final payloadBytes = Uint8List.fromList(List<int>.filled(20 * 1024, 0x5A));
      final wafSrv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(wafSrv.close);

      wafSrv.listen((socket) async {
        try {
          final lines = await readHeadLines(socket, <int>[]);
          if (lines.isEmpty) return;
          final reqPath = lines[0].split(' ')[1];
          final hostFirst = lines.length >= 2 && lines[1].startsWith('Host: ');
          final validUa = lines.any((l) => l.startsWith('User-Agent: ') && !l.contains('Dart/'));
          if (!hostFirst || !validUa || reqPath == '/force-403') {
            socket.write('HTTP/1.1 403 Forbidden\r\nContent-Length: 11\r\nConnection: close\r\n\r\nwaf-blocked');
            await socket.flush();
            return;
          }
          if (reqPath == '/cover.jpg') {
            socket.write('HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: ${jpegBytes.length}\r\nConnection: close\r\n\r\n');
            socket.add(jpegBytes);
          } else if (reqPath == '/stream.mp4' || reqPath == '/probe.bin') {
            socket.write('HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: ${payloadBytes.length}\r\nConnection: close\r\n\r\n');
            socket.add(payloadBytes);
          } else {
            socket.write('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 9\r\nConnection: close\r\n\r\n{"ok":1}\n');
          }
          await socket.flush();
        } catch (_) {
        } finally {
          socket.destroy();
        }
      });

      final base = 'http://127.0.0.1:${wafSrv.port}';
      final bundle = NetworkClientBundle();
      addTearDown(bundle.close);

      // 1) LocalStreamProxy: 200 OK on strict WAF + structured log on upstream 403.
      final logs = <String>[];
      final proxy = LocalStreamProxy(
        dio: bundle.downloadDio,
        allowLoopbackForTest: true,
        onDiagnostic: (level, tag, msg) => logs.add('$level:$tag:$msg'),
      );
      addTearDown(proxy.dispose);
      final proxyUri = await proxy.registerSession(videoId: 'waf_ok', cdnUrls: ['$base/stream.mp4']);
      final client = HttpClient();
      addTearDown(client.close);
      final pResp = await (await client.getUrl(proxyUri)).close();
      expect(pResp.statusCode, 200);
      await pResp.drain<void>();

      final p403Uri = await proxy.registerSession(videoId: 'waf_403', cdnUrls: ['$base/force-403']);
      final p403Resp = await (await client.getUrl(p403Uri)).close();
      expect(p403Resp.statusCode, 403);
      await p403Resp.drain<void>();
      expect(logs.any((l) => l.contains('status=403') && l.contains('host=127.0.0.1')), isTrue);

      // 2) CdnSpeedTester (CdnSmartRouter)
      final tester = CdnSpeedTester(dio: bundle.speedTestDio, allowLoopbackForTest: true);
      final node = await tester.testSingleNode(0, '$base/probe.bin');
      expect(node.testSuccess, isTrue);

      // 3) CoverCacheManager
      final tmpDir = await Directory.systemTemp.createTemp('zako_waf_cover_');
      addTearDown(() async { if (await tmpDir.exists()) await tmpDir.delete(recursive: true); });
      final coverMgr = CoverCacheManager(cacheDir: tmpDir.path, coverDio: bundle.coverDio, allowLoopbackForTest: true);
      expect(await coverMgr.ensureCoverPersisted('waf_cover', '$base/cover.jpg'), isNotNull);

      // 4) DownloadSecurityGuard
      const dlGuard = DownloadSecurityGuard(allowLoopbackForTest: true);
      final dlWrapped = dlGuard.createGuardedDio(bundle.downloadDio);
      if (dlWrapped.ownsDio) addTearDown(() => dlWrapped.dio.close(force: true));
      final dlResp = await dlGuard.sendGuarded<String>(
        dio: dlWrapped.dio, method: 'GET', url: '$base/api.json', responseType: ResponseType.plain,
      );
      expect(dlResp.response.statusCode, 200);

      // 5) JsNetworkGuard.send
      final jsGuard = JsNetworkGuard(
        dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
        socketConnector: (_, _, _, _) => Socket.startConnect(InternetAddress.loopbackIPv4, wafSrv.port),
      );
      final jsResp = await jsGuard.send(
        JsGuardHttpRequest(url: 'http://waf.example.com:${wafSrv.port}/api.json'),
        allowedDomains: const {'waf.example.com'},
      );
      expect(jsResp.statusCode, 200);
      expect(jsResp.bodyText, contains('"ok":1'));
    });
  });
}
