import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/downloads/downloads_api.dart';

class _StubResolver implements StreamLineResolver {
  _StubResolver(this._onResolve);

  final Future<ResolvedStreamResult?> Function() _onResolve;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) => _onResolve();
}

class _StubSource extends VideoDataSource {
  _StubSource(this._resolver);

  final StreamLineResolver _resolver;

  @override
  String get id => 'video.alpha';

  @override
  String get displayName => 'StubAlpha';

  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('hf_');

  @override
  StreamLineResolver? get streamResolver => _resolver;

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async =>
      const [];

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async => null;

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
}

class _RecordingDownloader extends MultiNodeDownloader {
  _RecordingDownloader() : super(downloadDio: Dio(), allowLoopbackForTest: true);

  Map<String, String> lastHeaders = const {};

  @override
  Future<void> startDownload({
    required String videoId,
    required String title,
    required List<String> cdnUrls,
    required File outputFile,
    int threadCount = 16,
    String sourceId = '',
    Map<String, String> headers = const {},
    int minSplitBytes = 2 * 1024 * 1024,
    String targetQuality = '',
    int? durationSeconds,
    int initialEstimatedBytes = 0,
    void Function(int optimalThreads)? onOptimalThreadsDetected,
    required void Function(
      int downloadedBytes,
      int totalBytes,
      int speedBps,
      int activeNodes,
    ) onProgress,
    required void Function(File file) onComplete,
    required void Function(Object error) onError,
  }) async {
    lastHeaders = Map<String, String>.from(headers);
    await outputFile.parent.create(recursive: true);
    await outputFile.writeAsBytes(const [1, 2, 3, 4], flush: true);
    onProgress(4, 4, 4096, 1);
    onComplete(outputFile);
  }
}

void main() {
  testWidgets(
    'DownloadsPage pops showWebChallengeDialog on challenge, applies clearance, and completes retry download',
    timeout: const Timeout(Duration(seconds: 20)),
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 860);

      final dir = Directory.systemTemp.createTempSync('zako_hf_widget_cf_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      var cleared = false;
      var dialogOpened = 0;
      final resolver = _StubResolver(() async {
        if (!cleared) {
          throw const CloudflareChallengeException(
            sourceId: 'video.alpha',
            targetUrl: 'https://example.com/challenge',
            allowedDomains: ['example.com'],
          );
        }
        return const ResolvedStreamResult(url: 'https://example.com/ok.mp4');
      });
      final recorder = _RecordingDownloader();

      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(
            AppStoragePaths(
              rootDir: dir.path,
              dbDir: path.join(dir.path, 'db'),
              cacheDir: path.join(dir.path, 'cache'),
              logsDir: path.join(dir.path, 'logs'),
              configDir: path.join(dir.path, 'config'),
              defaultDownloadsDir: path.join(dir.path, 'downloads'),
              pluginsDir: '',
            ),
          ),
          downloadsRepositoryProvider.overrideWithValue(InMemoryDownloadsRepository()),
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([_StubSource(resolver)]),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
          ),
          jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => null),
          multiNodeDownloaderProvider.overrideWithValue(recorder),
          webChallengeOverrideProvider.overrideWithValue((_, _, _) async {
            dialogOpened++;
            cleared = true;
            return const WebChallengeResult(
              cookie: 'cf_clearance=pass_999',
              userAgent: 'ZakoChallengeUA/2.0',
            );
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.runAsync(() async {
        await container.read(jsPluginManagerProvider.notifier).ensureInitialized();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppThemeBuilder.buildMaterialTheme(
              colorScheme: AppThemeBuilder.resolveColorScheme(brightness: Brightness.dark),
              visualStyle: AppVisualStyle.material3,
              supportsNativeWindowEffects: false,
            ),
            home: const DownloadsPage(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.runAsync(() async {
        container.read(downloadsStoreProvider.notifier).addDownload(
          const VideoItem(
            id: 'hf_99',
            title: 'Challenge Retry Video',
            barcode: 'hf_99',
            author: 'Tester',
            viewsCount: 1,
            viewsLabel: '1',
            publishDate: '2026-12-15',
            timestampDaysAgo: 0,
            duration: '01:00',
            sizeLabel: '10 MB',
            resolution: '1080P',
            category: '推荐',
            tags: [],
            company: 'Studio',
            series: '',
            isVip: false,
            posterSeed: 1,
            namedLines: [
              VideoStreamLine(
                name: 'LINE 1',
                url: 'https://example.com/embed/99',
                isEmbed: true,
              ),
            ],
            sourceId: 'video.alpha',
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (container.read(downloadsStoreProvider).pendingChallenge == null &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }

      expect(dialogOpened, 1);
      expect(container.read(settingsProvider).sourceCookies['video.alpha'], 'cf_clearance=pass_999');

      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (DateTime.now().isBefore(deadline)) {
          final task = container.read(downloadsStoreProvider).tasks.firstOrNull;
          if (task != null && task.isCompleted) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump(const Duration(seconds: 4));

      final finished = container.read(downloadsStoreProvider).tasks.first;
      expect(finished.isCompleted, isTrue);
      expect(recorder.lastHeaders['Cookie'], 'cf_clearance=pass_999');
      expect(recorder.lastHeaders['User-Agent'], 'ZakoChallengeUA/2.0');
    },
  );
}
