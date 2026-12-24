import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';

class _FakePlayerKernel implements PlayerKernel {
  final positionController = StreamController<Duration>.broadcast();
  final durationController = StreamController<Duration>.broadcast();
  final bufferController = StreamController<Duration>.broadcast();
  final playingController = StreamController<bool>.broadcast();
  final bufferingController = StreamController<bool>.broadcast();
  final completedController = StreamController<bool>.broadcast();

  final List<String> openedUris = [];
  final List<Map<String, String>> openedHeaders = [];
  final List<bool> autoPlays = [];
  final List<Duration> seeks = [];
  final List<double> rates = [];
  final List<double> volumes = [];
  final List<String> hwDecModes = [];
  int playCalls = 0;
  int pauseCalls = 0;
  int disposeCalls = 0;

  @override
  Stream<Duration> get positionStream => positionController.stream;

  @override
  Stream<Duration> get durationStream => durationController.stream;

  @override
  Stream<Duration> get bufferStream => bufferController.stream;

  @override
  Stream<bool> get playingStream => playingController.stream;

  @override
  Stream<bool> get bufferingStream => bufferingController.stream;

  @override
  Stream<int?> get bufferingSpeedStream => const Stream.empty();

  @override
  Stream<bool> get completedStream => completedController.stream;

  @override
  Stream<PlayerVideoSize> get videoSizeStream => const Stream.empty();

  @override
  VideoController? get videoController => null;

  @override
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
  }) async {
    openedUris.add(uriOrPath);
    openedHeaders.add(headers);
    autoPlays.add(autoPlay);
  }

  @override
  Future<void> play() async => playCalls++;

  @override
  Future<void> pause() async => pauseCalls++;

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Future<void> setRate(double rate) async => rates.add(rate);

  @override
  Future<void> setVolume(double volumeZeroToOne) async =>
      volumes.add(volumeZeroToOne);

  @override
  Future<void> setHardwareDecoding(String hwDecMode) async =>
      hwDecModes.add(hwDecMode);

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await positionController.close();
    await durationController.close();
    await bufferController.close();
    await playingController.close();
    await bufferingController.close();
    await completedController.close();
  }
}

class _SpyMediaControlBridge implements PlatformMediaControlBridge {
  final List<double> brightnessChanges = [];
  final List<double> volumeChanges = [];
  int resetBrightnessCalls = 0;

  @override
  Future<double?> getBrightness() async => 0.72;

  @override
  Future<bool> setBrightness(double value) async {
    brightnessChanges.add(value);
    return true;
  }

  @override
  Future<void> resetBrightness() async => resetBrightnessCalls++;

  @override
  Future<double?> getVolume() async => 0.65;

  @override
  Future<void> setVolume(double value) async => volumeChanges.add(value);
}

VideoItem _sampleVideo({
  String id = 'vid_stream_1',
  List<String> mp4Lines = const [],
  List<String> videoLines = const [],
}) {
  return VideoItem(
    id: id,
    title: 'Stream Proxy Test Video',
    barcode: 'ZK-STREAM-01',
    author: 'Tester',
    viewsCount: 1000,
    viewsLabel: '1.0K',
    publishDate: '2026-11-27',
    timestampDaysAgo: 0,
    duration: '05:00',
    sizeLabel: '120 MB',
    resolution: '1080P',
    category: '精选',
    tags: const ['Test'],
    company: 'Zako',
    series: 'Test',
    isVip: true,
    posterSeed: 1,
    mp4Lines: mp4Lines,
    videoLines: videoLines,
  );
}

void main() {
  group('LocalStreamProxy', () {
    test('slices Range 206 requests and fails over from 502 node to healthy node', () async {
      final payload = List<int>.generate(1024, (i) => i % 251);
      final failingServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => failingServer.close(force: true));
      failingServer.listen((req) async {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      });

      final healthyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => healthyServer.close(force: true));
      healthyServer.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts[1].isNotEmpty ? int.parse(parts[1]) : payload.length - 1;
          final slice = payload.sublist(start, end + 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${payload.length}',
          );
          req.response.headers.contentType = ContentType('video', 'mp4');
          req.response.contentLength = slice.length;
          if (req.method != 'HEAD') {
            req.response.add(slice);
          }
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          if (req.method != 'HEAD') {
            req.response.add(payload);
          }
        }
        await req.response.close();
      });

      final proxy = LocalStreamProxy(dio: Dio(), allowLoopbackForTest: true);
      addTearDown(proxy.dispose);

      expect(proxy.isRunning, isFalse);
      final proxyUri = await proxy.registerSession(
        videoId: 'v_failover',
        cdnUrls: [
          'http://127.0.0.1:${failingServer.port}/video.mp4',
          'http://127.0.0.1:${healthyServer.port}/video.mp4',
        ],
        headers: const {'Referer': 'https://example.com'},
      );
      expect(proxy.isRunning, isTrue);

      final client = HttpClient();
      addTearDown(client.close);

      // Verify 206 Partial Content byte-exact slice after automatic 502 failover.
      final getReq = await client.getUrl(proxyUri);
      getReq.headers.set(HttpHeaders.rangeHeader, 'bytes=100-299');
      final getResp = await getReq.close();
      final body = await getResp.fold<List<int>>([], (acc, c) => acc..addAll(c));

      expect(getResp.statusCode, HttpStatus.partialContent);
      expect(
        getResp.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 100-299/${payload.length}',
      );
      expect(getResp.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
      expect(getResp.headers.contentType?.mimeType, 'video/mp4');
      expect(body, payload.sublist(100, 300));

      // Verify HEAD request works and invalid token returns 403.
      final headReq = await client.openUrl('HEAD', proxyUri);
      headReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-9');
      final headResp = await headReq.close();
      await headResp.drain<void>();
      expect(headResp.statusCode, HttpStatus.partialContent);

      final badTokenReq = await client.getUrl(
        proxyUri.replace(queryParameters: {'token': 'invalid'}),
      );
      final badResp = await badTokenReq.close();
      await badResp.drain<void>();
      expect(badResp.statusCode, HttpStatus.forbidden);

      proxy.stopSession('v_failover');
      final stoppedReq = await client.getUrl(proxyUri);
      final stoppedResp = await stoppedReq.close();
      await stoppedResp.drain<void>();
      expect(stoppedResp.statusCode, HttpStatus.notFound);
    });
  });

  group('PlaybackSourceCoordinator', () {
    test('prioritizes local completed file unless forceOnline, and handles auto/manual CDN & proxy', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_b5_coord_');
      addTearDown(() => tempDir.delete(recursive: true));
      final localFile = File('${tempDir.path}/cached.mp4')
        ..writeAsBytesSync(const [1, 2, 3, 4]);

      final serverA = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final serverB = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => serverA.close(force: true));
      addTearDown(() => serverB.close(force: true));

      final slowHead = List<int>.filled(8 * 1024, 7);
      final slowTail = List<int>.filled(32 * 1024, 7);
      final fastPayload = List<int>.filled(256 * 1024, 9);
      serverA.listen((req) async {
        req.response.statusCode = HttpStatus.partialContent;
        req.response.add(slowHead);
        await req.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 150));
        req.response.add(slowTail);
        await req.response.close();
      });
      serverB.listen((req) async {
        req.response.statusCode = HttpStatus.partialContent;
        req.response.add(fastPayload);
        await req.response.close();
      });

      final urlA = 'http://127.0.0.1:${serverA.port}/a.mp4';
      final urlB = 'http://127.0.0.1:${serverB.port}/b.mp4';
      final video = _sampleVideo(mp4Lines: [urlA, urlB]);

      final container = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(activeSourceId: 'mock_video'),
              ),
            ),
          ),
          cdnSmartRouterProvider.overrideWith(
            (ref) => CdnSmartRouter(
              speedTester: CdnSpeedTester(
                dio: ref.watch(networkClientsProvider).speedTestDio,
                allowLoopbackForTest: true,
              ),
            ),
          ),
          localStreamProxyProvider.overrideWith(
            (ref) {
              final proxy = LocalStreamProxy(
                dio: ref.watch(networkClientsProvider).downloadDio,
                allowLoopbackForTest: true,
              );
              ref.onDispose(() => unawaited(proxy.dispose()));
              return proxy;
            },
          ),
          playbackSourceCoordinatorProvider.overrideWith(
            (ref) => PlaybackSourceCoordinator(
              readCompletedDownloads: () => ref.read(completedDownloadsProvider),
              readSettings: () => ref.read(settingsProvider),
              readCdnRouter: () => ref.read(cdnSmartRouterProvider),
              readStreamProxy: () => ref.read(localStreamProxyProvider),
              allowLoopbackForTest: true,
            ),
          ),
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(seed: [video]),
          ),
          downloadsRepositoryProvider.overrideWithValue(
            InMemoryDownloadsRepository(
              seedTasks: [
                DownloadTask(
                  videoId: video.id,
                  title: video.title,
                  duration: video.duration,
                  sizeLabel: '1 MB',
                  savePath: localFile.path,
                  resolution: '1080P',
                  progress: 1.0,
                  speedLabel: '已完成',
                  isCompleted: true,
                  isPaused: false,
                  posterSeed: 1,
                ),
              ],
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final coordinator = container.read(playbackSourceCoordinatorProvider);

      // 1. Local completed download takes priority.
      final localResolved = await coordinator.resolve(
        videoId: video.id,
        video: video,
      );
      expect(localResolved?.isLocalFile, isTrue);
      expect(localResolved?.uriOrPath, localFile.path);
      expect(localResolved?.selectedNode, isNull);

      // 2. forceOnline overrides local file and selects fastest CDN node (serverB).
      final autoOnline = await coordinator.resolve(
        videoId: video.id,
        forceOnline: true,
        video: video,
      );
      expect(autoOnline?.isLocalFile, isFalse);
      expect(autoOnline?.usesProxy, isFalse);
      expect(autoOnline?.uriOrPath, urlB);

      // 3. Manual preferred node + proxy mode registers LocalStreamProxy session.
      container.read(settingsProvider.notifier).setAutoCdnRoute(false);
      container.read(settingsProvider.notifier).setPreferredCdnNode('线路 2');
      container.read(settingsProvider.notifier).setDefaultEngine('系统内核 (省电)');
      final proxied = await coordinator.resolve(
        videoId: video.id,
        forceOnline: true,
        video: video,
      );
      expect(proxied?.isLocalFile, isFalse);
      expect(proxied?.usesProxy, isTrue);
      expect(proxied?.selectedNode?.url, urlB);
      expect(proxied?.uriOrPath, startsWith('http://127.0.0.1:'));
    });
  });

  group('PlayerSessionNotifier & VideoDetailNotifier with PlayerKernel', () {
    test('drives PlayerKernel lifecycle, streams, gestures, media bridge, and watch history resume/save', () async {
      final createdKernels = <_FakePlayerKernel>[];
      final spyMedia = _SpyMediaControlBridge();
      final historyRepo = InMemoryHistoryRepository(
        seedEntries: const [
          WatchHistoryEntry(
            videoId: 'v_kernel',
            title: 'Kernel Video',
            duration: '05:00',
            progressLabel: '01:05',
            dayBucket: '今天',
            watchedAt: '昨天',
            posterSeed: 1,
            playbackPositionMs: 65000,
            totalDurationMs: 300000,
          ),
        ],
      );
      final video = _sampleVideo(
        id: 'v_kernel',
        mp4Lines: const ['https://cdn.example.com/v_kernel.mp4'],
      );

      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(seed: [video]),
          ),
          historyRepositoryProvider.overrideWithValue(historyRepo),
          platformMediaControlBridgeProvider.overrideWithValue(spyMedia),
          playerKernelFactoryProvider.overrideWithValue(() {
            final k = _FakePlayerKernel();
            createdKernels.add(k);
            return k;
          }),
        ],
      );
      addTearDown(container.dispose);

      container.read(settingsProvider.notifier).setAutoCdnRoute(false);
      container.read(settingsProvider.notifier).setHwDecMode('mediacodec');

      const args = PlayerSessionArgs(videoId: 'v_kernel');
      final sub = container.listen(playerSessionProvider(args), (_, _) {});
      final notifier = container.read(playerSessionProvider(args).notifier);

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(createdKernels, hasLength(1));
      final kernel = createdKernels.first;

      // Before duration probe completes, seek is queued rather than sent raw.
      expect(kernel.openedUris, ['https://cdn.example.com/v_kernel.mp4']);
      expect(kernel.autoPlays, [true]);
      expect(kernel.hwDecModes, contains('mediacodec'));
      expect(kernel.seeks, isEmpty);

      // Live stream updates propagate and flush the queued resume seek once ready.
      kernel.durationController.add(const Duration(seconds: 300));
      await Future<void>.delayed(Duration.zero);
      expect(kernel.seeks, contains(const Duration(seconds: 65)));
      kernel.positionController.add(const Duration(seconds: 65));
      kernel.bufferController.add(const Duration(seconds: 120));
      kernel.positionController.add(const Duration(seconds: 80));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      var state = container.read(playerSessionProvider(args));
      expect(state.totalSeconds, 300);
      expect(state.currentSeconds, 80);
      expect(state.bufferedProgress, closeTo(0.4, 0.01));

      // Play/pause, seek, rate, long-press boost, and live hwdec change.
      notifier.togglePlayPause();
      expect(kernel.pauseCalls, 1);
      notifier.togglePlayPause();
      expect(kernel.playCalls, 1);

      notifier.commitScrub(150);
      expect(kernel.seeks.last, const Duration(seconds: 150));

      notifier.setPlaybackSpeed(1.25);
      expect(kernel.rates.last, 1.25);
      notifier.startLongPressSpeed();
      expect(kernel.rates.last, 2.0);
      notifier.stopLongPressSpeed();
      expect(kernel.rates.last, 1.25);

      container.read(settingsProvider.notifier).setHwDecMode('mediacodec-copy');
      await Future<void>.delayed(Duration.zero);
      expect(kernel.hwDecModes.last, 'mediacodec-copy');

      // Vertical brightness/volume gestures invoke MediaControlBridge + kernel volume.
      notifier.beginVerticalAdjust(true);
      notifier.updateVerticalAdjust(-50, 500);
      expect(spyMedia.brightnessChanges, isNotEmpty);

      notifier.beginVerticalAdjust(false);
      notifier.updateVerticalAdjust(-50, 500);
      expect(spyMedia.volumeChanges, isNotEmpty);
      expect(kernel.volumes, isNotEmpty);

      // Watch history saved playbackPositionMs & totalDurationMs.
      final savedAfterSeek = historyRepo
          .loadEntries()
          .firstWhere((e) => e.videoId == 'v_kernel');
      expect(savedAfterSeek.playbackPositionMs, 150000);
      expect(savedAfterSeek.totalDurationMs, 300000);
      expect(savedAfterSeek.isVip, isTrue);

      // Closing player session disposes kernel & resets brightness.
      sub.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(kernel.disposeCalls, 1);
      expect(spyMedia.resetBrightnessCalls, 1);

      // Re-opening unified PlayerSessionNotifier resumes from saved history position without duplicate seeks.
      const inlineArgs = PlayerSessionArgs(videoId: 'v_kernel');
      final detailSub = container.listen(
        playerSessionProvider(inlineArgs),
        (_, _) {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(createdKernels, hasLength(2));
      final detailKernel = createdKernels[1];
      final detailState = container.read(playerSessionProvider(inlineArgs));
      expect(detailState.currentSeconds, 150.0);
      expect(detailKernel.openedUris, ['https://cdn.example.com/v_kernel.mp4']);
      expect(detailKernel.autoPlays, [true]);
      expect(detailKernel.seeks, isEmpty);

      final detailNotifier =
          container.read(playerSessionProvider(inlineArgs).notifier);
      detailNotifier.togglePlayPause();
      expect(detailKernel.pauseCalls, 1);
      detailNotifier.togglePlayPause();
      expect(detailKernel.playCalls, 1);
      detailNotifier.commitScrub(180);
      expect(detailKernel.seeks, isEmpty);
      detailKernel.durationController.add(const Duration(seconds: 300));
      await Future<void>.delayed(Duration.zero);
      expect(detailKernel.seeks.last, const Duration(seconds: 180));
      detailSub.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(detailKernel.disposeCalls, 1);
    });
  });
}
