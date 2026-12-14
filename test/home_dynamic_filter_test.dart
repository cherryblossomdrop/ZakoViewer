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
  });

  @override
  final String id;
  @override
  final String displayName;
  final List<VideoItem> items;
  final List<Map<String, String>> listQueries = [];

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

class _InterceptAdapter implements HttpClientAdapter {
  _InterceptAdapter(this.handler);
  final ResponseBody Function(RequestOptions options) handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => handler(options);
}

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
    barcode: 'ABC-123',
    author: 'Actor',
    viewsCount: 100,
    viewsLabel: '100',
    publishDate: publishDate,
    timestampDaysAgo: timestampDaysAgo,
    duration: '12:00',
    sizeLabel: '',
    resolution: '1080P',
    category: '动漫',
    tags: const ['Cosplay', '白丝'],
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
  group('Dynamic source filter catalogs & Kotlin defect fixes', () {
    test('source catalogs isolate CosAV vs JavGuru options and ignore cos album tab', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final storeNotifier = container.read(sourceFilterCatalogStoreProvider.notifier);
      storeNotifier.mergeCosAvCategories([
        (chid: 'exclusive', name: '独家'),
        (chid: '5', name: '动漫'),
        (chid: '7', name: '里番'),
        (chid: 'cos', name: 'COS图'),
      ]);
      storeNotifier.mergeJavGuruTaxonomies(
        categories: [
          (label: 'Censored', slug: 'censored'),
          (label: 'English Subtitled', slug: 'english-subtitled'),
        ],
        tags: [(label: 'Uncensored Leak', slug: 'uncensored-leak')],
      );

      final store = container.read(sourceFilterCatalogStoreProvider);
      final cosCatalog = store['cosav']!;
      final jgCatalog = store['javguru']!;

      expect(cosCatalog.supportsVipFilter, isTrue);
      expect(cosCatalog.findCategory('动漫')?.channelId, '5');
      expect(cosCatalog.findCategory('里番')?.channelId, '7');
      expect(cosCatalog.containsCategory('COS图'), isFalse);

      expect(jgCatalog.supportsVipFilter, isFalse);
      expect(jgCatalog.containsCategory('国产'), isFalse);
      expect(jgCatalog.containsTag('探花'), isFalse);
      expect(jgCatalog.findTag('Big Tits')?.queryValue, 'big-tits');
      expect(jgCatalog.findCategory('Censored')?.channelId, 'censored');
      expect(jgCatalog.findTag('Uncensored Leak')?.queryValue, 'uncensored-leak');
    });

    test('simultaneous Category + Tag never overwrite each other on CosAV or JavGuru', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(sourceFilterCatalogStoreProvider.notifier).mergeCosAvCategories([
        (chid: '5', name: '动漫'),
      ]);
      final cosCatalog = container.read(sourceFilterCatalogStoreProvider)['cosav']!;

      // Channel-backed category + tag sends both `ct=5` and `tags=白丝`
      final cosChannelParams = resolveRemoteFeedQueryParams(
        const HomeFeedState(selectedCategory: '动漫', selectedTag: '白丝'),
        cosCatalog,
      );
      expect(cosChannelParams.channel, '5');
      expect(cosChannelParams.tags, '白丝');

      // Tag-backed category + tag keeps both via `tags` + `+catTag` in `keyword`
      final cosTagCatParams = resolveRemoteFeedQueryParams(
        const HomeFeedState(selectedCategory: '独家', selectedTag: '白丝'),
        cosCatalog,
      );
      expect(cosTagCatParams.tags, '白丝');
      expect(cosTagCatParams.keyword, '+独家');

      // JavGuru combines `/category/<slug>/` + `?s=<tag>` instead of dropping category or tag
      final seenUrls = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _InterceptAdapter((options) {
          seenUrls.add(options.uri.toString());
          return ResponseBody.fromString(
            '''
            <html><body>
              <a href="https://jav.guru/category/censored/">Censored</a>
              <a href="https://jav.guru/tag/vr/">VR</a>
              <article>
                <div class="imgg"><a href="/12345/sample-title/"><img src="/c.jpg" /></a></div>
                <h2><a href="/12345/sample-title/">ABC-123 Sample</a></h2>
              </article>
            </body></html>
            ''',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          );
        });
      final ds = JavGuruDataSource(
        dio: dio,
        clearanceReader: () => (cookie: '', userAgent: ''),
      );
      await ds.getVideoLists(
        channel: 'english-subtitled',
        tags: '4k',
        order: 'mv',
        page: 1,
      );
      expect(seenUrls.single, contains('/category/english-subtitled/'));
      expect(seenUrls.single, contains('s=4k'));
      expect(seenUrls.single, contains('orderby=views'));
    });

    test('switching data source sanitizes incompatible filters & restores per-source snapshots', () async {
      final cosSource = _RecordingDataSource(
        id: 'cosav',
        displayName: 'CosAV',
        items: [_video(id: 'c1', sourceId: 'cosav')],
      );
      final jgSource = _RecordingDataSource(
        id: 'javguru',
        displayName: 'JavGuru',
        items: [_video(id: 'j1', sourceId: 'javguru')],
      );

      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([cosSource, jgSource]),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(settingsProvider.notifier).unlockCosAv();
      container.read(settingsProvider.notifier).setActiveSourceId('cosav');
      final feed = container.read(homeFeedProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      feed.applyFilter(
        category: '国产',
        tag: '探花',
        includeVip: false,
        timeRange: HomeTimeRange.today,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cosSource.listQueries.last['tags'], '探花');
      expect(cosSource.listQueries.last['order'], 'mr');

      // Switch to JavGuru -> incompatible CosAV category/tag/VIP must reset cleanly
      container.read(settingsProvider.notifier).setActiveSourceId('javguru');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final onJg = container.read(homeFeedProvider);
      expect(onJg.selectedCategory, '推荐');
      expect(onJg.selectedTag, '');
      expect(onJg.includeVip, isTrue);

      // Select JavGuru category & switch back to CosAV -> CosAV snapshot restored
      feed.selectCategory('英文字幕');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(jgSource.listQueries.last['channel'], 'english-subtitled');

      container.read(settingsProvider.notifier).setActiveSourceId('cosav');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final backOnCos = container.read(homeFeedProvider);
      expect(backOnCos.selectedCategory, '国产');
      expect(backOnCos.selectedTag, '探花');
      expect(backOnCos.includeVip, isFalse);
    });

    test('timeRange filter excludes empty publishDate items in remote mode', () {
      final filtered = filterAndSortRemoteHomeVideos(
        remoteItems: [
          _video(id: 'dated_today', sourceId: 'cosav', publishDate: '2026-12-07', timestampDaysAgo: 0),
          _video(id: 'undated', sourceId: 'cosav', publishDate: '', timestampDaysAgo: 0),
          _video(id: 'old', sourceId: 'cosav', publishDate: '2025-01-01', timestampDaysAgo: 400),
        ],
        searchQuery: '',
        sourceId: 'cosav',
        includeVip: true,
        supportsVipFilter: true,
        timeRange: HomeTimeRange.today,
        sortDimension: HomeSortDimension.publishDate,
        sortDirection: HomeSortDirection.desc,
        applyClientSort: false,
      );
      expect(filtered.map((v) => v.id).toList(), ['dated_today']);
    });

    testWidgets('filter overlay isolates CosAV vs JavGuru UI and edits tag as draft', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      HomeFilterResult? cosResult;
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                cosResult = await showHomeFilterDialog(
                  context: context,
                  catalog: kDefaultCosAvFilterCatalog,
                  initialCategory: '推荐',
                  initialTag: '',
                  initialIncludeVip: true,
                  initialTimeRange: HomeTimeRange.all,
                );
              },
              child: const Text('open-cos'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-cos'));
      await tester.pumpAndSettle();

      // Verifies 4 sections: 分类, 标签, 时间范围 (6 tiers), 包含 (VIP)
      expect(find.text('视频综合筛选'), findsOneWidget);
      expect(find.text('国产'), findsOneWidget);
      expect(find.text('白丝'), findsOneWidget);
      expect(find.text('半年内'), findsOneWidget);
      expect(find.text('一年内'), findsOneWidget);
      expect(find.text('VIP抢先看视频'), findsOneWidget);

      // Clicking a tag updates draft without closing overlay prematurely
      await tester.tap(find.text('白丝'));
      await tester.pump();
      expect(find.text('视频综合筛选'), findsOneWidget);
      await tester.tap(find.text('国产'));
      await tester.tap(find.text('本周'));
      await tester.tap(find.text('VIP抢先看视频'));
      await tester.pump();

      // Reset clears draft back to defaults, then select tag & submit
      await tester.tap(find.text('重置筛选'));
      await tester.pump();
      await tester.tap(find.text('白丝'));
      await tester.tap(find.text('完成筛选'));
      await tester.pumpAndSettle();

      expect(cosResult?.selectedCategory, '推荐');
      expect(cosResult?.selectedTag, '白丝');
      expect(cosResult?.timeRange, HomeTimeRange.all);
      expect(cosResult?.includeVip, isTrue);

      // Verify JavGuru hides VIP and CosAV tags
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showHomeFilterDialog(
                  context: context,
                  catalog: kDefaultJavGuruFilterCatalog,
                  initialCategory: '推荐',
                  initialTag: '',
                  initialIncludeVip: true,
                  initialTimeRange: HomeTimeRange.all,
                );
              },
              child: const Text('open-jg'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-jg'));
      await tester.pumpAndSettle();

      expect(find.text('英文字幕'), findsOneWidget);
      expect(find.text('Big Tits'), findsOneWidget);
      expect(find.text('国产'), findsNothing);
      expect(find.text('VIP抢先看视频'), findsNothing);
    });
  });

  group('VideoDataSource & DataSourceRegistry contract abstraction', () {
    test('default capabilities, webChallengeSources, and resolveForVideoId dispatch cleanly', () {
      final cosClient = CosApiClient(dio: Dio());
      final cos = CosAvDataSource(cosClient);
      final jg = JavGuruDataSource(
        dio: Dio(),
        clearanceReader: () => (cookie: '', userAgent: ''),
      );
      final registry = DataSourceRegistry([cos, jg]);

      expect(cos.defaultFilterCatalog.sourceId, 'cosav');
      expect(cos.defaultStreamHeaders['Referer'], 'https://api.cos-dkop.net/');
      expect(cos.webChallengeEntryUrl, isNull);
      expect(cos.streamResolver, isNull);
      expect(cos.ownsVideoId('12345'), isFalse);

      expect(jg.defaultFilterCatalog.sourceId, 'javguru');
      expect(jg.defaultStreamHeaders, isEmpty);
      expect(jg.webChallengeEntryUrl, 'https://jav.guru/');
      expect(jg.streamResolver, isA<StreamLineResolver>());
      expect(jg.ownsVideoId('jg_999'), isTrue);
      expect(jg.ownsVideoId('cos_1'), isFalse);

      expect(registry.webChallengeSources.map((s) => s.id), ['javguru']);
      expect(registry.resolveForVideoId('jg_999', fallback: cos)?.id, 'javguru');
      expect(registry.resolveForVideoId('cos_1', fallback: cos)?.id, 'cosav');
    });
  });
}
