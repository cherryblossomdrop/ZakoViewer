import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/router/router_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';

class _DirectHttpOverrides extends HttpOverrides {}

class _SpyKernel implements PlayerKernel {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _play = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _done = StreamController<bool>.broadcast();
  final _size = StreamController<PlayerVideoSize>.broadcast();

  final List<String> openedUris = [];
  final List<Duration?> openedInitialPositions = [];
  final List<Duration> seeks = [];
  int swallowSeekCount = 0;
  int openCalls = 0;
  int playCalls = 0;
  int pauseCalls = 0;
  int disposeCalls = 0;
  double lastRate = 1.0;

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
  Stream<PlayerVideoSize> get videoSizeStream => _size.stream;
  @override
  VideoController? get videoController => null;

  void emitDuration(Duration d) => _dur.add(d);
  void emitPosition(Duration p) => _pos.add(p);
  void emitBuffering(bool b) => _buffering.add(b);
  void emitPlaying(bool p) => _play.add(p);
  void emitSize(int w, int h) => _size.add(PlayerVideoSize(width: w, height: h));

  @override
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
  }) async {
    openCalls++;
    openedUris.add(uriOrPath);
    openedInitialPositions.add(initialPosition);
    _play.add(autoPlay);
  }

  @override
  Future<void> play() async {
    playCalls++;
    _play.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _play.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    if (swallowSeekCount > 0) {
      swallowSeekCount--;
      _pos.add(Duration.zero);
      return;
    }
    _pos.add(position);
  }

  @override
  Future<void> setRate(double rate) async => lastRate = rate;
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await Future.wait([
      _pos.close(),
      _dur.close(),
      _buf.close(),
      _play.close(),
      _buffering.close(),
      _done.close(),
      _size.close(),
    ]);
  }
}

const _kStoragePaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

VideoItem _makeVideo(
  String id, {
  String duration = '05:00',
  List<VideoItem> relatedVideos = const [],
}) => VideoItem(
  id: id,
  title: 'Test Video $id',
  barcode: 'ZK-$id',
  author: 'Author $id',
  viewsCount: 100,
  viewsLabel: '100',
  publishDate: '2026-12-01',
  timestampDaysAgo: 0,
  duration: duration,
  sizeLabel: '100 MB',
  resolution: '1080P',
  category: '精选',
  tags: const ['Tag'],
  company: 'Zako',
  series: 'Batch2',
  isVip: false,
  posterSeed: 1,
  mp4Lines: ['https://cdn.example.com/$id.mp4'],
  relatedVideos: relatedVideos,
);

ProviderContainer _makeContainer({
  required List<VideoItem> seed,
  required PlayerKernelFactory kernelFactory,
  NoopWindowBridge? windowBridge,
  bool liveNetworkMode = true,
}) {
  final bridge = windowBridge ?? NoopWindowBridge();
  final container = ProviderContainer(
    overrides: [
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          const AppPreferencesSnapshot(
            settings: AppSettingsState(
              activeSourceId: 'mock_video',
              autoCdnRoute: false,
            ),
          ),
        ),
      ),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kStoragePaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(
        NoopCapabilitiesBridge(),
      ),
      windowBridgeProvider.overrideWithValue(bridge),
      platformMediaControlBridgeProvider.overrideWithValue(
        NoopMediaControlBridge(),
      ),
      liveNetworkModeProvider.overrideWith((ref) => liveNetworkMode),
      catalogRepositoryProvider.overrideWithValue(
        InMemoryCatalogRepository(seed: seed),
      ),
      favoritesRepositoryProvider.overrideWithValue(
        InMemoryFavoritesRepository(),
      ),
      historyRepositoryProvider.overrideWithValue(InMemoryHistoryRepository()),
      downloadsRepositoryProvider.overrideWithValue(
        InMemoryDownloadsRepository(),
      ),
      playerKernelFactoryProvider.overrideWithValue(kernelFactory),
    ],
  );
  container.read(settingsProvider);
  return container;
}

Widget _wrapRouterApp(ProviderContainer container) {
  final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.light);
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: scheme,
    visualStyle: AppVisualStyle.material3,
    supportsNativeWindowEffects: false,
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      theme: theme,
      routerConfig: container.read(appRouterProvider),
    ),
  );
}

Future<void> _pumpRouteTransition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump();
}

void main() {
  group('Batch 2 Fix 1: Pre-ready seek protection, duration collapse & proxy', () {
    test('ignores/queues seeks before kernel is prepared and rejects 8s duration collapse', () async {
      final created = <_SpyKernel>[];
      final video = _makeVideo('vid_pre', duration: '');
      final container = _makeContainer(
        seed: [video],
        kernelFactory: () {
          final k = _SpyKernel();
          created.add(k);
          return k;
        },
      );
      addTearDown(container.dispose);

      final sessionArgs = PlayerSessionArgs(videoId: video.id);
      final sub = container.listen(
        playerSessionProvider(sessionArgs),
        (_, _) {},
      );
      final notifier = container.read(
        playerSessionProvider(sessionArgs).notifier,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final kernel = created.single;

      // totalSeconds == 0 & !isPrepared: click/scrub/drag/±10s must NOT send raw seek.
      notifier.beginScrub(42);
      notifier.commitScrub(42);
      notifier.seekBySeconds(10);
      notifier.beginHorizontalSeek();
      notifier.updateHorizontalSeek(120, 400);
      notifier.endHorizontalSeek();
      expect(kernel.seeks, isEmpty);
      expect(
        container.read(playerSessionProvider(sessionArgs)).currentSeconds,
        0.0,
      );

      // Short <15s online probe on empty-duration video must NOT poison metadata cache.
      kernel.emitBuffering(true);
      kernel.emitDuration(const Duration(seconds: 8));
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(videosByIdProvider)[video.id]?.duration,
        isEmpty,
      );

      // Real 300s duration arrives while still buffering: commitScrub queues pendingSeek.
      kernel.emitDuration(const Duration(seconds: 300));
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(playerSessionProvider(sessionArgs)).isPrepared,
        isFalse,
      );
      notifier.commitScrub(125);
      expect(kernel.seeks, isEmpty);

      // Kernel finishes buffering -> becomes prepared -> flushes pending seek ONCE.
      kernel.emitBuffering(false);
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(playerSessionProvider(sessionArgs)).isPrepared,
        isTrue,
      );
      expect(kernel.seeks, [const Duration(seconds: 125)]);

      // Suspicious 8s collapse after 300s is established must be rejected.
      kernel.emitDuration(const Duration(seconds: 8));
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(playerSessionProvider(sessionArgs)).totalSeconds,
        300.0,
      );

      sub.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('LocalStreamProxy derives Content-Length from Content-Range and aborts truncated streams', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);

        server.listen((socket) {
          final buf = <int>[];
          var responded = false;
          socket.listen((data) async {
            if (responded) return;
            buf.addAll(data);
            final text = latin1.decode(buf, allowInvalid: true);
            if (!text.contains('\r\n\r\n')) return;
            responded = true;
            socket.add(
              latin1.encode(
                'HTTP/1.1 206 Partial Content\r\n'
                'Accept-Ranges: bytes\r\n'
                'Content-Range: bytes 0-999/5000\r\n'
                'Content-Type: video/mp4\r\n'
                'Connection: close\r\n'
                '\r\n',
              ),
            );
            socket.add(List<int>.filled(20, 7));
            await socket.flush();
            socket.destroy();
          });
        });

        final proxy = LocalStreamProxy(dio: Dio(), allowLoopbackForTest: true);
        addTearDown(proxy.dispose);
        final uri = await proxy.registerSession(
          videoId: 'v_trunc',
          cdnUrls: ['http://127.0.0.1:${server.port}/trunc.mp4'],
        );

        final client = HttpClient();
        addTearDown(client.close);
        final req = await client.getUrl(uri);
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-999');
        final resp = await req.close();
        expect(resp.statusCode, HttpStatus.partialContent);
        expect(resp.contentLength, 1000);

        await expectLater(
          resp.fold<List<int>>([], (acc, c) => acc..addAll(c)),
          throwsA(anyOf(isA<HttpException>(), isA<SocketException>())),
        );
      }, _DirectHttpOverrides());
    });
  });

  group('Batch 2 Fix 2: Seamless fullscreen kernel handoff (zero reload)', () {
    testWidgets('inline -> fullscreen -> pop (button & maybePop) reuses 1 kernel with 0 reopens', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(400, 820);
      tester.view.devicePixelRatio = 1.0;

      final created = <_SpyKernel>[];
      final video = _makeVideo('vid_handoff');
      final container = _makeContainer(
        seed: [video],
        kernelFactory: () {
          final k = _SpyKernel();
          created.add(k);
          return k;
        },
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapRouterApp(container));
      await tester.pumpAndSettle();
      container.read(appRouterProvider).go('/video/${video.id}');
      await _pumpRouteTransition(tester);

      expect(created, hasLength(1));
      final kernel = created.single;
      kernel.emitDuration(const Duration(seconds: 300));
      kernel.emitBuffering(false);
      await tester.pump();

      const fsArgs = PlayerSessionArgs(videoId: 'vid_handoff');
      final detailNotifier = container.read(
        playerSessionProvider(fsArgs).notifier,
      );
      detailNotifier.setPlaybackSpeed(1.5);
      detailNotifier.commitScrub(90);
      await tester.pump();
      expect(kernel.openCalls, 1);

      // Enter fullscreen -> same session & kernel shared, zero reload & zero pause.
      await tester.tap(
        find.descendant(
          of: find.byType(DetailInlinePlayerSection),
          matching: find.byTooltip('全屏播放'),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(created, hasLength(1));
      expect(kernel.openCalls, 1);
      expect(kernel.pauseCalls, 0);
      expect(kernel.disposeCalls, 0);

      expect(container.read(playerSessionProvider(fsArgs)).playbackSpeed, 1.5);
      expect(container.read(playerSessionProvider(fsArgs)).currentSeconds, 90.0);

      // Mutate in fullscreen, then exit via exit button -> zero reload & zero dispose.
      container.read(playerSessionProvider(fsArgs).notifier).setPlaybackSpeed(2.0);
      container.read(playerSessionProvider(fsArgs).notifier).commitScrub(150);
      await tester.pump();

      await tester.tap(
        find.descendant(
          of: find.byType(PlayerPage),
          matching: find.byTooltip('退出播放'),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(find.byType(VideoDetailPage), findsOneWidget);
      expect(created, hasLength(1));
      expect(kernel.openCalls, 1);
      expect(kernel.disposeCalls, 0);
      expect(
        container.read(playerSessionProvider(fsArgs)).playbackSpeed,
        2.0,
      );
      expect(
        container.read(playerSessionProvider(fsArgs)).currentSeconds,
        closeTo(150.0, 0.1),
      );

      // Re-enter fullscreen & exit via system back (maybePop / PopScope) -> still 1 kernel.
      await tester.tap(
        find.descendant(
          of: find.byType(DetailInlinePlayerSection),
          matching: find.byTooltip('全屏播放'),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(find.byType(PlayerPage), findsOneWidget);
      await Navigator.of(tester.element(find.byType(PlayerPage))).maybePop();
      await _pumpRouteTransition(tester);

      expect(find.byType(VideoDetailPage), findsOneWidget);
      expect(created, hasLength(1));
      expect(kernel.openCalls, 1);
      expect(kernel.disposeCalls, 0);

      container.read(appRouterProvider).go('/home');
      await _pumpRouteTransition(tester);
      expect(kernel.disposeCalls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('Batch 2 Fix 3: Single-active audio exclusion & dual detail lifecycle', () {
    testWidgets('pushing second VideoDetailPage pauses first; dialog does not; popping disposes cleanly', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1.0;

      final created = <_SpyKernel>[];
      final vidB = _makeVideo('vid_b');
      final vidA = _makeVideo('vid_a', relatedVideos: [vidB]);
      final container = _makeContainer(
        seed: [vidA, vidB],
        kernelFactory: () {
          final k = _SpyKernel();
          created.add(k);
          return k;
        },
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapRouterApp(container));
      await tester.pumpAndSettle();
      final router = container.read(appRouterProvider);
      router.go('/home');
      await _pumpRouteTransition(tester);
      unawaited(router.push('/video/${vidA.id}'));
      await _pumpRouteTransition(tester);

      final argsA = PlayerSessionArgs(videoId: vidA.id);
      final argsB = PlayerSessionArgs(videoId: vidB.id);
      expect(created, hasLength(1));
      final kernelA = created[0];
      expect(
        container.read(playerSessionProvider(argsA)).isPlaying,
        isTrue,
      );

      // Showing a modal Dialog (PopupRoute) must NOT pause A.
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(VideoDetailPage)),
          builder: (ctx) => const AlertDialog(title: Text('KeepPlaying')),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(find.text('KeepPlaying'), findsOneWidget);
      expect(
        container.read(playerSessionProvider(argsA)).isPlaying,
        isTrue,
      );
      Navigator.of(tester.element(find.text('KeepPlaying'))).pop();
      await _pumpRouteTransition(tester);

      // Pushing second VideoDetailPage(B) pauses A and plays B.
      unawaited(router.push('/video/${vidB.id}'));
      await _pumpRouteTransition(tester);

      expect(created, hasLength(2));
      final kernelB = created[1];
      expect(kernelA.pauseCalls, greaterThanOrEqualTo(1));
      expect(
        container.read(playerSessionProvider(argsA)).isPlaying,
        isFalse,
      );
      expect(
        container.read(playerSessionProvider(argsB)).isPlaying,
        isTrue,
      );

      // Resuming A directly via coordinator pauses B.
      container.read(playerSessionProvider(argsA).notifier).togglePlayPause();
      await tester.pump();
      expect(kernelB.pauseCalls, greaterThanOrEqualTo(1));
      expect(
        container.read(playerSessionProvider(argsB)).isPlaying,
        isFalse,
      );

      // Pop B -> B's kernel is disposed; pop A -> A's kernel is disposed.
      router.pop();
      await _pumpRouteTransition(tester);
      expect(kernelB.disposeCalls, 1);

      router.pop();
      await _pumpRouteTransition(tester);
      expect(kernelA.disposeCalls, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('Batch 2 Fix 4: Aspect-aware fullscreen orientation', () {
    testWidgets('16:9->landscape, 9:16->portrait, late probe corrects once, manual override wins, desktop untouched', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(400, 820);
      tester.view.devicePixelRatio = 1.0;

      // 1. Mobile 16:9 -> landscape, exit -> portrait; then late 9:16 probe -> portrait.
      final mobileBridge = NoopWindowBridge()..supportsOrientationOverride = true;
      final created = <_SpyKernel>[];
      final vidLand = _makeVideo('vid_land');
      final vidUnprobed = _makeVideo('vid_unprobed');
      final mobileContainer = _makeContainer(
        seed: [vidLand, vidUnprobed],
        windowBridge: mobileBridge,
        kernelFactory: () {
          final k = _SpyKernel();
          created.add(k);
          return k;
        },
      );
      addTearDown(mobileContainer.dispose);

      await tester.pumpWidget(_wrapRouterApp(mobileContainer));
      await tester.pumpAndSettle();
      mobileContainer.read(appRouterProvider).go('/video/${vidLand.id}');
      await _pumpRouteTransition(tester);
      created.last.emitSize(1920, 1080);
      await tester.pump();

      await tester.tap(
        find.descendant(
          of: find.byType(DetailInlinePlayerSection),
          matching: find.byTooltip('全屏播放'),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.landscape);

      await tester.tap(
        find.descendant(
          of: find.byType(PlayerPage),
          matching: find.byTooltip('退出播放'),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.systemDefault);
      expect(
        mobileBridge.orientationHistory.sublist(mobileBridge.orientationHistory.length - 3),
        [
          ScreenOrientationMode.landscape,
          ScreenOrientationMode.portrait,
          ScreenOrientationMode.systemDefault,
        ],
      );

      // 2. Unprobed video defaults to landscape, late 9:16 probe auto-corrects to portrait,
      // and manual toggle prevents another late probe from overriding user choice.
      mobileContainer.read(appRouterProvider).go('/video/${vidUnprobed.id}');
      await _pumpRouteTransition(tester);

      await tester.tap(
        find.descendant(
          of: find.byType(DetailInlinePlayerSection),
          matching: find.byTooltip('全屏播放'),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.landscape);

      created.last.emitSize(1080, 1920);
      await tester.pump();
      expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.portrait);

      // Manual rotate to landscape overrides auto-correction on subsequent size emission.
      await tester.tap(
        find.descendant(
          of: find.byType(PlayerPage),
          matching: find.byTooltip('旋转屏幕'),
        ),
      );
      await tester.pump();
      expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.landscape);
      created.last.emitSize(720, 1280);
      await tester.pump();
      expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.landscape);

      // 3. Desktop keeps zero orientation calls.
      final desktopBridge = NoopWindowBridge()..supportsOrientationOverride = false;
      final desktopContainer = _makeContainer(
        seed: [vidLand],
        windowBridge: desktopBridge,
        kernelFactory: _SpyKernel.new,
      );
      addTearDown(desktopContainer.dispose);
      await tester.pumpWidget(_wrapRouterApp(desktopContainer));
      await tester.pumpAndSettle();
      desktopContainer.read(appRouterProvider).go('/video/${vidLand.id}');
      await _pumpRouteTransition(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(DetailInlinePlayerSection),
          matching: find.byTooltip('全屏播放'),
        ),
      );
      await _pumpRouteTransition(tester);
      expect(desktopBridge.orientationCallCount, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('v3.1.0 resume start property, retry landing & zero-pos overwrite guard', () {
    test('MediaKitPlayerKernel formats start option for >=3s and resets to none otherwise', () {
      expect(MediaKitPlayerKernel.formatStartProperty(null), 'none');
      expect(
        MediaKitPlayerKernel.formatStartProperty(const Duration(seconds: 2)),
        'none',
      );
      expect(
        MediaKitPlayerKernel.formatStartProperty(const Duration(seconds: 108)),
        '+108',
      );
      expect(
        MediaKitPlayerKernel.formatStartProperty(
          const Duration(milliseconds: 108500),
        ),
        '+108.500',
      );
      expect(
        MediaKitPlayerKernel.buildOpenProperties(
          isLocalFile: true,
          initialPosition: const Duration(seconds: 5400),
        )['start'],
        '+5400',
      );
      expect(
        MediaKitPlayerKernel.buildOpenProperties(isLocalFile: false)['start'],
        'none',
      );
    });

    test('PlayerKernelSessionController retries swallowed initial resume seek until landed', () async {
      final kernel = _SpyKernel()..swallowSeekCount = 1;
      final proxy = LocalStreamProxy(dio: Dio(), allowLoopbackForTest: true);
      final emittedPositions = <double>[];
      final flushedTargets = <double>[];
      final ctrl = PlayerKernelSessionController(
        kernel: kernel,
        streamProxy: proxy,
        videoId: 'vid_resume_retry',
        initialResumeRetryDelay: const Duration(milliseconds: 25),
        onPosition: emittedPositions.add,
        onDuration: (_) {},
        onBuffer: (_) {},
        onPlaying: (_) {},
        onCompleted: () {},
        onLog: (_, _, message) {
          if (message.contains('resumeSeekRetry:')) {
            flushedTargets.add(5400);
          }
        },
      );
      addTearDown(() async {
        await ctrl.dispose();
        await proxy.dispose();
      });

      await ctrl.openResolvedSource(
        source: const ResolvedPlaybackSource(
          uriOrPath: 'https://cdn.example.com/retry.mp4',
          isLocalFile: false,
          selectedNode: null,
        ),
        hwDecMode: 'auto-safe',
        autoPlay: true,
        resumeSeconds: 5400,
      );
      expect(kernel.openedInitialPositions, [const Duration(seconds: 5400)]);
      expect(ctrl.hasPendingInitialResume, isTrue);

      // Duration arrives -> initial seek is sent, swallowed by fake libmpv (emits 0).
      kernel.emitDuration(const Duration(seconds: 7200));
      kernel.emitSize(1920, 1080);
      kernel.emitPosition(const Duration(milliseconds: 500));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(kernel.seeks, [const Duration(seconds: 5400)]);
      expect(ctrl.hasPendingInitialResume, isTrue);
      expect(emittedPositions, isEmpty);

      // Retry timer fires -> second seek succeeds and lands near 5400s.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(kernel.seeks.length, 2);
      expect(kernel.seeks.last, const Duration(seconds: 5400));
      expect(flushedTargets, [5400]);

      kernel.emitPosition(const Duration(seconds: 5398));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(ctrl.hasPendingInitialResume, isFalse);
      expect(emittedPositions, [5400.0, 5398.0]);
    });

    test('protects 5400s history on startup/403/quick-exit while allowing explicit manual seek to 0s', () async {
      const targetId = 'vid_guard_5400';
      final video = _makeVideo(targetId, duration: '02:00:00');

      // 1. InMemory repository via PlayerSessionNotifier lifecycle.
      final memRepo = InMemoryHistoryRepository(
        seedEntries: const [
          WatchHistoryEntry(
            videoId: targetId,
            title: 'Long Movie',
            duration: '02:00:00',
            progressLabel: '01:30:00',
            dayBucket: '今天',
            watchedAt: '昨天',
            posterSeed: 1,
            playbackPositionMs: 5400000,
            totalDurationMs: 7200000,
          ),
        ],
      );
      final created = <_SpyKernel>[];
      final container = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(
                  activeSourceId: 'mock_video',
                  autoCdnRoute: false,
                ),
              ),
            ),
          ),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_kStoragePaths),
          platformCapabilitiesBridgeProvider.overrideWithValue(
            NoopCapabilitiesBridge(),
          ),
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          platformMediaControlBridgeProvider.overrideWithValue(
            NoopMediaControlBridge(),
          ),
          liveNetworkModeProvider.overrideWithValue(true),
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(seed: [video]),
          ),
          historyRepositoryProvider.overrideWithValue(memRepo),
          playerKernelFactoryProvider.overrideWithValue(() {
            final k = _SpyKernel();
            created.add(k);
            return k;
          }),
        ],
      );
      addTearDown(container.dispose);

      // Direct helper guards: startup auto-record(0s), 403 fail, quick exit(1.101s).
      persistWatchHistoryProgress(
        incognitoMode: false,
        video: video,
        positionSeconds: 0,
        totalSeconds: 7200,
        watchHistoryNotifier: container.read(watchHistoryStoreProvider.notifier),
        historyRepository: memRepo,
        isStartupAutoRecord: true,
        hasFirstFrame: false,
      );
      expect(
        container.read(watchHistoryStoreProvider).first.playbackPositionMs,
        5400000,
      );
      expect(memRepo.loadEntries().first.playbackPositionMs, 5400000);

      persistWatchHistoryProgress(
        incognitoMode: false,
        video: video,
        positionSeconds: 0,
        totalSeconds: 7200,
        historyRepository: memRepo,
        hasFirstFrame: false,
        startupFailed: true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(memRepo.loadEntries().first.playbackPositionMs, 5400000);

      persistWatchHistoryProgress(
        incognitoMode: false,
        video: video,
        positionSeconds: 1.101,
        totalSeconds: 7200,
        watchHistoryNotifier: container.read(watchHistoryStoreProvider.notifier),
        historyRepository: memRepo,
        hasPendingInitialResume: true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(watchHistoryStoreProvider).first.playbackPositionMs,
        5400000,
      );
      expect(memRepo.loadEntries().first.playbackPositionMs, 5400000);

      // Explicit manual seek to 0s MUST overwrite saved progress.
      const args = PlayerSessionArgs(videoId: targetId);
      final sub = container.listen(playerSessionProvider(args), (_, _) {});
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      created.single.emitDuration(const Duration(seconds: 7200));
      await Future<void>.delayed(Duration.zero);
      container.read(playerSessionProvider(args).notifier).commitScrub(0);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(
        container.read(watchHistoryStoreProvider).first.playbackPositionMs,
        0,
      );
      expect(memRepo.loadEntries().first.playbackPositionMs, 0);

      // 2. DriftHistoryRepository verifies same DB-level protection & overwrite.
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final driftRepo = DriftHistoryRepository(db);
      await driftRepo.upsertEntry(
        const WatchHistoryEntry(
          videoId: targetId,
          title: 'Long Movie',
          duration: '02:00:00',
          progressLabel: '01:30:00',
          dayBucket: '今天',
          watchedAt: '刚刚',
          posterSeed: 1,
          playbackPositionMs: 5400000,
          totalDurationMs: 7200000,
        ),
      );
      await driftRepo.upsertEntry(
        const WatchHistoryEntry(
          videoId: targetId,
          title: 'Long Movie Updated',
          duration: '02:00:00',
          progressLabel: '00:01',
          dayBucket: '今天',
          watchedAt: '刚刚',
          posterSeed: 1,
          playbackPositionMs: 1101,
          totalDurationMs: 7200000,
        ),
        preserveExistingProgressOnLowPosition: true,
      );
      var row = await db.watchHistoryDao.getByVideoId(targetId);
      expect(row?.playbackPositionMs, 5400000);
      expect(row?.title, 'Long Movie Updated');

      await driftRepo.upsertEntry(
        const WatchHistoryEntry(
          videoId: targetId,
          title: 'Long Movie Updated',
          duration: '02:00:00',
          progressLabel: '00:00',
          dayBucket: '今天',
          watchedAt: '刚刚',
          posterSeed: 1,
          playbackPositionMs: 0,
          totalDurationMs: 7200000,
        ),
        preserveExistingProgressOnLowPosition: false,
      );
      row = await db.watchHistoryDao.getByVideoId(targetId);
      expect(row?.playbackPositionMs, 0);
    });
  });
}
