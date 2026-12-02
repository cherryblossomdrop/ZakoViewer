import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:zako_viewer/core/cdn/cdn_smart_router.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/platform/platform_capabilities_bridge.dart';
import 'package:zako_viewer/core/platform/platform_media_control_bridge.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/core/player/local_stream_proxy.dart';
import 'package:zako_viewer/core/player/playback_source_coordinator.dart';
import 'package:zako_viewer/core/player/player_kernel_adapter.dart';
import 'package:zako_viewer/core/router/app_router.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/data/models/library_models.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/catalog_repository.dart';
import 'package:zako_viewer/data/repositories/library_repositories.dart';
import 'package:zako_viewer/data/source/javguru/jav_guru_parser.dart';
import 'package:zako_viewer/data/source/javguru/jav_guru_stream_resolver.dart';
import 'package:zako_viewer/features/detail/application/video_detail_notifier.dart';
import 'package:zako_viewer/features/detail/presentation/video_detail_page.dart';
import 'package:zako_viewer/features/player/application/player_session_notifier.dart';
import 'package:zako_viewer/features/player/presentation/player_page.dart';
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
  Stream<bool> get completedStream => _done.stream;
  @override
  VideoController? get videoController => null;

  @override
  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true}) async {}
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

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);
  final Future<ResponseBody> Function(RequestOptions, Stream<Uint8List>?, Future<void>?) _handler;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) => _handler(o, r, c);
  @override
  void close({bool force = false}) {}
}

String _rot13(String s) => String.fromCharCodes(s.codeUnits.map((c) {
  if (c >= 65 && c <= 90) return ((c - 65 + 13) % 26) + 65;
  if (c >= 97 && c <= 122) return ((c - 97 + 13) % 26) + 97;
  return c;
}));

String _encodeVoePayload(String jsonStr) {
  final b64Inner = base64Encode(utf8.encode(jsonStr));
  final reversed = b64Inner.split('').reversed.join();
  final shifted = String.fromCharCodes([for (final u in reversed.codeUnits) u + 3]);
  final b64Outer = base64Encode(utf8.encode(shifted));
  return _rot13(b64Outer);
}

const _kStoragePaths = AppStoragePaths(
  rootDir: '/tmp/zako/data', dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache', logsDir: '/tmp/zako/data/logs', configDir: '/tmp/zako/data/config',
);

final _kTrendingChild = VideoItem(
  id: 'jg_trend_1', title: 'Trending Touko Video', barcode: 'TRND-001',
  author: 'Yoshinaga Touko', viewsCount: 340900, viewsLabel: '340.9K',
  publishDate: '2026-12-01', timestampDaysAgo: 0, duration: '45:00',
  sizeLabel: '', resolution: 'HD', category: 'JavGuru', tags: const ['HD'],
  company: '', series: '', isVip: false, posterSeed: 7,
  coverUrl: 'https://cdn.jav.guru/t1@3x.jpg', sourceId: 'javguru',
);

final _kEmptyDurationVideo = VideoItem(
  id: 'jg_empty_dur', title: 'Empty Duration JavGuru Video', barcode: 'EMP-209',
  author: 'Cast A', viewsCount: 52325, viewsLabel: '52,325',
  publishDate: '2026-12-01', timestampDaysAgo: 0, duration: '',
  sizeLabel: '', resolution: '1080P', category: 'JavGuru', tags: const ['1080P'],
  company: '', series: '', isVip: false, posterSeed: 9,
  namedLines: const [VideoStreamLine(name: 'STREAM SB', url: 'https://cdn.example.com/v209.m3u8')],
  trendingVideos: [_kTrendingChild], sourceId: 'javguru',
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
          settings: AppSettingsState(cosAvUnlocked: true, autoCdnRoute: false),
        )),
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
  group('ZakoViewer v2.0.9 jav.guru, trending, self-healing duration & inline parity', () {
    test('1. Live-format jav.guru HTML parsing (extra scripts, views, related, trending) & empty related', () async {
      final xdB64 = base64Encode(utf8.encode('https://jav.guru/searcho/?xd=111'));
      final tdB64 = base64Encode(utf8.encode('https://jav.guru/searcho/?td=222'));
      final odB64 = base64Encode(utf8.encode('https://jav.guru/searcho/?od=333'));
      final html = '''
<html><body>
  <h1 class="entry-title">MIDV-209 JavGuru Live Format Test</h1>
  <div class="javstats"><ul><li>Views: 52,325 views</li></ul></div>
  <div class="wp-btn-iframe">
    <a class="wp-btn-iframe__shortcode" data-localize="wp_btn_iframe_0">STREAM SB</a>
    <a class="wp-btn-iframe__shortcode" data-localize="wp_btn_iframe_1">STREAM VO</a>
    <a class="wp-btn-iframe__shortcode" data-localize="wp_btn_iframe_2">STREAM JK</a>
  </div>
  <script id="wp-btn-iframe-js-extra">
    var wp_btn_iframe_0 = {"iframe_url":"$xdB64"};
    var wp_btn_iframe_1 = {"iframe_url":"$tdB64"};
    var wp_btn_iframe_2 = {"iframe_url":"$odB64"};
  </script>
  <div class="woo-sc-related-posts">
    <ul>
      <li>
        <a class="related-title" href="https://jav.guru/11111/rel-one/" title="Related One">Related One</a>
        <img src="https://cdn.jav.guru/rel1.jpg" alt="Related One" />
        <span class="javstots">2026-11-20</span>
      </li>
    </ul>
  </div>
  <aside id="right-sidebar">
    <h3 class="widget-title">Trending Weekly</h3>
    <ul class="wpp-list">
      <li>
        <a class="wpp-post-title" href="https://jav.guru/22222/trend-touko/" title="Trending Touko">Trending Touko</a>
        <img class="wpp-thumbnail" src="https://cdn.jav.guru/t1@1x.jpg"
             srcset="https://cdn.jav.guru/t1@1x.jpg 1x, https://cdn.jav.guru/t1@3x.jpg 3x" />
        <span class="wpp-views">340.9K views</span>
        <span class="wpptax"><a href="https://jav.guru/actress/touko/">Yoshinaga Touko</a></span>
      </li>
    </ul>
  </aside>
</body></html>
''';
      final detail = await JavGuruParser.parseDetailAsync('jg_midv_209', html);
      expect(detail, isNotNull);
      expect(detail!.viewsLabel, '52,325');
      expect(detail.viewsCount, 52325);
      expect(detail.namedLines.map((e) => e.name).toList(), ['STREAM SB', 'STREAM VO', 'STREAM JK']);
      expect(detail.namedLines.map((e) => e.url).toList(), [
        'https://jav.guru/searcho/?xd=111',
        'https://jav.guru/searcho/?td=222',
        'https://jav.guru/searcho/?od=333',
      ]);
      expect(detail.relatedVideos, hasLength(1));
      expect(detail.relatedVideos.first.coverUrl, 'https://cdn.jav.guru/rel1.jpg');
      expect(detail.trendingVideos, hasLength(1));
      final trending = detail.trendingVideos.first;
      expect(trending.coverUrl, 'https://cdn.jav.guru/t1@3x.jpg');
      expect(trending.viewsLabel, '340.9K');
      expect(trending.viewsCount, 340900);
      expect(trending.author, 'Yoshinaga Touko');

      // Remote video with empty relatedVideos must return [] (NEVER kSeedVideos!).
      final c = _makeContainer(liveMode: true);
      addTearDown(c.dispose);
      c.read(remoteVideosCacheProvider.notifier).put(_kEmptyDurationVideo);
      expect(c.read(relatedVideosProvider(_kEmptyDurationVideo.id)), isEmpty);
    });

    test('2. JavGuruStreamResolver (cfg, VOE, Maxstream, Vidara) & Happy-Eyeballs embed waves', () async {
      final voePayload = _encodeVoePayload('{"source":"https://cdn.voe.example/stream.m3u8"}');
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((options, _, cancelFuture) async {
          final url = options.uri.toString();
          if (url == 'https://jav.guru/searcho/?xd=111') {
            return ResponseBody.fromString(
              '<div id="cfgbox" data-a="654" data-b="321"></div>'
              '<script>window.cfg={cid:"cfgbox",base:"/searcho/",rtype:"x",keys:["data-a","data-b"]};</script>',
              200,
            );
          }
          if (url == 'https://jav.guru/searcho/?xr=123456') {
            return ResponseBody.fromString('<iframe src="https://javclan.example/e/v209"></iframe>', 200);
          }
          if (url == 'https://javclan.example/e/v209') {
            return ResponseBody.fromString('{"hls2":"https://cdn.javclan.example/hls2.m3u8"}', 200);
          }
          if (url == 'https://voe.example/e/voe1') {
            return ResponseBody.fromString(
              '<video src="https://test-videos.co.uk/Big_Buck_Bunny.mp4"></video>'
              '<script type="application/json">["${voePayload.substring(0, 6)}@\$${voePayload.substring(6)}"]</script>',
              200,
            );
          }
          if (url == 'https://maxstream.example/e/max1') {
            return ResponseBody.fromString(
              "<script>eval(function(p,a,c,k,e,d){return p;}"
              "('0({1:\"2://3.4.5/6.7\",8:\"7227.60\"});',36,9,"
              "'setup|file|https|cdn|maxstream|example|video|m3u8|duration'.split('|')))</script>",
              200,
            );
          }
          if (url == 'https://vidara.example/e/vid1') {
            return ResponseBody.fromString('<script>fetch("/api/stream");</script>', 200);
          }
          if (url == 'https://vidara.example/api/stream' && options.method == 'POST') {
            return ResponseBody.fromString('{"streaming_url":"https://cdn.vidara.example/live.m3u8"}', 200);
          }
          if (url.contains('slow.example')) {
            final comp = Completer<ResponseBody>();
            final t = Timer(const Duration(seconds: 4), () {
              if (!comp.isCompleted) comp.complete(ResponseBody.fromString('timeout', 404));
            });
            cancelFuture?.whenComplete(() {
              t.cancel();
              if (!comp.isCompleted) {
                comp.completeError(DioException.requestCancelled(requestOptions: options, reason: 'cancelled'));
              }
            });
            return comp.future;
          }
          return ResponseBody.fromString('missing', 404);
        });

      final resolver = JavGuruStreamResolver(dio: dio);
      final javclanRes = await resolver.resolve(
        const VideoStreamLine(name: 'STREAM SB', url: 'https://jav.guru/searcho/?xd=111', isEmbed: true),
      );
      expect(javclanRes?.url, 'https://cdn.javclan.example/hls2.m3u8');

      final voeRes = await resolver.resolve(
        const VideoStreamLine(name: 'STREAM VO', url: 'https://voe.example/e/voe1', isEmbed: true),
      );
      expect(voeRes?.url, 'https://cdn.voe.example/stream.m3u8');

      final maxRes = await resolver.resolve(
        const VideoStreamLine(name: 'STREAM JK', url: 'https://maxstream.example/e/max1', isEmbed: true),
      );
      expect(maxRes?.url, 'https://cdn.maxstream.example/video.m3u8');
      expect(resolver.lookupCachedDurationSeconds('https://maxstream.example/e/max1'), 7227.60);

      final vidRes = await resolver.resolve(
        const VideoStreamLine(name: 'STREAM VI', url: 'https://vidara.example/e/vid1', isEmbed: true),
      );
      expect(vidRes?.url, 'https://cdn.vidara.example/live.m3u8');

      // Happy-Eyeballs wave resolution: wave 1 all fail -> falls back to wave 2 (index 3) and carries duration.
      final coordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => CompletedDownloadsIndex(const {}),
        readSettings: () => const AppSettingsState(defaultEngine: 'libmpv (推荐)', preferredCdnNode: 'STREAM FAIL'),
        readCdnRouter: () => CdnSmartRouter(speedTester: CdnSpeedTester(dio: dio)),
        readStreamProxy: () => LocalStreamProxy(),
        javGuruResolver: resolver,
      );
      final wave1Video = VideoItem(
        id: 'jg_wave1', title: 'Wave 1', barcode: 'W-1', author: '', viewsCount: 0, viewsLabel: '',
        publishDate: '', timestampDaysAgo: 0, duration: '', sizeLabel: '', resolution: '',
        category: 'JavGuru', tags: const [], company: '', series: '', isVip: false, posterSeed: 1,
        sourceId: 'javguru',
        namedLines: const [
          VideoStreamLine(name: 'STREAM FAIL', url: 'https://slow.example/1', isEmbed: true),
          VideoStreamLine(name: 'STREAM 2', url: 'https://dead.example/2', isEmbed: true),
          VideoStreamLine(name: 'STREAM JK', url: 'https://maxstream.example/e/max1', isEmbed: true),
        ],
      );
      final watch = Stopwatch()..start();
      final resolvedWave1 = await coordinator.resolve(videoId: 'jg_wave1', video: wave1Video);
      watch.stop();
      expect(resolvedWave1, isNotNull);
      expect(resolvedWave1!.selectedNode?.name, 'STREAM JK');
      expect(resolvedWave1.resolvedDurationSeconds, 7227.60);
      expect(watch.elapsedMilliseconds, lessThan(2000));

      final wave2Video = wave1Video.copyWith(
        id: 'jg_wave2',
        namedLines: const [
          VideoStreamLine(name: 'STREAM FAIL', url: 'https://dead.example/1', isEmbed: true),
          VideoStreamLine(name: 'STREAM 2', url: 'https://dead.example/2', isEmbed: true),
          VideoStreamLine(name: 'STREAM 3', url: 'https://dead.example/3', isEmbed: true),
          VideoStreamLine(name: 'STREAM VI', url: 'https://vidara.example/e/vid1', isEmbed: true),
        ],
      );
      final resolvedWave2 = await coordinator.resolve(videoId: 'jg_wave2', video: wave2Video);
      expect(resolvedWave2?.selectedNode?.name, 'STREAM VI');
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
        expect(find.text('Trending Touko Video'), findsOneWidget);
        expect(find.textContaining('播放 340.9K'), findsOneWidget);
        expect(find.textContaining('Yoshinaga Touko'), findsOneWidget);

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

      // Compact mobile viewport (390x844) with showOverlay == true
      await verifySwipesAtSize(const Size(390, 844), navigate: true);
      // Split tablet viewport (1024x768)
      await verifySwipesAtSize(const Size(1024, 768));

      // Bidirectional fullscreen handoff: inline -> PlayerPage -> pop PlayerFullscreenReturnPayload
      final detailNotifier = container.read(videoDetailSessionProvider(_kEmptyDurationVideo.id).notifier);
      createdKernels.first.emitDuration(const Duration(seconds: 600));
      await tester.pump();
      detailNotifier.setSpeed(1.5);
      detailNotifier.cycleAspectRatio(); // 0 -> 1 ('填充')
      detailNotifier.commitScrub(120.0);
      await tester.pump();

      await tester.tap(find.byTooltip('全屏播放'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(PlayerPage), findsOneWidget);

      const fsArgs = PlayerSessionArgs(videoId: 'jg_empty_dur');
      expect(container.read(playerSessionProvider(fsArgs)).playbackSpeed, 1.5);
      expect(container.read(playerSessionProvider(fsArgs)).aspectIndex, 1);

      // Mutate state inside fullscreen and pop back to inline
      container.read(playerSessionProvider(fsArgs).notifier).setPlaybackSpeed(2.0);
      container.read(playerSessionProvider(fsArgs).notifier).cycleAspectRatio(); // 1 -> 2 ('16:9')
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
