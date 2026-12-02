import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/config/app_version.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/features/detail/presentation/video_detail_page.dart';
import 'package:zako_viewer/features/downloads/presentation/downloads_page.dart';
import 'package:zako_viewer/features/favorites/presentation/favorites_page.dart';
import 'package:zako_viewer/features/history/presentation/watch_history_page.dart';
import 'package:zako_viewer/features/player/presentation/player_page.dart';
import 'package:zako_viewer/features/settings/presentation/about_page.dart';
import 'package:zako_viewer/features/settings/presentation/backup_restore_page.dart';
import 'package:zako_viewer/features/settings/presentation/datasource_settings_page.dart';
import 'package:zako_viewer/features/settings/presentation/download_settings_page.dart';
import 'package:zako_viewer/features/settings/presentation/log_viewer_page.dart';
import 'package:zako_viewer/features/settings/presentation/playback_settings_page.dart';
import 'package:zako_viewer/features/settings/presentation/privacy_settings_page.dart';
import 'package:zako_viewer/features/settings/presentation/settings_hub_page.dart';
import 'package:zako_viewer/features/settings/presentation/share_settings_page.dart';
import 'package:zako_viewer/features/watchlater/presentation/watch_later_page.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

ProviderContainer _createTestContainer({bool longPressShareUnlocked = true}) {
  return ProviderContainer(
    overrides: [
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(
            settings: AppSettingsState(
              cosAvUnlocked: true,
              longPressShareUnlocked: longPressShareUnlocked,
            ),
          ),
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
      expect(find.text('Cosplay 精选'), findsOneWidget);

      await tester.tap(find.text('Cosplay 精选'));
      await tester.pumpAndSettle();
      expect(find.text('Zygote 全局操作菜单与四字对齐弹窗基座'), findsOneWidget);

      await tester.tap(find.text('根目录'));
      await tester.pumpAndSettle();
      expect(find.text('Cosplay 精选'), findsOneWidget);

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
      await tester.tap(find.text('历史记录'));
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
      final container = _createTestContainer(longPressShareUnlocked: false);
      addTearDown(container.dispose);
      await _pumpApp(tester, container);

      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();

      // SettingsHubPage -> PrivacySettingsPage -> toggle cover blur
      await tester.scrollUntilVisible(find.text('全部设置'), 200);
      await tester.tap(find.text('全部设置'));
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

      // BackupRestorePage
      await tester.scrollUntilVisible(find.text('备份还原'), 200);
      await tester.tap(find.text('备份还原'));
      await tester.pumpAndSettle();
      expect(find.byType(BackupRestorePage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // Return to 我的 -> 关于应用 -> 5-tap unlock -> Share & DataSource & Logs
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('关于应用'), 200);
      await tester.tap(find.text('关于应用'));
      await tester.pumpAndSettle();
      expect(find.byType(AboutPage), findsOneWidget);

      final versionChip = find.text(kAppDisplayVersion);
      for (var i = 0; i < 5; i++) {
        await tester.tap(versionChip);
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pump();
      expect(container.read(settingsProvider).longPressShareUnlocked, isTrue);
      expect(container.read(settingsProvider).cosAvUnlocked, isTrue);
      ZakoToast.dismiss();

      // Open LogViewerPage from AboutPage
      await tester.tap(find.text('运行日志'));
      await tester.pumpAndSettle();
      expect(find.byType(LogViewerPage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // Return to 我的 and verify unlocked 分享设置 & 源站设置 open
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('分享设置'), -200);
      await tester.tap(find.text('分享设置'));
      await tester.pumpAndSettle();
      expect(find.byType(ShareSettingsPage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('源站设置'), 200);
      await tester.tap(find.text('源站设置'));
      await tester.pumpAndSettle();
      expect(find.byType(DataSourceSettingsPage), findsOneWidget);
    },
  );
}
