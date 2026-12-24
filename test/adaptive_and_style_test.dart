import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_glass_surface.dart';
import 'package:zako_viewer/shared/widgets/zako_page_topbar.dart';
import 'package:zako_viewer/shared/widgets/zako_profile_widgets.dart';
import 'package:zako_viewer/shared/widgets/zako_shell_nav.dart';
import 'package:zako_viewer/shared/widgets/zako_style_selector_group.dart';

import 'support/seed_fixtures.dart';

Widget _buildTestApp({
  required NoopWindowBridge windowBridge,
  required NoopStorageBridge storageBridge,
}) {
  return ProviderScope(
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
      windowBridgeProvider.overrideWithValue(windowBridge),
      storageBridgeProvider.overrideWithValue(storageBridge),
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
    'switches layout across breakpoints, centers side nav, and hides nav on pushed routes',
    (tester) async {
      final windowBridge = NoopWindowBridge();
      final storageBridge = NoopStorageBridge();

      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 800);

      await tester.pumpWidget(
        _buildTestApp(windowBridge: windowBridge, storageBridge: storageBridge),
      );
      await tester.pumpAndSettle();

      // Home header should NOT embed style switcher options directly.
      expect(find.text('Fluent Mica'), findsNothing);
      expect(find.text('Fluent Acrylic'), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);

      expect(find.byType(ZakoAdaptiveBottomNav), findsOneWidget);
      expect(find.byType(ZakoAdaptiveSideNav), findsNothing);
      final compactGrid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      expect(
        (compactGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        2,
      );

      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpAndSettle();

      expect(find.byType(ZakoAdaptiveBottomNav), findsNothing);
      final sideNavFinder = find.byType(ZakoAdaptiveSideNav);
      expect(sideNavFinder, findsOneWidget);
      final sideNav = tester.widget<ZakoAdaptiveSideNav>(sideNavFinder);
      expect(sideNav.extended, isTrue);
      expect(tester.getSize(sideNavFinder).width, 88.0);
      final spacers = tester
          .widgetList<Spacer>(
            find.descendant(of: sideNavFinder, matching: find.byType(Spacer)),
          )
          .toList();
      expect(spacers.map((s) => s.flex), [10, 12]);

      final expandedGrid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      expect(
        (expandedGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        greaterThanOrEqualTo(4),
      );

      // Push /settings/appearance from 我的 and verify side/bottom nav is hidden.
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观风格'));
      await tester.pumpAndSettle();
      expect(find.byType(AppearanceSettingsPage), findsOneWidget);
      expect(find.byType(ZakoAdaptiveSideNav), findsNothing);
      expect(find.byType(ZakoAdaptiveBottomNav), findsNothing);
    },
  );

  testWidgets(
    'appearance settings switches 3 styles with invariant icons & preserves Home scroll',
    (tester) async {
      final windowBridge = NoopWindowBridge();
      final storageBridge = NoopStorageBridge();

      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 720);

      await tester.pumpWidget(
        _buildTestApp(windowBridge: windowBridge, storageBridge: storageBridge),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
      await tester.pumpAndSettle();

      final initialOffset = tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;
      expect(initialOffset, greaterThan(0));

      // Navigate to 我的 -> 外观风格
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(find.text('外观风格'), findsOneWidget);
      await tester.tap(find.text('外观风格'));
      await tester.pumpAndSettle();
      expect(find.byType(AppearanceSettingsPage), findsOneWidget);
      expect(find.byType(ZakoAdaptiveBottomNav), findsNothing);

      void expectInvariantStyleIcons() {
        expect(
          find.byIcon(AppIcons.stylePreviewIcon(AppVisualStyle.material3)),
          findsOneWidget,
        );
        expect(
          find.byIcon(AppIcons.stylePreviewIcon(AppVisualStyle.fluentMica)),
          findsOneWidget,
        );
        expect(
          find.byIcon(AppIcons.stylePreviewIcon(AppVisualStyle.fluentAcrylic)),
          findsOneWidget,
        );
      }

      expectInvariantStyleIcons();

      if (resolveDefaultVisualStyle() != AppVisualStyle.material3) {
        await tester.tap(find.text('Material 3'));
        await tester.pumpAndSettle();
      }
      final countBeforeThreeSwitches = windowBridge.applyCount;

      await tester.tap(find.text('Fluent Mica'));
      await tester.pumpAndSettle();
      expect(windowBridge.lastAppliedBackdropStyle, WindowBackdropStyle.mica);
      expectInvariantStyleIcons();
      var tokens = AppTokens.of(
        tester.element(find.byType(AppearanceSettingsPage)),
      );
      expect(tokens.isFluent, isTrue);
      expect(tokens.cardRadius, 8.0);
      expect(tokens.cardBorderWidth, 1.0);
      expect(tokens.blurSigma, 0.0);

      await tester.tap(find.text('Fluent Acrylic'));
      await tester.pumpAndSettle();
      expect(windowBridge.lastAppliedBackdropStyle, WindowBackdropStyle.acrylic);
      expectInvariantStyleIcons();
      tokens = AppTokens.of(
        tester.element(find.byType(AppearanceSettingsPage)),
      );
      expect(tokens.isFluent, isTrue);
      expect(tokens.usesAcrylicBlur, isTrue);
      expect(tokens.blurSigma, 32.0);
      expect(
        find.descendant(
          of: find.byType(ZakoPageTopBar),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      await tester.tap(find.text('深浅外观'));
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsWidgets);
      await tester.tap(find.text('跟随系统').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Material 3'));
      await tester.pumpAndSettle();
      expect(windowBridge.lastAppliedBackdropStyle, WindowBackdropStyle.solid);
      expectInvariantStyleIcons();
      expect(windowBridge.applyCount, countBeforeThreeSwitches + 3);

      // Pop back to 我的 -> switch back to 推荐 tab and verify scroll offset.
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);

      await tester.tap(find.text('推荐').last);
      await tester.pumpAndSettle();
      final restoredOffset = tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;
      expect(restoredOffset, closeTo(initialOffset, 0.1));
      expect(
        AppTokens.of(tester.element(find.byType(HomePage))).isFluent,
        isFalse,
      );
    },
  );

  testWidgets(
    'search filtering, pagination toggle, and Zygote menu/confirm work in MD3 & Fluent',
    (tester) async {
      final windowBridge = NoopWindowBridge();
      final storageBridge = NoopStorageBridge();

      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);

      await tester.pumpWidget(
        _buildTestApp(windowBridge: windowBridge, storageBridge: storageBridge),
      );
      await tester.pumpAndSettle();

      // Search filtering
      await tester.enterText(find.byType(TextField), 'Zygote');
      await tester.pumpAndSettle();
      expect(find.text('Zygote 全局操作菜单与四字对齐弹窗基座'), findsOneWidget);
      expect(find.text('WinUI 3 原生 Mica 与亚克力合成体验演示'), findsNothing);

      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pumpAndSettle();
      expect(find.text('WinUI 3 原生 Mica 与亚克力合成体验演示'), findsOneWidget);

      // Pagination mode toggle
      final gridLayoutBtnFinder = find.ancestor(
        of: find.byTooltip('按页排布'),
        matching: find.byType(ZakoIconButton),
      );
      final gridLayoutBtn = tester.widget<ZakoIconButton>(gridLayoutBtnFinder);
      expect(gridLayoutBtn.active, isFalse);
      expect(gridLayoutBtn.tonal, isTrue);

      await tester.tap(find.byTooltip('按页排布'));
      await tester.pumpAndSettle();
      expect(find.text('下一页'), findsOneWidget);
      final pagedLayoutBtnFinder = find.ancestor(
        of: find.byTooltip('瀑布流'),
        matching: find.byType(ZakoIconButton),
      );
      final pagedLayoutBtn = tester.widget<ZakoIconButton>(
        pagedLayoutBtnFinder,
      );
      expect(pagedLayoutBtn.active, isFalse);
      expect(pagedLayoutBtn.tonal, isTrue);

      await tester.tap(find.byTooltip('瀑布流'));
      await tester.pumpAndSettle();
      expect(find.text('下一页'), findsNothing);

      const expectedLabels = [
        '加入收藏',
        '稍后再看',
        '视频详情',
        '文件信息',
        '删除文件',
      ];

      Future<void> verifyMenuAndDialog() async {
        final firstCard = find.text('WinUI 3 原生 Mica 与亚克力合成体验演示');
        await tester.longPress(firstCard);
        await tester.pumpAndSettle();

        expect(find.text('批量多选'), findsNothing);
        double previousDy = -1;
        for (final label in expectedLabels) {
          final finder = find.text(label);
          expect(finder, findsOneWidget);
          final dy = tester.getTopLeft(finder).dy;
          expect(dy, greaterThan(previousDy));
          previousDy = dy;
        }
        expect(find.text('查看路径、大小与本地状态'), findsOneWidget);

        await tester.tap(find.text('删除文件'));
        await tester.pumpAndSettle();
        expect(find.text('取消操作'), findsOneWidget);
        expect(find.text('确认删除'), findsOneWidget);

        await tester.tap(find.text('取消操作'));
        await tester.pumpAndSettle();
        expect(find.text('确认删除'), findsNothing);

        await tester.tap(firstCard, buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        for (final label in expectedLabels) {
          expect(find.text(label), findsOneWidget);
        }
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      }

      // Verify in MD3
      await verifyMenuAndDialog();

      // Switch to Fluent Acrylic via 我的 -> 外观风格 and return to 推荐
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观风格'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fluent Acrylic'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('推荐').first);
      await tester.pumpAndSettle();
      await verifyMenuAndDialog();
    },
  );

  testWidgets(
    'MD3 side nav and bottom nav share navSurfaceColor and 1px divider while Fluent desktop stays transparent',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;

      for (final brightness in [Brightness.light, Brightness.dark]) {
        final windowBridge = NoopWindowBridge();
        final storageBridge = NoopStorageBridge();
        final container = ProviderContainer(
          overrides: [
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                AppPreferencesSnapshot(
                  visualStyle: AppVisualStyle.material3,
                  themeMode:
                      brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
                  settings: const AppSettingsState(activeSourceId: 'mock_video'),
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
            storageBridgeProvider.overrideWithValue(storageBridge),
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
        addTearDown(container.dispose);

        tester.view.physicalSize = const Size(420, 800);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const ZakoViewerApp(),
          ),
        );
        await tester.pumpAndSettle();

        final bottomFinder = find.byType(ZakoAdaptiveBottomNav);
        expect(bottomFinder, findsOneWidget);
        final bottomTokens = AppTokens.of(tester.element(bottomFinder));
        final bottomChromeBox = tester.widget<DecoratedBox>(
          find.descendant(
            of: find.descendant(
              of: bottomFinder,
              matching: find.byType(ZakoChromeBarSurface),
            ),
            matching: find.byType(DecoratedBox),
          ).first,
        );
        final bottomDecoration = bottomChromeBox.decoration as BoxDecoration;
        expect(bottomDecoration.color, bottomTokens.navSurfaceColor);
        expect(bottomDecoration.color, isNot(bottomTokens.surfaceColor));
        final bottomBorder = bottomDecoration.border! as Border;
        expect(bottomBorder.top.color, bottomTokens.dividerColor);
        expect(bottomBorder.top.width, bottomTokens.borderWidth);
        expect(
          find.descendant(of: bottomFinder, matching: find.byType(BackdropFilter)),
          findsNothing,
        );

        // Tablet landscape: side nav shares the exact same tonal navSurfaceColor and 1px right divider.
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpAndSettle();
        final sideFinder = find.byType(ZakoAdaptiveSideNav);
        expect(sideFinder, findsOneWidget);
        final sideTokens = AppTokens.of(tester.element(sideFinder));

        BoxDecoration currentSideDecoration() {
          final box = tester.widget<DecoratedBox>(
            find.descendant(
              of: find.descendant(
                of: sideFinder,
                matching: find.byType(ZakoChromeBarSurface),
              ),
              matching: find.byType(DecoratedBox),
            ).first,
          );
          return box.decoration as BoxDecoration;
        }

        final homeSideDecoration = currentSideDecoration();
        expect(homeSideDecoration.color, sideTokens.navSurfaceColor);
        expect(homeSideDecoration.color, bottomDecoration.color);
        expect(homeSideDecoration.color, isNot(sideTokens.surfaceColor));
        final sideBorder = homeSideDecoration.border! as Border;
        expect(sideBorder.right.color, sideTokens.dividerColor);
        expect(sideBorder.right.width, sideTokens.borderWidth);
        expect(
          find.descendant(of: sideFinder, matching: find.byType(BackdropFilter)),
          findsNothing,
        );

        // Switching across 推荐 / 收藏夹 / 我的 keeps side nav color unchanged.
        await tester.tap(find.text('收藏夹'));
        await tester.pumpAndSettle();
        expect(currentSideDecoration().color, sideTokens.navSurfaceColor);

        await tester.tap(find.text('我的'));
        await tester.pumpAndSettle();
        expect(currentSideDecoration().color, sideTokens.navSurfaceColor);
      }

      // Desktop Fluent Mica & Acrylic must keep Layer 0 side nav strictly transparent.
      for (final fluentStyle in [
        AppVisualStyle.fluentMica,
        AppVisualStyle.fluentAcrylic,
      ]) {
        final desktopBridge = _DesktopFluentTestWindowBridge();
        final container = ProviderContainer(
          overrides: [
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                AppPreferencesSnapshot(
                  visualStyle: fluentStyle,
                  settings: const AppSettingsState(activeSourceId: 'mock_video'),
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
            windowBridgeProvider.overrideWithValue(desktopBridge),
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
        addTearDown(container.dispose);

        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const ZakoViewerApp(),
          ),
        );
        await tester.pumpAndSettle();

        final sideFinder = find.byType(ZakoAdaptiveSideNav);
        expect(sideFinder, findsOneWidget);
        final tokens = AppTokens.of(tester.element(sideFinder));
        expect(
          find.descendant(
            of: sideFinder,
            matching: find.byType(ZakoChromeBarSurface),
          ),
          findsNothing,
        );
        final box = tester.widget<DecoratedBox>(
          find.descendant(
            of: sideFinder,
            matching: find.byType(DecoratedBox),
          ).first,
        );
        expect((box.decoration as BoxDecoration).color, tokens.transparent);
      }
    },
  );

  testWidgets(
    'ProfilePage scrolls header inside halo ListView and SettingsPageScaffold clips body below transparent MD3 topbar',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 560)
        ..padding = const FakeViewPadding(top: 32);

      Future<void> pumpStandalonePage({
        required Widget page,
        required AppVisualStyle style,
        required Brightness brightness,
        required bool supportsNativeWindowEffects,
      }) async {
        final windowBridge = supportsNativeWindowEffects
            ? _DesktopFluentTestWindowBridge()
            : NoopWindowBridge();
        final scheme = AppThemeBuilder.resolveColorScheme(
          brightness: brightness,
          visualStyle: style,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appPreferencesStoreProvider.overrideWithValue(
                InMemoryAppPreferencesStore(
                  AppPreferencesSnapshot(
                    visualStyle: style,
                    settings: const AppSettingsState(activeSourceId: 'mock_video'),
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
              enabledContentSourcesProvider.overrideWithValue(const []),
              windowBridgeProvider.overrideWithValue(windowBridge),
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
            child: MaterialApp(
              key: ValueKey(
                '${page.runtimeType}_${style.name}_${brightness.name}',
              ),
              theme: AppThemeBuilder.buildMaterialTheme(
                colorScheme: scheme,
                visualStyle: style,
                supportsNativeWindowEffects: supportsNativeWindowEffects,
              ),
              home: page,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pump(const Duration(milliseconds: 60));
      }

      AnimatedContainer findTopBarContainer(Finder topBarFinder) =>
          tester.widget<AnimatedContainer>(
            find.descendant(
              of: topBarFinder,
              matching: find.byType(AnimatedContainer),
            ).first,
          );

      // MD3 Light & Dark: ProfilePage scrolls header inside ListView; no fixed topbar overlay.
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await pumpStandalonePage(
          page: const ProfilePage(),
          style: AppVisualStyle.material3,
          brightness: brightness,
          supportsNativeWindowEffects: false,
        );

        final scaffoldFinder = find.byType(Scaffold).first;
        final haloFinder = find.byType(ZakoAmbientHaloBackdrop);
        final listViewFinder = find.byType(ListView);

        expect(haloFinder, findsOneWidget);
        expect(find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey), findsOneWidget);
        expect(find.ancestor(of: scaffoldFinder, matching: haloFinder), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.byType(ZakoPageTopBar), findsNothing);

        final scaffold = tester.widget<Scaffold>(scaffoldFinder);
        expect(scaffold.backgroundColor, Colors.transparent);
        expect(scaffold.extendBodyBehindAppBar, isFalse);
        expect(scaffold.appBar, isNull);

        expect(tester.getTopLeft(listViewFinder).dy, 32.0);
        final headerTitleFinder = find.text('我的');
        final themeToggleFinder = find.byType(ZakoThemeModeToggleButton);
        final settingsButtonFinder = find.byTooltip('设置');
        expect(
          find.descendant(of: listViewFinder, matching: headerTitleFinder),
          findsOneWidget,
        );
        expect(
          find.descendant(of: listViewFinder, matching: themeToggleFinder),
          findsOneWidget,
        );
        expect(
          find.descendant(of: listViewFinder, matching: settingsButtonFinder),
          findsOneWidget,
        );

        final restTitleTop = tester.getTopLeft(headerTitleFinder).dy;
        await tester.drag(listViewFinder, const Offset(0, -160));
        await tester.pump(const Duration(milliseconds: 240));
        final scrolledTitleCount = headerTitleFinder.evaluate().length;
        if (scrolledTitleCount > 0) {
          expect(tester.getTopLeft(headerTitleFinder).dy, lessThan(restTitleTop));
        }
        expect(tester.takeException(), isNull);
      }

      // MD3 Light & Dark: SettingsPageScaffold uses Column(transparent ZakoPageTopBar, Expanded(ListView)).
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await pumpStandalonePage(
          page: const SettingsHubPage(),
          style: AppVisualStyle.material3,
          brightness: brightness,
          supportsNativeWindowEffects: false,
        );

        final scaffoldFinder = find.byType(Scaffold).first;
        final topBarFinder = find.byType(ZakoPageTopBar);
        final haloFinder = find.byType(ZakoAmbientHaloBackdrop);
        final listViewFinder = find.byType(ListView);
        final firstGroupFinder = find.byType(ZakoSettingsGroup).first;

        expect(haloFinder, findsOneWidget);
        expect(find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey), findsOneWidget);
        expect(find.ancestor(of: scaffoldFinder, matching: haloFinder), findsOneWidget);
        expect(find.ancestor(of: topBarFinder, matching: haloFinder), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        final scaffold = tester.widget<Scaffold>(scaffoldFinder);
        expect(scaffold.backgroundColor, Colors.transparent);
        expect(scaffold.extendBodyBehindAppBar, isFalse);
        expect(scaffold.appBar, isNull);

        final topBarRect = tester.getRect(topBarFinder);
        final listViewRect = tester.getRect(listViewFinder);
        final tokens = AppTokens.of(tester.element(topBarFinder));
        expect(topBarRect.top, 32.0);
        expect(topBarRect.height, kToolbarHeight);
        expect(listViewRect.top, topBarRect.bottom);
        expect(tester.getTopLeft(firstGroupFinder).dy, topBarRect.bottom + tokens.md);

        final restContainer = findTopBarContainer(topBarFinder);
        expect(restContainer.duration, const Duration(milliseconds: 180));
        expect(restContainer.curve, Curves.easeOutCubic);
        expect((restContainer.decoration! as BoxDecoration).color, Colors.transparent);
        final restBorder =
            (restContainer.foregroundDecoration! as BoxDecoration).border! as Border;
        expect(restBorder.bottom.color.a, 0.0);

        await tester.drag(listViewFinder, const Offset(0, -160));
        await tester.pump(const Duration(milliseconds: 240));
        final scrollablePosition = tester
            .state<ScrollableState>(
              find.descendant(
                of: listViewFinder,
                matching: find.byType(Scrollable),
              ),
            )
            .position;
        expect(scrollablePosition.pixels, greaterThan(ZakoPageTopBar.kScrollUnderThreshold));
        expect(tester.getRect(listViewFinder).top, topBarRect.bottom);

        final scrolledContainer = findTopBarContainer(topBarFinder);
        expect((scrolledContainer.decoration! as BoxDecoration).color, Colors.transparent);
        final scrolledBorder =
            (scrolledContainer.foregroundDecoration! as BoxDecoration).border! as Border;
        expect(scrolledBorder.bottom.width, 1.0);
        expect(scrolledBorder.bottom.color, tokens.dividerColor);

        await tester.drag(listViewFinder, const Offset(0, 220));
        await tester.pump(const Duration(milliseconds: 240));
        final returnedContainer = findTopBarContainer(topBarFinder);
        expect((returnedContainer.decoration! as BoxDecoration).color, Colors.transparent);
        final returnedBorder =
            (returnedContainer.foregroundDecoration! as BoxDecoration).border! as Border;
        expect(returnedBorder.bottom.color.a, 0.0);
        expect(tester.takeException(), isNull);
      }

      // Fluent Mica & Acrylic: halo passes through cleanly, zero topbar blur, native translucency preserved.
      for (final fluentStyle in [
        AppVisualStyle.fluentMica,
        AppVisualStyle.fluentAcrylic,
      ]) {
        await pumpStandalonePage(
          page: const ProfilePage(),
          style: fluentStyle,
          brightness: Brightness.dark,
          supportsNativeWindowEffects: true,
        );
        expect(find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey), findsNothing);
        expect(find.byType(ZakoPageTopBar), findsNothing);
        expect(
          find.descendant(of: find.byType(ListView), matching: find.text('我的')),
          findsOneWidget,
        );
        final profileScaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        expect(profileScaffold.extendBodyBehindAppBar, isFalse);
        expect(profileScaffold.backgroundColor, Colors.transparent);
        expect(tester.takeException(), isNull);

        await pumpStandalonePage(
          page: const SettingsHubPage(),
          style: fluentStyle,
          brightness: Brightness.dark,
          supportsNativeWindowEffects: true,
        );
        final topBarFinder = find.byType(ZakoPageTopBar);
        final listViewFinder = find.byType(ListView);
        expect(find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey), findsNothing);
        expect(
          find.descendant(of: topBarFinder, matching: find.byType(BackdropFilter)),
          findsNothing,
        );
        final settingsScaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        final tokens = AppTokens.of(tester.element(topBarFinder));
        expect(settingsScaffold.extendBodyBehindAppBar, isFalse);
        expect(settingsScaffold.backgroundColor, tokens.surfaceColor);
        expect(tokens.surfaceColor.a, lessThan(1.0));

        await tester.drag(listViewFinder, const Offset(0, -160));
        await tester.pump(const Duration(milliseconds: 240));
        final scrolledContainer = findTopBarContainer(topBarFinder);
        expect(
          (scrolledContainer.decoration! as BoxDecoration).color,
          tokens.topBarScrolledColor,
        );
        final scrolledBorder =
            (scrolledContainer.foregroundDecoration! as BoxDecoration).border! as Border;
        expect(scrolledBorder.bottom.color, tokens.borderColor);
        expect(tester.takeException(), isNull);
      }
    },
  );
}

class _DesktopFluentTestWindowBridge extends NoopWindowBridge {
  @override
  bool get usesCustomTitleBar => true;

  @override
  bool get supportsNativeWindowEffects => true;
}
