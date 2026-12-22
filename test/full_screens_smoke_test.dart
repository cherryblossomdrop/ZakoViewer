import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/downloads/downloads_api.dart';
import 'package:zako_viewer/features/favorites/favorites_api.dart';
import 'package:zako_viewer/features/history/history_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/features/watchlater/watchlater_api.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

ProviderContainer _createTestContainer({bool externalPluginsUnlocked = false}) {
  return ProviderContainer(
    overrides: [
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(
            settings: AppSettingsState(
              activeSourceId: 'mock_video',
              externalPluginsUnlocked: externalPluginsUnlocked,
            ),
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
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(
        const AppStoragePaths(
          rootDir: './data',
          dbDir: './data/db',
          cacheDir: './data/cache',
          logsDir: './data/logs',
          configDir: './data/config',
        ),
      ),
    ],
  );
}

Future<void> _pumpApp(WidgetTester tester, ProviderContainer container) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 840);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const ZakoViewerApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Favorites subfolder navigation, VideoDetailPage, and PlayerPage fullscreen lifecycle',
    (tester) async {
      addTearDown(tester.view.reset);
      final container = _createTestContainer();
      addTearDown(container.dispose);
      await _pumpApp(tester, container);

      // 1. FavoritesPage: enter subfolder and return via breadcrumb.
      await tester.tap(find.text('收藏夹'));
      await tester.pumpAndSettle();
      expect(find.byType(FavoritesPage), findsOneWidget);
      expect(find.text('设计精选'), findsOneWidget);

      await tester.tap(find.text('设计精选'));
      await tester.pumpAndSettle();
      expect(find.text('Zygote 全局操作菜单与四字对齐弹窗基座'), findsOneWidget);

      await tester.tap(find.text('根目录'));
      await tester.pumpAndSettle();
      expect(find.text('设计精选'), findsOneWidget);

      // 2. VideoDetailPage -> PlayerPage fullscreen toggle & pop reset.
      await tester.tap(find.text('推荐').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('WinUI 3 原生 Mica 与亚克力合成体验演示'));
      await tester.pumpAndSettle();
      expect(find.byType(VideoDetailPage), findsOneWidget);

      await tester.tap(find.byTooltip('全屏播放'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(container.read(fullscreenPlayerModeProvider), isTrue);

      await tester.tap(find.byTooltip('退出播放'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byType(PlayerPage), findsNothing);
      expect(container.read(fullscreenPlayerModeProvider), isFalse);
      expect(find.byType(VideoDetailPage), findsOneWidget);
    },
  );

  testWidgets(
    'DownloadsPage, WatchHistoryPage, and WatchLaterPage smoke checks',
    (tester) async {
      addTearDown(tester.view.reset);
      final container = _createTestContainer();
      addTearDown(container.dispose);
      await _pumpApp(tester, container);

      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(find.text('片库概览'), findsOneWidget);
      expect(find.text('观看历史'), findsOneWidget);
      expect(find.text('离线下载'), findsOneWidget);
      expect(find.text('稍后再看'), findsOneWidget);

      // DownloadsPage: switch tabs and toggle pause/resume.
      await tester.tap(find.text('离线下载'));
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(find.text('已完成 (4)'), findsOneWidget);
      expect(find.text('下载中 (3)'), findsOneWidget);

      await tester.tap(find.text('下载中 (3)'));
      await tester.pumpAndSettle();
      expect(find.text('Zygote 全局操作菜单与四字对齐弹窗基座'), findsOneWidget);
      await tester.tap(find.byTooltip('暂停下载').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('已暂停'), findsWidgets);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // WatchHistoryPage
      await tester.tap(find.text('观看历史'));
      await tester.pumpAndSettle();
      expect(find.byType(WatchHistoryPage), findsOneWidget);
      expect(find.text('今天'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // WatchLaterPage
      await tester.tap(find.text('稍后再看'));
      await tester.pumpAndSettle();
      expect(find.byType(WatchLaterPage), findsOneWidget);
      expect(find.text('Android 12+ 莫奈动态取色与低饱和材质适配'), findsOneWidget);
    },
  );

  testWidgets(
    'Settings hub, subpages, BackupRestore, and About 5-tap unlock flow',
    (tester) async {
      addTearDown(tester.view.reset);
      final container = _createTestContainer(externalPluginsUnlocked: false);
      addTearDown(container.dispose);
      await _pumpApp(tester, container);

      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();

      // Locked ProfilePage hides external plugin management entry.
      expect(find.text('插件管理'), findsNothing);
      expect(find.textContaining('当前数据源'), findsNothing);

      // SettingsHubPage via top-right gear -> PrivacySettingsPage -> toggle cover blur
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsHubPage), findsOneWidget);

      await tester.tap(find.text('隐私设置'));
      await tester.pumpAndSettle();
      expect(find.byType(PrivacySettingsPage), findsOneWidget);
      expect(container.read(coverBlurEnabledProvider), isFalse);
      await tester.tap(find.text('封面高斯模糊'));
      await tester.pumpAndSettle();
      expect(container.read(coverBlurEnabledProvider), isTrue);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // PlaybackSettingsPage
      await tester.tap(find.text('播放设置'));
      await tester.pumpAndSettle();
      expect(find.byType(PlaybackSettingsPage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // DownloadSettingsPage
      await tester.tap(find.text('下载设置'));
      await tester.pumpAndSettle();
      expect(find.byType(DownloadSettingsPage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // ShareSettingsPage
      await tester.tap(find.text('分享设置'));
      await tester.pumpAndSettle();
      expect(find.byType(ShareSettingsPage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // BackupRestorePage
      await tester.scrollUntilVisible(find.text('备份还原'), 200);
      await tester.tap(find.text('备份还原'));
      await tester.pumpAndSettle();
      expect(find.byType(BackupRestorePage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // Return to 我的 -> 关于 ZakoViewer -> 5-tap unlock -> Logs & DataSource
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('关于 ZakoViewer'), 200);
      await tester.tap(find.text('关于 ZakoViewer'));
      await tester.pumpAndSettle();
      expect(find.byType(AboutPage), findsOneWidget);

      final versionChip = find.text(kAppDisplayVersion);
      for (var i = 0; i < 5; i++) {
        await tester.tap(versionChip);
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pump();
      expect(container.read(externalPluginsUnlockedProvider), isTrue);
      ZakoToast.dismiss();

      // Open LogViewerPage from AboutPage
      await tester.scrollUntilVisible(find.text('运行日志'), 200);
      await tester.tap(find.text('运行日志'));
      await tester.pumpAndSettle();
      expect(find.byType(LogViewerPage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // Return to 我的 and verify active source status bar & 插件管理 open
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('当前数据源 · Mock Video'), -200);
      expect(find.text('当前数据源 · Mock Video'), findsOneWidget);
      expect(find.text('已启用 1 个插件'), findsOneWidget);
      expect(find.text('插件管理'), findsOneWidget);
      await tester.tap(find.text('插件管理'));
      await tester.pumpAndSettle();
      expect(find.byType(DataSourceSettingsPage), findsOneWidget);
    },
  );

  testWidgets(
    'NetworkProxySettingsPage switches modes, rejects bad address, saves valid custom proxy, and keeps 0 BackdropFilter',
    (tester) async {
      addTearDown(NetworkProxyRuntime.resetForTest);
      final container = _createTestContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppThemeBuilder.buildMaterialTheme(
              colorScheme: AppThemeBuilder.resolveColorScheme(
                brightness: Brightness.light,
                visualStyle: AppVisualStyle.material3,
              ),
              visualStyle: AppVisualStyle.material3,
              supportsNativeWindowEffects: false,
            ),
            home: const NetworkProxySettingsPage(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('网络代理'), findsOneWidget);
      expect(find.text('直连'), findsWidgets);
      expect(find.byType(BackdropFilter), findsNothing);

      // Select custom mode via dropdown
      await tester.tap(find.text('直连').last);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.text('自定义 HTTP 代理'));
      await tester.pump(const Duration(milliseconds: 120));

      // Invalid proxy shows inline validation error
      await tester.enterText(find.byType(TextField).first, 'socks5://127.0.0.1:1080');
      await tester.tap(find.text('保存配置'));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.textContaining('仅支持 HTTP/HTTPS 代理'), findsOneWidget);
      expect(NetworkProxyRuntime.current.mode, NetworkProxyMode.direct);

      // Valid custom proxy persists and activates NetworkProxyRuntime immediately
      await tester.enterText(find.byType(TextField).first, '127.0.0.1:7890');
      await tester.tap(find.text('保存配置'));
      await tester.pump(const Duration(milliseconds: 120));
      expect(NetworkProxyRuntime.current.mode, NetworkProxyMode.custom);
      expect(NetworkProxyRuntime.current.hostPort, '127.0.0.1:7890');
      expect(
        container.read(settingsProvider).networkProxyConfig.hostPort,
        '127.0.0.1:7890',
      );
      ZakoToast.dismiss();
    },
  );
}
