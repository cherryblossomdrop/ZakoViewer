import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/router/router_api.dart';
import 'package:zako_viewer/core/share/share_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/news/news_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';

import 'support/seed_fixtures.dart';

class _DirectHttpOverrides extends HttpOverrides {}

class _StubArticleSource implements ArticleDataSource {
  @override
  String get id => kBundledMsnPluginId;

  @override
  String get displayName => 'MSN 资讯';

  @override
  Future<List<ArticleCategory>> getCategories({
    RequestCancelToken? cancelToken,
  }) async => [
    for (final c in kMsnCategories) ArticleCategory(id: c, label: c),
  ];

  @override
  Future<List<ArticleItem>> getArticles({
    String category = '',
    int page = 1,
    bool liveMode = true,
    RequestCancelToken? cancelToken,
  }) async => [
    for (final a in kSeedMsnNewsArticles) ArticleItem.fromMsnNewsArticle(a),
  ];

  @override
  Future<ArticleItem?> getArticleDetail(
    ArticleItem article, {
    bool liveMode = true,
    RequestCancelToken? cancelToken,
  }) async => article;
}

class _StubVideoSource extends VideoDataSource {
  _StubVideoSource({
    this.sourceId = 'mock_video',
    this.sourceName = 'Mock Video',
    this.challengeUrl,
    this.clearanceReader,
    this.items = const [],
  });

  final String sourceId;
  final String sourceName;
  final String? challengeUrl;
  final ({String cookie, String userAgent}) Function()? clearanceReader;
  final List<VideoItem> items;

  @override
  String get id => sourceId;

  @override
  String get displayName => sourceName;

  @override
  String? get webChallengeEntryUrl => challengeUrl;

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
    if (clearanceReader != null) {
      final c = clearanceReader!();
      if (c.cookie != 'cf_clearance=verified_token') {
        throw CloudflareChallengeException(
          sourceId: sourceId,
          targetUrl: challengeUrl ?? 'https://video.example.com/',
        );
      }
    }
    return VideoPageResult(items: items, totalCount: items.length, page: page);
  }

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async =>
      items.where((e) => e.id == id).firstOrNull;
}

Dio _createLocalhostDio() => Dio()
  ..httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => HttpOverrides.runWithHttpOverrides(
      () => HttpClient(),
      _DirectHttpOverrides(),
    ),
  );

const _kTestPaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

(int, int)? _parseRange(String? header, int totalLength) {
  if (header == null || !header.startsWith('bytes=')) return null;
  final parts = header.substring(6).split('-');
  if (parts.length != 2) return null;
  final start = int.tryParse(parts[0]) ?? 0;
  final end = parts[1].isEmpty
      ? totalLength - 1
      : (int.tryParse(parts[1]) ?? totalLength - 1);
  return (start.clamp(0, totalLength - 1), end.clamp(0, totalLength - 1));
}

void main() {
  group('1. Default Article News Mode & 5-Tap Plugin Unlock', () {
    testWidgets(
      'boots in article news mode, switches to video plugin cleanly, and unlocks external plugins via 5-tap version',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = const Size(420, 860);
        var msnCreatedCount = 0;
        var msnDisposedCount = 0;
        final container = ProviderContainer(
          overrides: [
            ...seedRepositoryOverrides(),
            windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
            storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
            storagePathsProvider.overrideWithValue(_kTestPaths),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([_StubVideoSource()]),
            ),
            activeContentSourceProvider.overrideWith((ref) {
              final activeId = ref.watch(
                settingsProvider.select((s) => s.activeSourceId),
              );
              if (activeId == 'mock_video') {
                return const ActiveContentSource(
                  kind: ActiveContentSourceKind.video,
                  sourceId: 'mock_video',
                  displayName: 'Mock Video',
                  isJsPlugin: true,
                );
              }
              return const ActiveContentSource(
                kind: ActiveContentSourceKind.article,
                sourceId: kBundledMsnPluginId,
                displayName: 'MSN 资讯',
                isJsPlugin: true,
              );
            }),
            activeArticleDataSourceProvider.overrideWith((ref) {
              msnCreatedCount++;
              ref.onDispose(() => msnDisposedCount++);
              return _StubArticleSource();
            }),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const ZakoViewerApp(),
          ),
        );
        await tester.pumpAndSettle();

        expect(msnCreatedCount - msnDisposedCount, 1);
        for (final cat in kMsnCategories) {
          expect(find.text(cat), findsWidgets);
        }
        final firstArticle = kSeedMsnNewsArticles.first;
        expect(find.text(firstArticle.title), findsOneWidget);
        expect(find.byType(ZakoVideoCard), findsNothing);

        await tester.tap(find.text(firstArticle.title));
        await tester.pumpAndSettle();
        expect(find.byType(MsnNewsDetailPage), findsOneWidget);
        await tester.tap(find.byTooltip('加入收藏'));
        await tester.pumpAndSettle();
        expect(
          container.read(settingsProvider).sfwBookmarkedArticleIds,
          contains(firstArticle.id),
        );
        ZakoToast.dismiss();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('收藏夹'));
        await tester.pumpAndSettle();
        expect(find.text(firstArticle.title), findsOneWidget);

        await tester.tap(find.text('我的'));
        await tester.pumpAndSettle();
        expect(find.text('ZakoViewer'), findsOneWidget);
        expect(find.text('轻量化媒体播放器 · 本地与在线内容库'), findsOneWidget);
        expect(find.text('片库概览'), findsOneWidget);
        for (final metric in ['阅读历史', '资讯书签', '离线下载']) {
          expect(find.text(metric), findsOneWidget);
        }
        for (final tool in ['外观风格', '备份与还原', '清理缓存', '运行日志', '关于 ZakoViewer']) {
          expect(find.text(tool), findsOneWidget);
        }
        expect(find.text('插件管理'), findsNothing);
        expect(find.textContaining('当前数据源'), findsNothing);
        for (final removed in ['播放设置', '隐私设置', '分享设置', '下载设置', '全部设置']) {
          expect(find.text(removed), findsNothing);
        }

        await tester.tap(find.byTooltip('设置'));
        await tester.pumpAndSettle();
        for (final openEntry in ['播放设置', '下载设置', '分享设置', '备份还原']) {
          expect(find.text(openEntry), findsOneWidget);
        }
        expect(find.text('插件管理'), findsNothing);
        await tester.tap(find.text('隐私设置'));
        await tester.pumpAndSettle();
        expect(find.text('封面高斯模糊'), findsOneWidget);
        expect(find.text('无痕浏览模式'), findsOneWidget);
        expect(find.text('MSN 资讯模式'), findsNothing);
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('关于 ZakoViewer'), 200);
        await tester.tap(find.text('关于 ZakoViewer'));
        await tester.pumpAndSettle();
        expect(find.byType(AboutPage), findsOneWidget);
        expect(find.text('ZakoViewer'), findsOneWidget);
        expect(find.text('轻量跨平台插件化媒体客户端'), findsOneWidget);

        expect(container.read(externalPluginsUnlockedProvider), isFalse);
        for (var i = 0; i < 5; i++) {
          await tester.tap(find.text(kAppDisplayVersion));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
        expect(container.read(externalPluginsUnlockedProvider), isTrue);
        ZakoToast.dismiss();

        await tester.tap(find.text('许可声明'));
        await tester.pumpAndSettle();
        expect(find.text('Flutter & Dart SDK'), findsOneWidget);
        expect(find.text('libmpv / media_kit'), findsOneWidget);
        await tester.tap(find.text('我知道了'));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('当前数据源 · MSN 资讯'), -200);
        expect(find.text('当前数据源 · MSN 资讯'), findsOneWidget);
        expect(find.text('插件管理'), findsOneWidget);

        final router = container.read(appRouterProvider);
        router.go('/downloads');
        await tester.pumpAndSettle();
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          '/downloads',
        );
        router.go('/backup-restore');
        await tester.pumpAndSettle();
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          '/backup-restore',
        );
        router.go('/home');
        await tester.pumpAndSettle();

        final searchField = find.byType(TextField);
        for (final decoy in ['unlock', ShareCipherCodec.encode('v01')]) {
          await tester.enterText(searchField, decoy);
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
          expect(
            container.read(activeContentSourceKindProvider),
            ActiveContentSourceKind.article,
          );
          expect(find.text('无效分享暗号'), findsNothing);
        }

        await tester.enterText(searchField, '');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        container
            .read(settingsProvider.notifier)
            .setActiveSourceId('mock_video');
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          container.read(activeContentSourceKindProvider),
          ActiveContentSourceKind.video,
        );
        expect(find.byType(ZakoVideoCard), findsWidgets);
        expect(msnDisposedCount, greaterThanOrEqualTo(1));
        expect(msnCreatedCount - msnDisposedCount, 0);

        container
            .read(settingsProvider.notifier)
            .setActiveSourceId(kBundledMsnPluginId);
        await tester.pumpAndSettle();
        expect(
          container.read(activeContentSourceKindProvider),
          ActiveContentSourceKind.article,
        );
        expect(find.text(firstArticle.title), findsOneWidget);

        container
            .read(settingsProvider.notifier)
            .setActiveSourceId('mock_video');
        await tester.pumpAndSettle();
        expect(find.byType(ZakoVideoCard), findsWidgets);
        expect(msnCreatedCount - msnDisposedCount, 0);
        expect(msnDisposedCount, greaterThanOrEqualTo(1));
      },
    );
  });

  group('2. MultiNodeDownloader Work-Stealing & Adaptive Step-Down', () {
    int? observedOptimalThreads;

    test('steals remaining bytes from slow initial Range and writes .meta checkpoint', () async {
      final payload = Uint8List.fromList(
        List.generate(512 * 1024, (i) => i % 251),
      );
      final tempDir = await Directory.systemTemp.createTemp('zako_dl_steal_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.method == 'HEAD') {
          req.response
            ..statusCode = 200
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.set('Content-Length', payload.length);
          await req.response.close();
          return;
        }
        final range =
            _parseRange(req.headers.value('Range'), payload.length) ??
            (0, payload.length - 1);
        final slice = payload.sublist(range.$1, range.$2 + 1);
        req.response
          ..statusCode = 206
          ..headers.set('Accept-Ranges', 'bytes')
          ..headers.set(
            'Content-Range',
            'bytes ${range.$1}-${range.$2}/${payload.length}',
          )
          ..headers.set('Content-Length', slice.length);

        if (range.$1 == 0) {
          var offset = 0;
          try {
            while (offset < slice.length) {
              final step = (offset == 0 ? 4096 : 2048).clamp(
                1,
                slice.length - offset,
              );
              req.response.add(slice.sublist(offset, offset + step));
              await req.response.flush();
              offset += step;
              await Future<void>.delayed(const Duration(milliseconds: 90));
            }
            await req.response.close();
          } catch (_) {}
          return;
        }
        req.response.add(slice);
        await req.response.close();
      });

      final dio = _createLocalhostDio();
      addTearDown(() => dio.close(force: true));
      final outputFile = File(path.join(tempDir.path, 'steal.bin'));
      final metaFile = File('${outputFile.path}.meta');
      final logs = <String>[];
      var metaWritten = false;
      final done = Completer<File>();
      final downloader = MultiNodeDownloader(
        downloadDio: dio,
        allowLoopbackForTest: true,
        onLog: (_, _, msg) {
          logs.add(msg);
          if (metaFile.existsSync()) metaWritten = true;
        },
      );
      addTearDown(downloader.cancelAll);
      await downloader.startDownload(
        videoId: 'steal_test',
        title: 'WorkSteal',
        cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
        outputFile: outputFile,
        threadCount: 4,
        minSplitBytes: 64 * 1024,
        onProgress: (_, _, _, _) {
          if (metaFile.existsSync()) metaWritten = true;
        },
        onComplete: (file) {
          if (!done.isCompleted) done.complete(file);
        },
        onError: (e) {
          if (!done.isCompleted) done.completeError(e);
        },
      );

      final result = await done.future.timeout(const Duration(seconds: 15));
      expect(metaWritten, isTrue);
      expect(logs.any((m) => m.contains('Reallocated')), isTrue);
      expect(await result.readAsBytes(), equals(payload));
    });

    test('steps down 16 -> 8 -> 4 on 429 concurrency rejections', () async {
      final payload = Uint8List.fromList(
        List.generate(256 * 1024, (i) => (i * 7) % 253),
      );
      final tempDir = await Directory.systemTemp.createTemp('zako_dl_step_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var inFlight = 0;
      server.listen((req) async {
        if (req.method == 'HEAD') {
          req.response
            ..statusCode = 200
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.set('Content-Length', payload.length);
          await req.response.close();
          return;
        }
        inFlight++;
        try {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          if (inFlight > 4) {
            req.response.statusCode = 429;
            await req.response.close();
            return;
          }
          final range =
              _parseRange(req.headers.value('Range'), payload.length) ??
              (0, payload.length - 1);
          final slice = payload.sublist(range.$1, range.$2 + 1);
          req.response
            ..statusCode = 206
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.set(
              'Content-Range',
              'bytes ${range.$1}-${range.$2}/${payload.length}',
            )
            ..headers.set('Content-Length', slice.length)
            ..add(slice);
          await req.response.close();
        } finally {
          inFlight--;
        }
      });

      final dio = _createLocalhostDio();
      addTearDown(() => dio.close(force: true));
      final outputFile = File(path.join(tempDir.path, 'stepdown.bin'));
      final logs = <String>[];
      final done = Completer<File>();
      final downloader = MultiNodeDownloader(
        downloadDio: dio,
        allowLoopbackForTest: true,
        onLog: (_, _, msg) => logs.add(msg),
      );
      addTearDown(downloader.cancelAll);

      await downloader.startDownload(
        videoId: 'stepdown_test',
        title: 'StepDown',
        cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
        outputFile: outputFile,
        threadCount: 16,
        minSplitBytes: 16 * 1024,
        onOptimalThreadsDetected: (n) => observedOptimalThreads = n,
        onProgress: (_, _, _, _) {},
        onComplete: (file) {
          if (!done.isCompleted) done.complete(file);
        },
        onError: (e) {
          if (!done.isCompleted) done.completeError(e);
        },
      );

      final result = await done.future.timeout(const Duration(seconds: 15));
      expect(await result.readAsBytes(), equals(payload));
      expect(observedOptimalThreads, isNotNull);
      expect(observedOptimalThreads, lessThanOrEqualTo(4));
      expect(logs.any((m) => m.contains('stepping down to 8')), isTrue);
      expect(logs.any((m) => m.contains('stepping down to 4')), isTrue);
    });

    testWidgets(
      'DownloadSettingsPage renders 16/32 threads and recorded optimal source hints',
      (tester) async {
        final optimal = observedOptimalThreads ?? 4;
        final container = ProviderContainer(
          overrides: [
            windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
            storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
            storagePathsProvider.overrideWithValue(_kTestPaths),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([
                _StubVideoSource(
                  sourceId: 'mock_alpha',
                  sourceName: '源站 Alpha',
                ),
                _StubVideoSource(sourceId: 'mock_beta', sourceName: '源站 Beta'),
              ]),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                AppPreferencesSnapshot(
                  settings: AppSettingsState(
                    activeSourceId: 'mock_alpha',
                    downloadThreads: 16,
                    optimalDownloadThreadsBySource: {
                      'mock_alpha': optimal,
                      'mock_beta': optimal,
                    },
                  ),
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppThemeBuilder.buildMaterialTheme(
                colorScheme: AppThemeBuilder.resolveColorScheme(
                  brightness: Brightness.light,
                ),
                visualStyle: AppVisualStyle.material3,
                supportsNativeWindowEffects: false,
              ),
              home: const DownloadSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('根目录：'), findsNothing);
        expect(find.text('源站并发建议'), findsNothing);
        expect(
          find.textContaining('源站 Alpha 实测最佳 $optimal 线程'),
          findsOneWidget,
        );
        expect(find.textContaining('源站 Beta 实测最佳 $optimal 线程'), findsOneWidget);
        expect(find.text('16 线程'), findsOneWidget);
        await tester.ensureVisible(find.text('并发下载分片'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('并发下载分片'));
        await tester.pumpAndSettle();
        expect(find.text('32 线程'), findsOneWidget);
        expect(find.textContaining('源站 Alpha / 源站 Beta 实测最佳'), findsOneWidget);
      },
    );
  });

  group('3. VideoDataSource Cloudflare Manual Verification Bridge', () {
    const sampleVideo = VideoItem(
      id: 'mv_123',
      title: 'DEMO-001 Sample Title',
      subtitle: 'Alice',
      publishDate: '2026-11-20',
      duration: '01:45:00',
      posterSeed: 1,
      coverUrl: 'https://img.example.com/mv1.jpg',
      sourceId: 'mock_video',
    );

    testWidgets(
      'HomePage shows 手动验证 on CloudflareChallengeException and recovers via webChallengeOverrideProvider',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = const Size(420, 860);
        late ProviderContainer container;
        final stubSource = _StubVideoSource(
          sourceId: 'mock_video',
          sourceName: 'Mock Video',
          challengeUrl: 'https://video.example.com/',
          items: const [sampleVideo],
          clearanceReader: () => (
            cookie:
                container.read(settingsProvider).sourceCookies['mock_video'] ??
                '',
            userAgent:
                container
                    .read(settingsProvider)
                    .sourceUserAgents['mock_video'] ??
                '',
          ),
        );
        container = ProviderContainer(
          overrides: [
            windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
            storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
            storagePathsProvider.overrideWithValue(_kTestPaths),
            liveNetworkModeProvider.overrideWithValue(true),
            activeArticleDataSourceProvider.overrideWithValue(
              _StubArticleSource(),
            ),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                const AppPreferencesSnapshot(
                  settings: AppSettingsState(activeSourceId: 'mock_video'),
                ),
              ),
            ),
            dataSourceRegistryProvider.overrideWithValue(
              DataSourceRegistry([stubSource]),
            ),
            activeContentSourceProvider.overrideWithValue(
              const ActiveContentSource(
                kind: ActiveContentSourceKind.video,
                sourceId: 'mock_video',
                displayName: 'Mock Video',
                isJsPlugin: true,
              ),
            ),
            webChallengeOverrideProvider.overrideWithValue(
              (_, _, _) async => const WebChallengeResult(
                cookie: 'cf_clearance=verified_token',
                userAgent: 'TestUA/1.0',
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const ZakoViewerApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('手动验证'), findsOneWidget);
        await tester.tap(find.text('手动验证'));
        await tester.pumpAndSettle();
        expect(
          container.read(settingsProvider).sourceCookies['mock_video'],
          'cf_clearance=verified_token',
        );
        expect(
          container.read(settingsProvider).sourceUserAgents['mock_video'],
          'TestUA/1.0',
        );
        expect(find.text('DEMO-001 Sample Title'), findsOneWidget);
        expect(find.byType(ZakoVideoCard), findsOneWidget);
      },
    );
  });
}
