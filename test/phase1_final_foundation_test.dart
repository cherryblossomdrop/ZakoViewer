import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/favorites/favorites_api.dart';
import 'package:zako_viewer/features/history/history_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/multi_select_top_bar.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';
import 'package:zako_viewer/shared/widgets/zako_controls.dart';
import 'package:zako_viewer/shared/widgets/zako_search_bar.dart';
import 'package:zako_viewer/shared/widgets/zako_style_selector_group.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';
import 'package:zako_viewer/shared/widgets/zako_window_title_bar.dart';

import 'support/seed_fixtures.dart';

class _DesktopTestWindowBridge extends NoopWindowBridge {
  @override
  bool get usesCustomTitleBar => true;

  @override
  bool get supportsNativeWindowEffects => true;

  @override
  String? get primarySystemFontFamily => 'Microsoft YaHei UI';

  @override
  List<String> get systemFontFallback => const [
    'Segoe UI',
    'Microsoft YaHei',
    'sans-serif',
  ];
}

Widget _buildApp(PlatformWindowBridge windowBridge) {
  return ProviderScope(
    overrides: [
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
      windowBridgeProvider.overrideWithValue(windowBridge),
      ...seedRepositoryOverrides(),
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
    child: const ZakoViewerApp(),
  );
}

void main() {
  testWidgets(
    'supports 2x3 ThemeMode x AppVisualStyle hot switch, titlebar inversion, and Windows CJK font fallback',
    (tester) async {
      final bridge = _DesktopTestWindowBridge();
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      tester.binding.platformDispatcher.platformBrightnessTestValue =
          Brightness.light;

      await tester.pumpWidget(_buildApp(bridge));
      await tester.pumpAndSettle();

      expect(bridge.applyCount, 1);
      expect(
        bridge.lastAppliedBackdropStyle,
        windowBackdropForVisualStyle(resolveDefaultVisualStyle()),
      );
      expect(bridge.lastAppliedBrightness, Brightness.light);

      expect(find.byType(ZakoWindowTitleBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ZakoWindowTitleBar),
          matching: find.text('ZakoViewer'),
        ),
        findsNothing,
      );
      final titleToggleFinder = find.descendant(
        of: find.byType(ZakoWindowTitleBar),
        matching: find.byType(ZakoThemeModeToggleButton),
      );
      final toggleIconLight = tester.widget<Icon>(
        find.descendant(
          of: titleToggleFinder,
          matching: find.byType(Icon),
        ),
      );
      final titleBarElem = tester.element(find.byType(ZakoWindowTitleBar));
      final bodyStyle = Theme.of(titleBarElem).textTheme.bodyMedium;
      expect(bodyStyle?.fontFamily, 'Microsoft YaHei UI');
      expect(bodyStyle?.fontFamilyFallback, contains('Segoe UI'));
      expect(bodyStyle?.fontSize, bodyStyle?.fontSize?.roundToDouble());
      expect(AppTokens.of(titleBarElem).emphasisWeight, FontWeight.w400);

      // All 4 caption slots in title bar have identical 46x38 geometry.
      expect(
        tester.getSize(
          find.descendant(
            of: find.byType(ZakoWindowTitleBar),
            matching: find.byType(ZakoThemeModeToggleButton),
          ),
        ),
        const Size(46.0, 38.0),
      );
      for (final tip in ['最小化', '最大化', '关闭窗口']) {
        expect(
          tester.getSize(
            find.descendant(
              of: find.byType(ZakoWindowTitleBar),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.label == tip,
              ),
            ),
          ),
          const Size(46.0, 38.0),
        );
      }

      // Toggle light -> dark via titlebar quick toggle.
      await tester.tap(
        find.descendant(
          of: find.byType(ZakoWindowTitleBar),
          matching: find.byType(ZakoThemeModeToggleButton),
        ),
      );
      await tester.pumpAndSettle();
      expect(bridge.lastAppliedBrightness, Brightness.dark);

      final toggleIconDark = tester.widget<Icon>(
        find.descendant(
          of: titleToggleFinder,
          matching: find.byType(Icon),
        ),
      );
      expect(toggleIconDark.color, isNot(toggleIconLight.color));

      // Navigate to 外观设置 and test 3 styles + ThemeMode selector + ZakoSwitch.
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观风格'));
      await tester.pumpAndSettle();
      expect(find.byType(AppearanceSettingsPage), findsOneWidget);
      expect(
        find.byType(Switch),
        resolveDefaultVisualStyle() == AppVisualStyle.material3
            ? findsWidgets
            : findsNothing,
      );

      await tester.tap(find.text('Material 3'));
      await tester.pumpAndSettle();
      expect(bridge.lastAppliedBackdropStyle, WindowBackdropStyle.solid);
      expect(find.byType(Switch), findsWidgets);

      await tester.tap(find.text('Fluent Mica'));
      await tester.pumpAndSettle();
      expect(bridge.lastAppliedBackdropStyle, WindowBackdropStyle.mica);
      expect(bridge.lastAppliedBrightness, Brightness.dark);
      expect(find.byType(Switch), findsNothing);

      await tester.tap(find.text('Fluent Acrylic'));
      await tester.pumpAndSettle();
      expect(bridge.lastAppliedBackdropStyle, WindowBackdropStyle.acrylic);
      expect(find.byType(Switch), findsNothing);
      expect(find.text('莫奈动态取色'), findsNothing);
      expect(find.text('应用主题色'), findsNothing);

      await tester.tap(find.text('深浅外观'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('浅色模式').last);
      await tester.pumpAndSettle();
      expect(bridge.lastAppliedBrightness, Brightness.light);
      expect(bridge.lastAppliedBackdropStyle, WindowBackdropStyle.acrylic);

      await tester.tap(find.text('Material 3'));
      await tester.pumpAndSettle();
      expect(bridge.lastAppliedBackdropStyle, WindowBackdropStyle.solid);
      expect(bridge.lastAppliedBrightness, Brightness.light);
      expect(find.byType(Switch), findsWidgets);
      expect(find.text('莫奈动态取色'), findsOneWidget);

      // Toggle off 莫奈动态取色 and check light preset swatch row.
      await tester.tap(find.byType(ZakoSwitch).last);
      await tester.pumpAndSettle();
      expect(find.text('樱粉'), findsOneWidget);
      final swatchCard = find.ancestor(
        of: find.text('樱粉'),
        matching: find.byType(ZakoCard),
      );
      final swatchBox = tester.widget<AnimatedContainer>(
        find.descendant(
          of: swatchCard.first,
          matching: find.byType(AnimatedContainer),
        ).first,
      );
      final swatchColor = (swatchBox.decoration as BoxDecoration).color!;
      expect(swatchColor.a, greaterThan(0.5));
      expect(swatchColor.computeLuminance(), greaterThan(0.5));
    },
  );

  test('iconEmptyState and iconScale stay bounded across desktop and touch viewports', () {
    final smallTouch = AppDensitySpec.resolve(
      viewportSize: const Size(360, 480),
      isDesktopPointer: false,
    );
    final largeDesktop = AppDensitySpec.resolve(
      viewportSize: const Size(1680, 960),
      isDesktopPointer: true,
    );
    expect(smallTouch.iconScale, inInclusiveRange(0.88, 1.0));
    expect(smallTouch.minTapTarget, greaterThanOrEqualTo(40.0));
    expect(largeDesktop.iconScale, 1.05);

    const scheme = ColorScheme.light();
    final smallMd3 = AppTokens.fromScheme(
      colorScheme: scheme,
      style: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
      density: smallTouch,
    );
    final largeFluent = AppTokens.fromScheme(
      colorScheme: scheme,
      style: AppVisualStyle.fluentMica,
      supportsNativeWindowEffects: true,
      density: largeDesktop,
    );
    expect(smallMd3.iconEmptyState, inInclusiveRange(40.0, 48.0));
    expect(largeFluent.iconEmptyState, inInclusiveRange(44.0, 52.0));
    expect(largeFluent.iconMd, lessThan(22.0));
  });

  testWidgets(
    'wide screen action overlay caps maxWidth and dismisses anchored menu + multi-select via Esc',
    (tester) async {
      final bridge = _DesktopTestWindowBridge();
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);

      await tester.pumpWidget(_buildApp(bridge));
      await tester.pumpAndSettle();

      expect(bridge.applyCount, 1);
      expect(bridge.lastAppliedBackdropStyle, WindowBackdropStyle.solid);
      expect(bridge.lastAppliedBrightness, Brightness.light);

      // Long-press on Home card opens centered width-capped Dialog on >= 600dp.
      final homeCard = find.descendant(
        of: find.byType(HomePage),
        matching: find.byType(ZakoVideoCard),
      );
      await tester.longPress(homeCard.first);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      final dialogContentSize = tester.getSize(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(SingleChildScrollView),
        ),
      );
      expect(dialogContentSize.width, lessThanOrEqualTo(440.0));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);

      // Right-click opens anchored menu, Esc dismisses it.
      final center = tester.getCenter(homeCard.first);
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await mouse.addPointer(location: center);
      await mouse.down(center);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('视频详情'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('视频详情'), findsNothing);

      // Navigate to 收藏夹 -> enter multi-select -> open batch menu -> 2 Esc steps.
      await tester.tap(find.text('收藏夹'));
      await tester.pumpAndSettle();
      expect(find.byType(FavoritesPage), findsOneWidget);

      await tester.tap(find.byTooltip('批量多选'));
      await tester.pumpAndSettle();
      expect(find.byType(MultiSelectTopBar), findsOneWidget);

      final favCard = find.descendant(
        of: find.byType(FavoritesPage),
        matching: find.byType(ZakoVideoCard),
      );
      await tester.tap(favCard.first);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('移出收藏'), findsOneWidget);

      // 1st Esc dismisses batch menu while keeping multi-select active.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('移出收藏'), findsNothing);
      expect(find.byType(MultiSelectTopBar), findsOneWidget);

      // 2nd Esc exits multi-select mode.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(MultiSelectTopBar), findsNothing);
    },
  );

  testWidgets(
    'MD3 desktop backdrop uses surfaceColor, HomePage search has no placeholder, and Favorites/History use lazy SliverList with scrollCacheExtent',
    (tester) async {
      final bridge = _DesktopTestWindowBridge();
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);

      await tester.pumpWidget(_buildApp(bridge));
      await tester.pumpAndSettle();

      // Verify MD3 desktop _RootBackdropHost uses surfaceColor (no seam vs navSurfaceColor).
      final homeElem = tester.element(find.byType(HomePage));
      final tokens = AppTokens.of(homeElem);
      final rootBackdropBox = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byType(ZakoWindowTitleBar),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final backdropColor = (rootBackdropBox.decoration as BoxDecoration).color;
      expect(backdropColor, tokens.surfaceColor);
      expect(backdropColor, isNot(tokens.navSurfaceColor));

      // Verify HomePage search bar has no placeholder text.
      final homeSearchField = tester.widget<TextField>(
        find.descendant(
          of: find.descendant(
            of: find.byType(HomePage),
            matching: find.byType(ZakoSearchBar),
          ),
          matching: find.byType(TextField),
        ),
      );
      expect(homeSearchField.decoration?.hintText, isNull);

      // Verify FavoritesPage retains explicit placeholder and uses lazy SliverList + scrollCacheExtent.
      await tester.tap(find.text('收藏夹'));
      await tester.pumpAndSettle();
      final favSearchField = tester.widget<TextField>(
        find.descendant(
          of: find.descendant(
            of: find.byType(FavoritesPage),
            matching: find.byType(ZakoSearchBar),
          ),
          matching: find.byType(TextField),
        ),
      );
      expect(favSearchField.decoration?.hintText, '搜索当前收藏夹...');

      final favScrollView = tester.widget<CustomScrollView>(
        find.descendant(
          of: find.byType(FavoritesPage),
          matching: find.byType(CustomScrollView),
        ),
      );
      expect(
        favScrollView.scrollCacheExtent,
        ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
      );
      expect(
        find.descendant(
          of: find.byType(FavoritesPage),
          matching: find.byType(SliverList),
        ),
        findsWidgets,
      );

      // Verify WatchHistoryPage uses lazy SliverList + scrollCacheExtent.
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('观看历史'));
      await tester.pumpAndSettle();
      final historyTokens = AppTokens.of(
        tester.element(find.byType(WatchHistoryPage)),
      );
      final historyScrollView = tester.widget<CustomScrollView>(
        find.descendant(
          of: find.byType(WatchHistoryPage),
          matching: find.byType(CustomScrollView),
        ),
      );
      expect(
        historyScrollView.scrollCacheExtent,
        ScrollCacheExtent.pixels(historyTokens.scrollCacheExtent),
      );
      expect(
        find.descendant(
          of: find.byType(WatchHistoryPage),
          matching: find.byType(SliverList),
        ),
        findsWidgets,
      );
    },
  );
}
