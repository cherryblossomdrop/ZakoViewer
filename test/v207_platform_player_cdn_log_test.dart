import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/logger/zako_logger.dart';
import 'package:zako_viewer/core/platform/platform_capabilities_bridge.dart';
import 'package:zako_viewer/core/platform/platform_media_control_bridge.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/core/player/playback_source_coordinator.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/catalog_repository.dart';
import 'package:zako_viewer/data/source/cosav/cos_models.dart';
import 'package:zako_viewer/features/detail/application/video_detail_notifier.dart';
import 'package:zako_viewer/features/detail/presentation/detail_inline_player.dart';
import 'package:zako_viewer/features/detail/presentation/video_detail_page.dart';
import 'package:zako_viewer/features/player/application/player_session_notifier.dart';
import 'package:zako_viewer/features/player/presentation/player_dialogs.dart';
import 'package:zako_viewer/features/player/presentation/player_page.dart';
import 'package:zako_viewer/features/settings/presentation/playback_settings_page.dart';
import 'package:zako_viewer/features/settings/presentation/settings_hub_page.dart';

const _kTestPaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

const _kTestVideo = VideoItem(
  id: 'v_test_207',
  title: 'Adaptive Player Gesture Test',
  author: 'ZakoLab',
  company: 'NeoStudio',
  series: 'Test',
  category: '推荐',
  duration: '10:00',
  viewsLabel: '1.0K',
  viewsCount: 1000,
  publishDate: '2026-12-01',
  timestampDaysAgo: 0,
  barcode: 'ZK-207',
  resolution: '1080P',
  sizeLabel: '100 MB',
  isVip: false,
  posterSeed: 2,
  tags: ['Test'],
  videoLines: ['https://cdn.example.com/1.mp4', 'https://cdn.example.com/2.mp4'],
);

ProviderContainer _createContainer({
  required PlatformCapabilitiesBridge capabilities,
  PlatformMediaControlBridge? mediaBridge,
  AppSettingsState settings = const AppSettingsState(),
  List<VideoItem> videos = const [_kTestVideo],
}) {
  return ProviderContainer(
    overrides: [
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kTestPaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(capabilities),
      if (mediaBridge != null)
        platformMediaControlBridgeProvider.overrideWithValue(mediaBridge),
      catalogRepositoryProvider.overrideWithValue(
        InMemoryCatalogRepository(seed: videos),
      ),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(settings: settings),
        ),
      ),
    ],
  );
}

Widget _wrapApp(ProviderContainer container, Widget home) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
    useDynamicColor: false,
    visualStyle: AppVisualStyle.material3,
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      key: ObjectKey(container),
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: scheme,
        visualStyle: AppVisualStyle.material3,
        supportsNativeWindowEffects: true,
      ),
      home: home,
    ),
  );
}

void main() {
  group('v2.0.7 platform hwdec, player gestures, dynamic CDN & log isolation', () {
    testWidgets('Test 1: platform hwdec filtering, normalization, and wheel copy', (tester) async {
      // Android bridge normalizes persisted d3d11va -> auto-safe and excludes d3d11va.
      final androidContainer = _createContainer(
        capabilities: NoopCapabilitiesBridge(
          supportedHwDecModes: kAndroidHwDecModes,
          usesDesktopMouseWheelControls: false,
        ),
        settings: const AppSettingsState(hwDecMode: 'd3d11va'),
      );
      addTearDown(androidContainer.dispose);

      expect(androidContainer.read(settingsProvider).hwDecMode, 'auto-safe');
      await tester.pumpWidget(
        _wrapApp(androidContainer, const PlaybackSettingsPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('滑动调节亮度与音量'), findsOneWidget);
      await tester.tap(find.text('auto-safe').first);
      await tester.pumpAndSettle();
      expect(find.text('mediacodec'), findsOneWidget);
      expect(find.text('mediacodec-copy'), findsOneWidget);
      expect(find.text('d3d11va'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Open player hwdec dialog under Android bridge.
      await tester.pumpWidget(
        _wrapApp(
          androidContainer,
          Builder(
            builder: (context) => Consumer(
              builder: (_, ref, _) => Center(
                child: ElevatedButton(
                  onPressed: () =>
                      showPlayerHwDecDialog(context: context, ref: ref),
                  child: const Text('open_hwdec'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open_hwdec'));
      await tester.pumpAndSettle();
      expect(find.text('mediacodec'), findsOneWidget);
      expect(find.text('d3d11va'), findsNothing);
      await tester.tap(find.text('完成设置'));
      await tester.pumpAndSettle();

      // Windows bridge normalizes mediacodec -> auto-safe and shows wheel copy + d3d11va.
      final windowsContainer = _createContainer(
        capabilities: NoopCapabilitiesBridge(
          supportedHwDecModes: kWindowsHwDecModes,
          usesDesktopMouseWheelControls: true,
        ),
        settings: const AppSettingsState(hwDecMode: 'mediacodec'),
      );
      addTearDown(windowsContainer.dispose);

      expect(windowsContainer.read(settingsProvider).hwDecMode, 'auto-safe');
      await tester.pumpWidget(
        _wrapApp(windowsContainer, const PlaybackSettingsPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('滚轮调节亮度与音量'), findsOneWidget);
      await tester.tap(find.text('auto-safe').first);
      await tester.pumpAndSettle();
      expect(find.text('d3d11va'), findsOneWidget);
      expect(find.text('d3d11va-copy'), findsOneWidget);
      expect(find.text('mediacodec'), findsNothing);
    });

    testWidgets('Test 2: detail starts at 00:00 + wheel/touch gestures vs mouse drag', (tester) async {
      // Short viewport (600x420) places DetailInlinePlayerSection inside CustomScrollView.
      tester.view.physicalSize = const Size(600, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = _createContainer(
        capabilities: NoopCapabilitiesBridge(
          supportedHwDecModes: kWindowsHwDecModes,
          usesDesktopMouseWheelControls: true,
        ),
        mediaBridge: NoopMediaControlBridge(brightnessSupported: false),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrapApp(
          container,
          const VideoDetailPage(videoId: 'v_test_207'),
        ),
      );
      await tester.pumpAndSettle();

      // Detail page starts cleanly at 00:00 (0.0s, never 25%).
      final initialSession =
          container.read(videoDetailSessionProvider('v_test_207'));
      expect(initialSession.currentSeconds, 0.0);
      expect(initialSession.progress, 0.0);
      expect(find.text('00:00 / 10:00'), findsOneWidget);

      final playerFinder = find.byType(DetailInlinePlayerSection);
      final rect = tester.getRect(playerFinder);
      final leftPoint = Offset(rect.left + rect.width * 0.25, rect.center.dy);
      final rightPoint = Offset(rect.left + rect.width * 0.75, rect.center.dy);

      // Mouse drag MUST NOT alter brightness or volume.
      final mouseDrag = await tester.startGesture(
        leftPoint,
        kind: PointerDeviceKind.mouse,
      );
      await mouseDrag.moveBy(const Offset(0, -30));
      await tester.pump();
      await mouseDrag.moveBy(const Offset(0, -60));
      await tester.pump();
      await mouseDrag.up();
      await tester.pump();
      expect(
        container.read(videoDetailSessionProvider('v_test_207')).brightness,
        0.72,
      );
      expect(
        container.read(videoDetailSessionProvider('v_test_207')).hud,
        isNull,
      );

      // Mouse wheel on left/right adjusts brightness/volume & keeps Scrollable at 0.0.
      final wheelPointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(wheelPointer.hover(leftPoint));
      await tester.sendEventToBinding(wheelPointer.scroll(const Offset(0, 100)));
      await tester.pump();
      await tester.pump();
      var session = container.read(videoDetailSessionProvider('v_test_207'));
      expect(session.softwareBrightnessVeil, isTrue);
      expect(session.brightness, closeTo(0.95, 0.001));
      expect(session.hud?.kind, PlayerHudKind.brightness);

      await tester.sendEventToBinding(wheelPointer.hover(rightPoint));
      await tester.sendEventToBinding(wheelPointer.scroll(const Offset(0, -100)));
      await tester.pump();
      session = container.read(videoDetailSessionProvider('v_test_207'));
      expect(session.volume, closeTo(0.70, 0.001));
      expect(session.hud?.kind, PlayerHudKind.volume);

      final scrollState = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(scrollState.position.pixels, 0.0);

      // Touch vertical drag wins arena over outer CustomScrollView and adjusts brightness.
      final prevBrightness = session.brightness;
      final touchDrag = await tester.startGesture(
        leftPoint,
        kind: PointerDeviceKind.touch,
      );
      await touchDrag.moveBy(const Offset(0, -30));
      await tester.pump();
      await touchDrag.moveBy(const Offset(0, -60));
      await tester.pump();
      await touchDrag.up();
      await tester.pump();
      session = container.read(videoDetailSessionProvider('v_test_207'));
      expect(session.brightness, greaterThan(prevBrightness));
      expect(scrollState.position.pixels, 0.0);

      // Wait for HUD auto-clear timers before disposing, and verify PlayerPage ignores mouse drag.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(
        _wrapApp(
          container,
          const PlayerPage(videoId: 'v_test_207'),
        ),
      );
      await tester.pump();
      const args = PlayerSessionArgs(videoId: 'v_test_207');
      final fsInitialBrightness =
          container.read(playerSessionProvider(args)).brightness;
      final fsMouseDrag = await tester.startGesture(
        const Offset(150, 200),
        kind: PointerDeviceKind.mouse,
      );
      await fsMouseDrag.moveBy(const Offset(0, -30));
      await tester.pump();
      await fsMouseDrag.moveBy(const Offset(0, -60));
      await fsMouseDrag.up();
      await tester.pump();
      expect(
        container.read(playerSessionProvider(args)).brightness,
        fsInitialBrightness,
      );
      await tester.pump(const Duration(seconds: 5));
    });

    test('Test 3: dynamic CDN line deduplication and CdnProbeNotifier sync', () {
      final cosItem = CosVideoItem.fromJson(const {
        'id': 'cos_1',
        'title': 'Dedup Test',
        'video_url': ['https://cdn1.example.com/a.mp4', 'https://cdn2.example.com/a.mp4'],
        'video_url_compat': ['https://cdn1.example.com/c.mp4', 'https://cdn2.example.com/c.mp4'],
        'video_url_mp4': ['https://cdn1.example.com/m.mp4', 'https://cdn2.example.com/m.mp4'],
      });
      final videoItem = cosItem.toVideoItem();
      final candidateUrls =
          PlaybackSourceCoordinator.collectCandidateUrls(videoItem);
      expect(candidateUrls, hasLength(2));
      expect(candidateUrls, [
        'https://cdn1.example.com/a.mp4',
        'https://cdn2.example.com/a.mp4',
      ]);

      final container = _createContainer(
        capabilities: NoopCapabilitiesBridge(),
      );
      addTearDown(container.dispose);

      container.read(cdnProbeProvider.notifier).setCandidateUrls(candidateUrls);
      var probe = container.read(cdnProbeProvider);
      expect(probe.nodes.map((n) => n.name), ['线路 1', '线路 2']);
      expect(
        container.read(dynamicCdnLineOptionsProvider),
        ['线路 1', '线路 2'],
      );

      container.read(cdnProbeProvider.notifier).setCandidateUrls(const [
        'https://cdn1.example.com/1.mp4',
        'https://cdn2.example.com/2.mp4',
        'https://cdn3.example.com/3.mp4',
      ]);
      probe = container.read(cdnProbeProvider);
      expect(probe.nodes.map((n) => n.name), ['线路 1', '线路 2', '线路 3']);
      expect(
        container.read(dynamicCdnLineOptionsProvider),
        ['线路 1', '线路 2', '线路 3'],
      );
    });

    test('Test 4a: version-isolated FileLogSink ignores old versions and restores tail', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_v207_logs_');
      addTearDown(() => tempDir.delete(recursive: true));

      final legacyFile = File('${tempDir.path}/zako_v2.0.6+86_debug.log');
      await legacyFile.writeAsString(
        '[2026-11-30 10:00:00.000] [WARN] LegacyTag: old version log\n',
      );

      final sink1 = FileLogSink(
        logsDir: tempDir.path,
        appVersion: '2.0.7',
        buildNumber: 87,
        buildMode: 'debug',
      );
      await sink1.initialize(platformLabel: 'Windows');
      await sink1.append(
        LogRecord.now(level: 'INFO', tag: 'Test207', message: 'isolated entry'),
      );
      await sink1.flush();

      expect(sink1.activeLogFileName, 'zako_v2.0.7+87_debug.log');
      final activeFile = File('${tempDir.path}/zako_v2.0.7+87_debug.log');
      expect(activeFile.existsSync(), isTrue);
      final raw = await activeFile.readAsString();
      expect(raw, contains('isolated entry'));
      expect(raw, isNot(contains('old version log')));

      final sink2 = FileLogSink(
        logsDir: tempDir.path,
        appVersion: '2.0.7',
        buildNumber: 87,
        buildMode: 'debug',
      );
      await sink2.initialize();
      final restored = sink2.initialRecords();
      expect(restored.any((r) => r.message.contains('isolated entry')), isTrue);
      expect(restored.any((r) => r.message.contains('old version log')), isFalse);
    });

    testWidgets('Test 4b: SettingsHubPage renders 4-char 导出日志', (tester) async {
      final container = _createContainer(capabilities: NoopCapabilitiesBridge());
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapApp(container, const SettingsHubPage()));
      await tester.pumpAndSettle();

      expect(find.text('导出日志'), findsOneWidget);
      expect(find.text('运行日志与导出'), findsNothing);
    });
  });
}
