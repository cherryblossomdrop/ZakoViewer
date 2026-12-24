import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/shared/widgets/player_gesture_surface.dart';
import 'package:zako_viewer/shared/widgets/wavy_progress_slider.dart';

class _TestPlayerKernel implements PlayerKernel {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _play = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _done = StreamController<bool>.broadcast();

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
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async {
    await _pos.close();
    await _dur.close();
    await _buf.close();
    await _play.close();
    await _buffering.close();
    await _done.close();
  }
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);
  final Future<ResponseBody> Function(RequestOptions, Stream<Uint8List>?, Future<void>?) _handler;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? req, Future<void>? cancel) =>
      _handler(options, req, cancel);
  @override
  void close({bool force = false}) {}
}

class _MockCachingStreamResolver implements StreamLineResolver {
  final Map<String, ResolvedStreamResult> _cache = {};
  final Map<String, double> _durations = {};
  int resolveCalls = 0;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => _durations[rawLineUrl];

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) async {
    if (!forceRefresh && _cache.containsKey(line.url)) {
      return _cache[line.url];
    }
    resolveCalls++;
    final resolved = ResolvedStreamResult(
      url: 'https://cdn.streamhost.example/master.m3u8?round=$resolveCalls',
      headers: const {
        'Referer': 'https://embed.streamhost.example/',
        'Origin': 'https://embed.streamhost.example',
      },
    );
    _cache[line.url] = resolved;
    _durations[line.url] = 3600.0;
    return resolved;
  }
}

const _kStoragePaths = AppStoragePaths(
  rootDir: '/tmp/zako/data', dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache', logsDir: '/tmp/zako/data/logs', configDir: '/tmp/zako/data/config',
);

const _kSampleVideo = VideoItem(
  id: 'v_208', title: 'v2.0.8 跨端播放器与流媒体测试视频', barcode: 'ZAKO-208',
  author: 'ZakoLab', viewsCount: 9800, viewsLabel: '9.8K', publishDate: '2026-12-01',
  timestampDaysAgo: 0, duration: '10:00', sizeLabel: '320 MB', resolution: '1080P',
  category: '精选', tags: ['Test'], company: 'Zako', series: 'Test',
  isVip: false, posterSeed: 2, mp4Lines: ['https://cdn.example.com/v208.mp4'],
  sourceId: 'mock_video',
);

ProviderContainer _makeContainer({PlayerKernelFactory? kernelFactory}) => ProviderContainer(
  overrides: [
    windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
    storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
    storagePathsProvider.overrideWithValue(_kStoragePaths),
    platformCapabilitiesBridgeProvider.overrideWithValue(NoopCapabilitiesBridge()),
    platformMediaControlBridgeProvider.overrideWithValue(NoopMediaControlBridge(brightnessSupported: true)),
    appPreferencesStoreProvider.overrideWithValue(
      InMemoryAppPreferencesStore(const AppPreferencesSnapshot(
        visualStyle: AppVisualStyle.material3,
        settings: AppSettingsState(autoCdnRoute: false),
      )),
    ),
    catalogRepositoryProvider.overrideWithValue(InMemoryCatalogRepository(seed: const [_kSampleVideo])),
    historyRepositoryProvider.overrideWithValue(InMemoryHistoryRepository()),
    if (kernelFactory != null) playerKernelFactoryProvider.overrideWithValue(kernelFactory),
  ],
);

Widget _wrapPlayerApp(ProviderContainer container, Widget child) {
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFEC407A), brightness: Brightness.dark),
    visualStyle: AppVisualStyle.material3,
    supportsNativeWindowEffects: false,
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(theme: theme, home: Scaffold(body: Center(child: SizedBox(width: 640, child: child)))),
  );
}

Future<void> _drainWidgetTimers(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  group('ZakoViewer player gestures, named stream resolver & Happy-Eyeballs', () {
    testWidgets('1. No center play/pause button & inline/fullscreen control parity', (tester) async {
      final container = _makeContainer(kernelFactory: _TestPlayerKernel.new);
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapPlayerApp(container, const DetailInlinePlayerSection(video: _kSampleVideo)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(find.byType(PlayerLockOverlayButton), findsOneWidget);
      expect(find.byType(PlayerTopBar), findsOneWidget);
      expect(find.byType(PlayerMoreMenuButton), findsOneWidget);
      expect(find.byType(PlayerBottomControls), findsOneWidget);
      expect(find.byType(WavyProgressSlider), findsOneWidget);
      expect(find.byType(SpeedBadge), findsOneWidget);
      expect(find.text('1.0x'), findsOneWidget);
      expect(find.textContaining('在线线路 · 线路 1'), findsOneWidget);
      expect(find.text('适应'), findsOneWidget);
      expect(find.byTooltip('全屏播放'), findsOneWidget);

      final pauseButtons = find.byTooltip('暂停');
      expect(pauseButtons, findsOneWidget);
      expect(find.descendant(of: find.byType(PlayerBottomControls), matching: pauseButtons), findsOneWidget);
      expect(find.byTooltip('播放'), findsNothing);
      expect(tester.widget<PlayerMoreMenuButton>(find.byType(PlayerMoreMenuButton)).items, hasLength(7));

      await _drainWidgetTimers(tester);
    });

    testWidgets('2. Swapped play/pause HUD animation icons & labels', (tester) async {
      final icons = AppIcons.material;
      expect(playerHudIconFor(icons, PlayerHudKind.play, true), icons.pause);
      expect(playerHudIconFor(icons, PlayerHudKind.pause, false), icons.play);

      final container = _makeContainer(kernelFactory: _TestPlayerKernel.new);
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapPlayerApp(container, const DetailInlinePlayerSection(video: _kSampleVideo)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      final sampleArgs = PlayerSessionArgs(videoId: _kSampleVideo.id);
      final detailNotifier = container.read(playerSessionProvider(sampleArgs).notifier);
      detailNotifier.togglePlayPause();
      await tester.pump();
      var detailState = container.read(playerSessionProvider(sampleArgs));
      expect(detailState.hud?.kind, PlayerHudKind.pause);
      expect(detailState.hud?.label, '已暂停');
      expect(find.text('已暂停'), findsOneWidget);
      expect(tester.widget<GestureHudOverlay>(find.byType(GestureHudOverlay)).icon, icons.play);

      detailNotifier.togglePlayPause();
      await tester.pump();
      detailState = container.read(playerSessionProvider(sampleArgs));
      expect(detailState.hud?.kind, PlayerHudKind.play);
      expect(detailState.hud?.label, '继续播放');
      expect(find.text('继续播放'), findsOneWidget);
      expect(tester.widget<GestureHudOverlay>(find.byType(GestureHudOverlay)).icon, icons.pause);

      const args = PlayerSessionArgs(videoId: 'v_208');
      final sub = container.listen(playerSessionProvider(args), (_, _) {});
      addTearDown(sub.close);
      await tester.pump(const Duration(milliseconds: 20));
      final playerNotifier = container.read(playerSessionProvider(args).notifier);
      playerNotifier.togglePlayPause();
      expect(container.read(playerSessionProvider(args)).hud?.kind, PlayerHudKind.pause);
      expect(container.read(playerSessionProvider(args)).hud?.label, '已暂停');
      playerNotifier.togglePlayPause();
      expect(container.read(playerSessionProvider(args)).hud?.kind, PlayerHudKind.play);
      expect(container.read(playerSessionProvider(args)).hud?.label, '继续播放');

      await _drainWidgetTimers(tester);
    });

    testWidgets('3. Touchscreen zoned double-tap (-10s / play-pause / +10s) & long-press speed', (tester) async {
      final container = _makeContainer(kernelFactory: _TestPlayerKernel.new);
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapPlayerApp(container, const DetailInlinePlayerSection(video: _kSampleVideo)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      final sampleArgs = PlayerSessionArgs(videoId: _kSampleVideo.id);
      container.read(playerSessionProvider(sampleArgs).notifier).commitScrub(100);
      await tester.pump();

      final rect = tester.getRect(find.byType(DetailInlinePlayerSection));
      final y = rect.top + rect.height * 0.35;
      final leftPt = Offset(rect.left + rect.width * 0.15, y);
      final centerPt = Offset(rect.left + rect.width * 0.50, y);
      final rightPt = Offset(rect.left + rect.width * 0.85, y);

      Future<void> touchDoubleTap(Offset pos) async {
        await tester.tapAt(pos, kind: PointerDeviceKind.touch);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(pos, kind: PointerDeviceKind.touch);
        await tester.pump(const Duration(milliseconds: 60));
      }

      await touchDoubleTap(leftPt);
      expect(container.read(playerSessionProvider(sampleArgs)).currentSeconds, closeTo(90.0, 0.1));

      await touchDoubleTap(centerPt);
      expect(container.read(playerSessionProvider(sampleArgs)).isPlaying, isFalse);
      await touchDoubleTap(centerPt);
      expect(container.read(playerSessionProvider(sampleArgs)).isPlaying, isTrue);

      await touchDoubleTap(rightPt);
      expect(container.read(playerSessionProvider(sampleArgs)).currentSeconds, closeTo(100.0, 0.1));

      final hold = await tester.startGesture(centerPt, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 600));
      var state = container.read(playerSessionProvider(sampleArgs));
      expect(state.isLongPressSpeeding, isTrue);
      expect(state.playbackSpeed, 2.0);

      await hold.up();
      await tester.pump();
      state = container.read(playerSessionProvider(sampleArgs));
      expect(state.isLongPressSpeeding, isFalse);
      expect(state.playbackSpeed, 1.0);

      await _drainWidgetTimers(tester);
    });

    testWidgets('4. Windows mouse isolation & physical keyboard controls', (tester) async {
      var playPauseToggles = 0, mouseDoubleClicks = 0, longPressStarts = 0, longPressEnds = 0;
      final seeks = <double>[];
      var volume = 0.65, brightness = 0.72;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 640, height: 360,
              child: PlayerGestureSurface(
                autofocus: true,
                onTogglePlayPause: () => playPauseToggles++,
                onDoubleTapCenter: () => playPauseToggles++,
                onDoubleTapLeft: () => seeks.add(-10.0),
                onDoubleTapRight: () => seeks.add(10.0),
                onSeekStepSeconds: seeks.add,
                onMouseDoubleClick: () => mouseDoubleClicks++,
                onLongPressStart: () => longPressStarts++,
                onLongPressEnd: () => longPressEnds++,
                onVolumeStep: (d) => volume = (volume + d).clamp(0.0, 1.0),
                onBrightnessStep: (d) => brightness = (brightness + d).clamp(0.0, 1.0),
                videoChild: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final rect = tester.getRect(find.byType(PlayerGestureSurface));
      final leftPt = Offset(rect.left + rect.width * 0.15, rect.center.dy);

      final mouseHold = await tester.startGesture(leftPt, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 600));
      expect(longPressStarts, 0);
      await mouseHold.up();
      await tester.pump();

      await tester.tapAt(leftPt, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(leftPt, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 60));
      expect(mouseDoubleClicks, 1);
      expect(seeks, isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playPauseToggles, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(seeks.last, -10.0);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(seeks.last, 10.0);
      expect(longPressStarts, 0);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 250));
      expect(longPressStarts, 1);
      expect(longPressEnds, 0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(longPressEnds, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(volume, closeTo(0.70, 0.0001));
      expect(brightness, 0.72);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(volume, closeTo(0.65, 0.0001));
      expect(brightness, 0.72);
    });

    test('5. Named stream collection, StreamLineResolver headers, caching & forceRefresh', () async {
      const detail = VideoItem(
        id: 'mv_test_208',
        title: 'TEST-208 Named Streams',
        barcode: 'TEST-208',
        author: 'ZakoLab',
        viewsCount: 1200,
        viewsLabel: '1.2K',
        publishDate: '2026-12-01',
        timestampDaysAgo: 0,
        duration: '',
        sizeLabel: '',
        resolution: '1080P',
        category: '精选',
        tags: [],
        company: '',
        series: '',
        isVip: false,
        posterSeed: 1,
        sourceId: 'mock_video',
        namedLines: [
          VideoStreamLine(name: 'LINE ALPHA', url: 'https://embed.streamhost.example/play/alpha', isEmbed: true),
          VideoStreamLine(name: 'LINE BETA', url: 'https://embed.streamhost.example/play/beta', isEmbed: true),
          VideoStreamLine(name: 'LINE GAMMA', url: 'https://embed.streamhost.example/play/gamma', isEmbed: true),
        ],
      );

      expect(
        PlaybackSourceCoordinator.collectCandidateLines(detail).map((e) => e.name).toList(),
        ['LINE ALPHA', 'LINE BETA', 'LINE GAMMA'],
      );

      final resolver = _MockCachingStreamResolver();
      final proxy = LocalStreamProxy();
      addTearDown(proxy.dispose);
      final coordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => CompletedDownloadsIndex(const {}),
        readSettings: () => const AppSettingsState(defaultEngine: 'libmpv (推荐)', preferredCdnNode: 'LINE ALPHA'),
        readCdnRouter: () => CdnSmartRouter(speedTester: CdnSpeedTester(dio: Dio())),
        readStreamProxy: () => proxy,
        streamResolver: resolver,
      );

      final first = await coordinator.resolve(videoId: detail.id, video: detail);
      expect(first, isNotNull);
      expect(first!.usesProxy, isTrue);
      expect(first.proxyReason, 'hls_header_proxy');
      expect(first.selectedNode?.url, 'https://cdn.streamhost.example/master.m3u8?round=1');
      expect(first.uriOrPath, contains('/hls/${detail.id}/master.m3u8'));
      expect(first.headers['Referer'], 'https://embed.streamhost.example/');
      expect(first.headers['Origin'], 'https://embed.streamhost.example');
      expect(first.resolvedDurationSeconds, 3600.0);
      expect(resolver.resolveCalls, 1);

      final second = await coordinator.resolve(videoId: detail.id, video: detail);
      expect(second?.selectedNode?.url, first.selectedNode?.url);
      expect(resolver.resolveCalls, 1);

      final forced = await resolver.resolve(detail.namedLines.first, forceRefresh: true);
      expect(forced?.url, 'https://cdn.streamhost.example/master.m3u8?round=2');
      expect(resolver.resolveCalls, 2);
    });

    test('6. Happy-Eyeballs fast startup race cancels slow node & caches winning host', () async {
      var httpCalls = 0;
      var slowCancelled = false;
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((options, _, cancelFuture) async {
          httpCalls++;
          if (options.uri.host == 'slow.cdn.example') {
            final c = Completer<ResponseBody>();
            final timer = Timer(const Duration(milliseconds: 3000), () {
              if (!c.isCompleted) c.complete(ResponseBody.fromBytes(const [1], 206));
            });
            cancelFuture?.whenComplete(() {
              slowCancelled = true;
              timer.cancel();
              if (!c.isCompleted) {
                c.completeError(DioException.requestCancelled(requestOptions: options, reason: 'cancelled'));
              }
            });
            return c.future;
          }
          await Future<void>.delayed(const Duration(milliseconds: 15));
          return ResponseBody.fromBytes(
            Uint8List.fromList(List<int>.filled(32 * 1024, 7)), 206,
            headers: {'content-range': ['bytes 0-32767/1048576']},
          );
        });

      final router = CdnSmartRouter(speedTester: CdnSpeedTester(dio: dio));
      final watch = Stopwatch()..start();
      final winner = await router.selectFastestForStartup(
        const ['https://slow.cdn.example/a.mp4', 'https://fast.cdn.example/a.mp4'],
        names: const ['慢速线路', '极速线路'],
      );
      watch.stop();

      expect(winner.url, 'https://fast.cdn.example/a.mp4');
      expect(winner.name, '极速线路');
      expect(watch.elapsedMilliseconds, lessThan(400));
      expect(slowCancelled, isTrue);

      final callsBeforeRepeat = httpCalls;
      final cachedWinner = await router.selectFastestForStartup(
        const ['https://slow.cdn.example/b.mp4', 'https://fast.cdn.example/b.mp4'],
        names: const ['慢速线路', '极速线路'],
      );
      expect(cachedWinner.url, 'https://fast.cdn.example/b.mp4');
      expect(httpCalls, callsBeforeRepeat);
    });
  });
}
