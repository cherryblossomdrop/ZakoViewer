import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/cdn/source_line_loader.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/network/network_client_provider.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/share/share_cipher_codec.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/core/webview/web_challenge_models.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/source/cosav/cos_api_client.dart';
import 'package:zako_viewer/data/source/cosav/cos_crypto.dart';
import 'package:zako_viewer/data/source/video_data_source.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/home/application/home_feed_notifier.dart';
import 'package:zako_viewer/features/settings/presentation/datasource_settings_page.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

class _DirectHttpOverrides extends HttpOverrides {}

String _encryptCosPayload(Object payload) => jsonEncode({
  'code': 200,
  'status': 200,
  'data': CosCrypto.encrypt(jsonEncode(payload)),
});

Future<void> _waitForFeedReady(ProviderContainer container) async {
  for (var i = 0; i < 100; i++) {
    if (container.read(homeFeedProvider).status != HomeFeedStatus.loading) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for HomeFeedNotifier to finish loading');
}

class _FailingThenRecoveringJavGuruSource implements VideoDataSource {
  @override
  String get id => 'javguru';
  @override
  String get displayName => 'JavGuru';

  bool blockedByCloudflare = true;
  int recommendCalls = 0;
  int listCalls = 0;

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async {
    recommendCalls++;
    if (blockedByCloudflare) {
      throw const CloudflareChallengeException(
        sourceId: 'javguru',
        targetUrl: 'https://jav.guru/',
      );
    }
    return const [
      VideoItem(
        id: 'jg_201', sourceId: 'javguru', title: 'JG Verified Item',
        barcode: 'JG-201', author: 'Actress', viewsCount: 500, viewsLabel: '500',
        publishDate: '2026-12-01', timestampDaysAgo: 2, duration: '25:00',
        sizeLabel: '', resolution: '1080P', category: 'JavGuru', tags: [],
        company: '', series: '', isVip: false, posterSeed: 1,
        namedLines: [
          VideoStreamLine(name: 'STREAM SB', url: 'https://jg.test/sb', isEmbed: true),
          VideoStreamLine(name: 'STREAM LU', url: 'https://jg.test/lu', isEmbed: true),
        ],
      ),
    ];
  }

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1, String order = '', String keyword = '', String channel = '', String tags = '',
    int limit = 20, CancelToken? cancelToken,
  }) async {
    listCalls++;
    if (blockedByCloudflare) {
      throw const CloudflareChallengeException(sourceId: 'javguru', targetUrl: 'https://jav.guru/');
    }
    final items = await getRecommend(cancelToken: cancelToken);
    return VideoPageResult(items: items, totalCount: items.length, page: page);
  }

  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async =>
      (await getRecommend(cancelToken: cancelToken)).firstOrNull;

  @override
  Future<VideoPageResult> searchVideos(String keyword, {int page = 1, CancelToken? cancelToken}) =>
      getVideoLists(page: page, keyword: keyword, cancelToken: cancelToken);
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

AppPreferencesSnapshot _pollutedJavGuruPrefs() => AppPreferencesSnapshot.fromJson(const {
  'settings': {
    'cosAvUnlocked': true, 'cosAvEnabled': true, 'javGuruEnabled': true,
    'activeSourceId': 'javguru', 'autoCdnRoute': false,
    'preferredCdnNode': '线路 1',
    'preferredCdnNodeBySource': {'cosav': '线路 2', 'javguru': '线路 1'},
  },
});

void main() {
  test('Issue 1: CosAV search uses 0-based backend page=0, limit=30, preserves server hits, and supports waterfall loadMore', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final seenQueries = <Map<String, String>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/video/recommend') {
          req.response..statusCode = 200..write(_encryptCosPayload([
            {'id': 'rec1', 'title': '首页推荐', 'duration': '120', 'viewnumber': '100'},
          ]));
        } else if (req.uri.path == '/video/lists') {
          seenQueries.add(req.uri.queryParameters);
          final apiPage = int.tryParse(req.uri.queryParameters['page'] ?? '0') ?? 0;
          if (apiPage == 0) {
            req.response..statusCode = 200..write(_encryptCosPayload({
              'totalCnt': '32', 'page': 0,
              'list': [
                {'id': '55519', 'title': 'ノエル 251026 ネムイ ★', 'duration': '3842', 'viewnumber': '1531', 'adddate': '2026-10-26'},
                {'id': '55520', 'title': '251020 温泉旅行特辑', 'duration': '1426', 'viewnumber': '820', 'adddate': '2026-10-26'},
                for (var i = 3; i <= 30; i++)
                  {'id': 'p0_$i', 'title': 'ノエル 作品 $i', 'duration': '600', 'viewnumber': '${500 - i}'},
              ],
            }));
          } else {
            req.response..statusCode = 200..write(_encryptCosPayload({
              'totalCnt': '32', 'page': 1,
              'list': [
                {'id': 'p1_31', 'title': 'ノエル 第2页作品 31', 'duration': '600', 'viewnumber': '171'},
                {'id': 'p1_32', 'title': 'ノエル 第2页作品 32', 'duration': '600', 'viewnumber': '162'},
              ],
            }));
          }
        }
        await req.response.close();
      });

      final bundle = NetworkClientBundle();
      addTearDown(() => bundle.close(force: true));
      final client = CosApiClient(dio: bundle.apiDio, baseUrlOverride: 'http://127.0.0.1:${server.port}');
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          cosApiClientProvider.overrideWithValue(client),
          sourceLineCacheStoreProvider.overrideWithValue(
            InMemorySourceLineCacheStore({'cosav': const ['线路 1', '线路 2']}),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(settings: AppSettingsState(cosAvUnlocked: true, cosAvEnabled: true)),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(homeFeedProvider.notifier).refreshLiveFeed();
      seenQueries.clear();

      container.read(homeFeedProvider.notifier).submitSearch('ノエル');
      await _waitForFeedReady(container);

      expect(seenQueries, hasLength(1));
      expect(seenQueries.first['kw'], 'ノエル');
      expect(seenQueries.first['page'], '0');
      expect(seenQueries.first['limit'], '30');
      expect(seenQueries.first.containsKey('order'), isFalse);

      final afterFirstPage = container.read(homeFeedProvider);
      expect(afterFirstPage.remoteItems.length, 30);
      expect(afterFirstPage.remoteItems.first.id, '55519');
      expect(afterFirstPage.remoteItems.any((v) => v.id == '55520'), isTrue);
      expect(afterFirstPage.hasMoreRemote, isTrue);

      await container.read(homeFeedProvider.notifier).loadMore();
      expect(seenQueries.last['page'], '1');
      final afterLoadMore = container.read(homeFeedProvider);
      expect(afterLoadMore.currentPage, 2);
      expect(afterLoadMore.remoteItems.length, 32);
      expect(afterLoadMore.hasMoreRemote, isFalse);

      container.read(homeFeedProvider.notifier).setSearchQuery('');
      container.read(homeFeedProvider.notifier).selectCategory('精选');
      await _waitForFeedReady(container);
      expect(seenQueries.last['tags'], '独家');
      expect(seenQueries.last['page'], '0');
    }, _DirectHttpOverrides());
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
      jsonEncode({'cosav': ['线路 1', '线路 2'], 'javguru': ['线路 1']}),
    );

    final lineStore = FileSourceLineCacheStore(configDir: configDir, legacyCacheDir: cacheDir);
    final loaded = await lineStore.load();
    expect(loaded['cosav'], ['线路 1', '线路 2']);
    expect(loaded.containsKey('javguru'), isFalse);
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
        appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(_pollutedJavGuruPrefs())),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(settingsProvider).preferredNodeForSource('javguru'), isEmpty);
    container.read(settingsProvider.notifier).clearCache();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(sourceLineCacheProvider)['cosav'], ['线路 1', '线路 2']);
    expect(await File(path.join(configDir, 'source_lines.json')).exists(), isTrue);
  });

  testWidgets('Issue 2b: DataSourceSettingsPage isolates JavGuru from CosAV 线路 1 and prevents CF retry storms', (tester) async {
    final jgSource = _FailingThenRecoveringJavGuruSource();
    final container = ProviderContainer(
      overrides: [
        liveNetworkModeProvider.overrideWithValue(true),
        sourceLineCacheStoreProvider.overrideWithValue(
          InMemorySourceLineCacheStore({'cosav': const ['线路 1', '线路 2']}),
        ),
        dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([jgSource])),
        appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(_pollutedJavGuruPrefs())),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrapTestApp(const DataSourceSettingsPage(), container));
    await tester.pumpAndSettle();

    expect(jgSource.recommendCalls, 1);
    expect(jgSource.listCalls, 0);
    expect(container.read(dynamicCdnLineOptionsProvider), isEmpty);
    expect(find.text('暂无缓存线路'), findsOneWidget);
    expect(find.text('线路 1'), findsNothing);

    container.read(settingsProvider.notifier).setActiveSourceId('cosav');
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('cosav');
    await tester.pumpAndSettle();
    expect(container.read(dynamicCdnLineOptionsProvider), ['线路 1', '线路 2']);

    container.read(settingsProvider.notifier).setActiveSourceId('javguru');
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('javguru');
    await tester.pumpAndSettle();
    expect(jgSource.recommendCalls, 1);

    jgSource.blockedByCloudflare = false;
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('javguru', forceRetry: true);
    await tester.pumpAndSettle();
    expect(container.read(dynamicCdnLineOptionsProvider), ['STREAM SB', 'STREAM LU']);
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
      id: '55519', title: 'IPX-456 敏感测试标题岬奈奈美', barcode: 'IPX-456',
      author: '岬奈奈美', viewsCount: 1531, viewsLabel: '1531', publishDate: '2026-10-26',
      timestampDaysAgo: 5, duration: '01:04:02', sizeLabel: '在线流媒体', resolution: '1080P',
      category: '推荐', tags: ['独家'], company: 'IdeaPocket', series: '',
      isVip: false, posterSeed: 1, videoLines: ['https://cdn1.example.com/55519.m3u8'],
    );

    final container = ProviderContainer(
      overrides: [
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(cosAvUnlocked: true, longPressShareUnlocked: true, longPressShareEnabled: false),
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
    expect(copiedText, isNot(contains('IPX-456')));
    expect(copiedText, isNot(contains('岬奈奈美')));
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
