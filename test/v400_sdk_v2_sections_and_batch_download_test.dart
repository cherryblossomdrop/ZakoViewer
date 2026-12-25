import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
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
import 'package:go_router/go_router.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

Widget _wrapApp(ProviderContainer container, Widget child) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
  );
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
  int homeSectionsCalls = 0;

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
    homeSectionsCalls++;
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

class _EntityMockSource extends VideoDataSource {
  _EntityMockSource(this.id, this.handler);
  @override
  final String id;
  final List<VideoItem> Function(String keyword, VideoEntityFilter? entity)
  handler;
  final List<String> calls = [];
  @override
  String get displayName => id;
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
    calls.add(
      'kw=$keyword entity=${entityFilter?.kind}:${entityFilter?.value}',
    );
    final items = handler(keyword, entityFilter);
    return VideoPageResult(items: items, totalCount: items.length, page: page);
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
      expect(
        msnManifest.apiVersion,
        JsPluginManifestParser.kSupportedApiVersion,
      );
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
            if (s.isOdd) 'moreQuery': {'category': 'cat_$s', 'sort': 'hot'},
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
      final totalItems = sections.fold<int>(
        0,
        (sum, s) => sum + s.items.length,
      );
      expect(totalItems, lessThanOrEqualTo(200));
      for (final s in sections) {
        expect(s.items.length, lessThanOrEqualTo(50));
      }
    });

    testWidgets(
      'HomePage renders getHomeSections and tapping 更多 enters getFeed',
      (tester) async {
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
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([ds]),
            ),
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
      },
    );

    testWidgets(
      'section 更多 sub-view exits via 返回, system back, Esc and default category, restoring HomeSections without popping root',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(360, 640);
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
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([ds]),
            ),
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
        void expectInitialSections() {
          expect(find.byType(HomePage), findsOneWidget);
          expect(find.text('返回'), findsNothing);
          expect(find.text('焦点横幅影片'), findsOneWidget);
          expect(find.text('热播剧集'), findsOneWidget);
          expect(find.text('竖版剧集第一部'), findsOneWidget);
          // Trailing grid title is below the fold: assert snapshot state
          // and allow the offstage (cache-extent) title to be found.
          expect(
            container
                .read(homeFeedProvider)
                .homeSections
                .whereType<HomeGridSection>()
                .map((s) => s.title),
            contains('最新更新'),
          );
          expect(find.text('最新更新', skipOffstage: false), findsOneWidget);
          expect(find.text('更多'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        Future<void> enterSubView() async {
          // Scope 更多 to the 热播剧集 title row, never a same-label action.
          final moreInRailHeader = find.descendant(
            of: find
                .ancestor(of: find.text('热播剧集'), matching: find.byType(Row))
                .first,
            matching: find.text('更多'),
          );
          expect(moreInRailHeader, findsOneWidget);
          // Chrome bar overlays the viewport top, so default alignment
          // parks 更多 underneath it and swallows the tap: center it,
          // settle with bounded pumps, prove it hit-testable, then tap.
          await Scrollable.ensureVisible(
            tester.element(moreInRailHeader),
            alignment: 0.5,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(moreInRailHeader.hitTestable(), findsOneWidget);
          await tester.tap(moreInRailHeader.hitTestable());
          await tester.pumpAndSettle();
          // Sub-view title bar: section title on the left, < 返回 on the right.
          expect(find.text('热播剧集'), findsOneWidget);
          expect(find.text('返回'), findsOneWidget);
          expect(find.text('分类流 drama 第1页'), findsOneWidget);
          expect(find.text('焦点横幅影片'), findsNothing);
          expect(tester.takeException(), isNull);
        }

        await tester.pumpWidget(_wrapApp(container, const HomePage()));
        await tester.pumpAndSettle();
        expectInitialSections();
        expect(ds.homeSectionsCalls, 1);

        // 1. Exit via the < 返回 button: snapshot restores with no reload.
        await enterSubView();
        final feedCallsInSubView = ds.feedCalls.length;
        await tester.tap(find.text('返回'));
        await tester.pumpAndSettle();
        expectInitialSections();
        expect(ds.feedCalls.length, feedCallsInSubView);
        expect(ds.homeSectionsCalls, 1);

        // 2. System back / edge swipe is intercepted by PopScope.
        await enterSubView();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expectInitialSections();

        // 3. Desktop Esc exits the sub-view.
        await enterSubView();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expectInitialSections();

        // 4. Tapping the default first category resets to Home sections.
        await enterSubView();
        await tester.ensureVisible(find.text('推荐'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('推荐'));
        await tester.pumpAndSettle();
        expectInitialSections();
      },
    );
  });

  group(
    '3. Unified stream qualities, DetailSection caps & playlist batch download',
    () {
      test('JsPayloadValve preserves multi-quality direct MP4 and caps DetailSection at 20', () {
        final valve = JsPayloadValve();
        final resolved = valve.sanitizeResolvedStream({
          'url': 'https://cdn.example.com/1080p.mp4',
          'qualities': [
            {
              'id': '2160p',
              'label': '2160p',
              'height': 2160,
              'url': 'https://cdn.example.com/2160p.mp4',
              'estimatedBytes': 900000000,
            },
            {
              'id': '1080p',
              'label': '1080p',
              'height': 1080,
              'url': 'https://cdn.example.com/1080p.mp4',
              'estimatedBytes': 450000000,
            },
            {
              'id': '720p',
              'label': '720p',
              'height': 720,
              'url': 'https://cdn.example.com/720p.mp4',
              'estimatedBytes': 220000000,
            },
            {'id': 'bad', 'label': 'Bad', 'url': 'javascript:alert(1)'},
          ],
        }, sourceId: 'mock_v4');
        expect(resolved, isNotNull);
        expect(resolved!.qualities.map((q) => q.label).toList(), [
          '2160p',
          '1080p',
          '720p',
        ]);
        expect(resolved.qualities.first.estimatedBytes, 900000000);

        final detail = valve.sanitizeVideoItem(
          {
            'id': 'det_1',
            'title': 'Detail Test',
            'accessLock': {
              'badge': '抢先',
              'title': '会员抢先看',
              'subtitle': '3天后开放',
            },
            'sections': [
              {
                'type': 'metrics',
                'items': [
                  {'icon': 'like', 'label': '好评率', 'value': '98%'},
                ],
              },
              {'type': 'text', 'title': '简介', 'content': '正文内容'},
              {
                'type': 'chips',
                'title': '标签',
                'items': [
                  {'kind': 'tag', 'label': '科幻', 'value': 'sci_fi'},
                ],
              },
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
          },
          sourceId: 'mock_v4',
          allowNested: true,
        );
        expect(detail, isNotNull);
        expect(detail!.accessLock?.badge, '抢先');
        expect(detail.sections.length, 20);
        expect(detail.sections.whereType<DetailMetricsSection>().length, 1);
        expect(detail.sections.whereType<DetailPlaylistSection>().length, 1);
      });

      testWidgets(
        'playlist batch download skips downloaded items, enqueues in order, zero overflow at 360x640 & 844x390',
        (tester) async {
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
            // Prepend order: ep_2 then ep_3 yields [ep_3, ep_2].
            expect(queuedIds, ['ep_3', 'ep_2']);
            ZakoToast.dismiss();
            await tester.pump(const Duration(seconds: 3));
          }
        },
      );
    },
  );

  group('entity aggregation navigation', () {
    testWidgets(
      'person metric tap aggregates on detail source, long-press copies, back returns to detail',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(420, 840);
        addTearDown(tester.view.reset);
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        VideoItem hit(String id, String src) => VideoItem(
          id: id,
          sourceId: src,
          title: 'Hit $id',
          publishDate: '2026-12-24',
          duration: '10:00',
          posterSeed: 1,
        );
        final sourceA = _EntityMockSource(
          'mock_a',
          (kw, entity) => entity != null
              ? const []
              : (kw == 'demo creator' || kw == 'demo tag'
                    ? [hit('a_hit', 'mock_a')]
                    : [hit('a_home', 'mock_a')]),
        );
        final sourceB = _EntityMockSource(
          'mock_b',
          (kw, entity) => [hit('b_home', 'mock_b')],
        );
        final container = ProviderContainer(
          overrides: [
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                const AppPreferencesSnapshot(
                  settings: AppSettingsState(activeSourceId: 'mock_b'),
                ),
              ),
            ),
            liveNetworkModeProvider.overrideWithValue(true),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([sourceA, sourceB]),
            ),
            activeContentSourceProvider.overrideWith((ref) {
              final id = ref.watch(
                settingsProvider.select((s) => s.activeSourceId),
              );
              return ActiveContentSource(
                kind: ActiveContentSourceKind.video,
                sourceId: id,
                displayName: id,
                isJsPlugin: true,
              );
            }),
          ],
        );
        addTearDown(container.dispose);
        const video = VideoItem(
          id: 'det_a',
          sourceId: 'mock_a',
          title: 'Detail A',
          publishDate: '2026-12-24',
          duration: '10:00',
          posterSeed: 1,
        );
        final router = GoRouter(
          initialLocation: '/detail',
          routes: [
            GoRoute(
              path: '/detail',
              builder: (context, state) => Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => CustomScrollView(
                    slivers: [
                      const SliverToBoxAdapter(child: Text('DetailStub')),
                      ...buildDetailSectionSlivers(
                        context: context,
                        ref: ref,
                        video: video,
                        sessionVideoId: video.id,
                        sections: const [
                          DetailMetricsSection(
                            items: [
                              DetailMetricItem(
                                label: '作者',
                                value: 'Demo Creator',
                              ),
                            ],
                          ),
                          DetailChipsSection(
                            title: '标签',
                            items: [
                              DetailChipItem(
                                label: 'Demo Tag',
                                kind: 'tag',
                                value: 'demo_tag',
                              ),
                            ],
                          ),
                        ],
                        availableWidth: 420,
                        completedDownloads: CompletedDownloadsIndex(const {}),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            GoRoute(
              path: '/entity',
              builder: (context, state) {
                final p = state.uri.queryParameters;
                return HomePage(
                  initialEntityKind: p['entityKind'] ?? '',
                  initialEntityValue: p['entityValue'] ?? '',
                  initialEntityLabel: p['entityLabel'] ?? '',
                  initialEntityTitle: p['entityTitle'] ?? '',
                  initialEntitySourceId: p['entitySourceId'] ?? '',
                  isPushedEntityPage: true,
                );
              },
            ),
            GoRoute(
              path: '/home',
              builder: (context, state) => const HomePage(),
            ),
          ],
        );
        addTearDown(router.dispose);
        final scheme = AppThemeBuilder.resolveColorScheme(
          brightness: Brightness.light,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: AppThemeBuilder.buildMaterialTheme(
                colorScheme: scheme,
                visualStyle: AppVisualStyle.material3,
                supportsNativeWindowEffects: false,
              ),
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('DetailStub'), findsOneWidget);
        expect(find.text('Demo Creator'), findsOneWidget);
        expect(find.textContaining('作者'), findsNothing);
        await tester.longPress(find.text('Demo Creator'));
        await tester.pumpAndSettle();
        expect(copied, 'Demo Creator');
        expect(find.text('DetailStub'), findsOneWidget);
        ZakoToast.dismiss();
        await tester.pump(const Duration(seconds: 3));
        await tester.tap(find.text('Demo Creator'));
        await tester.pumpAndSettle();
        expect(find.text('DetailStub'), findsNothing);
        expect(find.textContaining('Demo Creator'), findsWidgets);
        expect(container.read(settingsProvider).activeSourceId, 'mock_a');
        expect(
          sourceA.calls.any((c) => c.contains('entity=author:Demo Creator')),
          isTrue,
        );
        expect(
          sourceA.calls.any((c) => c.startsWith('kw=demo creator')),
          isTrue,
        );
        expect(sourceB.calls.any((c) => c.contains('entity=author')), isFalse);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('DetailStub'), findsOneWidget);
        await tester.tap(find.text('Demo Tag'));
        await tester.pumpAndSettle();
        expect(find.text('DetailStub'), findsNothing);
        expect(
          sourceA.calls.any((c) => c.contains('entity=tag:demo_tag')),
          isTrue,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('DetailStub'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group(
    '4. SQLite v10 legacy column bidirectional zero-loss compatibility',
    () {
      test(
        'round-trips subtitle/accessLock with legacy author/isVip DB columns',
        () async {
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
        },
      );
    },
  );

  group('home layout density and carousel auto-play', () {
    test(
      'rail card width shows about 2.15 cards at 360 and caps on desktop',
      () {
        const padding = 12.0;
        const spacing = 10.0;
        final phone = AppLayoutSpec.railCardWidth(
          viewportWidth: 360,
          horizontalPadding: padding,
          spacing: spacing,
          visibleTarget: 2.15,
          maxCardWidth: 240,
        );
        final visible = (360 - padding * 2 + spacing) / (phone + spacing);
        expect(visible, inInclusiveRange(2.1, 2.3));
        expect(phone, lessThan(216));
        final desktop = AppLayoutSpec.railCardWidth(
          viewportWidth: 1280,
          horizontalPadding: padding,
          spacing: spacing,
          visibleTarget: 2.15,
          maxCardWidth: 240,
        );
        expect(desktop, lessThanOrEqualTo(240));
        final portraitDesktop = AppLayoutSpec.railCardWidth(
          viewportWidth: 1280,
          horizontalPadding: padding,
          spacing: spacing,
          visibleTarget: 3.15,
          maxCardWidth: 150,
        );
        expect(portraitDesktop, lessThanOrEqualTo(150));
        final tokens = AppTokens.fromScheme(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
          style: AppVisualStyle.material3,
          supportsNativeWindowEffects: false,
        );
        expect(tokens.gridCardFooterExtent, inInclusiveRange(80, 88));
        expect(tokens.railLandscapeCardMaxWidth, 240);
        expect(tokens.railPortraitCardMaxWidth, 150);
        expect(
          AppMotion.carouselAutoPlay.inMilliseconds,
          inInclusiveRange(4000, 5000),
        );
      },
    );
    Widget carouselApp(List<VideoItem> items) {
      final scheme = AppThemeBuilder.resolveColorScheme(
        brightness: Brightness.light,
      );
      // Carousel cards read cover/settings providers; scope is required.
      return ProviderScope(
        child: MaterialApp(
          theme: AppThemeBuilder.buildMaterialTheme(
            colorScheme: scheme,
            visualStyle: AppVisualStyle.material3,
            supportsNativeWindowEffects: false,
          ),
          home: Scaffold(
            body: LayoutBuilder(
              builder: (context, constraints) => CustomScrollView(
                slivers: buildHomeSectionSlivers(
                  context: context,
                  sections: [HomeCarouselSection(items: items)],
                  constraints: constraints,
                  topOffset: 0,
                  completedDownloads: CompletedDownloadsIndex(const {}),
                  onTapVideo: (_, _) {},
                  onVideoContextMenu: (_, _, _, _) {},
                  onOpenMore: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
    }

    const carouselItems = [
      VideoItem(
        id: 'car_1',
        sourceId: 'mock_v4',
        title: '轮播甲标题',
        subtitle: '作者甲 · 1.2万播放 · 12-24',
        publishDate: '2026-12-24',
        duration: '10:00',
        posterSeed: 11,
      ),
      VideoItem(
        id: 'car_2',
        sourceId: 'mock_v4',
        title: '轮播乙标题',
        subtitle: '作者乙 · 3.4万播放 · 12-25',
        publishDate: '2026-12-25',
        duration: '11:00',
        posterSeed: 12,
      ),
    ];
    testWidgets('carousel auto-advances, loops, and disposes its timer', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(carouselApp(carouselItems));
      await tester.pump();
      expect(find.text('轮播甲标题'), findsOneWidget);
      expect(find.text('作者甲 · 1.2万播放 · 12-24'), findsOneWidget);
      final firstDx = tester.getTopLeft(find.text('轮播甲标题')).dx;
      final secondDx = tester.getTopLeft(find.text('轮播乙标题')).dx;
      expect(secondDx, greaterThan(firstDx + 200));
      await tester.pump(AppMotion.carouselAutoPlay);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.getTopLeft(find.text('轮播乙标题')).dx, closeTo(firstDx, 30));
      await tester.pump(
        AppMotion.carouselAutoPlay - const Duration(milliseconds: 400),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.getTopLeft(find.text('轮播甲标题')).dx, closeTo(firstDx, 30));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
      expect(tester.takeException(), isNull);
    });
    testWidgets('single carousel item never starts auto-play', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(carouselApp([carouselItems.first]));
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('轮播甲标题'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
