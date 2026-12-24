import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/share/share_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

Future<void> _waitForFeedReady(ProviderContainer container) async {
  for (var i = 0; i < 100; i++) {
    if (container.read(homeFeedProvider).status != HomeFeedStatus.loading) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for HomeFeedNotifier to finish loading');
}

class _PagedMockAlphaSource extends VideoDataSource {
  final List<Map<String, String>> seenQueries = [];

  @override
  String get id => 'mock_alpha';

  @override
  String get displayName => 'Mock Alpha';

  @override
  SourceFilterCatalog get defaultFilterCatalog => const SourceFilterCatalog(
    sourceId: 'mock_alpha',
    categories: [
      SourceCategoryOption(label: '推荐'),
      SourceCategoryOption(label: '精选', value: 'featured'),
    ],
  );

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
    seenQueries.add({
      'page': '$page',
      'limit': '$limit',
      if (sort.isNotEmpty) 'sort': sort,
      if (keyword.isNotEmpty) 'kw': keyword,
      if (category.isNotEmpty) 'category': category,
    });
    if (page == 1) {
      return VideoPageResult(
        totalCount: 32,
        page: 1,
        pageSize: limit,
        items: [
          const VideoItem(
            id: '55519', title: '星河 251026 纪录片 ★',
            subtitle: '',
            publishDate: '2026-10-26', duration: '01:04:02', posterSeed: 1, sourceId: 'mock_alpha',),
          const VideoItem(
            id: '55520', title: '251020 自然风光特辑',
            subtitle: '',
            publishDate: '2026-10-26', duration: '23:46', posterSeed: 2, sourceId: 'mock_alpha',),
          for (var i = 3; i <= 30; i++)
            VideoItem(
              id: 'p1_$i', title: '星河 作品 $i',
              subtitle: '',
              publishDate: '2026-10-26', duration: '10:00', posterSeed: i % 5, sourceId: 'mock_alpha',),
        ],
      );
    }
    return const VideoPageResult(
      totalCount: 32,
      page: 2,
      pageSize: 30,
      items: [
        VideoItem(
          id: 'p2_31', title: '星河 第2页作品 31',
          subtitle: '',
          publishDate: '2026-10-26', duration: '10:00', posterSeed: 1, sourceId: 'mock_alpha',),
        VideoItem(
          id: 'p2_32', title: '星河 第2页作品 32',
          subtitle: '',
          publishDate: '2026-10-26', duration: '10:00', posterSeed: 2, sourceId: 'mock_alpha',),
      ],
    );
  }

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async => null;
}

class _FailingThenRecoveringSource extends VideoDataSource {
  @override
  String get id => 'mock_beta';
  @override
  String get displayName => 'Mock Beta';
  @override
  String? get webChallengeEntryUrl => 'https://beta.example.com/';

  bool blockedByCloudflare = true;
  int recommendCalls = 0;
  int listCalls = 0;

  @override
  Future<VideoPageResult> getFeed({
    int page = 1, int limit = 20, String category = '', String sort = '',
    Map<String, Object?> filters = const {}, VideoEntityFilter? entityFilter,
    String keyword = '', CancelToken? cancelToken,
  }) async {
    listCalls++;
    recommendCalls++;
    if (blockedByCloudflare) {
      throw const CloudflareChallengeException(sourceId: 'mock_beta', targetUrl: 'https://beta.example.com/');
    }
    const items = [
      VideoItem(
        id: 'mb_201', sourceId: 'mock_beta', title: 'Beta Verified Item', subtitle: 'Creator',
        publishDate: '2026-12-01', duration: '25:00', posterSeed: 1,
        lines: [
          VideoStreamLine(name: 'STREAM A', url: 'https://beta.example.com/sb', isDirect: false),
          VideoStreamLine(name: 'STREAM B', url: 'https://beta.example.com/lu', isDirect: false),
        ],),
    ];
    return VideoPageResult(items: items, totalCount: items.length, page: page);
  }

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async {
    final page = await getFeed(cancelToken: cancelToken);
    return page.items.firstOrNull;
  }
}

Widget _wrapTestApp(Widget child, ProviderContainer container) {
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

AppPreferencesSnapshot _multiSourcePrefs() => AppPreferencesSnapshot.fromJson(const {
  'settings': {
    'activeSourceId': 'mock_beta',
    'autoCdnRoute': false,
    'preferredCdnNode': '',
    'preferredCdnNodeBySource': {'mock_alpha': '线路 2'},
  },
});

void main() {
  test('Issue 1: Video search preserves server hits, supports 1-based waterfall loadMore, and applies category tagQuery', () async {
    final alpha = _PagedMockAlphaSource();
    final container = ProviderContainer(
      overrides: [
        liveNetworkModeProvider.overrideWithValue(true),
        dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([alpha])),
        activeContentSourceProvider.overrideWithValue(
          const ActiveContentSource(
            kind: ActiveContentSourceKind.video,
            sourceId: 'mock_alpha',
            displayName: 'Mock Alpha',
            isJsPlugin: true,
          ),
        ),
        sourceLineCacheStoreProvider.overrideWithValue(
          InMemorySourceLineCacheStore({'mock_alpha': const ['线路 1', '线路 2']}),
        ),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(settings: AppSettingsState(activeSourceId: 'mock_alpha')),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(homeFeedProvider.notifier).refreshLiveFeed();
    alpha.seenQueries.clear();

    container.read(homeFeedProvider.notifier).submitSearch('星河');
    await _waitForFeedReady(container);

    expect(alpha.seenQueries, hasLength(1));
    expect(alpha.seenQueries.first['kw'], '星河');
    expect(alpha.seenQueries.first['page'], '1');
    expect(alpha.seenQueries.first.containsKey('order'), isFalse);

    final afterFirstPage = container.read(homeFeedProvider);
    expect(afterFirstPage.remoteItems.length, 30);
    expect(afterFirstPage.remoteItems.first.id, '55519');
    expect(afterFirstPage.remoteItems.any((v) => v.id == '55520'), isTrue);
    expect(afterFirstPage.hasMoreRemote, isTrue);

    await container.read(homeFeedProvider.notifier).loadMore();
    expect(alpha.seenQueries.last['page'], '2');
    final afterLoadMore = container.read(homeFeedProvider);
    expect(afterLoadMore.currentPage, 2);
    expect(afterLoadMore.remoteItems.length, 32);
    expect(afterLoadMore.hasMoreRemote, isFalse);

    container.read(homeFeedProvider.notifier).setSearchQuery('');
    container.read(homeFeedProvider.notifier).selectCategory('精选');
    await _waitForFeedReady(container);
    expect(alpha.seenQueries.last['category'], 'featured');
    expect(alpha.seenQueries.last['page'], '1');
  });

  test('Issue 2a: FileSourceLineCacheStore migrates legacy cacheDir to configDir and survives clearCache', () async {
    final tempRoot = await Directory.systemTemp.createTemp('zako_batch1_lines_');
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      try {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      } catch (_) {}
    });

    final configDir = path.join(tempRoot.path, 'config');
    final cacheDir = path.join(tempRoot.path, 'cache');
    await Directory(configDir).create(recursive: true);
    await Directory(cacheDir).create(recursive: true);
    await File(path.join(cacheDir, 'source_lines.json')).writeAsString(
      jsonEncode({'mock_alpha': ['线路 1', '线路 2']}),
    );

    final lineStore = FileSourceLineCacheStore(configDir: configDir, legacyCacheDir: cacheDir);
    final loaded = await lineStore.load();
    expect(loaded['mock_alpha'], ['线路 1', '线路 2']);
    expect(loaded.containsKey('mock_beta'), isFalse);
    expect(await File(path.join(configDir, 'source_lines.json')).exists(), isTrue);

    final container = ProviderContainer(
      overrides: [
        sourceLineCacheStoreProvider.overrideWithValue(lineStore),
        storagePathsProvider.overrideWithValue(
          AppStoragePaths(
            rootDir: tempRoot.path, dbDir: path.join(tempRoot.path, 'db'),
            cacheDir: cacheDir, logsDir: path.join(tempRoot.path, 'logs'), configDir: configDir,
          ),
        ),
        appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(_multiSourcePrefs())),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(settingsProvider).preferredNodeForSource('mock_beta'), isEmpty);
    container.read(settingsProvider.notifier).clearCache();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(sourceLineCacheProvider)['mock_alpha'], ['线路 1', '线路 2']);
    expect(await File(path.join(configDir, 'source_lines.json')).exists(), isTrue);
  });

  testWidgets('Issue 2b: DataSourceSettingsPage isolates per-source lines and prevents CF retry storms', (tester) async {
    final betaSource = _FailingThenRecoveringSource();
    final container = ProviderContainer(
      overrides: [
        liveNetworkModeProvider.overrideWithValue(true),
        sourceLineCacheStoreProvider.overrideWithValue(
          InMemorySourceLineCacheStore({'mock_alpha': const ['线路 1', '线路 2']}),
        ),
        dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([betaSource])),
        activeContentSourceProvider.overrideWith((ref) {
          final activeId = ref.watch(settingsProvider.select((s) => s.activeSourceId));
          return ActiveContentSource(
            kind: ActiveContentSourceKind.video,
            sourceId: activeId,
            displayName: activeId,
            isJsPlugin: true,
          );
        }),
        appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(_multiSourcePrefs())),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrapTestApp(const DataSourceSettingsPage(), container));
    await tester.pumpAndSettle();

    expect(betaSource.listCalls, 1);
    expect(container.read(dynamicCdnLineOptionsProvider), isEmpty);
    expect(find.text('暂无缓存线路'), findsOneWidget);
    expect(find.text('线路 1'), findsNothing);

    container.read(settingsProvider.notifier).setActiveSourceId(
          'mock_alpha',
          cachedLines: container.read(sourceLineCacheProvider)['mock_alpha'] ?? const [],
        );
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('mock_alpha');
    await tester.pumpAndSettle();
    expect(container.read(dynamicCdnLineOptionsProvider), ['线路 1', '线路 2']);

    container.read(settingsProvider.notifier).setActiveSourceId(
          'mock_beta',
          cachedLines: container.read(sourceLineCacheProvider)['mock_beta'] ?? const [],
        );
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('mock_beta');
    await tester.pumpAndSettle();
    expect(betaSource.recommendCalls, 1);

    betaSource.blockedByCloudflare = false;
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('mock_beta', forceRetry: true);
    await tester.pumpAndSettle();
    expect(container.read(dynamicCdnLineOptionsProvider), ['STREAM A', 'STREAM B']);
  });

  testWidgets('Issue 3: copying share cipher never leaks video title and gates long-press full link', (tester) async {
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText = (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    const sampleVideo = VideoItem(
      id: '55519', title: 'DEMO-456 开源短片标题示例',
      subtitle: 'CreatorDemo', publishDate: '2026-10-26', duration: '01:04:02', posterSeed: 1,
      lines: [VideoStreamLine(name: '线路 1', url: 'https://cdn1.example.com/55519.m3u8')],);

    final container = ProviderContainer(
      overrides: [
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(activeSourceId: 'mock_alpha', longPressShareEnabled: false),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      _wrapTestApp(const SingleChildScrollView(child: DetailInfoAndActionsSection(video: sampleVideo)), container),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('暗号分享'));
    await tester.pump();
    ZakoToast.dismiss();
    await tester.pump();

    expect(copiedText, ShareCipherCodec.encode('55519'));
    expect(copiedText, isNot(contains('DEMO-456')));
    expect(copiedText, isNot(contains('CreatorDemo')));
    expect(copiedText!.contains('\n'), isFalse);
    expect(ShareCipherCodec.decode(copiedText!), '55519');

    copiedText = null;
    await tester.longPress(find.text('暗号分享'));
    await tester.pump();
    expect(copiedText, isNull);

    container.read(settingsProvider.notifier).setLongPressShareEnabled(true);
    await tester.pump();
    await tester.longPress(find.text('暗号分享'));
    await tester.pump();
    ZakoToast.dismiss();
    await tester.pump();
    expect(copiedText, 'https://cdn1.example.com/55519.m3u8');
  });
}
