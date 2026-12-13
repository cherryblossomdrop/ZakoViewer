import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/core/theme/app_icons.dart';
import 'package:zako_viewer/core/theme/app_tokens.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_page_topbar.dart';
import 'package:zako_viewer/shared/widgets/zako_shell_nav.dart';

Widget _buildTestApp({
  required NoopWindowBridge windowBridge,
  required NoopStorageBridge storageBridge,
}) {
  return ProviderScope(
    overrides: [
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          const AppPreferencesSnapshot(
            settings: AppSettingsState(
              cosAvUnlocked: true,
              longPressShareUnlocked: true,
            ),
          ),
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
      await tester.tap(find.text('外观设置'));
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

      // Navigate to 我的 -> 外观设置
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(find.text('外观设置'), findsOneWidget);
      await tester.tap(find.text('外观设置'));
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
      expect(windowBridge.lastAppliedStyle, AppVisualStyle.fluentMica);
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
      expect(windowBridge.lastAppliedStyle, AppVisualStyle.fluentAcrylic);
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
      expect(windowBridge.lastAppliedStyle, AppVisualStyle.material3);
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

      // Switch to Fluent Acrylic via 我的 -> 外观设置 and return to 推荐
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观设置'));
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
}
