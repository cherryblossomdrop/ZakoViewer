import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/router/router_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/shared/widgets/player_gesture_surface.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';

const _kStoragePaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

VideoItem _makeVideo(String id, String title, String barcode, {int seed = 1}) => VideoItem(
  id: id, title: title, subtitle: '作者', duration: '10:00',
  publishDate: '2026-12-01', posterSeed: seed,
  lines: [VideoStreamLine(name: '线路 1', url: 'https://cdn.example.com/$id.mp4')],);

final _kVideos = [
  _makeVideo('vid_1', '测试视频一：第一集', 'ZAKO-001', seed: 1).copyWith(
    sections: [
      const DetailTextSection(
        title: '简介',
        content: '用于确保详情页内容高度充足，支持向下滚动并测试内嵌播放器取消吸顶效果的占位说明文本。',
      ),
      DetailMediaGridSection(
        title: '相关推荐',
        items: [
          for (var i = 2; i <= 6; i++)
            _makeVideo('vid_$i', '测试视频$i', 'ZAKO-00$i', seed: i),
        ],
      ),
    ],
  ),
  _makeVideo('vid_2', '测试视频二：第二集', 'ZAKO-002', seed: 2),
  _makeVideo('vid_3', '测试视频三：第三集', 'ZAKO-003', seed: 3),
  _makeVideo('vid_4', '测试视频四：第四集', 'ZAKO-004', seed: 4),
  _makeVideo('vid_5', '测试视频五：第五集', 'ZAKO-005', seed: 5),
  _makeVideo('vid_6', '测试视频六：第六集', 'ZAKO-006', seed: 6),
];

class _FakePlayerStream implements PlayerStream {
  @override
  Stream<int?> get width => const Stream.empty();
  @override
  Stream<int?> get height => const Stream.empty();
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<List<String>> get subtitle => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements Player {
  @override
  final PlayerState state = const PlayerState();
  @override
  final PlayerStream stream = _FakePlayerStream();
  @override
  PlatformPlayer? platform;
  @override
  Future<void> pause() async {}
  @override
  Future<void> play() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVideoController implements VideoController {
  @override
  final Player player = _FakePlayer();
  @override
  final Completer<PlatformVideoController> platform = Completer();
  @override
  final ValueNotifier<PlatformVideoController?> notifier = ValueNotifier(null);
  @override
  final ValueNotifier<int?> id = ValueNotifier(null);
  @override
  final ValueNotifier<Rect?> rect = ValueNotifier(null);
  @override
  Future<void> get waitUntilFirstFrameRendered => Future.value();
  @override
  Future<void> setSize({int? width, int? height}) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubPlayerKernel implements PlayerKernel {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _play = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _done = StreamController<bool>.broadcast();

  @override Stream<Duration> get positionStream => _pos.stream;
  @override Stream<Duration> get durationStream => _dur.stream;
  @override Stream<Duration> get bufferStream => _buf.stream;
  @override Stream<bool> get playingStream => _play.stream;
  @override Stream<bool> get bufferingStream => _buffering.stream;
  @override Stream<int?> get bufferingSpeedStream => const Stream.empty();
  @override Stream<bool> get completedStream => _done.stream;
  @override Stream<PlayerVideoSize> get videoSizeStream => const Stream.empty();
  @override VideoController? get videoController => null;
  @override
  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true, Duration? initialPosition}) async =>
      _play.add(autoPlay);
  @override Future<void> play() async => _play.add(true);
  @override Future<void> pause() async => _play.add(false);
  @override Future<void> seek(Duration position) async => _pos.add(position);
  @override Future<void> setRate(double rate) async {}
  @override Future<void> setVolume(double volumeZeroToOne) async {}
  @override Future<void> setHardwareDecoding(String hwDecMode) async {}
  @override
  Future<void> dispose() async {
    await Future.wait([_pos.close(), _dur.close(), _buf.close(), _play.close(), _buffering.close(), _done.close()]);
  }
}

class _FakeMediaBridge extends NoopMediaControlBridge {
  double _brightness = 0.5;
  double _volume = 0.5;
  @override Future<double?> getBrightness() async => _brightness;
  @override
  Future<bool> setBrightness(double value) async {
    _brightness = value.clamp(0.0, 1.0);
    return true;
  }
  @override Future<double?> getVolume() async => _volume;
  @override
  Future<void> setVolume(double value) async => _volume = value.clamp(0.0, 1.0);
}

ProviderContainer _makeContainer({
  NoopWindowBridge? windowBridge,
  List<FavoriteFolder> folders = const [
    FavoriteFolder(id: 'root', parentId: null, name: '全部收藏', createdAt: '2026-12-01'),
  ],
  List<FavoriteVideo> favorites = const [],
  List<DownloadTask> downloads = const [],
  List<VideoItem> watchLater = const [],
  bool coverBlurEnabled = false,
  PlayerKernelFactory? kernelFactory,
}) {
  return ProviderContainer(
    overrides: [
      liveNetworkModeProvider.overrideWithValue(false),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(
            settings: AppSettingsState(activeSourceId: 'mock_video', coverBlurEnabled: coverBlurEnabled),
          ),
        ),
      ),
      windowBridgeProvider.overrideWithValue(windowBridge ?? NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kStoragePaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(NoopCapabilitiesBridge()),
      platformMediaControlBridgeProvider.overrideWithValue(_FakeMediaBridge()),
      catalogRepositoryProvider.overrideWithValue(InMemoryCatalogRepository(seed: _kVideos)),
      favoritesRepositoryProvider.overrideWithValue(
        InMemoryFavoritesRepository(seedFolders: folders, seedItems: favorites),
      ),
      downloadsRepositoryProvider.overrideWithValue(InMemoryDownloadsRepository(seedTasks: downloads)),
      historyRepositoryProvider.overrideWithValue(
        InMemoryHistoryRepository(
          seedEntries: const [],
          seedWatchLaterIds: [for (final v in watchLater) v.id],
          seedSearchHistory: const [],
        ),
      ),
      if (kernelFactory != null) playerKernelFactoryProvider.overrideWithValue(kernelFactory),
    ],
  );
}

Widget _wrapRouterApp(ProviderContainer container) {
  final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.dark);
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

Future<void> _pumpDetailActions(
  WidgetTester tester,
  ProviderContainer container,
  VideoItem video,
) async {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
  );
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: scheme,
    visualStyle: AppVisualStyle.material3,
    supportsNativeWindowEffects: false,
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: theme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: DetailInfoAndActionsSection(video: video),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('Batch Fix 2 regressions', () {
    testWidgets(
      '1. Pausing with coverBlurEnabled=true keeps Video surface unblurred',
      (tester) async {
        final fakeController = _FakeVideoController();
        addTearDown(() {
          fakeController.notifier.dispose();
          fakeController.id.dispose();
          fakeController.rect.dispose();
        });

        final scheme = AppThemeBuilder.resolveColorScheme(
          brightness: Brightness.dark,
        );
        final theme = AppThemeBuilder.buildMaterialTheme(
          colorScheme: scheme,
          visualStyle: AppVisualStyle.material3,
          supportsNativeWindowEffects: false,
        );

        Widget buildCanvas({
          required bool isPlaying,
          required VideoController? controller,
        }) {
          return MaterialApp(
            theme: theme,
            home: Scaffold(
              body: SizedBox(
                width: 320,
                height: 180,
                child: PlayerViewportCanvas(
                  aspectRatio: 16 / 9,
                  brightness: 0.72,
                  isPlaying: isPlaying,
                  videoId: 'vid_1',
                  video: _kVideos.first,
                  isLocalPlayback: true,
                  localPath: './data/cache/v1.mp4',
                  opaqueBlack: Colors.black,
                  videoController: controller,
                  coverBlurEnabled: true,
                ),
              ),
            ),
          );
        }

        // Playing with active controller -> Video mounted, no ImageFiltered blur.
        await tester.pumpWidget(
          buildCanvas(isPlaying: true, controller: fakeController),
        );
        await tester.pump();
        expect(find.byType(Video), findsOneWidget);
        expect(find.byType(ImageFiltered), findsNothing);

        // Paused with active controller + coverBlurEnabled=true -> Video remains mounted & unblurred.
        await tester.pumpWidget(
          buildCanvas(isPlaying: false, controller: fakeController),
        );
        await tester.pump();
        expect(find.byType(Video), findsOneWidget);
        expect(find.byType(ImageFiltered), findsNothing);

        // Null controller fallback with coverBlurEnabled=true -> cover fallback is blurred.
        await tester.pumpWidget(
          buildCanvas(isPlaying: false, controller: null),
        );
        await tester.pump();
        expect(find.byType(Video), findsNothing);
        expect(find.byType(ImageFiltered), findsOneWidget);
      },
    );

    testWidgets(
      '2. Detail inline player unpins on scroll and isolates inside-card vertical gestures',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);

        final container = _makeContainer(kernelFactory: _StubPlayerKernel.new);
        addTearDown(container.dispose);

        await tester.pumpWidget(_wrapRouterApp(container));
        await tester.pumpAndSettle();

        container.read(appRouterProvider).go('/video/vid_1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final playerFinder = find.byType(DetailInlinePlayerSection);
        final scrollFinder = find.descendant(
          of: find.byType(VideoDetailPage),
          matching: find.byType(CustomScrollView),
        );
        final initialRect = tester.getRect(playerFinder);
        expect(initialRect.top, greaterThanOrEqualTo(0.0));

        // Vertical swipe inside left side of player -> adjusts brightness, keeps page scroll at 0.
        final gestureRect = tester.getRect(find.byType(PlayerGestureSurface));
        const vid1Args = PlayerSessionArgs(videoId: 'vid_1');
        final beforeBrightness =
            container.read(playerSessionProvider(vid1Args)).brightness;
        final insideDrag = await tester.startGesture(
          Offset(
            gestureRect.left + gestureRect.width * 0.25,
            gestureRect.center.dy,
          ),
          kind: PointerDeviceKind.touch,
        );
        await insideDrag.moveBy(const Offset(0, -25));
        await tester.pump();
        await insideDrag.moveBy(const Offset(0, -35));
        await tester.pump();
        await insideDrag.up();
        await tester.pump();

        expect(
          container.read(playerSessionProvider(vid1Args)).brightness,
          greaterThan(beforeBrightness),
        );
        final scrollableState = tester.state<ScrollableState>(
          find.descendant(of: scrollFinder, matching: find.byType(Scrollable)).first,
        );
        expect(scrollableState.position.pixels, 0.0);

        // Vertical drag starting OUTSIDE player card -> scrolls the detail page and unpins player!
        final outsideStart = Offset(
          gestureRect.center.dx,
          gestureRect.bottom + 220,
        );
        await tester.dragFrom(outsideStart, const Offset(0, -140));
        await tester.pump(const Duration(milliseconds: 50));

        expect(scrollableState.position.pixels, greaterThan(80.0));
        expect(tester.getRect(playerFinder).top, lessThan(0.0));

        await tester.dragFrom(outsideStart, const Offset(0, -160));
        await tester.pump(const Duration(milliseconds: 50));
        expect(scrollableState.position.pixels, greaterThan(220.0));
        expect(playerFinder, findsNothing);

        // Verify wide split layout (>= 840dp) also keeps left column unpinned inside CustomScrollView.
        tester.view.physicalSize = const Size(1024, 520);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(scrollFinder, findsNWidgets(2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
      },
    );

    testWidgets(
      '3. Orientation button adapts to platform, hides absent neighbors, switches prev/next, and fits 360x540',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view.devicePixelRatio = 1.0;

        // 3a. Desktop bridge hides rotate button; middle item shows both skip buttons & fits 360x540.
        tester.view.physicalSize = const Size(360, 540);
        final desktopBridge = NoopWindowBridge()
          ..supportsOrientationOverride = false;
        final desktopContainer = _makeContainer(
          windowBridge: desktopBridge,
          kernelFactory: _StubPlayerKernel.new,
        );
        addTearDown(desktopContainer.dispose);
        desktopContainer.read(playbackQueueProvider.notifier).setVideoIds(
          'test_list',
          ['vid_1', 'vid_2', 'vid_3'],
        );

        await tester.pumpWidget(_wrapRouterApp(desktopContainer));
        await tester.pumpAndSettle();

        desktopContainer.read(appRouterProvider).go('/video/vid_1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // First item: previous hidden, next visible, rotate hidden on desktop.
        expect(find.byTooltip('上一个视频'), findsNothing);
        expect(find.byTooltip('下一个视频'), findsOneWidget);
        expect(find.byTooltip('旋转屏幕'), findsNothing);

        // Tap next -> switches detail page to vid_2 where both prev & next show.
        await tester.tap(find.byTooltip('下一个视频'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('测试视频二：第二集'), findsWidgets);
        expect(find.byTooltip('上一个视频'), findsOneWidget);
        expect(find.byTooltip('下一个视频'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));

        // 3b. Mobile inline player hides rotate button, while fullscreen preserves rotate & restores portrait on exit.
        tester.view.physicalSize = const Size(390, 844);
        final mobileBridge = NoopWindowBridge()
          ..supportsOrientationOverride = true;
        final mobileContainer = _makeContainer(
          windowBridge: mobileBridge,
          kernelFactory: _StubPlayerKernel.new,
        );
        addTearDown(mobileContainer.dispose);
        mobileContainer.read(playbackQueueProvider.notifier).setVideoIds(
          'test_list',
          ['vid_1', 'vid_2', 'vid_3'],
        );

        await tester.pumpWidget(_wrapRouterApp(mobileContainer));
        await tester.pumpAndSettle();

        mobileContainer.read(appRouterProvider).go('/video/vid_2');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byTooltip('旋转屏幕'), findsNothing);
        expect(find.byTooltip('上一个视频'), findsOneWidget);
        expect(find.byTooltip('下一个视频'), findsOneWidget);

        // Enter fullscreen -> rotate button is shown and toggles orientation, prev/next switch to vid_3.
        await tester.tap(find.byTooltip('全屏播放'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final playerPage = find.byType(PlayerPage);
        expect(playerPage, findsOneWidget);
        final fullscreenRotate = find.descendant(
          of: playerPage,
          matching: find.byTooltip('旋转屏幕'),
        );
        expect(fullscreenRotate, findsOneWidget);
        await tester.tap(fullscreenRotate);
        await tester.pump();
        expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.portrait);
        await tester.tap(fullscreenRotate);
        await tester.pump();
        expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.landscape);

        await tester.tap(
          find.descendant(of: playerPage, matching: find.byTooltip('下一个视频')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.descendant(of: playerPage, matching: find.text('测试视频三：第三集')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: playerPage, matching: find.byTooltip('上一个视频')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: playerPage, matching: find.byTooltip('下一个视频')),
          findsNothing,
        );

        // Pop fullscreen -> restores portrait briefly then unlocks to free rotation & syncs detail page to vid_3.
        await tester.tap(
          find.descendant(of: playerPage, matching: find.byTooltip('退出播放')),
        );
        await tester.pump();
        expect(mobileBridge.lastOrientationMode, ScreenOrientationMode.portrait);
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          mobileBridge.lastOrientationMode,
          ScreenOrientationMode.systemDefault,
        );
        expect(
          mobileBridge.orientationHistory.sublist(
            mobileBridge.orientationHistory.length - 3,
          ),
          [
            ScreenOrientationMode.landscape,
            ScreenOrientationMode.portrait,
            ScreenOrientationMode.systemDefault,
          ],
        );
        expect(find.byType(VideoDetailPage), findsOneWidget);
        expect(find.text('测试视频三：第三集'), findsWidgets);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
      },
    );

    testWidgets(
      '4. Detail action buttons toggle 4-char labels & solid/outline icons without coloring button containers',
      (tester) async {
        Future<void> verifyForStyle(AppVisualStyle style) async {
          final icons = AppIcons.forStyle(style);
          final scheme = AppThemeBuilder.resolveColorScheme(
            brightness: Brightness.light,
          );
          final theme = AppThemeBuilder.buildMaterialTheme(
            colorScheme: scheme,
            visualStyle: style,
            supportsNativeWindowEffects: false,
          );

          Future<void> pumpActions(ProviderContainer container) async {
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  theme: theme,
                  home: Scaffold(
                    body: SingleChildScrollView(
                      child: DetailInfoAndActionsSection(video: _kVideos.first),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          void expectCleanContainer(String label, AppTokens tokens) {
            final card = tester.widget<ZakoCard>(
              find.ancestor(of: find.text(label), matching: find.byType(ZakoCard)).first,
            );
            expect(card.selected, isFalse);
            expect(card.backgroundColor, tokens.controlFillColor);
            expect(card.borderColor, tokens.borderColor);
          }

          final inactiveContainer = _makeContainer();
          addTearDown(inactiveContainer.dispose);
          await pumpActions(inactiveContainer);

          expect(find.text('加入收藏'), findsOneWidget);
          expect(find.text('离线下载'), findsOneWidget);
          expect(find.text('稍后再看'), findsOneWidget);
          expect(find.text('暗号分享'), findsOneWidget);
          expect(find.byIcon(icons.favorites), findsOneWidget);
          expect(find.byIcon(icons.downloadOffline), findsOneWidget);
          expect(find.byIcon(icons.watchLater), findsOneWidget);
          expect(icons.downloadOffline, isNot(icons.downloadDone));

          final tokens = AppTokens.of(tester.element(find.text('加入收藏')));
          expectCleanContainer('加入收藏', tokens);

          final downloadingContainer = _makeContainer(
            favorites: const [
              FavoriteVideo(id: 'fav_1', folderId: 'root', videoId: 'vid_1', customTitle: '测试视频一', addedAt: '2026-12-01'),
            ],
            downloads: const [
              DownloadTask(
                videoId: 'vid_1', title: '测试视频一', duration: '10:00', sizeLabel: '120 MB',
                savePath: './data/cache/v1.mp4', resolution: '1080P', progress: 0.45,
                speedLabel: '4.2 MB/s', isCompleted: false, isPaused: false, posterSeed: 1,
              ),
            ],
            watchLater: [_kVideos.first],
          );
          addTearDown(downloadingContainer.dispose);
          await pumpActions(downloadingContainer);

          expect(find.text('已加收藏'), findsOneWidget);
          expect(find.text('正在下载'), findsOneWidget);
          expect(find.text('已加待看'), findsOneWidget);
          expect(find.byIcon(icons.favoritesSelected), findsOneWidget);
          expect(find.byIcon(icons.downloading), findsOneWidget);
          expect(find.byIcon(icons.watchLaterSelected), findsOneWidget);
          for (final label in ['已加收藏', '正在下载', '已加待看']) {
            expectCleanContainer(label, tokens);
          }

          // Completed label requires the physical file to actually exist.
          final completedDir = Directory.systemTemp.createTempSync('zako_done_');
          addTearDown(() => completedDir.deleteSync(recursive: true));
          final completedFile = File('${completedDir.path}/v1.mp4')
            ..writeAsBytesSync(const [0]);
          final completedContainer = _makeContainer(
            downloads: [
              DownloadTask(
                videoId: 'vid_1', title: '测试视频一', duration: '10:00', sizeLabel: '120 MB',
                savePath: completedFile.path, resolution: '1080P', progress: 1.0,
                speedLabel: '已完成', isCompleted: true, isPaused: false, posterSeed: 1,
              ),
            ],
          );
          addTearDown(completedContainer.dispose);
          await pumpActions(completedContainer);

          expect(find.text('已经下载'), findsOneWidget);
          expect(find.byIcon(icons.downloadDone), findsOneWidget);
          expectCleanContainer('已经下载', tokens);
        }

        await verifyForStyle(AppVisualStyle.material3);
        await verifyForStyle(AppVisualStyle.fluentMica);
      },
    );

    testWidgets(
      '4b. Completed record with missing file shows 重新下载 and re-enqueues preserving metadata and sourceId',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('zako_missing_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final container = _makeContainer(
          downloads: [
            DownloadTask(
              videoId: 'vid_1', title: '旧标题', duration: '09:00',
              sizeLabel: '120 MB', savePath: '${dir.path}/gone.mp4',
              resolution: '720P', quality: '720P', progress: 1.0,
              speedLabel: '已完成', isCompleted: true, isPaused: false,
              posterSeed: 7, coverUrl: 'https://cdn.example.com/cover.jpg',
              author: '旧作者', viewsLabel: '1万次播放', totalBytes: 123456,
              downloadedBytes: 123456, status: 'COMPLETED',
              cdnUrls: const ['https://cdn.example.com/vid_1.mp4'],
              sourceId: 'src_keep',
            ),
          ],
        );
        addTearDown(container.dispose);
        final video = _kVideos.first.copyWith(subtitle: '', coverUrl: '');
        await _pumpDetailActions(tester, container, video);

        expect(find.text('重新下载'), findsOneWidget);
        expect(find.text('已经下载'), findsNothing);
        await tester.tap(find.text('重新下载'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('该视频已下载完成'), findsNothing);
        expect(find.text('开始下载'), findsOneWidget);
        await tester.tap(find.text('开始下载'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final tasks = container.read(downloadsStoreProvider).tasks;
        expect(tasks, hasLength(1));
        expect(tasks.single.isCompleted, isFalse);
        expect(tasks.single.sourceId, 'src_keep');
        expect(tasks.single.quality, '720P');
        expect(tasks.single.coverUrl, 'https://cdn.example.com/cover.jpg');
        expect(tasks.single.author, '旧作者');
        expect(tasks.single.totalBytes, 123456);
        expect(find.text('正在下载'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
      },
    );

    testWidgets(
      '4c. Completed record with intact file still shows 已经下载 and does not re-enqueue',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('zako_intact_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/kept.mp4')..writeAsBytesSync(const [0]);
        final container = _makeContainer(
          downloads: [
            DownloadTask(
              videoId: 'vid_1', title: '测试视频一', duration: '10:00',
              sizeLabel: '120 MB', savePath: file.path, resolution: '1080P',
              progress: 1.0, speedLabel: '已完成', isCompleted: true,
              isPaused: false, posterSeed: 1, status: 'COMPLETED',
              sourceId: 'src_keep',
            ),
          ],
        );
        addTearDown(container.dispose);
        await _pumpDetailActions(tester, container, _kVideos.first);

        expect(find.text('已经下载'), findsOneWidget);
        expect(find.text('重新下载'), findsNothing);
        await tester.tap(find.text('已经下载'));
        await tester.pump();
        expect(find.text('该视频已下载完成'), findsOneWidget);
        expect(find.text('开始下载'), findsNothing);
        final tasks = container.read(downloadsStoreProvider).tasks;
        expect(tasks, hasLength(1));
        expect(tasks.single.isCompleted, isTrue);
        expect(tasks.single.savePath, file.path);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
      },
    );

    test(
      '4d. addDownload replaces alias-ID completed record whose file is missing',
      () {
        final dir = Directory.systemTemp.createTempSync('zako_alias_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final container = _makeContainer(
          downloads: [
            DownloadTask(
              videoId: 'vid_1_alias', title: '旧标题', duration: '09:00',
              sizeLabel: '120 MB', savePath: '${dir.path}/gone.mp4',
              resolution: '720P', quality: '720P', progress: 1.0,
              speedLabel: '已完成', isCompleted: true, isPaused: false,
              posterSeed: 7, status: 'COMPLETED', sourceId: 'src_keep',
            ),
          ],
        );
        addTearDown(container.dispose);
        container
            .read(videoIdAliasIndexProvider.notifier)
            .registerAlias(
              requestedId: 'vid_1_alias',
              canonicalId: 'vid_1',
              sourceId: 'src_keep',
            );
        container
            .read(downloadsStoreProvider.notifier)
            .addDownload(_kVideos.first);
        final tasks = container.read(downloadsStoreProvider).tasks;
        expect(tasks, hasLength(1));
        expect(tasks.single.videoId, 'vid_1');
        expect(tasks.single.isCompleted, isFalse);
        expect(tasks.single.sourceId, 'src_keep');
      },
    );

    testWidgets(
      '5. Tablet fullscreen exit unlocks straight to systemDefault; phone direct exit unlocks after brief portrait restore with generation guard',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view.devicePixelRatio = 1.0;

        // 5a. Tablet (1280x800, shortestSide=800 >= 600) from VideoDetailPage -> PlayerPage -> exit.
        tester.view.physicalSize = const Size(1280, 800);
        final tabletBridge = NoopWindowBridge()..supportsOrientationOverride = true;
        final tabletContainer = _makeContainer(
          windowBridge: tabletBridge,
          kernelFactory: _StubPlayerKernel.new,
        );
        addTearDown(tabletContainer.dispose);

        await tester.pumpWidget(_wrapRouterApp(tabletContainer));
        await tester.pumpAndSettle();
        tabletContainer.read(appRouterProvider).go('/video/vid_1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.byTooltip('全屏播放'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(tabletBridge.lastOrientationMode, ScreenOrientationMode.landscape);
        tabletBridge.orientationHistory.clear();

        await tester.tap(
          find.descendant(
            of: find.byType(PlayerPage),
            matching: find.byTooltip('退出播放'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tabletBridge.orientationHistory, contains(ScreenOrientationMode.systemDefault));
        expect(tabletBridge.orientationHistory, isNot(contains(ScreenOrientationMode.portrait)));
        expect(tabletBridge.lastOrientationMode, ScreenOrientationMode.systemDefault);

        // 5b. Tablet direct entry (/downloads -> /player/:id -> exit, no detail page).
        tabletContainer.read(appRouterProvider).go('/downloads');
        await tester.pumpAndSettle();
        tabletBridge.orientationHistory.clear();
        tabletContainer.read(appRouterProvider).push('/player/vid_1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(tabletBridge.lastOrientationMode, ScreenOrientationMode.landscape);
        tabletBridge.orientationHistory.clear();

        await tester.tap(
          find.descendant(
            of: find.byType(PlayerPage),
            matching: find.byTooltip('退出播放'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tabletBridge.orientationHistory, [ScreenOrientationMode.systemDefault]);
        expect(tabletBridge.lastOrientationMode, ScreenOrientationMode.systemDefault);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));

        // 5c. Phone (390x844, shortestSide < 600) direct exit (no detail page): portrait -> systemDefault.
        tester.view.physicalSize = const Size(390, 844);
        final phoneBridge = NoopWindowBridge()..supportsOrientationOverride = true;
        final phoneContainer = _makeContainer(
          windowBridge: phoneBridge,
          kernelFactory: _StubPlayerKernel.new,
        );
        addTearDown(phoneContainer.dispose);

        await tester.pumpWidget(_wrapRouterApp(phoneContainer));
        await tester.pumpAndSettle();
        phoneContainer.read(appRouterProvider).go('/downloads');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        phoneContainer.read(appRouterProvider).push('/player/vid_1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(phoneBridge.lastOrientationMode, ScreenOrientationMode.landscape);
        phoneBridge.orientationHistory.clear();

        await tester.tap(
          find.descendant(
            of: find.byType(PlayerPage),
            matching: find.byTooltip('退出播放'),
          ),
        );
        await tester.pump();
        expect(phoneBridge.lastOrientationMode, ScreenOrientationMode.portrait);
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          phoneBridge.orientationHistory,
          [ScreenOrientationMode.portrait, ScreenOrientationMode.systemDefault],
        );

        // 5d. Rapid re-entry within <400ms cancels stale unlock timer (generation guard).
        phoneBridge.orientationHistory.clear();
        phoneContainer.read(appRouterProvider).push('/player/vid_2');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(
          find.descendant(
            of: find.byType(PlayerPage),
            matching: find.byTooltip('退出播放'),
          ),
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(phoneBridge.lastOrientationMode, ScreenOrientationMode.portrait);
        phoneContainer.read(appRouterProvider).push('/player/vid_3');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
        expect(phoneBridge.lastOrientationMode, ScreenOrientationMode.landscape);

        // 5e. Phone entered in landscape (844x390) unlocks straight to systemDefault without forcing portrait.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
        tester.view.physicalSize = const Size(844, 390);
        final landPhoneBridge = NoopWindowBridge()..supportsOrientationOverride = true;
        final landPhoneContainer = _makeContainer(
          windowBridge: landPhoneBridge,
          kernelFactory: _StubPlayerKernel.new,
        );
        addTearDown(landPhoneContainer.dispose);
        await tester.pumpWidget(_wrapRouterApp(landPhoneContainer));
        await tester.pumpAndSettle();
        landPhoneContainer.read(appRouterProvider).go('/downloads');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        landPhoneContainer.read(appRouterProvider).push('/player/vid_1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        landPhoneBridge.orientationHistory.clear();
        await tester.tap(
          find.descendant(
            of: find.byType(PlayerPage),
            matching: find.byTooltip('退出播放'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(landPhoneBridge.orientationHistory, [ScreenOrientationMode.systemDefault]);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
      },
    );
  });
}
