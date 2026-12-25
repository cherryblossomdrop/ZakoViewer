import 'dart:async';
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
import 'package:zako_viewer/shared/widgets/web_challenge_dialog.dart';

Widget _challengeHarness(
  ProviderContainer container,
  void Function(Future<WebChallengeResult?> result) onOpen,
) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: AppThemeBuilder.resolveColorScheme(
          brightness: Brightness.dark,
        ),
        visualStyle: AppVisualStyle.material3,
        supportsNativeWindowEffects: false,
      ),
      home: Consumer(
        builder: (context, ref, _) => Scaffold(
          body: ElevatedButton(
            onPressed: () => onOpen(
              showWebChallengeDialog(
                context: context,
                ref: ref,
                sourceId: 'video.alpha',
                initialUrl: 'https://example.com/challenge',
                allowedDomains: const ['example.com'],
              ),
            ),
            child: const Text('OpenChallenge'),
          ),
        ),
      ),
    ),
  );
}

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
  Future<VideoPageResult> getFeed({
    int page = 1,
    int limit = 20,
    String category = '',
    String sort = '',
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    String keyword = '',
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);

  @override
  Future<VideoItem?> getDetail(
    String id, {
    CancelToken? cancelToken,
  }) async => null;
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
            subtitle: 'Tester',
            publishDate: '2026-12-15',
            duration: '01:00',
            posterSeed: 1,
            lines: [
              VideoStreamLine(
                name: 'LINE 1',
                url: 'https://example.com/embed/99',
                isDirect: false,
              ),
            ],
            sourceId: 'video.alpha',),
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

  test('over-long captured cookie keeps cf_clearance/__cf_bm and drops filler', () {
    final guard = WebChallengeNavGuard(
      initialUrl: 'https://example.com/challenge',
      allowedDomains: const ['example.com'],
    );
    final filler = List.generate(
      40,
      (i) => 'filler$i=${'x' * 80}',
    ).join('; ');
    final raw = '$filler; cf_clearance=clear_123; __cf_bm=bm_456';
    expect(raw.length, greaterThan(2048));
    final cleaned = guard.filterAndSanitizeCookieString(raw);
    expect(cleaned.length, lessThanOrEqualTo(2048));
    expect(cleaned, contains('cf_clearance=clear_123'));
    expect(cleaned, contains('__cf_bm=bm_456'));
    expect(challengeCookieHasClearance(cleaned), isTrue);
    expect(
      guard.filterAndSanitizeCookieString('a=1; cf_clearance=clear_123'),
      'a=1; cf_clearance=clear_123',
    );
  });

  test('clearance predicates require a real cookie credential', () {
    expect(challengeCookieHasClearance(''), isFalse);
    expect(challengeCookieHasClearance('__cf_bm=bm_456'), isFalse);
    expect(challengeCookieHasCredential('__cf_bm=bm_456'), isTrue);
    expect(challengeCookieHasCredential('cf_clearance='), isFalse);
    expect(challengeCookieHasCredential(''), isFalse);
    const uaOnly = WebChallengeResult(cookie: '', userAgent: 'UA/1.0');
    expect(uaOnly.hasCfClearance, isFalse);
    expect(uaOnly.hasCookieCredential, isFalse);
    const cleared = WebChallengeResult(
      cookie: 'cf_clearance=clear_123',
      userAgent: 'UA/1.0',
    );
    expect(cleared.hasCfClearance, isTrue);
    expect(cleared.hasCookieCredential, isTrue);
  });

  testWidgets(
    'empty capture keeps challenge dialog open with a retry prompt, then manual clearance completes',
    timeout: const Timeout(Duration(seconds: 20)),
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 860);
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(false),
          webChallengeOverrideProvider.overrideWithValue(null),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
          ),
        ],
      );
      addTearDown(container.dispose);

      Future<WebChallengeResult?>? pending;
      var completed = false;
      await tester.pumpWidget(
        _challengeHarness(container, (result) {
          pending = result;
          unawaited(result.then((_) => completed = true));
        }),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenChallenge'));
      await tester.pumpAndSettle();
      expect(find.text('完成验证'), findsOneWidget);

      await tester.tap(find.text('完成验证'));
      await tester.pumpAndSettle();
      expect(
        find.text('尚未检测到验证凭证，请等待页面加载完成后再点完成'),
        findsOneWidget,
      );
      expect(find.text('完成验证'), findsOneWidget);
      expect(completed, isFalse);
      expect(
        container.read(settingsProvider).sourceCookies['video.alpha'],
        isNull,
      );

      await tester.enterText(
        find.byType(EditableText),
        'cf_clearance=pass_123; __cf_bm=bm_456',
      );
      await tester.tap(find.text('完成验证'));
      await tester.pumpAndSettle();
      expect(find.text('完成验证'), findsNothing);
      final result = await pending;
      expect(result, isNotNull);
      expect(result!.hasCfClearance, isTrue);
      expect(result.cookie, contains('cf_clearance=pass_123'));
      expect(
        container.read(settingsProvider).sourceCookies['video.alpha'],
        contains('cf_clearance=pass_123'),
      );
    },
  );

  testWidgets(
    'empty override result is not solved and preserves saved clearance',
    timeout: const Timeout(Duration(seconds: 20)),
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 860);
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(false),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
          ),
          webChallengeOverrideProvider.overrideWithValue(
            (_, _, _) async => const WebChallengeResult(
              cookie: '',
              userAgent: 'UA/1.0',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(settingsProvider.notifier).saveSourceClearance(
        sourceId: 'video.alpha',
        cookie: 'cf_clearance=old_1',
        userAgent: 'OldUA/1.0',
      );

      Future<WebChallengeResult?>? pending;
      await tester.pumpWidget(
        _challengeHarness(container, (result) => pending = result),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenChallenge'));
      await tester.pumpAndSettle();
      expect(await pending, isNull);
      expect(
        container.read(settingsProvider).sourceCookies['video.alpha'],
        'cf_clearance=old_1',
      );
    },
  );
}
