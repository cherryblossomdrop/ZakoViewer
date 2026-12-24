import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/favorites/favorites_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_shell_nav.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';

import 'support/seed_fixtures.dart';

class _DesktopWindowBridge extends NoopWindowBridge {
  @override
  bool get usesCustomTitleBar => true;
}

ProviderContainer _createContainer({required PlatformWindowBridge bridge}) {
  return ProviderContainer(
    overrides: [
      ...seedRepositoryOverrides(),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          const AppPreferencesSnapshot(
            settings: AppSettingsState(activeSourceId: 'mock_video'),
          ),
        ),
      ),
      activeContentSourceProvider.overrideWithValue(
        const ActiveContentSource(
          kind: ActiveContentSourceKind.video,
          sourceId: 'mock_video',
          displayName: 'Mock Video',
          isJsPlugin: true,
        ),
      ),
      windowBridgeProvider.overrideWithValue(bridge),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(
        const AppStoragePaths(
          rootDir: '/tmp/zako/data',
          dbDir: '/tmp/zako/data/db',
          cacheDir: '/tmp/zako/data/cache',
          logsDir: '/tmp/zako/data/logs',
          configDir: '/tmp/zako/data/config',
        ),
      ),
    ],
  );
}

void main() {
  test('AppDensitySpec bounded clamp & Windows minimumWindowSize guard', () {
    final tinyTouch = AppDensitySpec.resolve(
      viewportSize: const Size(280, 300),
      isDesktopPointer: false,
    );
    final hugeTouch = AppDensitySpec.resolve(
      viewportSize: const Size(3840, 2160),
      isDesktopPointer: false,
    );
    final smallDesktop = AppDensitySpec.resolve(
      viewportSize: const Size(360, 540),
      isDesktopPointer: true,
    );

    expect(tinyTouch.spacingScale, inInclusiveRange(0.78, 1.10));
    expect(tinyTouch.verticalScale, inInclusiveRange(0.72, 1.06));
    expect(tinyTouch.fontScale, inInclusiveRange(0.92, 1.04));
    expect(tinyTouch.minTapTarget, greaterThanOrEqualTo(40.0));
    expect(hugeTouch.spacingScale, 1.10);
    expect(hugeTouch.verticalScale, 1.06);
    expect(hugeTouch.fontScale, 1.04);
    expect(smallDesktop.minTapTarget, lessThan(40.0));
    expect(WindowsWindowBridge().minimumWindowSize, const Size(360, 540));
  });

  testWidgets('Touch vs desktop tap target sizing and TextScaler cap', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 540);
    tester.platformDispatcher.textScaleFactorTestValue = 2.4;

    // Touch small window keeps >= 40dp buttons and clamps TextScaler <= 1.20.
    final touchDensity = AppDensitySpec.resolve(
      viewportSize: const Size(360, 540),
      isDesktopPointer: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(const AppStoragePaths(
            rootDir: './data', dbDir: './data/db', cacheDir: './data/cache',
            logsDir: './data/logs', configDir: './data/config',
          )),
        ],
        child: MaterialApp(
          theme: AppThemeBuilder.buildMaterialTheme(
            colorScheme: AppThemeBuilder.resolveColorScheme(
              brightness: Brightness.light,
            ),
            visualStyle: AppVisualStyle.material3,
            supportsNativeWindowEffects: false,
            density: touchDensity,
          ),
          home: Builder(
            builder: (context) {
              return MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: touchDensity.clampTextScaler(
                    const TextScaler.linear(2.4),
                  ),
                ),
                child: Scaffold(
                  body: Builder(
                    builder: (inner) {
                      expect(MediaQuery.textScalerOf(inner).scale(10), lessThanOrEqualTo(12.01));
                      return Column(
                        children: [
                          ZakoButton(label: '按钮', onPressed: () {}),
                          ZakoIconButton(icon: Icons.star, onPressed: () {}),
                        ],
                      );
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(ZakoButton)).height, greaterThanOrEqualTo(40.0));
    expect(tester.getSize(find.byType(ZakoIconButton)).height, greaterThanOrEqualTo(40.0));

    // Desktop small window compacts below 40dp via live app shell.
    final desktopContainer = _createContainer(bridge: _DesktopWindowBridge());
    addTearDown(desktopContainer.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: desktopContainer,
        child: MaterialApp(
          home: Builder(
            builder: (_) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(container: desktopContainer, child: const ZakoViewerApp()),
    );
    await tester.pumpAndSettle();

    final filterBtnSize = tester.getSize(find.byTooltip('筛选'));
    expect(filterBtnSize.height, lessThan(40.0));
    final searchCtx = tester.element(find.byType(HomePage));
    expect(MediaQuery.textScalerOf(searchCtx).scale(10), lessThanOrEqualTo(12.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Short-wide g(w,h) uses side nav and locks 16:9 card cover', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(560, 340);

    final container = _createContainer(bridge: NoopWindowBridge());
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const ZakoViewerApp()),
    );
    await tester.pumpAndSettle();

    final layout = AppLayoutSpec.fromSize(const Size(560, 340));
    expect(layout.isShortWide, isTrue);
    expect(layout.useSideNav, isTrue);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(ZakoAdaptiveSideNav), findsOneWidget);

    final firstCard = find.byType(ZakoVideoCard).first;
    final coverRatio = tester.widget<AspectRatio>(
      find.descendant(of: firstCard, matching: find.byType(AspectRatio)).first,
    );
    expect(coverRatio.aspectRatio, closeTo(16.0 / 9.0, 0.001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Live drag-resize sweep across MD3 & Fluent Acrylic has zero overflow', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;

    final container = _createContainer(bridge: _DesktopWindowBridge());
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const ZakoViewerApp()),
    );
    await tester.pumpAndSettle();

    const sweepSizes = [
      Size(360, 540),
      Size(340, 480),
      Size(560, 340),
      Size(640, 360),
      Size(1280, 800),
    ];

    for (final style in [AppVisualStyle.material3, AppVisualStyle.fluentAcrylic]) {
      container.read(visualStyleProvider.notifier).setStyle(style);
      await tester.pumpAndSettle();

      // HomePage (grid + paginated)
      for (final size in sweepSizes) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(find.byType(HomePage), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      final preToggleBtn = tester.widget<ZakoIconButton>(
        find.ancestor(
          of: find.byTooltip('按页排布'),
          matching: find.byType(ZakoIconButton),
        ),
      );
      expect(preToggleBtn.active, isFalse);
      expect(preToggleBtn.tonal, isTrue);

      await tester.tap(find.byTooltip('按页排布'));
      await tester.pumpAndSettle();
      final postToggleBtn = tester.widget<ZakoIconButton>(
        find.ancestor(
          of: find.byTooltip('瀑布流'),
          matching: find.byType(ZakoIconButton),
        ),
      );
      expect(postToggleBtn.active, isFalse);
      expect(postToggleBtn.tonal, isTrue);

      for (final size in sweepSizes) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byTooltip('瀑布流'));
      await tester.pumpAndSettle();

      // FavoritesPage
      await tester.tap(find.text('收藏夹'));
      await tester.pumpAndSettle();
      for (final size in sweepSizes) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(find.byType(FavoritesPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      // ProfilePage
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      for (final size in sweepSizes) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(find.byType(ProfilePage), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      // Back to Home -> VideoDetailPage
      await tester.tap(find.text('推荐').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ZakoVideoCard).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(VideoDetailPage), findsOneWidget);
      for (final size in sweepSizes) {
        tester.view.physicalSize = size;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(VideoDetailPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await tester.tap(find.byTooltip('返回').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
  });
}
