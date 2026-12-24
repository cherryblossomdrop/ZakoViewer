import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_glass_surface.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

import 'support/seed_fixtures.dart';

class _ChallengeMockSource extends VideoDataSource {
  @override
  String get id => 'mock_video';
  @override
  String get displayName => 'Mock Video';
  @override
  String? get webChallengeEntryUrl => 'https://video.example.com/';
  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async => const [];
  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1, String order = '', String keyword = '',
    String channel = '', String tags = '', int limit = 20, CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async => null;
  @override
  Future<VideoPageResult> searchVideos(String keyword, {int page = 1, CancelToken? cancelToken}) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

const _kTestPaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

const _kTestVideo = VideoItem(
  id: 'v01',
  title: 'WinUI 3 原生 Mica 与亚克力合成体验演示',
  author: 'ZakoLab',
  company: 'NeoStudio',
  series: 'Fluent 系列',
  category: '推荐',
  duration: '12:34',
  viewsLabel: '1.2万',
  viewsCount: 12000,
  publishDate: '2026-11-28',
  timestampDaysAgo: 1,
  barcode: 'ZAKO-206',
  resolution: '1080P',
  sizeLabel: '256 MB',
  isVip: false,
  posterSeed: 1,
  tags: ['WinUI 3', 'Fluent'],
  videoLines: ['https://example.com/1.mp4', 'https://example.com/2.mp4'],
);

void _expectNeutralGrayscale(Color color) {
  final argb = color.toARGB32();
  final r = (argb >> 16) & 0xFF;
  final g = (argb >> 8) & 0xFF;
  final b = argb & 0xFF;
  expect(r, g, reason: 'Expected neutral R==G for $color');
  expect(g, b, reason: 'Expected neutral G==B for $color');
}

ProviderContainer _createTestContainer({
  required PlatformCapabilitiesBridge capabilities,
  AppVisualStyle? initialStyle,
  AppSettingsState settings = const AppSettingsState(),
}) {
  return ProviderContainer(
    overrides: [
      ...seedRepositoryOverrides(),
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kTestPaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(capabilities),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(
            visualStyle: initialStyle,
            settings: settings,
          ),
        ),
      ),
    ],
  );
}

Widget _themedTestApp({
  required ProviderContainer container,
  required Widget home,
  AppVisualStyle styleOverride = AppVisualStyle.material3,
  Brightness brightnessOverride = Brightness.light,
  Color? seedColor,
}) {
  return UncontrolledProviderScope(
    container: container,
    child: Consumer(
      builder: (context, ref, _) {
        final style = ref.watch(visualStyleProvider);
        final mode = ref.watch(themeModeProvider);
        final brightness = switch (mode) {
          ThemeMode.light => Brightness.light,
          ThemeMode.dark => Brightness.dark,
          ThemeMode.system => brightnessOverride,
        };
        final effectiveStyle =
            home is AppearanceSettingsPage ? style : styleOverride;
        final scheme = AppThemeBuilder.resolveColorScheme(
          brightness: brightness,
          useDynamicColor: false,
          customSeedColor: seedColor,
          visualStyle: effectiveStyle,
        );
        return MaterialApp(
          theme: AppThemeBuilder.buildMaterialTheme(
            colorScheme: scheme,
            visualStyle: effectiveStyle,
            supportsNativeWindowEffects: true,
          ),
          home: home,
        );
      },
    ),
  );
}

void main() {
  group('1. Fluent Neutral Grayscale & Windows Platform Disabling', () {
    test('Fluent Mica & Acrylic ignore pink seed color and stay 100% neutral grayscale', () {
      const pinkSeed = Color(0xFFE91E63);
      for (final style in [
        AppVisualStyle.fluentMica,
        AppVisualStyle.fluentAcrylic,
      ]) {
        for (final brightness in [Brightness.light, Brightness.dark]) {
          for (final native in [true, false]) {
            final resolvedScheme = AppThemeBuilder.resolveColorScheme(
              brightness: brightness,
              useDynamicColor: false,
              customSeedColor: pinkSeed,
              visualStyle: style,
            );
            final seededScheme = ColorScheme.fromSeed(
              seedColor: pinkSeed,
              brightness: brightness,
            );
            for (final scheme in [resolvedScheme, seededScheme]) {
              final tokens = AppTokens.fromScheme(
                colorScheme: scheme,
                style: style,
                supportsNativeWindowEffects: native,
              );
              expect(
                resolvedScheme.primary,
                brightness == Brightness.dark
                    ? const Color(0xFF60CDFF)
                    : const Color(0xFF005FB8),
              );
              _expectNeutralGrayscale(resolvedScheme.surface);
              for (final c in [
                tokens.surfaceColor,
                tokens.layer1SurfaceColor,
                tokens.cardColor,
                tokens.heroCardColor,
                tokens.navSurfaceColor,
                tokens.chromeBarColor,
                tokens.topBarScrolledColor,
                tokens.controlFillColor,
                tokens.borderColor,
                tokens.flyoutBorderColor,
                tokens.dividerColor,
                tokens.menuSurfaceColor,
                tokens.dialogSurfaceColor,
                tokens.windowBaseVeilColor,
                tokens.ambientStartColor,
                tokens.ambientMidColor,
                tokens.ambientEndColor,
                tokens.sectionTitleColor,
                tokens.settingsIconColor,
                tokens.glassCardColor,
                tokens.glassCardBorderColor,
                tokens.statusPillBgColor,
                tokens.statusPillBorderColor,
              ]) {
                _expectNeutralGrayscale(c);
              }
            }
          }
        }
      }
    });

    test('Fluent Mica dark aligns with Fluent Acrylic dark neutral grayscale and differs from MD3 dark', () {
      final md3DarkScheme = AppThemeBuilder.resolveColorScheme(
        brightness: Brightness.dark,
        useDynamicColor: false,
        visualStyle: AppVisualStyle.material3,
      );
      final fluentDarkScheme = AppThemeBuilder.resolveColorScheme(
        brightness: Brightness.dark,
        useDynamicColor: false,
        visualStyle: AppVisualStyle.fluentMica,
      );
      final md3Dark = AppTokens.fromScheme(
        colorScheme: md3DarkScheme,
        style: AppVisualStyle.material3,
        supportsNativeWindowEffects: false,
      );
      final micaDark = AppTokens.fromScheme(
        colorScheme: fluentDarkScheme,
        style: AppVisualStyle.fluentMica,
        supportsNativeWindowEffects: true,
      );
      final acrylicDark = AppTokens.fromScheme(
        colorScheme: fluentDarkScheme,
        style: AppVisualStyle.fluentAcrylic,
        supportsNativeWindowEffects: true,
      );

      expect(micaDark.layer1SurfaceColor, isNot(md3Dark.surfaceColor));
      expect(micaDark.surfaceColor, isNot(md3Dark.surfaceColor));
      expect(
        micaDark.layer1SurfaceColor.toARGB32() & 0x00FFFFFF,
        acrylicDark.layer1SurfaceColor.toARGB32() & 0x00FFFFFF,
      );
      expect(micaDark.layer1SurfaceColor.a, lessThan(0.5));
      expect(micaDark.cardColor.a, inInclusiveRange(0.04, 0.08));
      expect(acrylicDark.cardColor.a, inInclusiveRange(0.04, 0.08));
    });

    testWidgets('Windows disables icon/color customization UI and ignores mutators', (tester) async {
      final container = _createTestContainer(
        capabilities: NoopCapabilitiesBridge(
          supportsThemeColorCustomization: false,
          supportsDynamicLauncherIcon: false,
        ),
        initialStyle: AppVisualStyle.fluentMica,
      );
      addTearDown(container.dispose);

      // Mutators must be inert no-ops on Windows.
      final before = container.read(settingsProvider);
      final notifier = container.read(settingsProvider.notifier);
      notifier
        ..setDynamicColor(false)
        ..setCustomSeedColor(0xFFE91E63)
        ..setAppIconStyle('monet_line')
        ..setAppIconFollowTheme(true);
      final after = container.read(settingsProvider);
      expect(after.dynamicColor, before.dynamicColor);
      expect(after.customSeedColor, before.customSeedColor);
      expect(after.appIconStyle, before.appIconStyle);
      expect(after.appIconFollowTheme, before.appIconFollowTheme);

      await tester.pumpWidget(
        _themedTestApp(
          container: container,
          home: const AppearanceSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      for (final label in ['Fluent Mica', 'Fluent Acrylic', 'Material 3']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(find.text('应用图标'), findsNothing);
        expect(find.text('桌面图标样式'), findsNothing);
        expect(find.text('主题与配色'), findsNothing);
        expect(find.text('莫奈动态取色'), findsNothing);
      }
    });
  });

  group('2. Android Icon Dropdown & Follow-Theme Switch', () {
    testWidgets('AppearanceSettingsPage hides follow-theme switch until 莫奈线条 is selected', (tester) async {
      final container = _createTestContainer(
        capabilities: NoopCapabilitiesBridge(
          supportsThemeColorCustomization: true,
          supportsDynamicLauncherIcon: true,
        ),
        initialStyle: AppVisualStyle.material3,
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _themedTestApp(
          container: container,
          home: const AppearanceSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('桌面图标样式'), findsOneWidget);
      expect(find.text('彩色图标'), findsOneWidget);
      expect(find.text('图标颜色跟随应用主题色'), findsNothing);

      await tester.tap(find.text('桌面图标样式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('莫奈线条').last);
      await tester.pumpAndSettle();
      ZakoToast.dismiss();
      await tester.pumpAndSettle();

      expect(container.read(settingsProvider).appIconStyle, 'monet_line');
      expect(find.text('图标颜色跟随应用主题色'), findsOneWidget);
    });

    test('AndroidCapabilitiesBridge.resolveLauncherIconPreset maps color, monet, and HSV hues', () {
      expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(false, 0xFFE91E63, iconStyle: 'color'), 'default');
      expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(true, 0xFFE91E63, iconStyle: 'color'), 'default');
      expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(false, 0xFFE91E63, iconStyle: 'monet_line'), 'monet');
      expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(true, null, iconStyle: 'monet_line'), 'monet');
      final hues = <String, double>{
        'red': 4, 'yellow': 36, 'green': 152, 'teal': 186, 'blue': 210, 'purple': 268, 'pink': 340,
      };
      for (final entry in hues.entries) {
        final argb = HSVColor.fromAHSV(1.0, entry.value, 0.72, 0.88).toColor().toARGB32();
        expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(true, argb, iconStyle: 'monet_line'), entry.key);
      }
    });
  });

  group('3. Cover Blur Toggle & Persistence', () {
    test('setCoverBlurEnabled updates state cleanly across source switches', () {
      final container = _createTestContainer(
        capabilities: NoopCapabilitiesBridge(),
      );
      addTearDown(container.dispose);

      final notifier = container.read(settingsProvider.notifier);
      expect(container.read(settingsProvider).coverBlurEnabled, isFalse);

      notifier.setCoverBlurEnabled(true);
      expect(container.read(settingsProvider).coverBlurEnabled, isTrue);

      notifier.setCoverBlurEnabled(false);
      notifier.setActiveSourceId('mock_video');
      expect(container.read(settingsProvider).coverBlurEnabled, isFalse);
    });
  });

  group('4. Full-Width Card Alignment & Inline Verify Button', () {
    testWidgets('DataSourceSettingsPage aligns all card widths and keeps 手动验证 inline', (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(800, 700);

      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_kTestPaths),
          platformCapabilitiesBridgeProvider.overrideWithValue(NoopCapabilitiesBridge()),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([_ChallengeMockSource()]),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(activeSourceId: 'mock_video'),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _themedTestApp(
          container: container,
          home: const DataSourceSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      double cardWidthFor(String title) {
        final finder = find.ancestor(
          of: find.text(title),
          matching: find.byType(SettingsSegmentedCard),
        );
        return tester.getSize(finder.first).width;
      }

      final activeSourceWidth = cardWidthFor('当前活跃数据源');
      final verifyCardWidth = cardWidthFor('Mock Video 人机验证');
      expect(verifyCardWidth, closeTo(activeSourceWidth, 0.5));

      final titleRect = tester.getRect(find.text('Mock Video 人机验证'));
      final verifyBtnRect = tester.getRect(find.text('手动验证'));
      expect(verifyBtnRect.left, greaterThan(titleRect.right));
      expect(
        verifyBtnRect.top < titleRect.bottom &&
            verifyBtnRect.bottom > titleRect.top,
        isTrue,
      );
    });

    testWidgets('DetailInfoAndActionsSection aligns 画质与体积 card width to 4-column action row', (tester) async {
      final container = _createTestContainer(
        capabilities: NoopCapabilitiesBridge(),
        settings: const AppSettingsState(activeSourceId: 'mock_video'),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _themedTestApp(
          container: container,
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 480,
                child: SingleChildScrollView(
                  child: DetailInfoAndActionsSection(video: _kTestVideo),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final actionRow = find
          .ancestor(of: find.text('已加收藏'), matching: find.byType(Row))
          .first;
      final qualityCard = find
          .ancestor(
            of: find.textContaining('画质与体积'),
            matching: find.byType(ZakoGlassSurface),
          )
          .first;
      expect(
        tester.getSize(qualityCard).width,
        closeTo(tester.getSize(actionRow).width, 0.5),
      );
    });
  });

  group('5. Player More Menus & Legacy Preference Migration', () {
    testWidgets('DetailInlinePlayerSection renders 7 main-aligned items inside neutral Fluent flyout', (tester) async {
      final container = _createTestContainer(
        capabilities: NoopCapabilitiesBridge(),
        initialStyle: AppVisualStyle.fluentMica,
        settings: const AppSettingsState(activeSourceId: 'mock_video'),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _themedTestApp(
          container: container,
          styleOverride: AppVisualStyle.fluentMica,
          brightnessOverride: Brightness.light,
          seedColor: const Color(0xFFE91E63),
          home: const Scaffold(
            body: DetailInlinePlayerSection(video: _kTestVideo),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多选项'));
      await tester.pumpAndSettle();

      for (final label in ['加入收藏', '稍后再看', '外部播放', '节点测速', '节点选择', '播放内核', '硬件解码']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('当前: libmpv (推荐)'), findsOneWidget);
      expect(find.text('当前: auto-safe'), findsOneWidget);

      final tokens = AppTokens.of(tester.element(find.text('加入收藏')));
      _expectNeutralGrayscale(tokens.menuSurfaceColor);
      final menuSurfaceFinder = find.ancestor(
        of: find.text('加入收藏'),
        matching: find.byWidgetPredicate((w) {
          if (w is! DecoratedBox) return false;
          final dec = w.decoration;
          return dec is BoxDecoration && dec.color == tokens.menuSurfaceColor;
        }),
      );
      expect(menuSurfaceFinder, findsOneWidget);
    });

    testWidgets('PlayerPage renders all 8 more menu items cleanly', (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(960, 540);

      final container = _createTestContainer(
        capabilities: NoopCapabilitiesBridge(),
        settings: const AppSettingsState(activeSourceId: 'mock_video'),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _themedTestApp(
          container: container,
          home: const PlayerPage(videoId: 'v01', forceOnline: true),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byTooltip('更多选项'));
      await tester.pumpAndSettle();

      for (final label in ['加入收藏', '稍后再看', '视频详情', '外部播放', '节点测速', '节点选择', '播放内核', '硬件解码']) {
        expect(find.text(label), findsOneWidget);
      }
    });

    test('AppPreferencesSnapshot.fromJson migrates legacy CDN, engine, and hwDec strings', () {
      final migrated = AppPreferencesSnapshot.fromJson({
        'settings': {
          'activeSourceId': 'mock_video',
          'preferredCdnNode': '香港节点 · HK-' '01',
          'defaultEngine': '系统播放器',
          'hwDecMode': 'software',
        },
      });
      expect(migrated.settings.preferredCdnNode, isEmpty);
      expect(migrated.settings.defaultEngine, '系统内核 (省电)');
      expect(migrated.settings.hwDecMode, 'no (软解)');
    });
  });
}
