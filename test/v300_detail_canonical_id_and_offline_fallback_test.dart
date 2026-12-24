import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent_ui;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';

class _SpyKernel implements PlayerKernel {
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<Duration>.broadcast();
  final _playCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _compCtrl = StreamController<bool>.broadcast();
  final _sizeCtrl = StreamController<PlayerVideoSize>.broadcast();

  final List<String> openedUris = [];
  int disposeCount = 0;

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
    openedUris.add(uriOrPath);
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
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
    disposeCount++;
    await Future.wait([
      _posCtrl.close(), _durCtrl.close(), _bufCtrl.close(), _playCtrl.close(),
      _bufferingCtrl.close(), _compCtrl.close(), _sizeCtrl.close(),
    ]);
  }
}

class _StubDetailDataSource extends VideoDataSource {
  _StubDetailDataSource({required this.onGetDetail});

  final Future<VideoItem?> Function(String id, CancelToken? cancelToken)
  onGetDetail;

  @override
  String get id => 'video.alpha';
  @override
  String get displayName => 'StubAlpha';
  @override
  bool ownsVideoId(String videoId) => true;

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
  }) => onGetDetail(id, cancelToken);

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
}

VideoItem _sampleVideo({
  required String id,
  required String title,
  String sourceId = 'video.alpha',
  String duration = '05:00',
  List<String> videoLines = const ['https://cdn.example.com/stream.mp4'],
}) {
  return VideoItem(
    id: id,
    title: title,
    barcode: id.toUpperCase(),
    author: 'AuthorA',
    viewsCount: 10,
    viewsLabel: '10',
    publishDate: '2026-12-01',
    timestampDaysAgo: 0,
    duration: duration,
    sizeLabel: '12 MB',
    resolution: '1080P',
    category: '推荐',
    tags: const ['tag1'],
    company: 'Studio',
    series: 'Series',
    isVip: false,
    posterSeed: 1,
    coverUrl: 'https://cdn.example.com/cover.jpg',
    videoLines: videoLines,
    sourceId: sourceId,
  );
}

DownloadTask _completedTask({
  required String videoId,
  required String savePath,
  required String title,
  String duration = '06:30',
  String sourceId = 'video.alpha',
}) {
  return DownloadTask(
    videoId: videoId,
    title: title,
    duration: duration,
    sizeLabel: '8 MB',
    savePath: savePath,
    resolution: '1080P',
    progress: 1.0,
    speedLabel: '完成',
    isCompleted: true,
    isPaused: false,
    posterSeed: 2,
    coverUrl: 'https://cdn.example.com/local_cover.jpg',
    author: 'LocalAuthor',
    viewsLabel: '88',
    totalBytes: 4096,
    downloadedBytes: 4096,
    status: 'COMPLETED',
    sourceId: sourceId,
  );
}

Widget _wrapDetailApp(Widget child) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
  );
  return MaterialApp(
    theme: AppThemeBuilder.buildMaterialTheme(
      colorScheme: scheme,
      visualStyle: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
    ),
    builder: (context, widget) => fluent_ui.FluentTheme(
      data: AppThemeBuilder.buildFluentTheme(
        colorScheme: scheme,
        visualStyle: AppVisualStyle.material3,
        supportsNativeWindowEffects: false,
      ),
      child: widget ?? const SizedBox.shrink(),
    ),
    home: child,
  );
}

File _createTempMediaFile(String prefix, String fileName) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return File(path.join(dir.path, fileName))
    ..writeAsBytesSync(List<int>.filled(4096, 7));
}

Future<void> _pumpDetailFrames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  group('Canonicalized plugin videoId alias handling', () {
    test(
      'caches detail under both requested alias and canonical id, and evicts both by sourceId',
      () async {
        final canonical = _sampleVideo(
          id: 'canonical_123',
          title: 'Canonical Title',
        );
        final source = _StubDetailDataSource(
          onGetDetail: (id, _) async =>
              id == 'legacy_alias_id' ? canonical : null,
        );
        final registry = DataSourceRegistry([source]);
        final container = ProviderContainer(
          overrides: [
            liveNetworkModeProvider.overrideWithValue(true),
            dataSourceRegistryProvider.overrideWithValue(registry),
            activeDataSourceProvider.overrideWithValue(source),
            playerKernelFactoryProvider.overrideWithValue(null),
          ],
        );
        addTearDown(container.dispose);

        final sub = container.listen(
          videoDetailSessionProvider('legacy_alias_id'),
          (_, _) {},
          fireImmediately: true,
        );
        addTearDown(sub.close);

        await container
            .read(videoDetailSessionProvider('legacy_alias_id').notifier)
            .refreshRemoteDetail();

        final byId = container.read(videosByIdProvider);
        expect(byId['legacy_alias_id']?.id, 'canonical_123');
        expect(byId['canonical_123']?.id, 'canonical_123');

        final session = container.read(
          videoDetailSessionProvider('legacy_alias_id'),
        );
        expect(session.resolvedVideo?.id, 'canonical_123');
        expect(session.resolvedVideo?.title, 'Canonical Title');
        expect(session.detailError, isNull);
        expect(session.isLoadingDetail, isFalse);
        expect(session.offlineNotice, isNull);

        container
            .read(remoteVideosCacheProvider.notifier)
            .removeBySourceId('video.alpha');
        final afterEvict = container.read(videosByIdProvider);
        expect(afterEvict.containsKey('legacy_alias_id'), isFalse);
        expect(afterEvict.containsKey('canonical_123'), isFalse);
      },
    );

    test(
      'matches local download and watch history across alias and canonical ids without duplicate history rows',
      () async {
        final localFile = _createTempMediaFile(
          'zako_alias_dl_',
          'legacy_alias_id.mp4',
        );
        final canonical = _sampleVideo(
          id: 'canonical_123',
          title: 'Canonical Local Title',
        );
        final task = _completedTask(
          videoId: 'legacy_alias_id',
          savePath: localFile.path,
          title: 'Legacy Local Title',
        );
        final source = _StubDetailDataSource(
          onGetDetail: (id, _) async => canonical,
        );
        final registry = DataSourceRegistry([source]);
        final spyKernel = _SpyKernel();
        final historyEntries = [
          const WatchHistoryEntry(
            videoId: 'legacy_alias_id',
            title: 'Legacy Local Title',
            duration: '05:00',
            progressLabel: '00:42',
            dayBucket: '今天',
            watchedAt: '刚刚',
            posterSeed: 1,
            playbackPositionMs: 42000,
            totalDurationMs: 300000,
          ),
        ];

        final container = ProviderContainer(
          overrides: [
            liveNetworkModeProvider.overrideWithValue(true),
            dataSourceRegistryProvider.overrideWithValue(registry),
            activeDataSourceProvider.overrideWithValue(source),
            playerKernelFactoryProvider.overrideWithValue(() => spyKernel),
            downloadsRepositoryProvider.overrideWithValue(
              InMemoryDownloadsRepository(seedTasks: [task]),
            ),
            historyRepositoryProvider.overrideWithValue(
              InMemoryHistoryRepository(
                seedEntries: historyEntries,
                seedWatchLaterIds: const [],
                seedSearchHistory: const [],
              ),
            ),
            favoritesRepositoryProvider.overrideWithValue(
              InMemoryFavoritesRepository(
                seedFolders: const [
                  FavoriteFolder(
                    id: 'root',
                    parentId: null,
                    name: '全部收藏',
                    createdAt: '',
                  ),
                ],
                seedItems: const [
                  FavoriteVideo(
                    id: 'fav_1',
                    folderId: 'root',
                    videoId: 'legacy_alias_id',
                    customTitle: 'Legacy Fav',
                    addedAt: '2026-12-01',
                  ),
                ],
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final coordinator = PlaybackSourceCoordinator(
          readCompletedDownloads: () =>
              CompletedDownloadsIndex({'legacy_alias_id': task}),
          readSettings: () => container.read(settingsProvider),
          readCdnRouter: () => container.read(cdnSmartRouterProvider),
          readStreamProxy: () => container.read(localStreamProxyProvider),
        );
        final byLegacy = await coordinator.resolve(
          videoId: 'legacy_alias_id',
          video: canonical,
        );
        final byCanonicalWithAliasVideo = await coordinator.resolve(
          videoId: 'canonical_123',
          video: canonical.copyWith(id: 'legacy_alias_id'),
        );
        expect(byLegacy?.isLocalFile, isTrue);
        expect(byLegacy?.uriOrPath, localFile.path);
        expect(byCanonicalWithAliasVideo?.isLocalFile, isTrue);
        expect(byCanonicalWithAliasVideo?.uriOrPath, localFile.path);

        final savedByCanonical = resolveSavedPlaybackSeconds(
          videoId: 'canonical_123',
          aliasVideoIds: const ['legacy_alias_id'],
          storeEntries: historyEntries,
          repoEntries: const [],
          maxSeconds: 300,
        );
        expect(savedByCanonical, closeTo(42.0, 0.1));

        final sub = container.listen(
          videoDetailSessionProvider('legacy_alias_id'),
          (_, _) {},
          fireImmediately: true,
        );
        addTearDown(sub.close);
        const aliasArgs = PlayerSessionArgs(videoId: 'legacy_alias_id');
        final playerSub = container.listen(
          playerSessionProvider(aliasArgs),
          (_, _) {},
          fireImmediately: true,
        );
        addTearDown(playerSub.close);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        final detailState = container.read(
          videoDetailSessionProvider('legacy_alias_id'),
        );
        final playerState = container.read(playerSessionProvider(aliasArgs));
        expect(detailState.resolvedVideo?.id, 'canonical_123');
        expect(playerState.currentSeconds, 42.0);
        expect(playerState.isLocalPlayback, isTrue);
        expect(spyKernel.openedUris, [localFile.path]);

        container
            .read(playerSessionProvider(aliasArgs).notifier)
            .recordSessionProgress(88);
        final updatedHistory = container.read(watchHistoryStoreProvider);
        expect(updatedHistory.length, 1);
        expect(updatedHistory.first.videoId, 'legacy_alias_id');
        expect(updatedHistory.first.playbackPositionMs, 88000);
      },
    );
  });

  group('Offline download fallback when remote detail times out', () {
    for (final caseEntry in <({String name, Object error})>[
      (name: 'TimeoutException', error: TimeoutException('remote timed out')),
      (
        name: 'DioException.connectionTimeout',
        error: DioException.connectionTimeout(
          timeout: const Duration(seconds: 5),
          requestOptions: RequestOptions(path: '/detail'),
        ),
      ),
    ]) {
      test(
        'builds offline detail and plays local file on ${caseEntry.name}',
        () async {
          final localFile = _createTempMediaFile(
            'zako_offline_fallback_',
            'offline_dl_001.mp4',
          );
          final task = _completedTask(
            videoId: 'offline_dl_001',
            savePath: localFile.path,
            title: 'Offline Cached Video',
            duration: '06:30',
          );
          final source = _StubDetailDataSource(
            onGetDetail: (id, _) async => throw caseEntry.error,
          );
          final registry = DataSourceRegistry([source]);
          final spyKernel = _SpyKernel();

          final container = ProviderContainer(
            overrides: [
              liveNetworkModeProvider.overrideWithValue(true),
              dataSourceRegistryProvider.overrideWithValue(registry),
              activeDataSourceProvider.overrideWithValue(source),
              playerKernelFactoryProvider.overrideWithValue(() => spyKernel),
              downloadsRepositoryProvider.overrideWithValue(
                InMemoryDownloadsRepository(seedTasks: [task]),
              ),
            ],
          );
          addTearDown(container.dispose);

          final sub = container.listen(
            videoDetailSessionProvider('offline_dl_001'),
            (_, _) {},
            fireImmediately: true,
          );
          addTearDown(sub.close);
          const offlineArgs = PlayerSessionArgs(videoId: 'offline_dl_001');
          final playerSub = container.listen(
            playerSessionProvider(offlineArgs),
            (_, _) {},
            fireImmediately: true,
          );
          addTearDown(playerSub.close);
          await Future<void>.delayed(const Duration(milliseconds: 80));

          final session = container.read(
            videoDetailSessionProvider('offline_dl_001'),
          );
          expect(session.isLoadingDetail, isFalse);
          expect(session.detailError, isNull);
          expect(session.offlineNotice, kOfflineDownloadDetailNotice);
          expect(session.resolvedVideo?.title, 'Offline Cached Video');
          expect(session.resolvedVideo?.duration, '06:30');
          expect(
            session.resolvedVideo?.coverUrl,
            'https://cdn.example.com/local_cover.jpg',
          );
          expect(container.read(playerSessionProvider(offlineArgs)).isLocalPlayback, isTrue);
          expect(spyKernel.openedUris, [localFile.path]);
        },
      );
    }
  });

  group('VideoDetailPage widget verification', () {
    testWidgets(
      'renders canonical detail with alias download/favorite and opens single kernel',
      (tester) async {
        final localFile = _createTempMediaFile(
          'zako_detail_widget_alias_',
          'legacy_alias_id.mp4',
        );
        final canonical = _sampleVideo(
          id: 'canonical_123',
          title: 'Canonical Widget Title',
        );
        final task = _completedTask(
          videoId: 'legacy_alias_id',
          savePath: localFile.path,
          title: 'Legacy Local Title',
        );
        final source = _StubDetailDataSource(
          onGetDetail: (id, _) async => canonical,
        );
        final registry = DataSourceRegistry([source]);
        var createdKernels = 0;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              liveNetworkModeProvider.overrideWithValue(true),
              dataSourceRegistryProvider.overrideWithValue(registry),
              activeDataSourceProvider.overrideWithValue(source),
              playerKernelFactoryProvider.overrideWithValue(() {
                createdKernels++;
                return _SpyKernel();
              }),
              downloadsRepositoryProvider.overrideWithValue(
                InMemoryDownloadsRepository(seedTasks: [task]),
              ),
              favoritesRepositoryProvider.overrideWithValue(
                InMemoryFavoritesRepository(
                  seedFolders: const [
                    FavoriteFolder(
                      id: 'root',
                      parentId: null,
                      name: '全部收藏',
                      createdAt: '',
                    ),
                  ],
                  seedItems: const [
                    FavoriteVideo(
                      id: 'fav_alias',
                      folderId: 'root',
                      videoId: 'legacy_alias_id',
                      customTitle: 'Legacy Fav',
                      addedAt: '2026-12-01',
                    ),
                  ],
                ),
              ),
            ],
            child: _wrapDetailApp(
              const VideoDetailPage(videoId: 'legacy_alias_id'),
            ),
          ),
        );
        await _pumpDetailFrames(tester);

        expect(find.text('Canonical Widget Title'), findsWidgets);
        expect(find.text('已经下载'), findsOneWidget);
        expect(find.text('已加收藏'), findsOneWidget);
        expect(find.textContaining('未找到对应视频'), findsNothing);
        expect(createdKernels, 1);
      },
    );

    testWidgets(
      'renders offline notice and local title when remote detail times out',
      (tester) async {
        final localFile = _createTempMediaFile(
          'zako_detail_widget_offline_',
          'offline_dl_001.mp4',
        );
        final task = _completedTask(
          videoId: 'offline_dl_001',
          savePath: localFile.path,
          title: 'Offline Fallback Widget Title',
        );
        final source = _StubDetailDataSource(
          onGetDetail: (id, _) async => throw TimeoutException('timeout'),
        );
        final registry = DataSourceRegistry([source]);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              liveNetworkModeProvider.overrideWithValue(true),
              dataSourceRegistryProvider.overrideWithValue(registry),
              activeDataSourceProvider.overrideWithValue(source),
              playerKernelFactoryProvider.overrideWithValue(_SpyKernel.new),
              downloadsRepositoryProvider.overrideWithValue(
                InMemoryDownloadsRepository(seedTasks: [task]),
              ),
            ],
            child: _wrapDetailApp(
              const VideoDetailPage(videoId: 'offline_dl_001'),
            ),
          ),
        );
        await _pumpDetailFrames(tester);

        expect(find.text('Offline Fallback Widget Title'), findsWidgets);
        expect(find.text(kOfflineDownloadDetailNotice), findsOneWidget);
        expect(find.text('已经下载'), findsOneWidget);
        expect(find.textContaining('未找到对应视频'), findsNothing);
      },
    );
  });

  group('v3.1.0 bidirectional alias matching & history dedup merge', () {
    test(
      'opening canonical_123 directly hits legacy_alias_id local file, download task, and favorite',
      () async {
        final localFile = _createTempMediaFile(
          'zako_bidir_alias_',
          'legacy_alias_id.mp4',
        );
        final canonical = _sampleVideo(
          id: 'canonical_123',
          title: 'Canonical Video',
        );
        final legacyTask = _completedTask(
          videoId: 'legacy_alias_id',
          savePath: localFile.path,
          title: 'Legacy Cached Title',
        );
        final source = _StubDetailDataSource(
          onGetDetail: (id, _) async => canonical,
        );
        final registry = DataSourceRegistry([source]);
        final spyKernel = _SpyKernel();

        final container = ProviderContainer(
          overrides: [
            liveNetworkModeProvider.overrideWithValue(true),
            dataSourceRegistryProvider.overrideWithValue(registry),
            activeDataSourceProvider.overrideWithValue(source),
            playerKernelFactoryProvider.overrideWithValue(() => spyKernel),
            downloadsRepositoryProvider.overrideWithValue(
              InMemoryDownloadsRepository(seedTasks: [legacyTask]),
            ),
            favoritesRepositoryProvider.overrideWithValue(
              InMemoryFavoritesRepository(
                seedFolders: const [
                  FavoriteFolder(
                    id: 'root',
                    parentId: null,
                    name: '全部收藏',
                    createdAt: '',
                  ),
                ],
                seedItems: const [
                  FavoriteVideo(
                    id: 'fav_legacy',
                    folderId: 'root',
                    videoId: 'legacy_alias_id',
                    customTitle: 'Legacy Fav',
                    addedAt: '2026-12-01',
                  ),
                ],
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        // Remote detail visited via legacy alias registers canonical_123 <-> legacy_alias_id.
        container
            .read(remoteVideosCacheProvider.notifier)
            .put(canonical, aliasId: 'legacy_alias_id');

        final aliasIndex = container.read(videoIdAliasIndexProvider);
        expect(
          aliasIndex.equivalentIds('canonical_123', sourceId: 'video.alpha'),
          containsAll(['canonical_123', 'legacy_alias_id']),
        );
        expect(
          container.read(completedDownloadsProvider)['canonical_123']?.videoId,
          'legacy_alias_id',
        );
        expect(
          findMatchingDownloadTask(
            container.read(downloadsStoreProvider).tasks,
            const ['canonical_123'],
            aliasIndex: aliasIndex,
            sourceId: 'video.alpha',
          )?.videoId,
          'legacy_alias_id',
        );

        final resolved = await container
            .read(playbackSourceCoordinatorProvider)
            .resolve(videoId: 'canonical_123', video: canonical);
        expect(resolved?.isLocalFile, isTrue);
        expect(resolved?.uriOrPath, localFile.path);

        final expandedForFav = aliasIndex.expandAll(
          const ['canonical_123'],
          sourceId: 'video.alpha',
        );
        expect(
          container
              .read(favoritesStoreProvider)
              .items
              .any((i) => expandedForFav.contains(i.videoId)),
          isTrue,
        );

        // Opening unified PlayerSessionNotifier directly by canonical_123 plays local file.
        const canonArgs = PlayerSessionArgs(videoId: 'canonical_123');
        final sub = container.listen(
          playerSessionProvider(canonArgs),
          (_, _) {},
          fireImmediately: true,
        );
        addTearDown(sub.close);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(
          container.read(playerSessionProvider(canonArgs)).isLocalPlayback,
          isTrue,
        );
        expect(spyKernel.openedUris, [localFile.path]);
      },
    );

    test(
      'merges split alias/canonical history rows keeping non-zero progress and preserves delete isolation',
      () async {
        final localFile = _createTempMediaFile(
          'zako_bidir_hist_',
          'legacy_alias_id.mp4',
        );
        final canonical = _sampleVideo(
          id: 'canonical_123',
          title: 'Merged History Movie',
        );
        final legacyTask = _completedTask(
          videoId: 'legacy_alias_id',
          savePath: localFile.path,
          title: 'Merged History Movie',
        );

        // 1. InMemory + provider state dedup merge.
        final splitEntries = const [
          WatchHistoryEntry(
            videoId: 'legacy_alias_id',
            title: 'Merged History Movie',
            duration: '02:00:00',
            progressLabel: '00:00',
            dayBucket: '今天',
            watchedAt: '刚刚',
            posterSeed: 1,
            playbackPositionMs: 0,
            totalDurationMs: 7200000,
          ),
          WatchHistoryEntry(
            videoId: 'canonical_123',
            title: 'Merged History Movie',
            duration: '02:00:00',
            progressLabel: '01:27:36',
            dayBucket: '今天',
            watchedAt: '刚刚',
            posterSeed: 1,
            playbackPositionMs: 5256000,
            totalDurationMs: 7200000,
          ),
        ];
        final container = ProviderContainer(
          overrides: [
            downloadsRepositoryProvider.overrideWithValue(
              InMemoryDownloadsRepository(seedTasks: [legacyTask]),
            ),
            favoritesRepositoryProvider.overrideWithValue(
              InMemoryFavoritesRepository(
                seedFolders: const [
                  FavoriteFolder(
                    id: 'root',
                    parentId: null,
                    name: '全部收藏',
                    createdAt: '',
                  ),
                ],
                seedItems: const [
                  FavoriteVideo(
                    id: 'fav_legacy',
                    folderId: 'root',
                    videoId: 'legacy_alias_id',
                    customTitle: 'Legacy Fav',
                    addedAt: '2026-12-01',
                  ),
                ],
              ),
            ),
            historyRepositoryProvider.overrideWithValue(
              InMemoryHistoryRepository(
                seedEntries: splitEntries,
                seedWatchLaterIds: const [],
                seedSearchHistory: const [],
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        container
            .read(remoteVideosCacheProvider.notifier)
            .put(canonical, aliasId: 'legacy_alias_id');
        final aliasIndex = container.read(videoIdAliasIndexProvider);
        final expanded = aliasIndex.expandAll(
          const ['legacy_alias_id'],
          sourceId: 'video.alpha',
        );

        // Stale 00:00 legacy row must NOT shadow canonical 01:27:36 progress.
        final saved = resolveSavedPlaybackSeconds(
          videoId: 'legacy_alias_id',
          aliasVideoIds: expanded,
          storeEntries: splitEntries,
          repoEntries: const [],
          maxSeconds: 7200,
        );
        expect(saved, closeTo(5256.0, 0.1));

        container.read(watchHistoryStoreProvider.notifier).recordWatch(
          canonical.copyWith(id: 'legacy_alias_id'),
          progressLabel: '00:00',
          playbackPositionMs: 0,
          totalDurationMs: 7200000,
          preserveExistingProgressOnLowPosition: true,
        );
        final merged = container.read(watchHistoryStoreProvider);
        expect(merged, hasLength(1));
        expect(merged.single.videoId, 'canonical_123');
        expect(merged.single.playbackPositionMs, 5256000);

        // Delete isolation: removing download task keeps favorites & history intact.
        container
            .read(downloadsStoreProvider.notifier)
            .deleteTasks(const {'legacy_alias_id'});
        expect(
          container.read(completedDownloadsProvider)['canonical_123'],
          isNull,
        );
        expect(container.read(favoritesStoreProvider).items, hasLength(1));
        expect(container.read(watchHistoryStoreProvider), hasLength(1));

        // Removing favorite keeps watch history intact.
        container
            .read(favoritesStoreProvider.notifier)
            .removeItems(const {'fav_legacy'});
        expect(container.read(favoritesStoreProvider).items, isEmpty);
        expect(container.read(watchHistoryStoreProvider), hasLength(1));

        // 2. DriftHistoryRepository DB-level dedup merge.
        final db = ZakoDatabase.inMemory();
        addTearDown(db.close);
        final driftRepo = DriftHistoryRepository(db);
        await db.watchHistoryDao.insertOrUpdate(
          const WatchHistoryEntity(
            videoId: 'legacy_alias_id',
            title: 'Merged History Movie',
            duration: '02:00:00',
            watchedAt: 2000,
            playbackPositionMs: 0,
            totalDurationMs: 7200000,
          ),
        );
        await db.watchHistoryDao.insertOrUpdate(
          const WatchHistoryEntity(
            videoId: 'canonical_123',
            title: 'Merged History Movie',
            duration: '02:00:00',
            watchedAt: 1500,
            playbackPositionMs: 5256000,
            totalDurationMs: 7200000,
          ),
        );
        await driftRepo.upsertEntry(
          const WatchHistoryEntry(
            videoId: 'canonical_123',
            title: 'Merged History Movie',
            duration: '02:00:00',
            progressLabel: '00:00',
            dayBucket: '今天',
            watchedAt: '刚刚',
            posterSeed: 1,
            playbackPositionMs: 0,
            totalDurationMs: 7200000,
          ),
          mergeAliasIds: const {'legacy_alias_id', 'canonical_123'},
          preserveExistingProgressOnLowPosition: true,
        );
        final dbRows = await db.watchHistoryDao.getAll();
        expect(dbRows, hasLength(1));
        expect(dbRows.single.videoId, 'canonical_123');
        expect(dbRows.single.playbackPositionMs, 5256000);
      },
    );

    testWidgets(
      'DetailInfoAndActionsSection renders likesCount and likeRatio variants cleanly',
      (tester) async {
        Widget buildDetailCard(VideoItem item) {
          return ProviderScope(
            child: _wrapDetailApp(
              Scaffold(
                body: SingleChildScrollView(
                  child: DetailInfoAndActionsSection(video: item),
                ),
              ),
            ),
          );
        }

        const base = VideoItem(
          id: 'rate_1',
          title: 'Rating Demo',
          barcode: '',
          author: 'Author',
          viewsCount: 100,
          viewsLabel: '100',
          publishDate: '2026-12-22',
          timestampDaysAgo: 1,
          duration: '10:00',
          sizeLabel: '',
          resolution: '1080P',
          category: '推荐',
          tags: [],
          company: '',
          series: '',
          isVip: false,
          posterSeed: 1,
        );

        // 1. Both ratio + likesCount (compact formatting).
        await tester.pumpWidget(
          buildDetailCard(base.copyWith(likesCount: 73, likeRatio: 0.92)),
        );
        await tester.pump();
        expect(find.text('92% (73)'), findsOneWidget);
        expect(find.byIcon(AppIcons.material.thumbUp), findsOneWidget);

        await tester.pumpWidget(
          buildDetailCard(base.copyWith(likesCount: 12400, likeRatio: 0.95)),
        );
        await tester.pump();
        expect(find.text('95% (1.2万)'), findsOneWidget);

        // 2. Only likeRatio.
        await tester.pumpWidget(buildDetailCard(base.copyWith(likeRatio: 0.88)));
        await tester.pump();
        expect(find.text('88% 好评'), findsOneWidget);

        // 3. Only likesCount.
        await tester.pumpWidget(buildDetailCard(base.copyWith(likesCount: 420)));
        await tester.pump();
        expect(find.text('420'), findsOneWidget);

        // 4. Both null -> omitted with zero thumbUp icon.
        await tester.pumpWidget(buildDetailCard(base));
        await tester.pump();
        expect(find.byIcon(AppIcons.material.thumbUp), findsNothing);
      },
    );
  });
}
