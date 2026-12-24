import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';

class _SpyPlayerKernel implements PlayerKernel {
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<Duration>.broadcast();
  final _playCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _compCtrl = StreamController<bool>.broadcast();
  final _sizeCtrl = StreamController<PlayerVideoSize>.broadcast();

  int openCount = 0;
  int playCount = 0;
  int pauseCount = 0;
  int disposeCount = 0;
  bool isCurrentlyPlaying = false;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durCtrl.stream;
  @override
  Stream<Duration> get bufferStream => _bufCtrl.stream;
  @override
  Stream<bool> get playingStream => _playCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  @override
  Stream<int?> get bufferingSpeedStream => const Stream.empty();
  @override
  Stream<bool> get completedStream => _compCtrl.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => _sizeCtrl.stream;
  @override
  PlayerVideoHandle? get videoController => null;

  @override
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
  }) async {
    openCount++;
    isCurrentlyPlaying = autoPlay;
    if (autoPlay) playCount++;
  }

  @override
  Future<void> play() async {
    isCurrentlyPlaying = true;
    playCount++;
  }

  @override
  Future<void> pause() async {
    isCurrentlyPlaying = false;
    pauseCount++;
  }

  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async {
    isCurrentlyPlaying = false;
    disposeCount++;
    await Future.wait([
      _posCtrl.close(),
      _durCtrl.close(),
      _bufCtrl.close(),
      _playCtrl.close(),
      _bufferingCtrl.close(),
      _compCtrl.close(),
      _sizeCtrl.close(),
    ]);
  }
}

class _CountingResolver implements StreamLineResolver {
  _CountingResolver({this.onResolve});

  final Future<ResolvedStreamResult?> Function(
    VideoStreamLine line,
    CancelToken? cancelToken,
  )? onResolve;

  int resolveCalls = 0;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) async {
    resolveCalls++;
    if (onResolve != null) return onResolve!(line, cancelToken);
    return const ResolvedStreamResult(
      url: 'https://cdn.example.com/resolved.mp4',
      headers: {'Referer': 'https://beta.example.com/'},
    );
  }
}

class _StubDetailDataSource extends VideoDataSource {
  _StubDetailDataSource({
    required this.sourceId,
    required this.detailItem,
    this.resolver,
    this.delay = Duration.zero,
  });

  final String sourceId;
  final VideoItem detailItem;
  final StreamLineResolver? resolver;
  final Duration delay;

  @override
  String get id => sourceId;
  @override
  String get displayName => sourceId;
  @override
  StreamLineResolver? get streamResolver => resolver;
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('mb_');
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
  }) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (cancelToken?.isCancelled == true) return null;
    return detailItem;
  }

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

class _TestSettingsNotifier extends AppSettingsNotifier {
  _TestSettingsNotifier(this.initial);
  final AppSettingsState initial;

  @override
  AppSettingsState build() => initial;
}

VideoItem _sampleVideo({
  required String id,
  required String title,
  required String sourceId,
  List<String> videoLines = const ['https://cdn.example.com/v.mp4'],
  List<VideoStreamLine> namedLines = const [],
}) {
  return VideoItem(
    id: id,
    title: title,
    barcode: id.toUpperCase(),
    author: 'Tester',
    viewsCount: 100,
    viewsLabel: '100',
    publishDate: '2026-12-01',
    timestampDaysAgo: 0,
    duration: '05:00',
    sizeLabel: '120 MB',
    resolution: '1080P',
    category: '推荐',
    tags: const ['tag1'],
    company: 'Studio',
    series: 'Series',
    isVip: false,
    posterSeed: 1,
    coverUrl: 'https://cdn.example.com/c.jpg',
    videoLines: videoLines,
    namedLines: namedLines,
    sourceId: sourceId,
  );
}

void main() {
  group('3. Bug 2: Watch history persistence & multi-source coexistence', () {
    test('recording source B before cold-start Drift stream emits preserves existing source A rows', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      await db.watchHistoryDao.insertOrUpdate(
        WatchHistoryEntity(
          videoId: 'ma_001',
          title: 'Old Alpha Video',
          duration: '12:00',
          watchedAt: 1000,
          playbackPositionMs: 120000,
          totalDurationMs: 720000,
        ),
      );
      final repo = DriftHistoryRepository(db);
      final container = ProviderContainer(
        overrides: [historyRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(watchHistoryStoreProvider.notifier);
      notifier.recordWatch(_sampleVideo(id: 'mb_901', title: 'New Beta', sourceId: 'mock_beta'));

      await Future<void>.delayed(const Duration(milliseconds: 120));
      final rows = await db.watchHistoryDao.getAll();
      expect(rows.map((r) => r.videoId).toSet(), {'ma_001', 'mb_901'});
      expect(container.read(watchHistoryStoreProvider).map((e) => e.videoId).toSet(), {'ma_001', 'mb_901'});

      notifier.recordWatch(_sampleVideo(id: 'ma_001', title: 'Old Alpha Video', sourceId: 'mock_alpha'));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final updatedRows = await db.watchHistoryDao.getAll();
      expect(updatedRows.first.videoId, 'ma_001');
      expect(updatedRows.length, 2);
      expect(updatedRows.first.playbackPositionMs, 120000);
    });

    test('offline local playback & online VideoDetail open both persist watch history', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final repo = DriftHistoryRepository(db);
      final dir = await Directory.systemTemp.createTemp('zako_hist_local_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final localFile = File(path.join(dir.path, 'ma_offline.mp4'))
        ..writeAsBytesSync(List<int>.filled(4096, 1));
      final spyKernel = _SpyPlayerKernel();

      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          historyRepositoryProvider.overrideWithValue(repo),
          playerKernelFactoryProvider.overrideWithValue(() => spyKernel),
        ],
      );
      addTearDown(container.dispose);

      container.read(downloadsStoreProvider.notifier).addDownload(
        _sampleVideo(id: 'ma_offline', title: 'Offline Alpha', sourceId: 'mock_alpha', videoLines: const []),
      );
      final sub = container.listen(
        playerSessionProvider(PlayerSessionArgs(videoId: 'ma_offline', localPath: localFile.path)),
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(sub.close);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      final rows = await db.watchHistoryDao.getAll();
      expect(rows.any((r) => r.videoId == 'ma_offline'), isTrue);

      final onlineVideo = _sampleVideo(id: 'ma_online', title: 'Online Alpha', sourceId: 'mock_alpha');
      container.read(remoteVideosCacheProvider.notifier).put(onlineVideo);
      final detailSub = container.listen(
        playerSessionProvider(const PlayerSessionArgs(videoId: 'ma_online')),
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(detailSub.close);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final rowsAfterDetail = await db.watchHistoryDao.getAll();
      expect(rowsAfterDetail.map((r) => r.videoId).toSet(), {'ma_offline', 'ma_online'});
    });
  });

  group('4. Bug 3: Orphan player audio & duplicate concurrent resolve', () {
    test('async resolve disposed mid-flight never opens/plays kernel and disposes it', () async {
      final resolveGate = Completer<ResolvedStreamResult?>();
      final resolver = _CountingResolver(
        onResolve: (_, _) => resolveGate.future,
      );
      final spyKernel = _SpyPlayerKernel();
      final detailVideo = _sampleVideo(
        id: 'mb_hawa',
        title: 'DEMO-391',
        sourceId: 'mock_beta',
        videoLines: const [],
        namedLines: const [
          VideoStreamLine(name: 'STREAM 1', url: 'https://beta.example.com/embed/1', isEmbed: true),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          playerKernelFactoryProvider.overrideWithValue(() => spyKernel),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([
              _StubDetailDataSource(sourceId: 'mock_beta', detailItem: detailVideo, resolver: resolver),
            ]),
          ),
        ],
      );
      container.read(remoteVideosCacheProvider.notifier).put(detailVideo);
      final sub = container.listen(
        playerSessionProvider(const PlayerSessionArgs(videoId: 'mb_hawa')),
        (_, _) {},
        fireImmediately: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(resolver.resolveCalls, 1);

      sub.close();
      container.dispose();
      resolveGate.complete(const ResolvedStreamResult(
        url: 'https://cdn.example.com/late.m3u8',
        headers: {'Referer': 'https://beta.example.com/'},
      ));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(spyKernel.openCount, 0);
      expect(spyKernel.playCount, 0);
      expect(spyKernel.isCurrentlyPlaying, isFalse);
      expect(spyKernel.disposeCount, greaterThanOrEqualTo(1));
    });

    test('cached video needing remote detail refresh fires only 1 resolve round', () async {
      final resolver = _CountingResolver();
      final spyKernel = _SpyPlayerKernel();
      final partialCached = _sampleVideo(
        id: 'mb_snos',
        title: 'DEMO-490-MR',
        sourceId: 'mock_beta',
        videoLines: const [],
        namedLines: const [
          VideoStreamLine(name: 'STREAM 1', url: 'https://beta.example.com/embed/2', isEmbed: true),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          playerKernelFactoryProvider.overrideWithValue(() => spyKernel),
          settingsProvider.overrideWith(() => _TestSettingsNotifier(const AppSettingsState(activeSourceId: 'mock_beta'))),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([
              _StubDetailDataSource(
                sourceId: 'mock_beta',
                detailItem: partialCached,
                resolver: resolver,
                delay: const Duration(milliseconds: 50),
              ),
            ]),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(remoteVideosCacheProvider.notifier).put(partialCached);

      final detailSub = container.listen(videoDetailSessionProvider('mb_snos'), (_, _) {}, fireImmediately: true);
      addTearDown(detailSub.close);
      final sub = container.listen(
        playerSessionProvider(const PlayerSessionArgs(videoId: 'mb_snos')),
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(resolver.resolveCalls, 1);
    });

    test('PlayerSessionNotifier ref-counting: exit without inline disposes kernel; shared inline+fullscreen stays alive until all detach', () async {
      final spyKernel = _SpyPlayerKernel();
      final dir = await Directory.systemTemp.createTemp('zako_exit_nodetail_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final localFile = File(path.join(dir.path, 'v01.mp4'))
        ..writeAsBytesSync(List<int>.filled(4096, 2));
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          playerKernelFactoryProvider.overrideWithValue(() => spyKernel),
        ],
      );
      addTearDown(container.dispose);

      // Case 1: Fullscreen-only (no inline detail attached) -> detachView immediately disposes kernel.
      final args = PlayerSessionArgs(videoId: 'v01', localPath: localFile.path);
      final sub = container.listen(playerSessionProvider(args), (_, _) {}, fireImmediately: true);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(spyKernel.openCount, 1);

      final notifier = container.read(playerSessionProvider(args).notifier);
      notifier.attachView(PlayerViewHost.fullscreen);
      notifier.detachView(PlayerViewHost.fullscreen);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        spyKernel.disposeCount,
        1,
        reason: 'logs=${container.read(logsProvider).map((l) => l.formattedLine).join(" || ")}',
      );
      expect(spyKernel.isCurrentlyPlaying, isFalse);
      sub.close();

      // Case 2: Both inline & fullscreen attached -> detaching fullscreen keeps kernel alive;
      // detaching inline afterwards disposes kernel cleanly.
      final sharedKernel = _SpyPlayerKernel();
      final sharedContainer = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          playerKernelFactoryProvider.overrideWithValue(() => sharedKernel),
        ],
      );
      addTearDown(sharedContainer.dispose);
      final sharedArgs = PlayerSessionArgs(videoId: 'v02', localPath: localFile.path);
      final sharedSub = sharedContainer.listen(
        playerSessionProvider(sharedArgs),
        (_, _) {},
        fireImmediately: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final sharedNotifier = sharedContainer.read(playerSessionProvider(sharedArgs).notifier);
      sharedNotifier.attachView(PlayerViewHost.inline);
      sharedNotifier.attachView(PlayerViewHost.fullscreen);
      expect(sharedContainer.read(playerSessionProvider(sharedArgs)).activeHost, PlayerViewHost.fullscreen);

      sharedNotifier.detachView(PlayerViewHost.fullscreen);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sharedKernel.disposeCount, 0);
      expect(sharedContainer.read(playerSessionProvider(sharedArgs)).activeHost, PlayerViewHost.inline);

      sharedNotifier.detachView(PlayerViewHost.inline);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sharedKernel.disposeCount, 1);
      sharedSub.close();
    });
  });
}
