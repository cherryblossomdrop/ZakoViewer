import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/router/router_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/shared/widgets/player_gesture_surface.dart';

class _TestKernel implements PlayerKernel {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _play = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _done = StreamController<bool>.broadcast();
  double lastRate = 1.0;

  void emitDuration(Duration d) => _dur.add(d);

  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _dur.stream;
  @override
  Stream<Duration> get bufferStream => _buf.stream;
  @override
  Stream<bool> get playingStream => _play.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<int?> get bufferingSpeedStream => const Stream.empty();
  @override
  Stream<bool> get completedStream => _done.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => const Stream.empty();
  @override
  VideoController? get videoController => null;

  @override
  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true, Duration? initialPosition}) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setRate(double rate) async => lastRate = rate;
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async {
    await Future.wait([_pos.close(), _dur.close(), _buf.close(), _play.close(), _buffering.close(), _done.close()]);
  }
}

class _WaveMockStreamResolver implements StreamLineResolver {
  final Map<String, double> _durations = {};

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => _durations[rawLineUrl];

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) async {
    if (line.url.contains('slow.example')) {
      final comp = Completer<ResolvedStreamResult?>();
      final timer = Timer(const Duration(seconds: 4), () {
        if (!comp.isCompleted) comp.complete(null);
      });
      cancelToken?.whenCancel.then((_) {
        timer.cancel();
        if (!comp.isCompleted) comp.complete(null);
      });
      return comp.future;
    }
    if (line.url.contains('dead.example')) {
      return null;
    }
    if (line.url.contains('wave1.example')) {
      _durations[line.url] = 7227.60;
      return const ResolvedStreamResult(
        url: 'https://cdn.wave1.example/video.m3u8',
      );
    }
    if (line.url.contains('wave2.example')) {
      return const ResolvedStreamResult(
        url: 'https://cdn.wave2.example/live.m3u8',
      );
    }
    return null;
  }
}

const _kStoragePaths = AppStoragePaths(
  rootDir: '/tmp/zako/data', dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache', logsDir: '/tmp/zako/data/logs', configDir: '/tmp/zako/data/config',
);

const _kTrendingChild = VideoItem(
  id: 'mv_trend_1', title: 'Trending Sample Video', barcode: 'TRND-001',
  author: 'Author Demo', viewsCount: 340900, viewsLabel: '340.9K',
  publishDate: '2026-12-01', timestampDaysAgo: 0, duration: '45:00',
  sizeLabel: '', resolution: 'HD', category: '推荐', tags: ['HD'],
  company: '', series: '', isVip: false, posterSeed: 7,
  coverUrl: 'https://img.example.com/t1@3x.jpg', sourceId: 'mock_video',
);

const _kEmptyDurationVideo = VideoItem(
  id: 'mv_empty_dur', title: 'Empty Duration Sample Video', barcode: 'EMP-209',
  author: 'Cast A', viewsCount: 52325, viewsLabel: '52,325',
  publishDate: '2026-12-01', timestampDaysAgo: 0, duration: '',
  sizeLabel: '', resolution: '1080P', category: '推荐', tags: ['1080P'],
  company: '', series: '', isVip: false, posterSeed: 9,
  namedLines: [VideoStreamLine(name: 'LINE ALPHA', url: 'https://cdn.example.com/v209.m3u8')],
  trendingVideos: [_kTrendingChild], sourceId: 'mock_video',
);

ProviderContainer _makeContainer({
  List<VideoItem> seed = const [],
  PlayerKernelFactory? kernelFactory,
  bool liveMode = false,
}) {
  return ProviderContainer(
    overrides: [
      liveNetworkModeProvider.overrideWithValue(liveMode),
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kStoragePaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(NoopCapabilitiesBridge()),
      platformMediaControlBridgeProvider.overrideWithValue(NoopMediaControlBridge(brightnessSupported: true)),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(const AppPreferencesSnapshot(
          visualStyle: AppVisualStyle.material3,
          settings: AppSettingsState(activeSourceId: 'mock_video', autoCdnRoute: false),
        )),
      ),
      activeContentSourceProvider.overrideWithValue(
        const ActiveContentSource(
          kind: ActiveContentSourceKind.video,
          sourceId: 'mock_video',
          displayName: 'Mock Video',
          isJsPlugin: true,
        ),
      ),
      catalogRepositoryProvider.overrideWithValue(InMemoryCatalogRepository(seed: seed)),
      historyRepositoryProvider.overrideWithValue(InMemoryHistoryRepository()),
      if (kernelFactory != null) playerKernelFactoryProvider.overrideWithValue(kernelFactory),
    ],
  );
}

Widget _wrapRouterApp(ProviderContainer container) {
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFEC407A), brightness: Brightness.dark),
    visualStyle: AppVisualStyle.material3, supportsNativeWindowEffects: false,
  );
  return UncontrolledProviderScope(
    container: container,
    child: Consumer(
      builder: (context, ref, _) => MaterialApp.router(
        theme: theme,
        routerConfig: ref.watch(appRouterProvider),
      ),
    ),
  );
}

void main() {
  group('ZakoViewer stream resolver waves, trending, self-healing duration & inline parity', () {
    test('1. Live-mode empty relatedVideos never falls back to seed catalog', () async {
      final c = _makeContainer(liveMode: true);
      addTearDown(c.dispose);
      c.read(remoteVideosCacheProvider.notifier).put(_kEmptyDurationVideo);
      expect(c.read(relatedVideosProvider(_kEmptyDurationVideo.id)), isEmpty);
    });

    test('2. Happy-Eyeballs staggered embed waves fall back across waves and carry duration', () async {
      final resolver = _WaveMockStreamResolver();
      final coordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => CompletedDownloadsIndex(const {}),
        readSettings: () => const AppSettingsState(defaultEngine: 'libmpv (推荐)', preferredCdnNode: 'STREAM FAIL'),
        readCdnRouter: () => CdnSmartRouter(speedTester: CdnSpeedTester(dio: Dio())),
        readStreamProxy: () => LocalStreamProxy(),
        streamResolver: resolver,
      );
      const wave1Video = VideoItem(
        id: 'mv_wave1', title: 'Wave 1', barcode: 'W-1', author: '', viewsCount: 0, viewsLabel: '',
        publishDate: '', timestampDaysAgo: 0, duration: '', sizeLabel: '', resolution: '',
        category: '推荐', tags: [], company: '', series: '', isVip: false, posterSeed: 1,
        sourceId: 'mock_video',
        namedLines: [
          VideoStreamLine(name: 'STREAM FAIL', url: 'https://slow.example/1', isEmbed: true),
          VideoStreamLine(name: 'STREAM 2', url: 'https://dead.example/2', isEmbed: true),
          VideoStreamLine(name: 'STREAM WAVE1', url: 'https://wave1.example/e/w1', isEmbed: true),
        ],
      );
      final watch = Stopwatch()..start();
      final resolvedWave1 = await coordinator.resolve(videoId: 'mv_wave1', video: wave1Video);
      watch.stop();
      expect(resolvedWave1, isNotNull);
      expect(resolvedWave1!.selectedNode?.name, 'STREAM WAVE1');
      expect(resolvedWave1.resolvedDurationSeconds, 7227.60);
      expect(watch.elapsedMilliseconds, lessThan(2000));

      final wave2Video = wave1Video.copyWith(
        id: 'mv_wave2',
        namedLines: const [
          VideoStreamLine(name: 'STREAM FAIL', url: 'https://dead.example/1', isEmbed: true),
          VideoStreamLine(name: 'STREAM 2', url: 'https://dead.example/2', isEmbed: true),
          VideoStreamLine(name: 'STREAM 3', url: 'https://dead.example/3', isEmbed: true),
          VideoStreamLine(name: 'STREAM WAVE2', url: 'https://wave2.example/e/w2', isEmbed: true),
        ],
      );
      final resolvedWave2 = await coordinator.resolve(videoId: 'mv_wave2', video: wave2Video);
      expect(resolvedWave2?.selectedNode?.name, 'STREAM WAVE2');
      expect(resolvedWave2?.uriOrPath, 'https://cdn.wave2.example/live.m3u8');
    });

    testWidgets('3. Empty duration never shows 08:42, renders --:--, & self-heals to 02:00:28', (tester) async {
      late _TestKernel kernel;
      final container = _makeContainer(
        seed: [_kEmptyDurationVideo],
        kernelFactory: () => kernel = _TestKernel(),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapRouterApp(container));
      await tester.pumpAndSettle();

      container.read(appRouterProvider).go('/video/${_kEmptyDurationVideo.id}');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.textContaining('08:42'), findsNothing);
      expect(find.text('00:00 / --:--'), findsOneWidget);
      expect(container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id)).totalSeconds, 0.0);

      kernel.emitDuration(const Duration(seconds: 7228));
      await tester.pump();

      expect(find.text('00:00 / 02:00:28'), findsOneWidget);
      expect(container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id)).totalSeconds, 7228.0);
      expect(container.read(remoteVideosCacheProvider)[_kEmptyDurationVideo.id]?.duration, '02:00:28');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('4. Inline vertical swipe (tablet & compact), PlayerFullscreenReturnPayload & 每周热门', (tester) async {
      addTearDown(tester.view.reset);
      final createdKernels = <_TestKernel>[];
      final container = _makeContainer(
        seed: [_kEmptyDurationVideo],
        kernelFactory: () {
          final k = _TestKernel();
          createdKernels.add(k);
          return k;
        },
      );
      addTearDown(container.dispose);

      Future<void> verifySwipesAtSize(Size size, {bool navigate = false}) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        if (navigate) {
          await tester.pumpWidget(_wrapRouterApp(container));
          await tester.pumpAndSettle();
          container.read(appRouterProvider).go('/video/${_kEmptyDurationVideo.id}');
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('每周热门 (1)'), findsOneWidget);
        expect(find.text('Trending Sample Video'), findsOneWidget);
        expect(find.textContaining('播放 340.9K'), findsOneWidget);
        expect(find.textContaining('Author Demo'), findsOneWidget);

        final rect = tester.getRect(find.byType(PlayerGestureSurface));
        final beforeB = container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id)).brightness;
        final beforeV = container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id)).volume;

        final leftDrag = await tester.startGesture(
          Offset(rect.left + rect.width * 0.25, rect.center.dy),
          kind: PointerDeviceKind.touch,
        );
        await leftDrag.moveBy(const Offset(0, -25));
        await tester.pump();
        await leftDrag.moveBy(const Offset(0, -20));
        await tester.pump();
        await leftDrag.up();
        await tester.pump();
        expect(container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id)).brightness, greaterThan(beforeB));

        final rightDrag = await tester.startGesture(
          Offset(rect.left + rect.width * 0.75, rect.center.dy),
          kind: PointerDeviceKind.touch,
        );
        await rightDrag.moveBy(const Offset(0, -25));
        await tester.pump();
        await rightDrag.moveBy(const Offset(0, -20));
        await tester.pump();
        await rightDrag.up();
        await tester.pump();
        expect(container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id)).volume, greaterThan(beforeV));
      }

      await verifySwipesAtSize(const Size(390, 844), navigate: true);
      await verifySwipesAtSize(const Size(1024, 768));

      final detailNotifier = container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id).notifier);
      createdKernels.first.emitDuration(const Duration(seconds: 600));
      await tester.pump();
      detailNotifier.setSpeed(1.5);
      detailNotifier.cycleAspectRatio();
      detailNotifier.commitScrub(120.0);
      await tester.pump();

      await tester.tap(find.byTooltip('全屏播放'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(PlayerPage), findsOneWidget);

      const fsArgs = PlayerSessionArgs(videoId: 'mv_empty_dur');
      expect(container.read(playerSessionProvider(fsArgs)).playbackSpeed, 1.5);
      expect(container.read(playerSessionProvider(fsArgs)).aspectIndex, 1);

      container.read(playerSessionProvider(fsArgs).notifier).setPlaybackSpeed(2.0);
      container.read(playerSessionProvider(fsArgs).notifier).cycleAspectRatio();
      container.read(playerSessionProvider(fsArgs).notifier).commitScrub(240.0);
      await tester.pump();

      await tester.tap(find.byTooltip('退出播放'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byType(VideoDetailPage), findsOneWidget);
      final synced = container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id));
      expect(synced.speed, 2.0);
      expect(synced.aspectIndex, 2);
      expect(synced.currentSeconds, closeTo(240.0, 0.1));
      expect(createdKernels.first.lastRate, 2.0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
