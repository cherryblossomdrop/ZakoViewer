import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

Widget _wrapApp(ProviderContainer container, Widget child) {
  final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.light);
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: scheme,
        visualStyle: AppVisualStyle.material3,
        supportsNativeWindowEffects: false,
      ),
      home: Scaffold(body: child),
    ),
  );
}

class _SectionMockDataSource extends VideoDataSource {
  final List<Map<String, Object?>> feedCalls = [];

  @override
  String get id => 'mock_v4';

  @override
  String get displayName => 'Mock v4';

  @override
  bool get supportsHomeSections => true;

  @override
  SourceFilterCatalog get defaultFilterCatalog => const SourceFilterCatalog(
    sourceId: 'mock_v4',
    categories: [
      SourceCategoryOption(label: '推荐'),
      SourceCategoryOption(label: '剧集', value: 'drama'),
    ],
  );

  @override
  Future<List<HomeSection>> getHomeSections({CancelToken? cancelToken}) async {
    return const [
      HomeCarouselSection(
        items: [
          VideoItem(
            id: 'hero_1',
            sourceId: 'mock_v4',
            title: '焦点横幅影片',
            subtitle: '编辑精选',
            publishDate: '2026-12-24',
            duration: '12:00',
            posterSeed: 1,
          ),
        ],
      ),
      HomeHorizontalRailSection(
        id: 'rail_drama',
        title: '热播剧集',
        cardAspect: MediaCardAspect.portrait,
        moreQuery: FeedQuery(category: 'drama', sort: 'popular'),
        items: [
          VideoItem(
            id: 'rail_1',
            sourceId: 'mock_v4',
            title: '竖版剧集第一部',
            subtitle: '全12集',
            badges: ['2160p'],
            publishDate: '2026-12-24',
            duration: '45:00',
            posterSeed: 2,
          ),
        ],
      ),
      HomeGridSection(
        title: '最新更新',
        hasMore: true,
        items: [
          VideoItem(
            id: 'grid_1',
            sourceId: 'mock_v4',
            title: '首页网格推荐',
            subtitle: '创作者甲',
            publishDate: '2026-12-24',
            duration: '08:30',
            posterSeed: 3,
          ),
        ],
      ),
    ];
  }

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
    feedCalls.add({
      'page': page,
      'category': category,
      'sort': sort,
      'keyword': keyword,
    });
    return VideoPageResult(
      items: [
        VideoItem(
          id: 'feed_${category}_$page',
          sourceId: 'mock_v4',
          title: '分类流 $category 第$page页',
          subtitle: '创作者乙',
          publishDate: '2026-12-24',
          duration: '10:00',
          posterSeed: 4,
        ),
      ],
      totalCount: 20,
      page: page,
      pageSize: 20,
    );
  }

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async =>
      null;
}

void main() {
  group('1. v4.0.0 apiVersion 2 hard cut & bundled msn_news.js', () {
    test('rejects apiVersion 1 with UNSUPPORTED_API_VERSION and accepts bundled msn_news.js v2', () {
      const legacyV1Js = '''
/* @zako-manifest
{"id":"legacy.v1","name":"Legacy V1","version":"1.0.0","author":"Test","description":"Legacy v1 fixture","apiVersion":1,"contentType":"video","domains":["example.com"],"permissions":["network"]}
*/
globalThis.plugin = { getFeed: function() { return { items: [] }; }, getDetail: function() { return null; } };
''';
      expect(
        () => JsPluginManifestParser.parseFromBytes(
          Uint8List.fromList(utf8.encode(legacyV1Js)),
        ),
        throwsA(
          isA<JsManifestException>()
              .having((e) => e.code, 'code', 'UNSUPPORTED_API_VERSION')
              .having((e) => e.message, 'message', contains('apiVersion: 2')),
        ),
      );

      final msnBytes = File('assets/plugins/msn_news.js').readAsBytesSync();
      final msnManifest = JsPluginManifestParser.parseFromBytes(msnBytes);
      expect(msnManifest.apiVersion, JsPluginManifestParser.kSupportedApiVersion);
      expect(msnManifest.apiVersion, 2);
      expect(msnManifest.version, '2.0.0');
      final auditReport = auditPluginSource(msnBytes);
      expect(auditReport.passed, isTrue);
    });
  });

  group('2. Home controlled section engine & JsPayloadValve caps', () {
    test('JsPayloadValve clamps HomeSection count (<=12), per-section (<=50), total (<=200)', () {
      final valve = JsPayloadValve();
      final raw = [
        for (var s = 0; s < 15; s++)
          {
            'type': s == 0
                ? 'carousel'
                : (s.isOdd ? 'horizontal_rail' : 'grid'),
            'id': 'sec_$s',
            'title': '板块 $s',
            'cardAspect': s.isOdd ? 'portrait' : 'landscape',
            if (s.isOdd)
              'moreQuery': {'category': 'cat_$s', 'sort': 'hot'},
            if (s.isEven && s > 0) 'hasMore': true,
            'items': [
              for (var i = 0; i < 60; i++)
                {'id': 'v_${s}_$i', 'title': 'Video $s-$i'},
            ],
          },
      ];

      final sections = valve.sanitizeHomeSections(raw, sourceId: 'mock_v4');
      expect(sections.length, lessThanOrEqualTo(12));
      expect(sections.first, isA<HomeCarouselSection>());
      final rail = sections[1] as HomeHorizontalRailSection;
      expect(rail.cardAspect, MediaCardAspect.portrait);
      expect(rail.moreQuery?.category, 'cat_1');
      final totalItems = sections.fold<int>(0, (sum, s) => sum + s.items.length);
      expect(totalItems, lessThanOrEqualTo(200));
      for (final s in sections) {
        expect(s.items.length, lessThanOrEqualTo(50));
      }
    });

    testWidgets('HomePage renders getHomeSections and tapping 更多 enters getFeed', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 840);
      addTearDown(tester.view.reset);

      final ds = _SectionMockDataSource();
      final container = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(activeSourceId: 'mock_v4'),
              ),
            ),
          ),
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([ds])),
          activeContentSourceProvider.overrideWithValue(
            const ActiveContentSource(
              kind: ActiveContentSourceKind.video,
              sourceId: 'mock_v4',
              displayName: 'Mock v4',
              isJsPlugin: true,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapApp(container, const HomePage()));
      await tester.pumpAndSettle();

      expect(find.text('焦点横幅影片'), findsOneWidget);
      expect(find.text('热播剧集'), findsOneWidget);
      expect(find.text('竖版剧集第一部'), findsOneWidget);
      expect(find.text('更多'), findsOneWidget);

      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();

      expect(ds.feedCalls, isNotEmpty);
      expect(ds.feedCalls.last['category'], 'drama');
      expect(find.text('分类流 drama 第1页'), findsOneWidget);
    });
  });

  group('3. Unified stream qualities, DetailSection caps & playlist batch download', () {
    test('JsPayloadValve preserves multi-quality direct MP4 and caps DetailSection at 20', () {
      final valve = JsPayloadValve();
      final resolved = valve.sanitizeResolvedStream({
        'url': 'https://cdn.example.com/1080p.mp4',
        'qualities': [
          {'id': '2160p', 'label': '2160p', 'height': 2160, 'url': 'https://cdn.example.com/2160p.mp4', 'estimatedBytes': 900000000},
          {'id': '1080p', 'label': '1080p', 'height': 1080, 'url': 'https://cdn.example.com/1080p.mp4', 'estimatedBytes': 450000000},
          {'id': '720p', 'label': '720p', 'height': 720, 'url': 'https://cdn.example.com/720p.mp4', 'estimatedBytes': 220000000},
          {'id': 'bad', 'label': 'Bad', 'url': 'javascript:alert(1)'},
        ],
      }, sourceId: 'mock_v4');
      expect(resolved, isNotNull);
      expect(resolved!.qualities.map((q) => q.label).toList(), ['2160p', '1080p', '720p']);
      expect(resolved.qualities.first.estimatedBytes, 900000000);

      final detail = valve.sanitizeVideoItem({
        'id': 'det_1',
        'title': 'Detail Test',
        'accessLock': {'badge': '抢先', 'title': '会员抢先看', 'subtitle': '3天后开放'},
        'sections': [
          {'type': 'metrics', 'items': [{'icon': 'like', 'label': '好评率', 'value': '98%'}]},
          {'type': 'text', 'title': '简介', 'content': '正文内容'},
          {'type': 'chips', 'title': '标签', 'items': [{'kind': 'tag', 'label': '科幻', 'value': 'sci_fi'}]},
          {
            'type': 'playlist',
            'title': '合集选集',
            'items': [
              {'id': 'ep_1', 'label': '第1集', 'title': '第一集'},
              {'id': 'ep_2', 'label': '第2集', 'title': '第二集'},
            ],
          },
          for (var i = 0; i < 25; i++)
            {'type': 'text', 'title': 'Extra $i', 'content': 'Body $i'},
        ],
      }, sourceId: 'mock_v4', allowNested: true);
      expect(detail, isNotNull);
      expect(detail!.accessLock?.badge, '抢先');
      expect(detail.sections.length, 20);
      expect(detail.sections.whereType<DetailMetricsSection>().length, 1);
      expect(detail.sections.whereType<DetailPlaylistSection>().length, 1);
    });

    testWidgets('playlist batch download skips downloaded items, enqueues in order, zero overflow at 360x640 & 844x390', (tester) async {
      addTearDown(ZakoToast.dismiss);
      addTearDown(tester.view.reset);

      const parentVideo = VideoItem(
        id: 'ep_1',
        sourceId: 'mock_v4',
        title: '合集主视频',
        subtitle: '作者',
        publishDate: '2026-12-24',
        duration: '24:00',
        posterSeed: 1,
      );
      const playlist = VideoPlaylist(
        title: '第一季全集',
        currentIndex: 0,
        items: [
          VideoPlaylistEntry(id: 'ep_1', label: '第1集', title: '第一集 序章'),
          VideoPlaylistEntry(id: 'ep_2', label: '第2集', title: '第二集 启程'),
          VideoPlaylistEntry(id: 'ep_3', label: '第3集', title: '第三集 终章'),
        ],
      );

      for (final size in const [Size(360, 640), Size(844, 390)]) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = size;

        final container = ProviderContainer(
          overrides: [
            downloadsRepositoryProvider.overrideWithValue(
              InMemoryDownloadsRepository(
                seedTasks: const [
                  DownloadTask(
                    videoId: 'ep_1',
                    sourceId: 'mock_v4',
                    title: '第一集 序章',
                    duration: '24:00',
                    sizeLabel: '1.0 KB',
                    savePath: '/tmp/ep_1.mp4',
                    resolution: '1080p',
                    progress: 1.0,
                    speedLabel: '0 B/s',
                    isCompleted: true,
                    isPaused: false,
                    posterSeed: 1,
                    totalBytes: 1024,
                    downloadedBytes: 1024,
                    status: 'COMPLETED',
                  ),
                ],
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        int? enqueuedCount;
        await tester.pumpWidget(
          _wrapApp(
            container,
            Consumer(
              builder: (context, ref, _) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    enqueuedCount = await showPlaylistBatchDownloadDialog(
                      context: context,
                      ref: ref,
                      playlist: playlist,
                      parentVideo: parentVideo,
                    );
                  },
                  child: const Text('OPEN_BATCH'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('OPEN_BATCH'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('批量下载'), findsOneWidget);
        expect(find.text('已下载'), findsOneWidget);

        // Tap confirm to enqueue ep_2 and ep_3 (ep_1 is already downloaded).
        await tester.tap(find.text('开始下载'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(enqueuedCount, 2);

        final queuedIds = container
            .read(downloadsStoreProvider)
            .tasks
            .where((t) => t.videoId != 'ep_1')
            .map((t) => t.videoId)
            .toList();
        // DownloadsStore prepends newly enqueued tasks, so ep_2 -> ep_3 yields [ep_3, ep_2].
        expect(queuedIds, ['ep_3', 'ep_2']);
        ZakoToast.dismiss();
        await tester.pump(const Duration(seconds: 3));
      }
    });
  });

  group('4. SQLite v10 legacy column bidirectional zero-loss compatibility', () {
    test('round-trips subtitle/accessLock with legacy author/isVip DB columns', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);

      final repo = DriftFavoritesRepository(db);
      final video = const VideoItem(
        id: 'compat_1',
        sourceId: 'mock_v4',
        title: '兼容测试影片',
        subtitle: '老字段副标题',
        badges: ['12.3万'],
        publishDate: '2026-12-24',
        duration: '15:00',
        accessLock: MediaAccessLock(badge: '受限', title: '受限内容'),
        posterSeed: 5,
      );

      final item = FavoriteVideo(
        id: 'fav_compat_1',
        videoId: video.id,
        folderId: 'root',
        customTitle: video.title,
        author: video.subtitle,
        duration: video.duration,
        coverUrl: video.coverUrl,
        isVip: video.isAccessLocked,
        addedAt: '2026-12-24',
      );
      await repo.saveItems([item]);

      final rawRows = await db.watchItems().first;
      expect(rawRows.single.author, '老字段副标题');
      expect(rawRows.single.isVip, isTrue);

      final loaded = await repo.watchItems().first;
      expect(loaded.single.author, '老字段副标题');
      expect(loaded.single.isVip, isTrue);
    });
  });
}
