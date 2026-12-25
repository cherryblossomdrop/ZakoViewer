import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/shared/widgets/zako_controls.dart';
import 'package:zako_viewer/shared/widgets/zako_text_field.dart';

class _RecordingDataSource extends VideoDataSource {
  _RecordingDataSource({
    required this.id,
    required this.displayName,
    this.items = const [],
    this.customCatalog,
    this.challengeUrl,
    this.resolver,
    this.idPrefix,
    this.feedHandler,
  });

  @override
  final String id;
  @override
  final String displayName;
  final List<VideoItem> items;
  final SourceFilterCatalog? customCatalog;
  final String? challengeUrl;
  final StreamLineResolver? resolver;
  final String? idPrefix;
  final List<VideoItem> Function({
    required String keyword,
    required VideoEntityFilter? entityFilter,
  })?
  feedHandler;
  final List<Map<String, Object?>> listQueries = [];

  @override
  SourceFilterCatalog get defaultFilterCatalog =>
      customCatalog ?? super.defaultFilterCatalog;

  @override
  String? get webChallengeEntryUrl => challengeUrl;

  @override
  StreamLineResolver? get streamResolver => resolver;

  @override
  bool ownsVideoId(String videoId) =>
      idPrefix != null && videoId.startsWith(idPrefix!);

  @override
  Future<VideoPageResult> getFeed({
    int page = 1,
    int limit = 20,
    String category = '',
    String sort = '',
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    String keyword = '',
    CancelToken? cancelToken,
  }) async {
    listQueries.add({
      'page': '$page',
      'category': category,
      'sort': sort,
      'keyword': keyword,
      if (filters.isNotEmpty) 'filters': filters,
      if (entityFilter != null) 'entityFilter': entityFilter.toQueryMap(),
    });
    final handled =
        feedHandler?.call(keyword: keyword, entityFilter: entityFilter) ??
        items;
    return VideoPageResult(
      items: handled,
      totalCount: handled.length,
      page: page,
    );
  }

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async =>
      null;
}

class _StubResolver implements StreamLineResolver {
  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) async => null;
}

const _alphaCatalog = SourceFilterCatalog(
  sourceId: 'mock_alpha',
  categories: [
    SourceCategoryOption(label: '推荐'),
    SourceCategoryOption(label: '原创', value: 'original'),
    SourceCategoryOption(label: '科技', value: '5'),
    SourceCategoryOption(label: '纪录片', value: 'doc'),
  ],
  sortOptions: [
    SourceSortOption(label: '最新', value: 'latest'),
    SourceSortOption(label: '热门', value: 'views'),
  ],
  filterGroups: [
    SourceFilterGroup(
      id: 'tag',
      label: '标签',
      multiSelect: false,
      options: [
        SourceFilterOption(label: '精选标签', value: 'featured_tag'),
        SourceFilterOption(label: '标签A', value: 'tag_a'),
      ],
    ),
    SourceFilterGroup(
      id: 'exclude_locked',
      label: '排除锁定内容',
      controlType: SourceFilterControlType.toggle,
      onValue: '1',
    ),
  ],
);

const _betaCatalog = SourceFilterCatalog(
  sourceId: 'mock_beta',
  supportsTimeRangeFilter: false,
  categories: [
    SourceCategoryOption(label: '推荐'),
    SourceCategoryOption(label: '双语字幕', value: 'bilingual-sub'),
    SourceCategoryOption(label: 'Standard', value: 'standard'),
  ],
  filterGroups: [
    SourceFilterGroup(
      id: 'quality',
      label: '清晰度',
      options: [
        SourceFilterOption(label: 'HD', value: 'hd'),
        SourceFilterOption(label: '4K', value: '4k'),
      ],
    ),
  ],
);

VideoItem _video({
  required String id,
  required String sourceId,
  String publishDate = '2026-12-07',
}) {
  return VideoItem(
    id: id,
    sourceId: sourceId,
    title: 'Sample $id',
    subtitle: 'Demo Creator',
    publishDate: publishDate,
    duration: '12:00',
    posterSeed: 1,
  );
}

Widget _wrapApp(Widget child) {
  final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.light);
  return MaterialApp(
    theme: AppThemeBuilder.buildMaterialTheme(
      colorScheme: scheme,
      visualStyle: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
    ),
    home: Scaffold(body: child),
  );
}

void main() {
  group('Dynamic source filter catalogs & query composition (v4 apiVersion 2)', () {
    test('source catalogs isolate per-plugin categories and filterGroups independently', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final storeNotifier = container.read(sourceFilterCatalogStoreProvider.notifier);
      storeNotifier
        ..registerPluginCatalog(_alphaCatalog)
        ..registerPluginCatalog(_betaCatalog);

      final store = container.read(sourceFilterCatalogStoreProvider);
      final alphaCatalog = store['mock_alpha']!;
      final betaCatalog = store['mock_beta']!;

      expect(alphaCatalog.findCategory('科技')?.value, '5');
      expect(alphaCatalog.findFilterGroup('exclude_locked')?.isToggle, isTrue);

      expect(betaCatalog.supportsTimeRangeFilter, isFalse);
      expect(betaCatalog.containsCategory('纪录片'), isFalse);
      expect(betaCatalog.findFilterGroup('quality')?.findOption('4k')?.label, '4K');
      expect(betaCatalog.findCategory('Standard')?.value, 'standard');
    });

    test('simultaneous category + filterGroup preserve both parameters in getFeed query', () {
      final resolved = resolveRemoteFeedQueryParams(
        const HomeFeedState(
          selectedCategory: '科技',
          selectedFilters: {'tag': ['featured_tag']},
        ),
        _alphaCatalog,
      );
      expect(resolved.category, '5');
      expect(resolved.filters, {'tag': 'featured_tag'});
      expect(resolved.keyword, '');
    });

    test('switching data source sanitizes incompatible filters & restores per-source snapshots', () async {
      final alphaSource = _RecordingDataSource(
        id: 'mock_alpha',
        displayName: 'Mock Alpha',
        customCatalog: _alphaCatalog,
        items: [_video(id: 'a1', sourceId: 'mock_alpha')],
      );
      final betaSource = _RecordingDataSource(
        id: 'mock_beta',
        displayName: 'Mock Beta',
        customCatalog: _betaCatalog,
        items: [_video(id: 'b1', sourceId: 'mock_beta')],
      );

      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([alphaSource, betaSource]),
          ),
          activeContentSourceProvider.overrideWith((ref) {
            final activeId = ref.watch(settingsProvider.select((s) => s.activeSourceId));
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

      container.read(sourceFilterCatalogStoreProvider.notifier)
        ..registerPluginCatalog(_alphaCatalog)
        ..registerPluginCatalog(_betaCatalog);

      container.read(settingsProvider.notifier).setActiveSourceId('mock_alpha');
      final feed = container.read(homeFeedProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      feed.applyFilter(
        category: '纪录片',
        timeRange: HomeTimeRange.today,
        filters: const {'tag': ['tag_a']},
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(alphaSource.listQueries.last['category'], 'doc');
      expect(alphaSource.listQueries.last['filters'], {'tag': 'tag_a'});
      expect(alphaSource.listQueries.last['keyword'], '');

      container.read(settingsProvider.notifier).setActiveSourceId('mock_beta');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final onBeta = container.read(homeFeedProvider);
      expect(onBeta.selectedCategory, '推荐');
      expect(onBeta.selectedFilters, isEmpty);

      feed.selectCategory('双语字幕');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(betaSource.listQueries.last['category'], 'bilingual-sub');

      container.read(settingsProvider.notifier).setActiveSourceId('mock_alpha');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final backOnAlpha = container.read(homeFeedProvider);
      expect(backOnAlpha.selectedCategory, '纪录片');
      expect(backOnAlpha.selectedFilters, {'tag': ['tag_a']});
    });

    testWidgets('filter overlay isolates plugin UI capabilities and edits filters as draft', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      HomeFilterResult? alphaResult;
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                alphaResult = await showHomeFilterDialog(
                  context: context,
                  catalog: _alphaCatalog,
                  initialCategory: '推荐',
                  initialTimeRange: HomeTimeRange.all,
                );
              },
              child: const Text('open-alpha'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-alpha'));
      await tester.pumpAndSettle();

      expect(find.text('视频综合筛选'), findsOneWidget);
      expect(find.text('纪录片'), findsOneWidget);
      expect(find.text('精选标签'), findsOneWidget);
      expect(find.text('半年内'), findsOneWidget);
      expect(find.text('一年内'), findsOneWidget);
      expect(find.text('排除锁定内容'), findsOneWidget);

      await tester.tap(find.text('精选标签'));
      await tester.pump();
      expect(find.text('视频综合筛选'), findsOneWidget);
      await tester.tap(find.text('纪录片'));
      await tester.tap(find.text('本周'));
      await tester.pump();

      await tester.tap(find.text('重置筛选'));
      await tester.pump();
      await tester.tap(find.text('精选标签'));
      await tester.tap(find.text('完成筛选'));
      await tester.pumpAndSettle();

      expect(alphaResult?.selectedCategory, '推荐');
      expect(alphaResult?.selectedFilters, {'tag': ['featured_tag']});
      expect(alphaResult?.timeRange, HomeTimeRange.all);

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showHomeFilterDialog(
                  context: context,
                  catalog: _betaCatalog,
                  initialCategory: '推荐',
                  initialTimeRange: HomeTimeRange.all,
                );
              },
              child: const Text('open-beta'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-beta'));
      await tester.pumpAndSettle();

      expect(find.text('双语字幕'), findsOneWidget);
      expect(find.text('4K'), findsOneWidget);
      expect(find.text('纪录片'), findsNothing);
      expect(find.text('排除锁定内容'), findsNothing);
    });
  });

  group('VideoDataSource & DataSourceRegistry contract abstraction', () {
    test('default capabilities, webChallengeSources, and resolveForVideoId dispatch cleanly', () {
      final alpha = _RecordingDataSource(id: 'mock_alpha', displayName: 'Mock Alpha');
      final beta = _RecordingDataSource(
        id: 'mock_beta',
        displayName: 'Mock Beta',
        challengeUrl: 'https://beta.example.com/',
        resolver: _StubResolver(),
        idPrefix: 'mb_',
      );
      final registry = DataSourceRegistry([alpha, beta]);

      expect(alpha.defaultFilterCatalog.sourceId, 'mock_alpha');
      expect(alpha.defaultStreamHeaders, isEmpty);
      expect(alpha.webChallengeEntryUrl, isNull);
      expect(alpha.streamResolver, isNull);
      expect(alpha.ownsVideoId('12345'), isFalse);

      expect(beta.defaultFilterCatalog.sourceId, 'mock_beta');
      expect(beta.webChallengeEntryUrl, 'https://beta.example.com/');
      expect(beta.streamResolver, isA<StreamLineResolver>());
      expect(beta.ownsVideoId('mb_999'), isTrue);
      expect(beta.ownsVideoId('ma_1'), isFalse);

      expect(registry.webChallengeSources.map((s) => s.id), ['mock_beta']);
      expect(registry.resolveForVideoId('mb_999', fallback: alpha)?.id, 'mock_beta');
      expect(registry.resolveForVideoId('ma_1', fallback: alpha)?.id, 'mock_alpha');
    });
  });

  group('v4.0.0 orthogonal filterGroups, defaultOrder, entityFilter & overflow', () {
    const richCatalog = SourceFilterCatalog(
      sourceId: 'mock_rich',
      supportsTimeRangeFilter: false,
      categories: [
        SourceCategoryOption(label: '推荐'),
        SourceCategoryOption(label: '最新', value: 'new', defaultOrder: 'latest'),
        SourceCategoryOption(label: '热门', value: 'hot'),
      ],
      sortOptions: [
        SourceSortOption(label: '最新', value: 'latest'),
        SourceSortOption(label: '热门', value: 'views'),
      ],
      filterGroups: [
        SourceFilterGroup(
          id: 'region',
          label: '地区',
          multiSelect: false,
          options: [
            SourceFilterOption(label: '华语', value: 'zh'),
            SourceFilterOption(label: '日韩', value: 'jk'),
          ],
        ),
        SourceFilterGroup(
          id: 'genre',
          label: '题材',
          multiSelect: true,
          options: [
            SourceFilterOption(label: '剧情', value: 'drama'),
            SourceFilterOption(label: '科幻', value: 'scifi'),
          ],
        ),
      ],
    );

    test('defaultOrder can be overridden by user sort, clears when leaving, and filterGroups/entityFilter never pollute keyword', () async {
      final source = _RecordingDataSource(
        id: 'mock_rich',
        displayName: 'Rich',
        customCatalog: richCatalog,
        items: [_video(id: 'r1', sourceId: 'mock_rich')],
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
          activeContentSourceProvider.overrideWithValue(
            const ActiveContentSource(
              kind: ActiveContentSourceKind.video,
              sourceId: 'mock_rich',
              displayName: 'Rich',
              isJsPlugin: true,
            ),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(activeSourceId: 'mock_rich'),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      notifier.selectCategory('最新');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).selectedRemoteOrder, 'latest');
      expect(source.listQueries.last['sort'], 'latest');

      notifier.applyRemoteSort('views');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).selectedRemoteOrder, 'views');
      expect(source.listQueries.last['sort'], 'views');

      notifier.selectCategory('推荐');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).selectedRemoteOrder, 'views');

      notifier.selectCategory('最新');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).isRemoteOrderFromCategoryDefault, isTrue);
      notifier.selectCategory('推荐');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).selectedRemoteOrder, isNull);

      notifier.applyFilter(
        category: '推荐',
        timeRange: HomeTimeRange.today,
        filters: const {
          'region': ['zh'],
          'genre': ['drama', 'scifi'],
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).timeRange, HomeTimeRange.all);
      expect(source.listQueries.last['keyword'], '');
      expect(source.listQueries.last['filters'], {
        'region': 'zh',
        'genre': ['drama', 'scifi'],
      });

      notifier.applyEntityFilter(const VideoEntityFilter(
        kind: 'actor',
        value: 'actor_01',
        label: '人物一',
        title: '人物',
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(source.listQueries.last['keyword'], '');
      expect(source.listQueries.last['entityFilter'], {
        'kind': 'actor',
        'value': 'actor_01',
        'label': '人物一',
        'title': '人物',
      });

      notifier.clearEntityFilter();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).entityFilter, isNull);
      expect(source.listQueries.last.containsKey('entityFilter'), isFalse);
    });

    test('entity aggregation starts clean and empty page falls back to keyword search for author and tag kinds', () async {
      final hit = _video(id: 'e1', sourceId: 'mock_rich');
      final source = _RecordingDataSource(
        id: 'mock_rich',
        displayName: 'Rich',
        customCatalog: richCatalog,
        // Source answers entityFilter queries with an empty page but a
        // plain keyword search for the same label returns items.
        feedHandler: ({required keyword, required entityFilter}) =>
            entityFilter != null
            ? const []
            : (keyword == 'demo creator' || keyword == 'demo tag'
                  ? [hit]
                  : [hit]),
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
          activeContentSourceProvider.overrideWithValue(
            const ActiveContentSource(
              kind: ActiveContentSourceKind.video,
              sourceId: 'mock_rich',
              displayName: 'Rich',
              isJsPlugin: true,
            ),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(activeSourceId: 'mock_rich'),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Residual browsing state must not AND into the aggregation query.
      notifier.selectCategory('热门');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      notifier.applyFilter(
        timeRange: HomeTimeRange.today,
        filters: const {
          'region': ['zh'],
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      notifier.applyRemoteSort('views');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      notifier.applyEntityFilter(const VideoEntityFilter(
        kind: 'author',
        value: 'creator_01',
        label: 'Demo Creator',
        title: '作者',
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final state = container.read(homeFeedProvider);
      expect(state.selectedCategory, '推荐');
      expect(state.selectedFilters, isEmpty);
      expect(state.selectedRemoteOrder, isNull);
      expect(state.entityFilter?.kind, 'author');
      // Empty entity page fell back to keyword search and returned items.
      expect(state.entityKeywordFallback, isTrue);
      expect(state.searchQuery, 'Demo Creator');
      expect(state.remoteItems.map((v) => v.id), ['e1']);
      final entityQuery = source.listQueries[source.listQueries.length - 2];
      expect(entityQuery['category'], '');
      expect(entityQuery['sort'], '');
      expect(entityQuery.containsKey('filters'), isFalse);
      expect(entityQuery['keyword'], '');
      expect(entityQuery['entityFilter'], {
        'kind': 'author',
        'value': 'creator_01',
        'label': 'Demo Creator',
        'title': '作者',
      });
      final fallbackQuery = source.listQueries.last;
      // Wire keyword is lowercased by SearchQueryParser term
      // normalization, exactly as a manual multi-word search sends it;
      // state.searchQuery above keeps the original label casing.
      expect(fallbackQuery['keyword'], 'demo creator');
      expect(fallbackQuery.containsKey('entityFilter'), isFalse);

      // Leaving the aggregation clears the fallback keyword too.
      notifier.clearEntityFilter();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(homeFeedProvider).entityFilter, isNull);
      expect(container.read(homeFeedProvider).searchQuery, '');
      expect(container.read(homeFeedProvider).entityKeywordFallback, isFalse);

      // Tag kind behaves the same.
      notifier.applyEntityFilter(const VideoEntityFilter(
        kind: 'tag',
        value: 'demo_tag',
        label: 'Demo Tag',
        title: '标签',
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final tagState = container.read(homeFeedProvider);
      expect(tagState.entityKeywordFallback, isTrue);
      expect(tagState.searchQuery, 'Demo Tag');
      expect(tagState.remoteItems.map((v) => v.id), ['e1']);
      // Same lowercase wire normalization as manual search (see above).
      expect(source.listQueries.last['keyword'], 'demo tag');
      expect(source.listQueries.last.containsKey('entityFilter'), isFalse);
    });

    test('non-empty entity aggregation does not fall back or pollute keyword', () async {
      final hit = _video(id: 'e2', sourceId: 'mock_rich');
      final source = _RecordingDataSource(
        id: 'mock_rich',
        displayName: 'Rich',
        customCatalog: richCatalog,
        items: [hit],
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
          activeContentSourceProvider.overrideWithValue(
            const ActiveContentSource(
              kind: ActiveContentSourceKind.video,
              sourceId: 'mock_rich',
              displayName: 'Rich',
              isJsPlugin: true,
            ),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(activeSourceId: 'mock_rich'),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final before = source.listQueries.length;
      notifier.applyEntityFilter(const VideoEntityFilter(
        kind: 'series',
        value: 'series_01',
        label: 'Demo Series',
        title: '系列',
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final state = container.read(homeFeedProvider);
      expect(state.entityKeywordFallback, isFalse);
      expect(state.searchQuery, '');
      expect(state.remoteItems.map((v) => v.id), ['e2']);
      expect(source.listQueries.length, before + 1);
      expect(source.listQueries.last['keyword'], '');
      expect(source.listQueries.last.containsKey('entityFilter'), isTrue);
    });

    testWidgets('showHomeFilterDialog renders filterGroups, hides time range when unsupported, and avoids overflow on narrow/landscape', (tester) async {
      HomeFilterResult? result;
      for (final size in const [Size(360, 640), Size(844, 390)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showHomeFilterDialog(
                    context: context,
                    catalog: richCatalog,
                    initialCategory: '推荐',
                    initialTimeRange: HomeTimeRange.all,
                  );
                },
                child: const Text('open-rich'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open-rich'));
        await tester.pumpAndSettle();

        expect(find.text('地区'), findsOneWidget);
        expect(find.text('题材'), findsOneWidget);
        expect(find.text('时间范围'), findsNothing);

        await tester.tap(find.text('华语'));
        await tester.tap(find.text('剧情'));
        await tester.tap(find.text('科幻'));
        await tester.pump();
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('已选 2'), findsOneWidget);

        await tester.tap(find.text('完成筛选'));
        await tester.pumpAndSettle();
        expect(result?.selectedFilters, {
          'region': ['zh'],
          'genre': ['drama', 'scifi'],
        });
        expect(tester.takeException(), isNull);
      }
    });

    test('cross-source tag aggregation switches source and falls back on that source', () async {
      final hit = _video(id: 'b_tag', sourceId: 'mock_beta');
      final alpha = _RecordingDataSource(id: 'mock_alpha', displayName: 'Alpha', customCatalog: _alphaCatalog, items: [_video(id: 'a1', sourceId: 'mock_alpha')]);
      final beta = _RecordingDataSource(id: 'mock_beta', displayName: 'Beta', customCatalog: _betaCatalog, feedHandler: ({required keyword, required entityFilter}) => entityFilter != null ? const [] : (keyword == 'demo tag' ? [hit] : const []));
      final container = ProviderContainer(overrides: [liveNetworkModeProvider.overrideWithValue(true), dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([alpha, beta])), activeContentSourceProvider.overrideWith((ref) { final id = ref.watch(settingsProvider.select((s) => s.activeSourceId)); return ActiveContentSource(kind: ActiveContentSourceKind.video, sourceId: id, displayName: id, isJsPlugin: true); }), appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(const AppPreferencesSnapshot(settings: AppSettingsState(activeSourceId: 'mock_alpha'))))]);
      addTearDown(container.dispose);
      container.read(sourceFilterCatalogStoreProvider.notifier)..registerPluginCatalog(_alphaCatalog)..registerPluginCatalog(_betaCatalog);
      final notifier = container.read(homeFeedProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      notifier.applyFilter(category: '纪录片', timeRange: HomeTimeRange.today, filters: const {'tag': ['tag_a']});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final alphaQueriesBefore = alpha.listQueries.length;
      notifier.applyEntityFilter(const VideoEntityFilter(kind: 'tag', value: 'demo_tag', label: 'Demo Tag', title: '标签'), sourceId: 'mock_beta');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final state = container.read(homeFeedProvider);
      expect(container.read(settingsProvider).activeSourceId, 'mock_beta');
      expect(alpha.listQueries.length, alphaQueriesBefore);
      expect(state.selectedCategory, '推荐');
      expect(state.selectedFilters, isEmpty);
      expect(state.entityKeywordFallback, isTrue);
      expect(state.remoteItems.map((v) => v.id), ['b_tag']);
      expect(beta.listQueries[beta.listQueries.length - 2]['entityFilter'], {'kind': 'tag', 'value': 'demo_tag', 'label': 'Demo Tag', 'title': '标签'});
      expect(beta.listQueries.last['keyword'], 'demo tag');
      expect(beta.listQueries.last.containsKey('entityFilter'), isFalse);
    });

    test('toggle filter group wire payload respects onValue and optional offValue', () async {
      final toggleCatalog = SourceFilterCatalog(
        sourceId: 'toggle_src',
        categories: const [
          SourceCategoryOption(label: '推荐'),
          SourceCategoryOption(label: '最新', value: 'new'),
        ],
        supportsTimeRangeFilter: false,
        filterGroups: const [
          SourceFilterGroup(
            id: 'hd_only',
            label: '仅看高清',
            controlType: SourceFilterControlType.toggle,
            onValue: 'hd',
          ),
          SourceFilterGroup(
            id: 'sub_flag',
            label: '字幕过滤',
            controlType: SourceFilterControlType.toggle,
            onValue: '1',
            offValue: '0',
          ),
        ],
      );
      final source = _RecordingDataSource(
        id: 'toggle_src',
        displayName: 'Toggle Source',
        customCatalog: toggleCatalog,
        items: [_video(id: 'tv_1', sourceId: 'toggle_src')],
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
          activeContentSourceProvider.overrideWithValue(
            const ActiveContentSource(
              kind: ActiveContentSourceKind.video,
              sourceId: 'toggle_src',
              displayName: 'Toggle Source',
              isJsPlugin: true,
            ),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(activeSourceId: 'toggle_src'),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(homeFeedProvider.notifier);
      notifier.applyFilter(
        category: '最新',
        timeRange: HomeTimeRange.all,
        filters: const {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(source.listQueries.last['filters'], {'sub_flag': '0'});

      notifier.applyFilter(
        category: '推荐',
        timeRange: HomeTimeRange.all,
        filters: const {'hd_only': ['hd']},
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(source.listQueries.last['filters'], {
        'hd_only': 'hd',
        'sub_flag': '0',
      });
      expect(container.read(homeFeedProvider).activeFilterCountFor(toggleCatalog), 1);
    });

    testWidgets(
      'showHomeFilterDialog renders toggle ZakoSwitch, collapses >16-option groups with local search, and avoids overflow on 360x640 & 844x390',
      (tester) async {
        final advancedCatalog = SourceFilterCatalog(
          sourceId: 'adv_src',
          categories: const [SourceCategoryOption(label: '推荐')],
          supportsTimeRangeFilter: false,
          filterGroups: [
            const SourceFilterGroup(
              id: 'hd_only',
              label: '仅看高清',
              controlType: SourceFilterControlType.toggle,
              onValue: '1',
            ),
            SourceFilterGroup(
              id: 'many_tags',
              label: '高维标签',
              multiSelect: true,
              options: [
                for (var i = 1; i <= 24; i++)
                  SourceFilterOption(
                    label: i == 19 ? '赛博朋克' : '标签项$i',
                    value: 'tag_$i',
                  ),
              ],
            ),
          ],
        );

        for (final size in const [Size(360, 640), Size(844, 390)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          HomeFilterResult? result;
          await tester.pumpWidget(
            _wrapApp(
              Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showHomeFilterDialog(
                      context: context,
                      catalog: advancedCatalog,
                      initialCategory: '推荐',
                      initialTimeRange: HomeTimeRange.all,
                    );
                  },
                  child: const Text('open-adv'),
                ),
              ),
            ),
          );

          await tester.tap(find.text('open-adv'));
          await tester.pumpAndSettle();

          expect(find.byType(ZakoSwitch), findsOneWidget);
          expect(find.text('高维标签'), findsOneWidget);
          expect(find.text('多选 · 24 项'), findsOneWidget);
          expect(find.text('赛博朋克'), findsNothing);

          await tester.tap(find.byType(ZakoSwitch));
          await tester.pump();
          expect(find.text('已选 1'), findsOneWidget);

          await tester.ensureVisible(find.text('高维标签'));
          await tester.tap(find.text('高维标签'));
          await tester.pumpAndSettle();
          expect(find.byType(ZakoTextField), findsOneWidget);

          await tester.enterText(find.byType(ZakoTextField), '赛博');
          await tester.pump();
          expect(find.text('赛博朋克'), findsOneWidget);
          expect(find.text('标签项1'), findsNothing);

          await tester.tap(find.text('赛博朋克'));
          await tester.pump();
          expect(find.text('已选 2'), findsOneWidget);

          await tester.enterText(find.byType(ZakoTextField), '不存在的词');
          await tester.pump();
          expect(find.text('未找到匹配「不存在的词」的选项'), findsOneWidget);
          expect(find.text('赛博朋克'), findsOneWidget);

          await tester.tap(find.text('重置筛选'));
          await tester.pump();
          expect(find.text('已选 2'), findsNothing);
          expect(find.text('已选 1'), findsNothing);

          await tester.ensureVisible(find.byType(ZakoSwitch));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(ZakoSwitch));
          await tester.pump();
          await tester.tap(find.text('完成筛选'));
          await tester.pumpAndSettle();
          expect(result?.selectedFilters, {'hd_only': ['1']});
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
