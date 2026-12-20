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

class _RecordingDataSource extends VideoDataSource {
  _RecordingDataSource({
    required this.id,
    required this.displayName,
    this.items = const [],
    this.customCatalog,
    this.challengeUrl,
    this.resolver,
    this.idPrefix,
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
  final List<Map<String, String>> listQueries = [];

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
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async => items;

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
    listQueries.add({
      'page': '$page',
      'order': order,
      'keyword': keyword,
      'channel': channel,
      'tags': tags,
    });
    return VideoPageResult(items: items, totalCount: items.length, page: page);
  }

  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async =>
      null;

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) => getVideoLists(page: page, keyword: keyword, cancelToken: cancelToken);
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
  supportsVipFilter: true,
  categories: [
    SourceCategoryOption(label: '推荐'),
    SourceCategoryOption(label: '原创', tagQuery: '原创'),
    SourceCategoryOption(label: '科技', channelId: '5'),
    SourceCategoryOption(label: '纪录片', tagQuery: '纪录片'),
  ],
  tags: [
    SourceTagOption(label: '原创', queryValue: '原创'),
    SourceTagOption(label: '开源短片', queryValue: '开源短片'),
    SourceTagOption(label: '精选标签', queryValue: '精选标签'),
    SourceTagOption(label: '标签A', queryValue: '标签A'),
  ],
);

const _betaCatalog = SourceFilterCatalog(
  sourceId: 'mock_beta',
  supportsVipFilter: false,
  categories: [
    SourceCategoryOption(label: '推荐'),
    SourceCategoryOption(label: '双语字幕', channelId: 'bilingual-sub'),
    SourceCategoryOption(label: 'Standard', channelId: 'standard'),
  ],
  tags: [
    SourceTagOption(label: 'HD', queryValue: 'hd'),
    SourceTagOption(label: '4K', queryValue: '4k'),
    SourceTagOption(label: 'Drama', queryValue: 'drama'),
  ],
);

VideoItem _video({
  required String id,
  required String sourceId,
  String publishDate = '2026-12-07',
  int timestampDaysAgo = 0,
  bool isVip = false,
}) {
  return VideoItem(
    id: id,
    sourceId: sourceId,
    title: 'Sample $id',
    barcode: 'DEMO-001',
    author: 'Demo Creator',
    viewsCount: 100,
    viewsLabel: '100',
    publishDate: publishDate,
    timestampDaysAgo: timestampDaysAgo,
    duration: '12:00',
    sizeLabel: '',
    resolution: '1080P',
    category: '科技',
    tags: const ['开源短片', '精选标签'],
    company: '',
    series: '',
    isVip: isVip,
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
  group('Dynamic source filter catalogs & query composition', () {
    test('source catalogs isolate per-plugin options and enrich categories/tags independently', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final storeNotifier = container.read(sourceFilterCatalogStoreProvider.notifier);
      storeNotifier
        ..registerPluginCatalog(_alphaCatalog)
        ..registerPluginCatalog(_betaCatalog)
        ..mergeRemoteCategories('mock_alpha', [
          (chid: '7', name: '科普'),
        ])
        ..recordObservedTags('mock_alpha', [
          _video(id: 'a1', sourceId: 'mock_alpha'),
        ])
        ..mergeRemoteCategories('mock_beta', [
          (chid: 'director-cut', name: 'Director Cut'),
        ]);

      final store = container.read(sourceFilterCatalogStoreProvider);
      final alphaCatalog = store['mock_alpha']!;
      final betaCatalog = store['mock_beta']!;

      expect(alphaCatalog.supportsVipFilter, isTrue);
      expect(alphaCatalog.findCategory('科技')?.channelId, '5');
      expect(alphaCatalog.findCategory('科普')?.channelId, '7');

      expect(betaCatalog.supportsVipFilter, isFalse);
      expect(betaCatalog.containsCategory('纪录片'), isFalse);
      expect(betaCatalog.containsTag('标签A'), isFalse);
      expect(betaCatalog.findTag('Drama')?.queryValue, 'drama');
      expect(betaCatalog.findCategory('Standard')?.channelId, 'standard');
      expect(betaCatalog.findCategory('Director Cut')?.channelId, 'director-cut');
    });

    test('simultaneous Category + Tag preserve both parameters in query composition', () {
      final channelAndTag = resolveRemoteFeedQueryParams(
        const HomeFeedState(selectedCategory: '科技', selectedTag: '精选标签'),
        _alphaCatalog,
      );
      expect(channelAndTag.channel, '5');
      expect(channelAndTag.tags, '精选标签');

      final tagCatAndTag = resolveRemoteFeedQueryParams(
        const HomeFeedState(selectedCategory: '原创', selectedTag: '精选标签'),
        _alphaCatalog,
      );
      expect(tagCatAndTag.tags, '精选标签');
      expect(tagCatAndTag.keyword, '原创');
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
        tag: '标签A',
        includeVip: false,
        timeRange: HomeTimeRange.today,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(alphaSource.listQueries.last['tags'], '标签A');
      expect(alphaSource.listQueries.last['order'], 'mr');

      container.read(settingsProvider.notifier).setActiveSourceId('mock_beta');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final onBeta = container.read(homeFeedProvider);
      expect(onBeta.selectedCategory, '推荐');
      expect(onBeta.selectedTag, '');
      expect(onBeta.includeVip, isTrue);

      feed.selectCategory('双语字幕');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(betaSource.listQueries.last['channel'], 'bilingual-sub');

      container.read(settingsProvider.notifier).setActiveSourceId('mock_alpha');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final backOnAlpha = container.read(homeFeedProvider);
      expect(backOnAlpha.selectedCategory, '纪录片');
      expect(backOnAlpha.selectedTag, '标签A');
      expect(backOnAlpha.includeVip, isFalse);
    });

    test('timeRange filter excludes empty publishDate items in remote mode', () {
      final filtered = filterAndSortRemoteHomeVideos(
        remoteItems: [
          _video(id: 'dated_today', sourceId: 'mock_alpha', publishDate: '2026-12-07', timestampDaysAgo: 0),
          _video(id: 'undated', sourceId: 'mock_alpha', publishDate: '', timestampDaysAgo: 0),
          _video(id: 'old', sourceId: 'mock_alpha', publishDate: '2025-01-01', timestampDaysAgo: 400),
        ],
        searchQuery: '',
        sourceId: 'mock_alpha',
        includeVip: true,
        supportsVipFilter: true,
        timeRange: HomeTimeRange.today,
        sortDimension: HomeSortDimension.publishDate,
        sortDirection: HomeSortDirection.desc,
        applyClientSort: false,
      );
      expect(filtered.map((v) => v.id).toList(), ['dated_today']);
    });

    testWidgets('filter overlay isolates plugin UI capabilities and edits tag as draft', (tester) async {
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
                  initialTag: '',
                  initialIncludeVip: true,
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
      expect(find.text('VIP抢先看视频'), findsOneWidget);

      await tester.tap(find.text('精选标签'));
      await tester.pump();
      expect(find.text('视频综合筛选'), findsOneWidget);
      await tester.tap(find.text('纪录片'));
      await tester.tap(find.text('本周'));
      await tester.tap(find.text('VIP抢先看视频'));
      await tester.pump();

      await tester.tap(find.text('重置筛选'));
      await tester.pump();
      await tester.tap(find.text('精选标签'));
      await tester.tap(find.text('完成筛选'));
      await tester.pumpAndSettle();

      expect(alphaResult?.selectedCategory, '推荐');
      expect(alphaResult?.selectedTag, '精选标签');
      expect(alphaResult?.timeRange, HomeTimeRange.all);
      expect(alphaResult?.includeVip, isTrue);

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showHomeFilterDialog(
                  context: context,
                  catalog: _betaCatalog,
                  initialCategory: '推荐',
                  initialTag: '',
                  initialIncludeVip: true,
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
      expect(find.text('Drama'), findsOneWidget);
      expect(find.text('纪录片'), findsNothing);
      expect(find.text('VIP抢先看视频'), findsNothing);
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
}
