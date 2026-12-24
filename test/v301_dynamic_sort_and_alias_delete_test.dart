import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';

class _SortRecordingSource extends VideoDataSource {
  _SortRecordingSource({
    required this.id,
    required this.displayName,
    required this.customCatalog,
    this.items = const [],
  });

  @override
  final String id;
  @override
  final String displayName;
  final SourceFilterCatalog customCatalog;
  final List<VideoItem> items;
  final List<Map<String, String>> listQueries = [];
  int recommendCalls = 0;

  @override
  SourceFilterCatalog get defaultFilterCatalog => customCatalog;
  @override
  bool ownsVideoId(String videoId) => false;

  @override
  Future<VideoPageResult> getFeed({
    int page = 1, int limit = 20, String category = '', String sort = '',
    Map<String, Object?> filters = const {}, VideoEntityFilter? entityFilter,
    String keyword = '', CancelToken? cancelToken,
  }) async {
    recommendCalls++;
    listQueries.add({'page': '$page', 'sort': sort, 'keyword': keyword, 'category': category});
    return VideoPageResult(items: items, totalCount: items.length * 3, page: page, pageSize: items.isEmpty ? 20 : items.length);
  }

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async => null;
}

VideoItem _video({
  required String id,
  required String title,
  String sourceId = 'video.alpha',
  int viewsCount = 10,
  String publishDate = '2026-12-10',
  String duration = '05:00',
}) {
  return VideoItem(
    id: id, title: title, subtitle: 'AuthorA', publishDate: publishDate, duration: duration, posterSeed: id.hashCode,
    coverUrl: 'https://cdn.example.com/cover.jpg', sourceId: sourceId,);
}

DownloadTask _completedTask({
  required String videoId, required String savePath, String sourceId = 'video.alpha',
}) {
  return DownloadTask(
    videoId: videoId, title: 'Downloaded $videoId', duration: '05:00',
    sizeLabel: '8 MB', savePath: savePath, resolution: '1080P', progress: 1.0,
    speedLabel: '完成', isCompleted: true, isPaused: false, posterSeed: 2,
    coverUrl: 'https://cdn.example.com/local_cover.jpg', author: 'LocalAuthor',
    viewsLabel: '88', totalBytes: 4096, downloadedBytes: 4096,
    status: 'COMPLETED', sourceId: sourceId,
  );
}

const _dynamicCatalogA = SourceFilterCatalog(
  sourceId: 'source.dynamic.a',
  categories: [
    SourceCategoryOption(label: '推荐'),
    SourceCategoryOption(label: '热门', value: 'cat_hot'),
  ],
  sortOptions: [
    SourceSortOption(label: '最多收藏', value: 'favorites'),
    SourceSortOption(label: '评分最高', value: 'rating_desc'),
  ],
);

const _legacyCatalog = SourceFilterCatalog(
  sourceId: 'source.legacy',
  categories: [SourceCategoryOption(label: '推荐')],
);

const _otherDynamicCatalog = SourceFilterCatalog(
  sourceId: 'source.dynamic.b',
  categories: [SourceCategoryOption(label: '推荐')],
  sortOptions: [SourceSortOption(label: '最近更新', value: 'updated_at')],
);

ProviderContainer _createLiveContainer(
  List<_SortRecordingSource> sources, {
  required String initialSourceId,
}) {
  final container = ProviderContainer(
    overrides: [
      liveNetworkModeProvider.overrideWithValue(true),
      dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry(sources)),
      activeContentSourceProvider.overrideWith((ref) {
        final activeId = ref.watch(
          settingsProvider.select((s) => s.activeSourceId),
        );
        return ActiveContentSource(
          kind: ActiveContentSourceKind.video,
          sourceId: activeId,
          displayName: activeId,
          isJsPlugin: true,
        );
      }),
    ],
  );
  addTearDown(container.dispose);

  final store = container.read(sourceFilterCatalogStoreProvider.notifier);
  for (final s in sources) {
    store.registerPluginCatalog(s.customCatalog);
  }
  container.read(settingsProvider.notifier).setActiveSourceId(initialSourceId);
  return container;
}

File _createTempMediaFile(String prefix, String fileName) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return File(path.join(dir.path, fileName))
    ..writeAsBytesSync(List<int>.filled(4096, 7));
}

Future<void> _flush() => Future<void>.delayed(const Duration(milliseconds: 25));

ProviderContainer _createAliasIsolationContainer({
  required File localFile,
  required VideoItem canonical,
  required VideoItem unrelatedBeta,
}) {
  final container = ProviderContainer(
    overrides: [
      liveNetworkModeProvider.overrideWithValue(true),
      downloadsRepositoryProvider.overrideWithValue(
        InMemoryDownloadsRepository(
          seedTasks: [
            _completedTask(
              videoId: 'legacy_alias_id',
              savePath: localFile.path,
            ),
          ],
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
              id: 'fav_alias',
              folderId: 'root',
              videoId: 'legacy_alias_id',
              customTitle: 'Alias Favorite',
              addedAt: '2026-12-21',
            ),
          ],
        ),
      ),
      historyRepositoryProvider.overrideWithValue(
        InMemoryHistoryRepository(
          seedEntries: const [
            WatchHistoryEntry(
              videoId: 'legacy_alias_id',
              title: 'Alias History',
              duration: '05:00',
              progressLabel: '00:42',
              dayBucket: '今天',
              watchedAt: '刚刚',
              posterSeed: 1,
              playbackPositionMs: 42000,
              totalDurationMs: 300000,
            ),
          ],
          seedWatchLaterIds: const [],
          seedSearchHistory: const [],
        ),
      ),
    ],
  );
  addTearDown(container.dispose);

  container
      .read(remoteVideosCacheProvider.notifier)
      ..put(canonical, aliasId: 'legacy_alias_id')
      ..put(unrelatedBeta);
  return container;
}

void main() {
  group('Dynamic FilterCatalog sort orderValue', () {
    test('forwards selected sortOptions orderValue verbatim without direction suffix or client re-sort', () async {
      final serverOrder = [
        _video(id: 'v_low', title: 'Low Views First', sourceId: 'source.dynamic.a', viewsCount: 5),
        _video(id: 'v_high', title: 'High Views Second', sourceId: 'source.dynamic.a', viewsCount: 999),
      ];
      final source = _SortRecordingSource(
        id: 'source.dynamic.a',
        displayName: 'Dynamic A',
        customCatalog: _dynamicCatalogA,
        items: serverOrder,
      );
      final container = _createLiveContainer([source], initialSourceId: source.id);
      final notifier = container.read(homeFeedProvider.notifier);
      await _flush();

      notifier.applyRemoteSort('rating_desc');
      await _flush();
      final state = container.read(homeFeedProvider);
      expect(state.selectedRemoteOrder, 'rating_desc');
      expect(state.hasNonDefaultSort, isTrue);
      expect(source.listQueries.last['sort'], 'rating_desc');
      expect(state.remoteItems.map((v) => v.id).toList(), ['v_low', 'v_high']);

      notifier.applyRemoteSort('favorites');
      await _flush();
      expect(container.read(homeFeedProvider).selectedRemoteOrder, 'favorites');
      expect(source.listQueries.last['sort'], 'favorites');
    });

    test('category order overrides user selectedRemoteOrder', () async {
      final source = _SortRecordingSource(
        id: 'source.dynamic.a',
        displayName: 'Dynamic A',
        customCatalog: _dynamicCatalogA,
        items: [_video(id: 'v1', title: 'One', sourceId: 'source.dynamic.a')],
      );
      final container = _createLiveContainer([source], initialSourceId: source.id);
      final notifier = container.read(homeFeedProvider.notifier);
      await _flush();

      notifier.applyRemoteSort('rating_desc');
      await _flush();
      expect(source.listQueries.last['sort'], 'rating_desc');

      notifier.selectCategory('热门');
      await _flush();

      final resolved = resolveRemoteFeedQueryParams(
        container.read(homeFeedProvider),
        _dynamicCatalogA,
      );
      expect(resolved.category, 'cat_hot');
      expect(resolved.sort, 'rating_desc');
      expect(source.listQueries.last['category'], 'cat_hot');
      expect(source.listQueries.last['sort'], 'rating_desc');
    });

    test('source without sortOptions sends clean empty sort without legacy mr/mv fallback', () async {
      final defaultParams = resolveRemoteFeedQueryParams(const HomeFeedState(), _legacyCatalog);
      expect(defaultParams.sort, '');

      final legacySource = _SortRecordingSource(
        id: 'source.legacy',
        displayName: 'Legacy',
        customCatalog: _legacyCatalog,
        items: [_video(id: 'l1', title: 'Legacy 1', sourceId: 'source.legacy')],
      );
      final container = _createLiveContainer([legacySource], initialSourceId: legacySource.id);
      final notifier = container.read(homeFeedProvider.notifier);
      await _flush();

      expect(legacySource.recommendCalls, greaterThanOrEqualTo(1));
      notifier.goToPage(2, totalPages: 3);
      await _flush();
      expect(legacySource.listQueries.last['sort'], '');
      expect(legacySource.listQueries.last['page'], '2');
    });

    test('switching data source or updating catalog resets invalid selectedRemoteOrder to null', () async {
      final sourceA = _SortRecordingSource(
        id: 'source.dynamic.a',
        displayName: 'Dynamic A',
        customCatalog: _dynamicCatalogA,
        items: [_video(id: 'a1', title: 'A1', sourceId: 'source.dynamic.a')],
      );
      final sourceB = _SortRecordingSource(
        id: 'source.dynamic.b',
        displayName: 'Dynamic B',
        customCatalog: _otherDynamicCatalog,
        items: [_video(id: 'b1', title: 'B1', sourceId: 'source.dynamic.b')],
      );
      final legacy = _SortRecordingSource(
        id: 'source.legacy',
        displayName: 'Legacy',
        customCatalog: _legacyCatalog,
        items: [_video(id: 'l1', title: 'L1', sourceId: 'source.legacy')],
      );
      final container = _createLiveContainer(
        [sourceA, sourceB, legacy],
        initialSourceId: sourceA.id,
      );
      final notifier = container.read(homeFeedProvider.notifier);
      await _flush();

      notifier.applyRemoteSort('rating_desc');
      await _flush();
      expect(container.read(homeFeedProvider).selectedRemoteOrder, 'rating_desc');

      container.read(settingsProvider.notifier).setActiveSourceId(sourceB.id);
      await _flush();
      expect(container.read(homeFeedProvider).selectedRemoteOrder, isNull);
      expect(
        sourceB.listQueries.every((q) => q['order'] != 'rating_desc'),
        isTrue,
      );

      container.read(settingsProvider.notifier).setActiveSourceId(legacy.id);
      await _flush();
      expect(container.read(homeFeedProvider).selectedRemoteOrder, isNull);

      container.read(settingsProvider.notifier).setActiveSourceId(sourceA.id);
      await _flush();
      expect(container.read(homeFeedProvider).selectedRemoteOrder, 'rating_desc');

      container
          .read(sourceFilterCatalogStoreProvider.notifier)
          .registerPluginCatalog(
            _dynamicCatalogA.copyWith(
              sortOptions: const [
                SourceSortOption(label: '最多收藏', value: 'favorites'),
              ],
            ),
          );
      await _flush();
      expect(container.read(homeFeedProvider).selectedRemoteOrder, isNull);
    });

    test('offline mode continues local sorting by HomeSortDimension and HomeSortDirection', () {
      final seed = [
        _video(id: 's1', title: 'Short Old', viewsCount: 200, publishDate: '2026-01-01', duration: '02:00'),
        _video(id: 's2', title: 'Long Mid', viewsCount: 100, publishDate: '2026-06-01', duration: '20:00'),
        _video(id: 's3', title: 'Mid New', viewsCount: 500, publishDate: '2026-12-01', duration: '10:00'),
      ];
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(false),
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(seed: seed),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(homeFeedProvider.notifier);
      List<String> currentIds() => container
          .read(homeFilteredVideosProvider(container.read(homeFeedProvider).query))
          .map((v) => v.id)
          .toList();

      expect(currentIds(), ['s1', 's3', 's2']);

      notifier.applySort(
        dimension: HomeSortDimension.duration,
        direction: HomeSortDirection.asc,
      );
      expect(currentIds(), ['s1', 's3', 's2']);

      notifier.applySort(
        dimension: HomeSortDimension.publishDate,
        direction: HomeSortDirection.desc,
      );
      expect(currentIds(), ['s3', 's2', 's1']);
    });
  });

  group('Alias videoId delete isolation', () {
    test('deleting download task clears alias and canonical lookup while preserving favorites and history', () async {
      final localFile = _createTempMediaFile('zako_v301_dl_', 'legacy_alias_id.mp4');
      final canonical = _video(id: 'canonical_123', title: 'Canonical Title');
      final otherBeta = _video(id: 'beta_001', title: 'Beta', sourceId: 'video.beta');
      final container = _createAliasIsolationContainer(
        localFile: localFile,
        canonical: canonical,
        unrelatedBeta: otherBeta,
      );

      container
          .read(downloadsStoreProvider.notifier)
          .deleteTasks(const {'legacy_alias_id', 'canonical_123'});

      final completed = container.read(completedDownloadsProvider);
      expect(completed['legacy_alias_id'], isNull);
      expect(completed['canonical_123'], isNull);
      expect(
        findMatchingDownloadTask(
          container.read(downloadsStoreProvider).tasks,
          const ['legacy_alias_id', 'canonical_123'],
        ),
        isNull,
      );

      final coordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => container.read(completedDownloadsProvider),
        readSettings: () => container.read(settingsProvider),
        readCdnRouter: () => container.read(cdnSmartRouterProvider),
        readStreamProxy: () => container.read(localStreamProxyProvider),
      );
      final byLegacy = await coordinator.resolve(
        videoId: 'legacy_alias_id',
        video: canonical.copyWith(lines: const []),
      );
      final byCanonical = await coordinator.resolve(
        videoId: 'canonical_123',
        video: canonical.copyWith(lines: const []),
      );
      expect(byLegacy?.isLocalFile ?? false, isFalse);
      expect(byCanonical?.isLocalFile ?? false, isFalse);

      final favItems = container.read(favoritesStoreProvider).items;
      expect(favItems.map((i) => i.id).toList(), ['fav_alias']);
      expect(favItems.first.videoId, 'legacy_alias_id');

      final history = container.read(watchHistoryStoreProvider);
      expect(history.length, 1);
      expect(history.first.videoId, 'legacy_alias_id');
      expect(history.first.playbackPositionMs, 42000);
    });

    test('removing favorite item preserves download task and watch history', () {
      final localFile = _createTempMediaFile('zako_v301_fav_', 'legacy_alias_id.mp4');
      final canonical = _video(id: 'canonical_123', title: 'Canonical Title');
      final otherBeta = _video(id: 'beta_001', title: 'Beta', sourceId: 'video.beta');
      final container = _createAliasIsolationContainer(
        localFile: localFile,
        canonical: canonical,
        unrelatedBeta: otherBeta,
      );

      container.read(favoritesStoreProvider.notifier).removeItems(const {'fav_alias'});

      final favItems = container.read(favoritesStoreProvider).items;
      expect(
        favItems.where((i) => i.videoId == 'legacy_alias_id' || i.videoId == 'canonical_123'),
        isEmpty,
      );
      expect(container.read(completedDownloadsProvider)['legacy_alias_id'], isNotNull);
      expect(container.read(downloadsStoreProvider).tasks.length, 1);
      final history = container.read(watchHistoryStoreProvider);
      expect(history.length, 1);
      expect(history.first.videoId, 'legacy_alias_id');
      expect(history.first.playbackPositionMs, 42000);
    });

    test('clearing source detail cache evicts both alias and canonical keys without affecting other sources or library records', () {
      final localFile = _createTempMediaFile('zako_v301_cache_', 'legacy_alias_id.mp4');
      final canonical = _video(id: 'canonical_123', title: 'Canonical Title');
      final otherBeta = _video(id: 'beta_001', title: 'Beta', sourceId: 'video.beta');
      final container = _createAliasIsolationContainer(
        localFile: localFile,
        canonical: canonical,
        unrelatedBeta: otherBeta,
      );

      final before = container.read(videosByIdProvider);
      expect(before['legacy_alias_id']?.id, 'canonical_123');
      expect(before['canonical_123']?.id, 'canonical_123');

      container
          .read(remoteVideosCacheProvider.notifier)
          .removeBySourceId('video.alpha');

      final remoteAfter = container.read(remoteVideosCacheProvider);
      final byIdAfter = container.read(videosByIdProvider);
      expect(remoteAfter.containsKey('legacy_alias_id'), isFalse);
      expect(remoteAfter.containsKey('canonical_123'), isFalse);
      expect(byIdAfter.containsKey('legacy_alias_id'), isFalse);
      expect(byIdAfter.containsKey('canonical_123'), isFalse);
      expect(remoteAfter.containsKey('beta_001'), isTrue);

      expect(container.read(completedDownloadsProvider)['legacy_alias_id'], isNotNull);
      expect(container.read(favoritesStoreProvider).items.map((i) => i.id).toList(), ['fav_alias']);
      expect(container.read(watchHistoryStoreProvider).first.videoId, 'legacy_alias_id');
    });
  });
}
