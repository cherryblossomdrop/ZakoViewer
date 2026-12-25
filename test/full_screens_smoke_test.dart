import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/downloads/downloads_api.dart';
import 'package:zako_viewer/features/favorites/favorites_api.dart';
import 'package:zako_viewer/features/history/history_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/features/watchlater/watchlater_api.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

import 'support/seed_fixtures.dart';

ProviderContainer _createTestContainer({bool externalPluginsUnlocked = false}) {
  return ProviderContainer(
    overrides: [
      ...seedRepositoryOverrides(),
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
      await tester.scrollUntilVisible(
        find.text('WinUI 3 原生 Mica 与亚克力合成体验演示'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(find.text('WinUI 3 原生 Mica 与亚克力合成体验演示'));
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
      await tester.enterText(
        find.byType(TextField).first,
        'socks5://127.0.0.1:1080',
      );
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

  testWidgets(
    'Detail description collapse/expand, gallery viewer swipe/Esc, metadataLinks entity filter & legacy tag fallback',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 840);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = _createTestContainer();
      addTearDown(container.dispose);

      const richVideo = VideoItem(
        id: 'detail_v32',
        title: 'Detail v3.2 Sample',
        subtitle: 'LegacyAuthor',
        publishDate: '2026-12-22',
        duration: '05:00',
        posterSeed: 32,
        sections: [
          DetailTextSection(
            title: '简介',
            content: '第一行简介内容用于验证三行折叠展开交互效果。第二行继续填充更多文字内容以确保在窄屏手机宽度下必定超出三行限制，同时确保字符长度超过一百二十字以稳定触发折叠开关。第三行继续补充详细信息说明，第四行测试文字应该在默认收起时被隐藏，仅在点击展开后完整显示。',
          ),
          DetailGallerySection(
            title: '预览图集',
            items: [
              DetailGalleryItem(url: 'https://cdn.example.com/gallery_1.jpg'),
              DetailGalleryItem(url: 'https://cdn.example.com/gallery_2.jpg'),
              DetailGalleryItem(url: 'https://cdn.example.com/gallery_3.jpg'),
            ],
          ),
          DetailChipsSection(
            title: '人物',
            items: [
              DetailChipItem(kind: 'actor', label: '示例人物', value: 'actor_demo'),
            ],
          ),
          DetailChipsSection(
            title: '系列',
            items: [
              DetailChipItem(
                kind: 'series',
                label: '示例系列',
                value: 'series_demo',
              ),
            ],
          ),
        ],
      );

      final legacyVideo = richVideo.copyWith(
        id: 'detail_legacy',
        sections: const [],
      );
      container.read(remoteVideosCacheProvider.notifier).putAll([
        richVideo,
        legacyVideo,
      ]);

      final router = GoRouter(
        initialLocation: '/detail-rich',
        routes: [
          GoRoute(
            path: '/home',
            builder: (context, state) {
              final q = state.uri.queryParameters;
              return Scaffold(
                body: HomePage(
                  initialQuery: q['q'] ?? '',
                  initialEntityKind: q['entityKind'] ?? '',
                  initialEntityValue: q['entityValue'] ?? '',
                  initialEntityLabel: q['entityLabel'] ?? '',
                  initialEntityTitle: q['entityTitle'] ?? '',
                ),
              );
            },
          ),
          // Mirrors the app router: person/entity chips push /entity above
          // the detail route instead of replacing it with /home.
          GoRoute(
            path: '/entity',
            builder: (context, state) {
              final q = state.uri.queryParameters;
              return Scaffold(
                body: HomePage(
                  initialEntityKind: q['entityKind'] ?? '',
                  initialEntityValue: q['entityValue'] ?? '',
                  initialEntityLabel: q['entityLabel'] ?? '',
                  initialEntityTitle: q['entityTitle'] ?? '',
                  initialEntitySourceId: q['entitySourceId'] ?? '',
                  isPushedEntityPage: true,
                ),
              );
            },
          ),
          GoRoute(
            path: '/detail-rich',
            builder: (_, _) => const VideoDetailPage(videoId: 'detail_v32'),
          ),
          GoRoute(
            path: '/detail-legacy',
            builder: (_, _) => const VideoDetailPage(videoId: 'detail_legacy'),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            theme: AppThemeBuilder.buildMaterialTheme(
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF4F46E5),
                brightness: Brightness.light,
              ),
              visualStyle: AppVisualStyle.material3,
              supportsNativeWindowEffects: false,
            ),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Description collapses by default and toggles cleanly.
      final detailScrollable = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('简介'),
        200,
        scrollable: detailScrollable,
      );
      expect(find.text('简介'), findsOneWidget);
      expect(find.text('展开全部'), findsOneWidget);
      await tester.tap(find.text('展开全部'));
      await tester.pump();
      expect(find.text('收起简介'), findsOneWidget);
      await tester.tap(find.text('收起简介'));
      await tester.pump();
      expect(find.text('展开全部'), findsOneWidget);

      // 2. Gallery strip opens viewer, steps page 1/3 -> 2/3, closes on Esc.
      await tester.scrollUntilVisible(
        find.text('预览图集'),
        200,
        scrollable: detailScrollable,
      );
      expect(find.text('预览图集'), findsOneWidget);
      final thumbFinder = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(GestureDetector),
      );
      await tester.tap(thumbFinder.first);
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      await tester.tap(find.byTooltip('下一张'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsNothing);

      // 3. Structured chips section pushes the entity aggregation page with
      // its filter banner (empty searchQuery). The person chip stays
      // present and tappable; its role label is normalized to the neutral
      // performer title instead of echoing the section heading.
      await tester.scrollUntilVisible(
        find.text('示例人物'),
        200,
        scrollable: detailScrollable,
      );
      expect(find.text('示例人物'), findsOneWidget);
      await tester.tap(find.text('示例人物'));
      await tester.pumpAndSettle();
      expect(find.text('人物 · 示例人物'), findsOneWidget);
      expect(find.text('人物 · 示例人物'), findsNothing);
      expect(container.read(homeFeedProvider).searchQuery, isEmpty);
      expect(
        container.read(homeFeedProvider).entityFilter,
        const VideoEntityFilter(
          kind: 'actor',
          value: 'actor_demo',
          label: '示例人物',
          title: '人物',
        ),
      );
      await tester.tap(find.text('退出聚合'));
      await tester.pumpAndSettle();
      expect(container.read(homeFeedProvider).entityFilter, isNull);

      // 4. Item without sections renders no description/gallery blocks.
      router.go('/detail-legacy');
      await tester.pumpAndSettle();
      expect(find.text('简介'), findsNothing);
      expect(find.text('预览图集'), findsNothing);
    },
  );
}
