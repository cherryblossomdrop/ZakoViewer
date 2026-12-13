import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/platform/platform_capabilities_bridge.dart';
import 'package:zako_viewer/core/platform/platform_media_control_bridge.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/theme/app_icons.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_tokens.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/shared/widgets/zako_glass_surface.dart';

class _StubPlayerKernel implements PlayerKernel {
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
  Stream<bool> get completedStream => _done.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => const Stream.empty();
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
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async {
    await Future.wait([_pos.close(), _dur.close(), _buf.close(), _play.close(), _buffering.close(), _done.close()]);
  }
}

const _kStoragePaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

const _kVipWithDays = VideoItem(
  id: 'vip_5d', title: 'VIP 抢先看测试视频（含解锁天数）', barcode: 'VIP-005',
  author: 'ZakoLab', viewsCount: 2500, viewsLabel: '2.5K', publishDate: '2026-12-08',
  timestampDaysAgo: 0, duration: '12:00', sizeLabel: '在线流媒体', resolution: '1080P',
  category: '推荐', tags: ['VIP'], company: 'Zako', series: 'VIP',
  isVip: true, vipUnlockDays: 5, posterSeed: 1,
);

const _kVipWithoutDays = VideoItem(
  id: 'vip_no_days', title: 'VIP 抢先看测试视频（无天数）', barcode: 'VIP-000',
  author: 'ZakoLab', viewsCount: 1500, viewsLabel: '1.5K', publishDate: '2026-12-08',
  timestampDaysAgo: 0, duration: '10:00', sizeLabel: '在线流媒体', resolution: '1080P',
  category: '推荐', tags: ['VIP'], company: 'Zako', series: 'VIP',
  isVip: true, vipUnlockDays: null, posterSeed: 2,
);

const _kFailedRegularVideo = VideoItem(
  id: 'reg_fail', title: '普通视频（线路为空触发失败）', barcode: 'REG-404',
  author: 'ZakoLab', viewsCount: 800, viewsLabel: '800', publishDate: '2026-12-08',
  timestampDaysAgo: 0, duration: '08:00', sizeLabel: '在线流媒体', resolution: '1080P',
  category: '推荐', tags: [], company: 'Zako', series: 'Regular',
  isVip: false, posterSeed: 3,
);

const _kPlayableVideo = VideoItem(
  id: 'play_ok', title: '正常可播放视频', barcode: 'OK-214',
  author: 'ZakoLab', viewsCount: 1200, viewsLabel: '1.2K', publishDate: '2026-12-08',
  timestampDaysAgo: 0, duration: '09:00', sizeLabel: '在线流媒体', resolution: '1080P',
  category: '推荐', tags: [], company: 'Zako', series: 'Ok',
  isVip: false, posterSeed: 4, mp4Lines: ['https://cdn.example.com/ok.mp4'],
);

ProviderContainer _makeContainer({
  List<VideoItem> seed = const [],
  PlayerKernelFactory? kernelFactory,
  AppVisualStyle style = AppVisualStyle.material3,
}) {
  return ProviderContainer(
    overrides: [
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kStoragePaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(NoopCapabilitiesBridge()),
      platformMediaControlBridgeProvider.overrideWithValue(
        NoopMediaControlBridge(brightnessSupported: true),
      ),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(
            visualStyle: style,
            settings: const AppSettingsState(autoCdnRoute: false),
          ),
        ),
      ),
      catalogRepositoryProvider.overrideWithValue(InMemoryCatalogRepository(seed: seed)),
      historyRepositoryProvider.overrideWithValue(InMemoryHistoryRepository()),
      if (kernelFactory != null)
        playerKernelFactoryProvider.overrideWithValue(kernelFactory),
    ],
  );
}

Widget _wrapThemed({
  required AppVisualStyle style,
  required Brightness brightness,
  required Widget child,
  ProviderContainer? container,
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: brightness,
    visualStyle: style,
  );
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: scheme,
    visualStyle: style,
    supportsNativeWindowEffects: false,
  );
  final app = MaterialApp(theme: theme, home: Scaffold(body: child));
  if (container != null) {
    return UncontrolledProviderScope(container: container, child: app);
  }
  return app;
}

void _expectNoBordersInside(WidgetTester tester, Finder scope) {
  expect(
    find.descendant(of: scope, matching: find.byType(ZakoGlassSurface)),
    findsNothing,
  );
  for (final element in find.descendant(of: scope, matching: find.byType(DecoratedBox)).evaluate()) {
    final widget = element.widget as DecoratedBox;
    final dec = widget.decoration;
    if (dec is BoxDecoration) {
      expect(dec.border, isNull, reason: 'Unexpected Border on $dec');
    }
  }
  for (final element in find.descendant(of: scope, matching: find.byType(Container)).evaluate()) {
    final widget = element.widget as Container;
    final dec = widget.decoration;
    if (dec is BoxDecoration) {
      expect(dec.border, isNull, reason: 'Unexpected Border on Container $dec');
    }
  }
}

void _expectNeutralGrayscale(Color color) {
  final argb = color.toARGB32();
  final r = (argb >> 16) & 0xFF;
  final g = (argb >> 8) & 0xFF;
  final b = argb & 0xFF;
  expect(r, g);
  expect(g, b);
}

Future<void> _drainTimers(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  group('1. Borderless Lightweight Transient Gesture HUD & SpeedBadge', () {
    for (final style in AppVisualStyle.values) {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        testWidgets(
          'HUD kinds & SpeedBadge are borderless and layered properly (${style.name}, ${brightness.name})',
          (tester) async {
            final icons = AppIcons.forStyle(style);
            final kinds = <(PlayerHudKind, IconData, String, double?)>[
              (PlayerHudKind.play, icons.pause, '继续播放', null),
              (PlayerHudKind.pause, icons.play, '已暂停', null),
              (PlayerHudKind.seek, icons.play, '+10s · 01:10 / 10:00', 0.12),
              (PlayerHudKind.brightness, icons.brightness, '亮度 80%', 0.8),
              (PlayerHudKind.volume, icons.volume, '音量 65%', 0.65),
              (PlayerHudKind.speedBoost, icons.speed, '2.0x 倍速播放中', null),
              (PlayerHudKind.lock, icons.lock, '屏幕已锁定', null),
            ];

            for (final (kind, icon, label, progress) in kinds) {
              await tester.pumpWidget(
                _wrapThemed(
                  style: style,
                  brightness: brightness,
                  child: SizedBox(
                    width: 640,
                    height: 360,
                    child: Stack(
                      children: [
                        GestureHudOverlay(
                          kind: kind,
                          icon: icon,
                          label: label,
                          progress: progress,
                          topBarVisible: kind == PlayerHudKind.speedBoost,
                        ),
                        SpeedBadge(speed: 1.5, onTap: () {}),
                      ],
                    ),
                  ),
                ),
              );
              await tester.pump();

              final hudFinder = find.byType(GestureHudOverlay);
              expect(hudFinder, findsOneWidget);
              _expectNoBordersInside(tester, hudFinder);
              _expectNoBordersInside(tester, find.byType(SpeedBadge));
              expect(find.text(label), findsOneWidget);

              if (kind == PlayerHudKind.play || kind == PlayerHudKind.pause) {
                final circleDecorated = find.descendant(
                  of: hudFinder,
                  matching: find.byWidgetPredicate(
                    (w) =>
                        w is DecoratedBox &&
                        w.decoration is BoxDecoration &&
                        (w.decoration as BoxDecoration).shape == BoxShape.circle,
                  ),
                );
                expect(circleDecorated, findsOneWidget);
              }

              if (kind == PlayerHudKind.speedBoost) {
                final hudRect = tester.getRect(hudFinder);
                final pillRect = tester.getRect(find.text(label));
                expect(pillRect.center.dy, lessThan(hudRect.center.dy));
                expect((pillRect.center.dx - hudRect.center.dx).abs(), lessThan(40));
              }
            }
          },
        );
      }
    }

    testWidgets('Long-press speed badge renders top-center in inline & fullscreen players', (tester) async {
      final container = _makeContainer(
        seed: const [_kPlayableVideo],
        kernelFactory: _StubPlayerKernel.new,
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrapThemed(
          style: AppVisualStyle.fluentAcrylic,
          brightness: Brightness.dark,
          container: container,
          child: const Center(
            child: SizedBox(
              width: 640,
              child: DetailInlinePlayerSection(video: _kPlayableVideo),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      final rect = tester.getRect(find.byType(DetailInlinePlayerSection));
      final hold = await tester.startGesture(rect.center, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('2.0x 倍速播放中'), findsOneWidget);
      final badgeRect = tester.getRect(find.text('2.0x 倍速播放中'));
      expect(badgeRect.center.dy, lessThan(rect.center.dy));
      await hold.up();
      await tester.pump();

      await tester.pumpWidget(
        _wrapThemed(
          style: AppVisualStyle.fluentAcrylic,
          brightness: Brightness.dark,
          container: container,
          child: const SizedBox(
            width: 800,
            height: 450,
            child: PlayerPage(videoId: 'play_ok'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      final fsRect = tester.getRect(find.byType(PlayerPage));
      final fsHold = await tester.startGesture(fsRect.center, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('2.0x 倍速播放中'), findsOneWidget);
      final fsBadgeRect = tester.getRect(find.text('2.0x 倍速播放中'));
      expect(fsBadgeRect.center.dy, lessThan(fsRect.center.dy));
      await fsHold.up();
      await tester.pump();

      await _drainTimers(tester);
    });
  });

  group('2. CosAV VIP Unlock Days Parsing', () {
    test('extracts positive days from message, explicit field, or future date; never returns 0', () {
      final now = DateTime(2026, 12, 8, 12, 0);

      final itemFromMsg = CosVideoItem.fromJson({
        'id': 'c1',
        'title': 'VIP Msg',
        'is_exclusive': 1,
        'can_play': 0,
        'can_play_msg': 'VIP抢先看，3天后解锁',
      }).toVideoItem();
      expect(itemFromMsg.isVip, isTrue);
      expect(itemFromMsg.vipUnlockDays, 3);

      final itemFromExplicitField = CosVideoItem.fromJson({
        'id': 'c2',
        'title': 'VIP Explicit',
        'is_exclusive': 1,
        'can_play': 0,
        'unlock_days': '7',
        'can_play_msg': 'VIP专享',
      }).toVideoItem();
      expect(itemFromExplicitField.isVip, isTrue);
      expect(itemFromExplicitField.vipUnlockDays, 7);

      expect(
        parseCosVipUnlockDays(
          canPlayMsg: 'VIP专享，2026-12-15 解锁',
          now: now,
        ),
        7,
      );
      expect(
        parseCosVipUnlockDays(
          unlockTimeRaw: DateTime(2026, 12, 10, 18, 0).millisecondsSinceEpoch,
          now: now,
        ),
        3,
      );
      expect(parseCosVipUnlockDays(canPlayMsg: '0天后解锁', now: now), isNull);
      expect(parseCosVipUnlockDays(unlockDaysRaw: 0, now: now), isNull);
      expect(parseCosVipUnlockDays(canPlayMsg: 'VIP专享，开通后可看', now: now), isNull);
      expect(parseCosVipUnlockDays(canPlayMsg: '2026-12-01 已过期', now: now), isNull);

      final playableItem = CosVideoItem.fromJson({
        'id': 'c3',
        'title': 'Playable',
        'is_exclusive': 1,
        'can_play': 1,
        'video_url': ['https://cdn.example.com/c3.m3u8'],
      }).toVideoItem();
      expect(playableItem.isVip, isFalse);
      expect(playableItem.vipUnlockDays, isNull);
    });
  });

  group('3. Borderless Full-Bleed Player Status Overlay (VIP & Error)', () {
    for (final style in AppVisualStyle.values) {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        testWidgets(
          'VIP locked & normal failure render cleanly without rectangular card (${style.name}, ${brightness.name})',
          (tester) async {
            var retryCount = 0;

            await tester.pumpWidget(
              _wrapThemed(
                style: style,
                brightness: brightness,
                child: SizedBox(
                  width: 360,
                  height: 202,
                  child: Builder(
                    builder: (context) => PlayerViewportCanvas(
                      aspectRatio: 16 / 9,
                      brightness: 0.72,
                      isPlaying: false,
                      videoId: _kVipWithDays.id,
                      video: _kVipWithDays,
                      isLocalPlayback: false,
                      localPath: '',
                      opaqueBlack: AppTokens.of(context).badgeBgColor.withValues(alpha: 1.0),
                      isVipLocked: true,
                      vipUnlockDays: 5,
                      onRetry: () => retryCount++,
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
            expect(find.text('VIP 抢先看视频'), findsOneWidget);
            expect(find.text('5 天后解锁观看'), findsOneWidget);
            expect(find.text('重新检测'), findsOneWidget);
            expect(find.textContaining('当前线路解析失败'), findsNothing);
            _expectNoBordersInside(tester, find.byType(PlayerViewportCanvas));

            await tester.tap(find.text('重新检测'));
            await tester.pump();
            expect(retryCount, 1);

            if (style != AppVisualStyle.material3) {
              final tokens = AppTokens.of(tester.element(find.byType(PlayerViewportCanvas)));
              _expectNeutralGrayscale(tokens.badgeBgColor);
              _expectNeutralGrayscale(tokens.badgeFgColor);
            }

            // Fallback when vipUnlockDays is null: never show "0 天后"
            await tester.pumpWidget(
              _wrapThemed(
                style: style,
                brightness: brightness,
                child: SizedBox(
                  width: 320,
                  height: 180,
                  child: PlayerViewportCanvas(
                    aspectRatio: 16 / 9,
                    brightness: 0.72,
                    isPlaying: false,
                    videoId: _kVipWithoutDays.id,
                    video: _kVipWithoutDays,
                    isLocalPlayback: false,
                    localPath: '',
                    opaqueBlack: const Color(0xFF141414),
                    isVipLocked: true,
                    vipUnlockDays: null,
                    onRetry: () => retryCount++,
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
            expect(find.text('VIP 抢先看视频'), findsOneWidget);
            expect(find.text('暂未开放免费观看'), findsOneWidget);
            expect(find.textContaining('0 天后'), findsNothing);

            // Normal stream failure state
            await tester.pumpWidget(
              _wrapThemed(
                style: style,
                brightness: brightness,
                child: SizedBox(
                  width: 360,
                  height: 202,
                  child: PlayerViewportCanvas(
                    aspectRatio: 16 / 9,
                    brightness: 0.72,
                    isPlaying: false,
                    videoId: _kFailedRegularVideo.id,
                    video: _kFailedRegularVideo,
                    isLocalPlayback: false,
                    localPath: '',
                    opaqueBlack: const Color(0xFF141414),
                    playbackError: '当前线路解析失败，请切换节点或重试',
                    onRetry: () => retryCount++,
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
            expect(find.text('当前线路解析失败，请切换节点或重试'), findsOneWidget);
            expect(find.text('重试加载'), findsOneWidget);
            _expectNoBordersInside(tester, find.byType(PlayerViewportCanvas));
          },
        );
      }
    }

    testWidgets('Inline & fullscreen notifiers classify VIP locked vs normal failure cleanly', (tester) async {
      final container = _makeContainer(
        seed: const [_kVipWithDays, _kVipWithoutDays, _kFailedRegularVideo],
        kernelFactory: _StubPlayerKernel.new,
      );
      addTearDown(container.dispose);

      // Mobile 16:9 inline VIP locked -> hides bottom controls & lock button, keeps top bar, zero overlap.
      await tester.pumpWidget(
        _wrapThemed(
          style: AppVisualStyle.fluentMica,
          brightness: Brightness.dark,
          container: container,
          child: const Center(
            child: SizedBox(
              width: 360,
              child: DetailInlinePlayerSection(video: _kVipWithDays),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      expect(tester.takeException(), isNull);
      expect(find.byType(PlayerTopBar), findsOneWidget);
      expect(find.byType(PlayerBottomControls), findsNothing);
      expect(find.byType(PlayerLockOverlayButton), findsNothing);
      expect(find.text('VIP 抢先看视频'), findsOneWidget);
      expect(find.text('5 天后解锁观看'), findsOneWidget);
      expect(find.text('重新检测'), findsOneWidget);
      expect(find.textContaining('当前线路解析失败'), findsNothing);
      final inlineVipIcons = AppIcons.forStyle(AppVisualStyle.fluentMica);
      expect(
        tester.getRect(find.byIcon(inlineVipIcons.vip)).top,
        greaterThanOrEqualTo(tester.getRect(find.byType(PlayerTopBar)).bottom),
      );
      expect(
        tester.getRect(find.text('重新检测')).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(DetailInlinePlayerSection)).bottom),
      );
      await tester.tap(find.text('重新检测'));
      await tester.pump();

      // Fullscreen VIP locked -> hides bottom controls & lock button, keeps top bar, zero overlap.
      await tester.pumpWidget(
        _wrapThemed(
          style: AppVisualStyle.fluentMica,
          brightness: Brightness.dark,
          container: container,
          child: const SizedBox(
            width: 800,
            height: 450,
            child: PlayerPage(videoId: 'vip_no_days'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      expect(tester.takeException(), isNull);
      expect(find.byType(PlayerTopBar), findsOneWidget);
      expect(find.byType(PlayerBottomControls), findsNothing);
      expect(find.byType(PlayerLockOverlayButton), findsNothing);
      expect(find.text('VIP 抢先看视频'), findsOneWidget);
      expect(find.text('暂未开放免费观看'), findsOneWidget);
      expect(find.text('重新检测'), findsOneWidget);
      expect(
        tester.getRect(find.byIcon(inlineVipIcons.vip)).top,
        greaterThanOrEqualTo(tester.getRect(find.byType(PlayerTopBar)).bottom),
      );

      // Mobile 16:9 inline Error state -> hides bottom controls & lock button, keeps top bar, zero overlap.
      await tester.pumpWidget(
        _wrapThemed(
          style: AppVisualStyle.fluentMica,
          brightness: Brightness.dark,
          container: container,
          child: const Center(
            child: SizedBox(
              width: 360,
              child: DetailInlinePlayerSection(video: _kFailedRegularVideo),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      expect(tester.takeException(), isNull);
      expect(find.byType(PlayerTopBar), findsOneWidget);
      expect(find.byType(PlayerBottomControls), findsNothing);
      expect(find.byType(PlayerLockOverlayButton), findsNothing);
      expect(find.text('当前线路解析失败，请切换节点或重试'), findsOneWidget);
      expect(find.text('重试加载'), findsOneWidget);
      expect(
        tester.getRect(find.byIcon(inlineVipIcons.warning)).top,
        greaterThanOrEqualTo(tester.getRect(find.byType(PlayerTopBar)).bottom),
      );

      // Fullscreen Error state -> hides bottom controls & lock button, keeps top bar, zero overlap.
      await tester.pumpWidget(
        _wrapThemed(
          style: AppVisualStyle.fluentMica,
          brightness: Brightness.dark,
          container: container,
          child: const SizedBox(
            width: 800,
            height: 450,
            child: PlayerPage(videoId: 'reg_fail'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      expect(tester.takeException(), isNull);
      expect(find.byType(PlayerTopBar), findsOneWidget);
      expect(find.byType(PlayerBottomControls), findsNothing);
      expect(find.byType(PlayerLockOverlayButton), findsNothing);
      expect(find.text('当前线路解析失败，请切换节点或重试'), findsOneWidget);
      expect(
        tester.getRect(find.byIcon(inlineVipIcons.warning)).top,
        greaterThanOrEqualTo(tester.getRect(find.byType(PlayerTopBar)).bottom),
      );

      await _drainTimers(tester);
    });

    testWidgets('PlayerTopBar uses AppIcons.downloadDone and PlayerBottomControls hides rotate when inline', (tester) async {
      for (final style in [AppVisualStyle.material3, AppVisualStyle.fluentMica]) {
        final icons = AppIcons.forStyle(style);
        await tester.pumpWidget(
          _wrapThemed(
            style: style,
            brightness: Brightness.dark,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PlayerTopBar(
                  title: '本地缓存测试',
                  sourceBadge: '本地缓存 · libmpv',
                  aspectRatioLabel: '适应',
                  isLocalPlayback: true,
                  onBack: () {},
                  onCycleAspectRatio: () {},
                  moreMenuItems: const [],
                  onMoreAction: (_) {},
                ),
                PlayerBottomControls(
                  progress: 0.25,
                  bufferedProgress: 0.5,
                  isPlaying: false,
                  currentLabel: '01:00',
                  durationLabel: '04:00',
                  speed: 1.0,
                  isFullscreen: false,
                  onTogglePlayPause: () {},
                  onSeekChanged: (_) {},
                  onSeekEnd: (_) {},
                  onOpenSpeedDialog: () {},
                  onToggleFullscreen: () {},
                  onRotateOrientation: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byIcon(icons.downloadDone), findsOneWidget);
        expect(find.byIcon(icons.verified), findsNothing);
        expect(find.byTooltip('旋转屏幕'), findsNothing);
      }
    });
  });
}
