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
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/config/app_version.dart';
import 'package:zako_viewer/core/download/multi_node_downloader.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/core/router/app_router.dart';
import 'package:zako_viewer/core/share/share_cipher_codec.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/core/webview/web_challenge_models.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/library_notifiers.dart';
import 'package:zako_viewer/data/source/javguru/jav_guru_data_source.dart';
import 'package:zako_viewer/data/source/javguru/jav_guru_parser.dart';
import 'package:zako_viewer/data/source/msn/msn_news_client.dart';
import 'package:zako_viewer/data/source/msn/msn_news_models.dart';
import 'package:zako_viewer/data/source/video_data_source.dart';
import 'package:zako_viewer/features/news/presentation/msn_news_detail_page.dart';
import 'package:zako_viewer/features/settings/presentation/about_page.dart';
import 'package:zako_viewer/features/settings/presentation/download_settings_page.dart';
import 'package:zako_viewer/shared/widgets/zako_controls.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';

class _MockHtmlAdapter implements HttpClientAdapter {
  _MockHtmlAdapter(this.handler);
  final ResponseBody Function(RequestOptions options) handler;
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async => handler(options);
  @override
  void close({bool force = false}) {}
}

class _DirectHttpOverrides extends HttpOverrides {}

class _StubMsnClient extends MsnNewsClient {
  _StubMsnClient() : super(dio: Dio());
  @override
  Future<List<MsnNewsArticle>> fetchFeed({required bool liveMode, CancelToken? cancelToken}) async => kSeedMsnNewsArticles;
}

class _BridgeTestJavGuruSource extends JavGuruDataSource {
  _BridgeTestJavGuruSource({required super.dio, required super.clearanceReader, required this.parsedItems});
  final List<VideoItem> parsedItems;
  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1, String order = '', String keyword = '', String channel = '', String tags = '', int limit = 20, CancelToken? cancelToken,
  }) async {
    final c = clearanceReader();
    if (c.cookie != 'cf_clearance=verified_token') {
      throw const CloudflareChallengeException(sourceId: 'javguru', targetUrl: 'https://jav.guru/');
    }
    return VideoPageResult(items: parsedItems, totalCount: parsedItems.length, page: page);
  }
}

Dio _createLocalhostDio() => Dio()
  ..httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => HttpOverrides.runWithHttpOverrides(() => HttpClient(), _DirectHttpOverrides()),
  );

const _kTestPaths = AppStoragePaths(
  rootDir: '/tmp/zako/data', dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache', logsDir: '/tmp/zako/data/logs', configDir: '/tmp/zako/data/config',
);

(int, int)? _parseRange(String? header, int totalLength) {
  if (header == null || !header.startsWith('bytes=')) return null;
  final parts = header.substring(6).split('-');
  if (parts.length != 2) return null;
  final start = int.tryParse(parts[0]) ?? 0;
  final end = parts[1].isEmpty ? totalLength - 1 : (int.tryParse(parts[1]) ?? totalLength - 1);
  return (start.clamp(0, totalLength - 1), end.clamp(0, totalLength - 1));
}

void main() {
  group('1. SFW MSN News Stealth Mode & Base64 Unlock', () {
    testWidgets('boots in SFW news mode, seals video/backup/about entries, blocks routes, and unlocks via Base64 cipher', (tester) async {
        addTearDown(tester.view.reset);
        tester.view..devicePixelRatio = 1.0..physicalSize = const Size(420, 860);
        var msnCreatedCount = 0;
        var msnDisposedCount = 0;
        final container = ProviderContainer(overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_kTestPaths),
          msnNewsClientProvider.overrideWith((ref) { msnCreatedCount++; ref.onDispose(() => msnDisposedCount++); return _StubMsnClient(); }),
        ]);
        addTearDown(container.dispose);
        await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const ZakoViewerApp()));
        await tester.pumpAndSettle();

        expect(msnCreatedCount - msnDisposedCount, 1);
        for (final cat in kMsnCategories) { expect(find.text(cat), findsWidgets); }
        final firstArticle = kSeedMsnNewsArticles.first;
        expect(find.text(firstArticle.title), findsOneWidget);
        expect(find.byType(ZakoVideoCard), findsNothing);

        await tester.tap(find.text(firstArticle.title));
        await tester.pumpAndSettle();
        expect(find.byType(MsnNewsDetailPage), findsOneWidget);
        await tester.tap(find.byTooltip('加入收藏'));
        await tester.pumpAndSettle();
        expect(container.read(settingsProvider).sfwBookmarkedArticleIds, contains(firstArticle.id));
        ZakoToast.dismiss();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('收藏夹'));
        await tester.pumpAndSettle();
        expect(find.text(firstArticle.title), findsOneWidget);

        await tester.tap(find.text('我的'));
        await tester.pumpAndSettle();
        for (final hidden in ['离线下载', '稍后再看', '播放设置', '分享设置', '下载设置', '源站设置', '备份还原']) { expect(find.text(hidden), findsNothing); }
        await tester.scrollUntilVisible(find.text('全部设置'), 200);
        await tester.tap(find.text('全部设置'));
        await tester.pumpAndSettle();
        for (final hidden in ['播放设置', '下载设置', '源站设置', '分享设置', '备份还原']) { expect(find.text(hidden), findsNothing); }
        await tester.tap(find.text('隐私设置'));
        await tester.pumpAndSettle();
        expect(find.text('无痕阅读模式'), findsOneWidget);
        expect(find.text('封面高斯模糊'), findsNothing);
        expect(find.text('返回资讯模式'), findsNothing);
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('关于应用'), 200);
        await tester.tap(find.text('关于应用'));
        await tester.pumpAndSettle();
        expect(find.byType(AboutPage), findsOneWidget);
        expect(find.text('ZakoViewer'), findsOneWidget);
        expect(find.text('轻量跨平台资讯阅读客户端'), findsOneWidget);

        for (var i = 0; i < 5; i++) { await tester.tap(find.text(kAppDisplayVersion)); await tester.pump(const Duration(milliseconds: 50)); }
        await tester.pumpAndSettle();
        expect(container.read(isAppUnlockedProvider), isFalse);
        expect(container.read(settingsProvider).longPressShareUnlocked, isFalse);

        await tester.tap(find.text('许可声明'));
        await tester.pumpAndSettle();
        expect(find.text('Flutter & Dart SDK'), findsOneWidget);
        expect(find.text('libmpv / media_kit'), findsNothing);
        await tester.tap(find.text('我知道了'));
        await tester.pumpAndSettle();

        final router = container.read(appRouterProvider);
        router.go('/downloads');
        await tester.pumpAndSettle();
        expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
        router.go('/backup-restore');
        await tester.pumpAndSettle();
        expect(router.routerDelegate.currentConfiguration.uri.path, '/home');

        final searchField = find.byType(TextField);
        for (final decoy in ['unlock', ShareCipherCodec.encode('v01')]) {
          await tester.enterText(searchField, decoy);
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
          expect(container.read(isAppUnlockedProvider), isFalse);
          expect(find.text('无效分享暗号'), findsNothing);
          expect(find.text('已解锁隐藏数据源'), findsNothing);
        }

        await tester.enterText(searchField, kAppVersionUnlockCipher);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 50));
        expect(container.read(isAppUnlockedProvider), isTrue);
        expect(container.read(hasEverUnlockedProvider), isTrue);
        expect(container.read(coverBlurEnabledProvider), isTrue);
        expect(container.read(searchHistoryProvider), isNot(contains(kAppVersionUnlockCipher)));
        expect(find.byType(ZakoVideoCard), findsWidgets);
        expect(msnDisposedCount, 1);
        expect(msnCreatedCount - msnDisposedCount, 0);
        ZakoToast.dismiss();
        await tester.pumpAndSettle();

        await tester.tap(find.text('我的'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('全部设置'), 200);
        await tester.tap(find.text('全部设置'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('隐私设置'));
        await tester.pumpAndSettle();
        expect(find.text('MSN 资讯模式'), findsOneWidget);
        await tester.tap(find.byType(ZakoSwitch).last);
        await tester.pumpAndSettle();
        expect(container.read(isAppUnlockedProvider), isFalse);
        expect(container.read(hasEverUnlockedProvider), isTrue);
        expect(find.text('MSN 资讯流'), findsOneWidget);
        await tester.tap(find.byType(ZakoSwitch).last);
        await tester.pumpAndSettle();
        expect(container.read(isAppUnlockedProvider), isTrue);
        expect(find.text('MSN 资讯模式'), findsOneWidget);
        router.go('/home');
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
      final payload = Uint8List.fromList(List.generate(512 * 1024, (i) => i % 251));
      final tempDir = await Directory.systemTemp.createTemp('zako_dl_steal_');
      addTearDown(() async { if (await tempDir.exists()) await tempDir.delete(recursive: true); });

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.method == 'HEAD') {
          req.response..statusCode = 200..headers.set('Accept-Ranges', 'bytes')..headers.set('Content-Length', payload.length);
          await req.response.close();
          return;
        }
        final range = _parseRange(req.headers.value('Range'), payload.length) ?? (0, payload.length - 1);
        final slice = payload.sublist(range.$1, range.$2 + 1);
        req.response..statusCode = 206..headers.set('Accept-Ranges', 'bytes')
          ..headers.set('Content-Range', 'bytes ${range.$1}-${range.$2}/${payload.length}')
          ..headers.set('Content-Length', slice.length);

        if (range.$1 == 0) {
          var offset = 0;
          try {
            while (offset < slice.length) {
              final step = (offset == 0 ? 4096 : 2048).clamp(1, slice.length - offset);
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
        onLog: (_, _, msg) { logs.add(msg); if (metaFile.existsSync()) metaWritten = true; },
      );
      addTearDown(downloader.cancelAll);
      await downloader.startDownload(
        videoId: 'steal_test', title: 'WorkSteal', cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
        outputFile: outputFile, threadCount: 4, minSplitBytes: 64 * 1024,
        onProgress: (_, _, _, _) { if (metaFile.existsSync()) metaWritten = true; },
        onComplete: (file) { if (!done.isCompleted) done.complete(file); },
        onError: (e) { if (!done.isCompleted) done.completeError(e); },
      );

      final result = await done.future.timeout(const Duration(seconds: 15));
      expect(metaWritten, isTrue);
      expect(logs.any((m) => m.contains('Reallocated')), isTrue);
      expect(await result.readAsBytes(), equals(payload));
    });

    test('steps down 16 -> 8 -> 4 on 429 concurrency rejections', () async {
      final payload = Uint8List.fromList(List.generate(256 * 1024, (i) => (i * 7) % 253));
      final tempDir = await Directory.systemTemp.createTemp('zako_dl_step_');
      addTearDown(() async { if (await tempDir.exists()) await tempDir.delete(recursive: true); });

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var inFlight = 0;
      server.listen((req) async {
        if (req.method == 'HEAD') {
          req.response..statusCode = 200..headers.set('Accept-Ranges', 'bytes')..headers.set('Content-Length', payload.length);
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
          final range = _parseRange(req.headers.value('Range'), payload.length) ?? (0, payload.length - 1);
          final slice = payload.sublist(range.$1, range.$2 + 1);
          req.response..statusCode = 206..headers.set('Accept-Ranges', 'bytes')
            ..headers.set('Content-Range', 'bytes ${range.$1}-${range.$2}/${payload.length}')
            ..headers.set('Content-Length', slice.length)..add(slice);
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
      final downloader = MultiNodeDownloader(downloadDio: dio, onLog: (_, _, msg) => logs.add(msg));
      addTearDown(downloader.cancelAll);

      await downloader.startDownload(
        videoId: 'stepdown_test', title: 'StepDown', cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
        outputFile: outputFile, threadCount: 16, minSplitBytes: 16 * 1024,
        onOptimalThreadsDetected: (n) => observedOptimalThreads = n,
        onProgress: (_, _, _, _) {},
        onComplete: (file) { if (!done.isCompleted) done.complete(file); },
        onError: (e) { if (!done.isCompleted) done.completeError(e); },
      );

      final result = await done.future.timeout(const Duration(seconds: 15));
      expect(await result.readAsBytes(), equals(payload));
      expect(observedOptimalThreads, isNotNull);
      expect(observedOptimalThreads!, lessThanOrEqualTo(4));
      expect(logs.any((m) => m.contains('stepping down to 8')), isTrue);
      expect(logs.any((m) => m.contains('stepping down to 4')), isTrue);
    });

    testWidgets('DownloadSettingsPage renders 16/32 threads and recorded optimal source hints', (tester) async {
      final optimal = observedOptimalThreads ?? 4;
      final container = ProviderContainer(overrides: [
        windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
        storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
        storagePathsProvider.overrideWithValue(_kTestPaths),
        appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(AppPreferencesSnapshot(
          settings: AppSettingsState(
            cosAvUnlocked: true, downloadThreads: 16,
            optimalDownloadThreadsBySource: {'cosav': optimal, 'javguru': optimal},
          ),
        ))),
      ]);
      addTearDown(container.dispose);

      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppThemeBuilder.buildMaterialTheme(
            colorScheme: AppThemeBuilder.resolveColorScheme(brightness: Brightness.light),
            visualStyle: AppVisualStyle.material3, supportsNativeWindowEffects: false,
          ),
          home: const DownloadSettingsPage(),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('根目录：'), findsNothing);
      expect(find.text('源站并发建议'), findsNothing);
      expect(find.textContaining('CosAV 实测最佳 $optimal 线程'), findsOneWidget);
      expect(find.textContaining('JavGuru 实测最佳 $optimal 线程'), findsOneWidget);
      expect(find.text('16 线程'), findsOneWidget);
      await tester.tap(find.text('并发下载分片'));
      await tester.pumpAndSettle();
      expect(find.text('32 线程'), findsOneWidget);
      expect(find.textContaining('CosAV / JavGuru 实测最佳'), findsOneWidget);
    });
  });

  group('3. JavGuruDataSource Parsing & Cloudflare Manual Verification Bridge', () {
    const sampleListHtml = '''
<html><body>
  <article>
    <div class="imgg"><img data-src="https://img.example.com/jg1.jpg" /></div>
    <h2><a href="https://jav.guru/12345/abc-123-demo/">ABC-123 Sample Title</a></h2>
    <time datetime="2026-11-20">2026-11-20</time>
    <span class="views">12.5K views</span>
    <div class="tags"><a href="/tag/hd/">HD</a><a href="/tag/sub/">Subtitled</a></div>
  </article>
  <a class="next page-numbers" href="/page/2/">Next</a>
</body></html>''';

    const sampleDetailHtml = '''
<html><body>
  <h1 class="entry-title">ABC-123 Sample Detail Title</h1>
  <div class="large-screenimg"><img data-src="https://img.example.com/jg1-large.jpg" /></div>
  <ul class="javstats">
    <li>Code: ABC-123</li>
    <li>Studio: <a href="/studio/s1/">S1 Studio</a></li>
    <li>Series: Demo Series</li>
    <li>Actress: <a href="/actress/alice/">Alice</a></li>
    <li>Category: <a href="/tag/hd/">HD</a>, <a href="/tag/drama/">Drama</a></li>
    <li>Duration: 01:45:00</li>
  </ul>
  <script>
    var stream = "https://cdn.example.com/master.m3u8";
    var iframe_url = "aHR0cHM6Ly9lbWJlZC5leGFtcGxlLmNvbS9wbGF5LzEyMw==";
  </script>
  <div class="related-posts"><article>
    <h2><a href="https://jav.guru/99999/xyz-999-rel/">XYZ-999 Related</a></h2>
    <img src="https://img.example.com/rel.jpg" />
  </article></div>
</body></html>''';

    test('JavGuruParser parses list & detail HTML and JavGuruDataSource enforces Cloudflare clearance', () async {
      final listRes = await JavGuruParser.parseListWithPaginationAsync(sampleListHtml);
      expect(listRes.hasNextPage, isTrue);
      final item = listRes.items.single;
      expect(item.id, startsWith('jg_'));
      expect(item.barcode, 'ABC-123');
      expect(item.tags, ['HD', 'Subtitled']);
      expect(item.sourceId, 'javguru');
      expect(item.viewsCount, 12500);

      final detail = await JavGuruParser.parseDetailAsync(item.id, sampleDetailHtml);
      expect(detail, isNotNull);
      expect(detail!.barcode, 'ABC-123');
      expect(detail.company, 'S1 Studio');
      expect(detail.series, 'Demo Series');
      expect(detail.author, 'Alice');
      expect(detail.tags, containsAll(['HD', 'Drama']));
      expect(detail.videoLines, ['https://cdn.example.com/master.m3u8']);
      final embedDetail = await JavGuruParser.parseDetailAsync(
        'jg_embed_only',
        '<html><body><h1>ABC-124 Embed Only</h1><script>var iframe_url = "aHR0cHM6Ly9lbWJlZC5leGFtcGxlLmNvbS9wbGF5LzEyMw==";</script></body></html>',
      );
      expect(embedDetail!.videoLines, contains('https://embed.example.com/play/123'));
      expect(detail.relatedVideos.single.barcode, 'XYZ-999');
      expect(detail.sourceId, 'javguru');

      String? capturedCookie;
      String? capturedUa;
      var cookie = '';
      var ua = '';
        final dio = Dio()..httpClientAdapter = _MockHtmlAdapter((options) {
          capturedCookie = options.headers['Cookie'] as String?;
          capturedUa = options.headers['User-Agent'] as String?;
          if (capturedCookie == 'cf_clearance=verified_token') {
            return ResponseBody.fromString(sampleListHtml, 200, headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']});
          }
          return ResponseBody.fromString('<html><head><title>Just a moment...</title></head><body><div class="cf-turnstile"></div>challenge-platform</body></html>', 403, headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8'], 'cf-mitigated': ['challenge']});
        });
        addTearDown(() => dio.close(force: true));

        final source = JavGuruDataSource(dio: dio, clearanceReader: () => (cookie: cookie, userAgent: ua));
        await expectLater(source.getVideoLists(), throwsA(isA<CloudflareChallengeException>().having((e) => e.sourceId, 'sourceId', 'javguru')));
        cookie = 'cf_clearance=verified_token';
        ua = 'TestUA/1.0';
        final page = await source.getVideoLists();
        expect(capturedCookie, 'cf_clearance=verified_token');
        expect(capturedUa, 'TestUA/1.0');
        expect(page.items.single.title, 'ABC-123 Sample Title');
    });

    testWidgets('HomePage shows 手动验证 on CloudflareChallengeException and recovers via webChallengeOverrideProvider', (tester) async {
      addTearDown(tester.view.reset);
      tester.view..devicePixelRatio = 1.0..physicalSize = const Size(420, 860);
      final parsed = await tester.runAsync(() => JavGuruParser.parseListWithPaginationAsync(sampleListHtml));
      final dio = Dio(); addTearDown(() => dio.close(force: true));
      final container = ProviderContainer(overrides: [
        windowBridgeProvider.overrideWithValue(NoopWindowBridge()), storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
        storagePathsProvider.overrideWithValue(_kTestPaths), liveNetworkModeProvider.overrideWithValue(true),
        msnNewsClientProvider.overrideWithValue(_StubMsnClient()),
        appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(const AppPreferencesSnapshot(
          settings: AppSettingsState(cosAvUnlocked: true, activeSourceId: 'javguru', javGuruEnabled: true),
        ))),
        javGuruDataSourceProvider.overrideWith((ref) => _BridgeTestJavGuruSource(
          dio: dio, parsedItems: parsed!.items,
          clearanceReader: () => (cookie: ref.read(settingsProvider).sourceCookies['javguru'] ?? '', userAgent: ref.read(settingsProvider).sourceUserAgents['javguru'] ?? ''),
        )),
        webChallengeOverrideProvider.overrideWithValue((_, _, _) async => const WebChallengeResult(cookie: 'cf_clearance=verified_token', userAgent: 'TestUA/1.0')),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const ZakoViewerApp()));
      await tester.pumpAndSettle();
      expect(find.text('手动验证'), findsOneWidget);
      await tester.tap(find.text('手动验证'));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).sourceCookies['javguru'], 'cf_clearance=verified_token');
      expect(container.read(settingsProvider).sourceUserAgents['javguru'], 'TestUA/1.0');
      expect(find.text('ABC-123 Sample Title'), findsOneWidget);
      expect(find.byType(ZakoVideoCard), findsOneWidget);
    });
  });
}
