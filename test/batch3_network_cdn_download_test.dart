import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/cdn/cdn_smart_router.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/config/app_version.dart';
import 'package:zako_viewer/core/cover/cover_cache_manager.dart';
import 'package:zako_viewer/core/download/download_migration_helper.dart';
import 'package:zako_viewer/core/download/multi_node_downloader.dart';
import 'package:zako_viewer/core/network/network_client_provider.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/data/local/zako_database.dart';
import 'package:zako_viewer/data/models/library_models.dart';
import 'package:zako_viewer/data/repositories/catalog_repository.dart';
import 'package:zako_viewer/data/repositories/drift_library_repositories.dart';
import 'package:zako_viewer/data/repositories/library_repositories.dart';
import 'package:zako_viewer/data/source/cosav/cos_api_client.dart';
import 'package:zako_viewer/data/source/cosav/cos_crypto.dart';
import 'package:zako_viewer/data/source/cosav/cos_models.dart';
import 'package:zako_viewer/data/source/video_data_source.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/home/application/home_feed_notifier.dart';
import 'package:zako_viewer/features/player/presentation/player_dialogs.dart';

String _encryptPayload(Object payload) {
  final cipher = CosCrypto.encrypt(jsonEncode(payload));
  return jsonEncode({'code': 200, 'status': 200, 'data': cipher});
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
  group('CosCrypto AES-256-ECB & Isolate helpers', () {
    test('derives exact keyHex and round-trips UTF-8 strings and Isolate JSON', () async {
      expect(CosCrypto.keyHex, '58de4cb9bf7ce1ab6fe84ca0889e8445');
      expect(utf8.encode(CosCrypto.keyHex).length, 32);

      const sample = '{"title":"ZakoViewer 2.0 测试","count":42}';
      final encrypted = CosCrypto.encrypt(sample);
      expect(encrypted, isNotEmpty);
      expect(CosCrypto.decrypt(encrypted), sample);
      expect(await CosCrypto.decryptInIsolate(encrypted), sample);

      final decoded = await CosCrypto.decryptAndDecodeJsonInIsolate(encrypted);
      expect(decoded, {'title': 'ZakoViewer 2.0 测试', 'count': 42});

      final envelope = jsonEncode({'code': 0, 'data': encrypted});
      final res = await CosCrypto.parseAndDecryptEnvelopeInIsolate(envelope);
      expect(res.hasError, isFalse);
      expect(res.payload, {'title': 'ZakoViewer 2.0 测试', 'count': 42});
    });
  });

  group('CosApiClient, CosAvDataSource & Live Home/Detail integration', () {
    test('decodes encrypted endpoints, enforces 1-based page, and surfaces errors', () async {
      String? capturedListsQuery;
      String? capturedTokenParam;
      String? capturedDeviceId;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        capturedTokenParam = req.headers.value('Tokenparam');
        capturedDeviceId = req.headers.value('X-Device-Id');

        if (req.uri.path == '/video/recommend') {
          req.response
            ..statusCode = 200
            ..write(_encryptPayload([
              {
                'id': 'cos101',
                'title': '推荐Cosplay作品',
                'photo': 'https://img.example.com/101.jpg',
                'duration': '185',
                'viewnumber': '12500',
                'adddate': '2026-11-20',
                'is_exclusive': 0,
                'tags': '原神,Cosplay',
              },
            ]));
        } else if (req.uri.path == '/video/lists') {
          capturedListsQuery = req.uri.query;
          req.response
            ..statusCode = 200
            ..write(_encryptPayload({
              'totalCnt': '42',
              'page': 2,
              'list': [
                {
                  'id': 'cos202',
                  'title': '第2页搜索结果',
                  'duration': '04:10',
                  'hits': 8800,
                  'is_exclusive': '1',
                },
              ],
            }));
        } else if (req.uri.path == '/video/videoinfo') {
          final reqId = req.uri.queryParameters['id'] ?? 'cos101';
          if (reqId == 'ratelimit') {
            req.response.statusCode = 429;
          } else if (reqId == 'bizerr') {
            req.response
              ..statusCode = 200
              ..write(jsonEncode({'code': 5001, 'msg': '参数校验失败'}));
          } else {
            req.response
              ..statusCode = 200
              ..write(_encryptPayload({
                'id': reqId,
                'title': '推荐Cosplay作品完整详情',
                'duration': '320',
                'video_url': ['https://cdn1.example.com/a.m3u8'],
                'video_url_mp4': ['https://cdn2.example.com/a.mp4'],
                'comments': [
                  {'username': '观众A', 'comment': '画质很清晰', 'addtime': '2026-11-26'},
                ],
                'cnxh': [
                  {'id': 'cos303', 'title': '关联推荐视频', 'duration': '02:30'},
                ],
              }));
          }
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final bundle = NetworkClientBundle();
      addTearDown(() => bundle.close(force: true));
      final baseUrl = 'http://127.0.0.1:${server.port}';
      final client = CosApiClient(dio: bundle.apiDio, baseUrlOverride: baseUrl);
      final dataSource = CosAvDataSource(client);

      final rec = await dataSource.getRecommend();
      expect(rec.length, 1);
      expect(rec.first.id, 'cos101');
      expect(rec.first.duration, '03:05');
      expect(capturedTokenParam, startsWith('CosAppMakeBigMoney,'));
      expect(capturedDeviceId?.length, 32);

      final firstPage = await dataSource.getVideoLists(
        page: 1,
        keyword: 'ノエル',
      );
      expect(capturedListsQuery, contains('page=0'));
      expect(capturedListsQuery, contains('limit=30'));
      expect(firstPage.page, 1);
      expect(firstPage.pageSize, 30);

      final listPage = await dataSource.getVideoLists(
        page: 2,
        order: 'mr',
        keyword: 'Cos',
      );
      expect(capturedListsQuery, contains('page=1'));
      expect(capturedListsQuery, contains('limit=30'));
      expect(capturedListsQuery, contains('order=mr'));
      expect(capturedListsQuery, contains('kw=Cos'));
      expect(listPage.page, 2);
      expect(listPage.totalCount, 42);
      expect(listPage.items.single.isVip, isTrue);

      await expectLater(
        client.getVideoDetail('ratelimit'),
        throwsA(isA<CosApiException>().having((e) => e.code, 'code', 429)),
      );
      await expectLater(
        client.getVideoDetail('bizerr'),
        throwsA(
          isA<CosApiException>().having((e) => e.rawMessage, 'rawMessage', '参数校验失败'),
        ),
      );

      // Wire into live HomeFeedNotifier + VideoDetailNotifier.
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          cosApiClientProvider.overrideWithValue(client),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(homeFeedProvider).status, HomeFeedStatus.dataSourceDisabled);
      container.read(homeFeedProvider.notifier).submitSearch(kAppVersionUnlockCipher);
      await container.read(homeFeedProvider.notifier).refreshLiveFeed();

      final homeState = container.read(homeFeedProvider);
      expect(homeState.status, HomeFeedStatus.ready);
      expect(homeState.remoteItems.map((e) => e.id), ['cos101']);
      expect(container.read(videosByIdProvider)['cos101'], isNotNull);

      final detailSub = container.listen(videoDetailSessionProvider('cos101'), (_, _) {});
      addTearDown(detailSub.close);
      await container.read(videoDetailSessionProvider('cos101').notifier).refreshRemoteDetail();

      final enriched = container.read(videosByIdProvider)['cos101']!;
      expect(enriched.mp4Lines, ['https://cdn2.example.com/a.mp4']);
      expect(enriched.comments.single.content, '画质很清晰');
      expect(container.read(relatedVideosProvider('cos101')).single.id, 'cos303');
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

      final router = CdnSmartRouter(speedTester: CdnSpeedTester(dio: bundle.speedTestDio));
      final best = await router.autoSelectFastestNode(['$base/slow', '$base/fast']);
      expect(seenRange, 'bytes=0-524287');
      expect(best.testSuccess, isTrue);
      expect(best.url, '$base/fast');
      expect(router.nodes.first.url, '$base/fast');

      final container = ProviderContainer(
        overrides: [networkClientsProvider.overrideWithValue(bundle)],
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
      final coverBytes = Uint8List.fromList(List.generate(2048, (i) => i % 255));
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
          // Drip first chunk slowly on initial run so pause captures partial state.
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
      final downloader = MultiNodeDownloader(downloadDio: bundle.downloadDio);

      // 1. Start multi-chunk download, pause mid-flight, verify .part & .meta.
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

      // 2. Resume from .meta + .part and verify byte-exact completion.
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

      // 3. CoverCacheManager persistence + byte formatting + cleanup preserving .mp4.
      final coverMgr = CoverCacheManager(cacheDir: cacheDir, coverDio: bundle.coverDio);
      final coverFile = await coverMgr.ensureCoverPersisted('vid_01', '$base/cover.jpg');
      expect(coverFile, isNotNull);
      expect(await coverMgr.hasValidCover('vid_01'), isTrue);
      expect(await coverMgr.computeCacheBytes(), coverBytes.length);
      expect(StorageByteFormatter.formatBytes(coverBytes.length), '2.0 KB');

      final mp4InsideCache = File(path.join(cacheDir, 'keep.mp4'))..writeAsBytesSync([1, 2, 3]);
      await coverMgr.clearCacheDirectory();
      expect(await coverMgr.computeCacheBytes(), 0);
      expect(await mp4InsideCache.exists(), isTrue);

      // 4. DownloadMigrationHelper 64KB chunked migration + Drift savePath update.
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
  });
}
