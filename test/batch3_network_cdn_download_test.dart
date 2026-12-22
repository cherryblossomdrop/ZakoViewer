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
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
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
}
