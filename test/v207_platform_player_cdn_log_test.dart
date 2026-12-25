import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';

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
  subtitle: 'ZakoLab',
  duration: '10:00',
  publishDate: '2026-12-01',
  posterSeed: 2,
  lines: [VideoStreamLine(name: '线路 1', url: 'https://cdn.example.com/1.mp4'), VideoStreamLine(name: '线路 2', url: 'https://cdn.example.com/2.mp4')],);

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
  group('v2.0.7 platform hwdec, player gestures, dynamic CDN & unified log' , () {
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Detail page starts cleanly at 00:00 (0.0s, never 25%).
      const sessionArgs = PlayerSessionArgs(videoId: 'v_test_207');
      final initialSession =
          container.read(playerSessionProvider(sessionArgs));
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
        container.read(playerSessionProvider(sessionArgs)).brightness,
        0.72,
      );
      expect(
        container.read(playerSessionProvider(sessionArgs)).hud,
        isNull,
      );

      // Mouse wheel on left/right adjusts brightness/volume & keeps Scrollable at 0.0.
      final wheelPointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(wheelPointer.hover(leftPoint));
      await tester.sendEventToBinding(wheelPointer.scroll(const Offset(0, 100)));
      await tester.pump();
      await tester.pump();
      var session = container.read(playerSessionProvider(sessionArgs));
      expect(session.softwareBrightnessVeil, isTrue);
      expect(session.brightness, closeTo(0.95, 0.001));
      expect(session.hud?.kind, PlayerHudKind.brightness);

      await tester.sendEventToBinding(wheelPointer.hover(rightPoint));
      await tester.sendEventToBinding(wheelPointer.scroll(const Offset(0, -100)));
      await tester.pump();
      session = container.read(playerSessionProvider(sessionArgs));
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
      session = container.read(playerSessionProvider(sessionArgs));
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
      const videoItem = VideoItem(
        id: 'mv_1',
        title: 'Dedup Test',
        subtitle: 'Tester',
        publishDate: '',
        duration: '05:00',
        posterSeed: 1,
        lines: [VideoStreamLine(name: '线路 1', url: 'https://cdn1.example.com/a.mp4'), VideoStreamLine(name: '线路 2', url: 'https://cdn2.example.com/a.mp4'), VideoStreamLine(name: '线路 1 备用', url: 'https://cdn1.example.com/a.mp4'), VideoStreamLine(name: '线路 2 备用', url: 'https://cdn2.example.com/a.mp4')],);
      final candidateUrls =
          PlaybackSourceCoordinator.collectCandidateUrls(videoItem);
      expect(candidateUrls, hasLength(2));
      expect(candidateUrls, [
        'https://cdn1.example.com/a.mp4',
        'https://cdn2.example.com/a.mp4',
      ]);

      final container = _createContainer(
        capabilities: NoopCapabilitiesBridge(),
        settings: const AppSettingsState(activeSourceId: 'mock_video'),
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

    test('Test 4a: unified zako.log merges legacy shard with per-line versions', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_v207_logs_');
      addTearDown(() => tempDir.delete(recursive: true));
      final now = DateTime(2026, 12, 1, 10);

      final legacyFile = File('${tempDir.path}/zako_v2.0.6+86_debug.log');
      await legacyFile.writeAsString(
        '[2026-11-30 10:00:00.000] [WARN] LegacyTag: old version log\n',
      );

      final sink1 = FileLogSink(
        logsDir: tempDir.path,
        appVersion: '2.0.7',
        buildNumber: 87,
        buildMode: 'debug',
        clock: () => now,
      );
      await sink1.initialize(platformLabel: 'Windows');
      await sink1.append(
        LogRecord(
          timestamp: '2026-12-01 10:01:00.000',
          level: 'INFO',
          tag: 'Test207',
          message: 'unified entry',
        ),
      );
      await sink1.flush();

      expect(sink1.activeLogFileName, 'zako.log');
      expect(legacyFile.existsSync(), isFalse);
      final activeFile = File('${tempDir.path}/zako.log');
      expect(activeFile.existsSync(), isTrue);
      final raw = await activeFile.readAsString();
      expect(raw, contains('[v2.0.6+86] [WARN] LegacyTag: old version log'));
      expect(raw, contains('[v2.0.7+87] [INFO] Test207: unified entry'));
      expect(
        tempDir.listSync().whereType<File>().map((f) => f.path).length,
        1,
      );

      final sink2 = FileLogSink(
        logsDir: tempDir.path,
        appVersion: '2.0.7',
        buildNumber: 87,
        buildMode: 'debug',
        clock: () => now,
      );
      await sink2.initialize();
      final restored = sink2.initialRecords();
      expect(
        restored.any(
          (r) => r.message.contains('unified entry') && r.version == 'v2.0.7+87',
        ),
        isTrue,
      );
      expect(
        restored.any(
          (r) =>
              r.message.contains('old version log') && r.version == 'v2.0.6+86',
        ),
        isTrue,
      );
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

  group('unified zako.log merge, 14-day TTL, 5 MB cap, clear', () {
    final now = DateTime(2026, 12, 25, 12);
    Directory makeDir() {
      final dir = Directory.systemTemp.createTempSync('zako_unified_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      return dir;
    }

    FileLogSink makeSink(Directory dir) => FileLogSink(
      logsDir: dir.path,
      appVersion: '4.0.0',
      buildNumber: 201,
      buildMode: 'release',
      clock: () => now,
    );

    test('cold start merges legacy shards in time order, deletes them', () async {
      final dir = makeDir();
      final shardA = File('${dir.path}/zako_v3.1.0+100_debug.log')
        ..writeAsStringSync('[2026-12-24 09:00:00.000] [INFO] A: first\n'
            '[2026-12-24 11:00:00.000] [INFO] A: third\n')
        ..setLastModifiedSync(DateTime(2026, 12, 24, 9));
      final shardB = File('${dir.path}/zako_v3.2.0+104_release.log')
        ..writeAsStringSync('# header\n[2026-12-24 10:00:00.000] [WARN] B: second\n')
        ..setLastModifiedSync(DateTime(2026, 12, 24, 10));
      File('${dir.path}/zako.log').writeAsStringSync(
          '[2026-12-24 12:00:00.000] [v4.0.0+201] [INFO] C: fourth\n');
      final sink = makeSink(dir);
      await sink.initialize();
      await sink.flush();
      expect(shardA.existsSync(), isFalse);
      expect(shardB.existsSync(), isFalse);
      final files = dir.listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      final raw = files.single.readAsStringSync();
      final order = ['first', 'second', 'third', 'fourth'].map(raw.indexOf).toList();
      expect(order, orderedEquals([...order]..sort()));
      expect(raw, contains('[v3.1.0+100] [INFO] A: first'));
      expect(raw, contains('[v3.2.0+104] [WARN] B: second'));
      expect(raw, contains('[v4.0.0+201] [INFO] C: fourth'));
    });

    test('lines older than 14 days dropped, boundary kept', () async {
      final dir = makeDir();
      File('${dir.path}/zako.log').writeAsStringSync(
          '[2026-12-10 11:59:59.000] [v3.2.0+104] [INFO] T: expired line\n'
          '[2026-12-11 12:00:00.000] [v3.2.0+104] [INFO] T: boundary line\n'
          '[2026-12-24 12:00:00.000] [v4.0.0+201] [INFO] T: fresh line\n');
      final sink = makeSink(dir);
      await sink.initialize();
      await sink.flush();
      final raw = File('${dir.path}/zako.log').readAsStringSync();
      expect(raw, isNot(contains('expired line')));
      expect(raw, contains('boundary line'));
      expect(raw, contains('fresh line'));
      expect(sink.initialRecords().any((r) => r.message.contains('expired')), isFalse);
    });

    test('over 5 MB trims to newest half on whole-line boundaries', () async {
      final dir = makeDir();
      final buffer = StringBuffer();
      for (var i = 0; i < 60000; i++) {
        buffer.writeln('[2026-12-25 11:00:00.000] [v4.0.0+201] [INFO] Bulk: '
            'bulk-${i.toString().padLeft(6, '0')}-${'x' * 48}');
      }
      final file = File('${dir.path}/zako.log')..writeAsStringSync(buffer.toString());
      expect(file.lengthSync(), greaterThan(FileLogSink.maxFileBytes));
      final sink = makeSink(dir);
      await sink.initialize();
      await sink.flush();
      expect(file.lengthSync(), lessThanOrEqualTo(FileLogSink.maxFileBytes ~/ 2 + 4096));
      final raw = file.readAsStringSync();
      expect(raw, contains('bulk-059999'));
      expect(raw, isNot(contains('bulk-000000')));
      for (final line in raw.split('\n')) {
        if (line.isEmpty || line.startsWith('#')) continue;
        expect(line, startsWith('[2026-12-25'));
        expect(line, contains('[v4.0.0+201]'));
      }
      expect(sink.initialRecords(), hasLength(kMaxLogRecords));
    });

    test('clear truncates zako.log and removes unmerged shards', () async {
      final dir = makeDir();
      final sink = makeSink(dir);
      await sink.initialize();
      await sink.flush();
      final shard = File('${dir.path}/zako_v3.2.0+104_release.log')
        ..writeAsStringSync('[2026-12-24 10:00:00.000] [INFO] B: stale\n');
      await sink.clear();
      await sink.flush();
      expect(File('${dir.path}/zako.log').lengthSync(), 0);
      expect(shard.existsSync(), isFalse);
      expect(sink.initialRecords(), isEmpty);
    });
  });
}
