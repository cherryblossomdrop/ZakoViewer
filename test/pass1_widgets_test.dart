import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/shared/widgets/folder_tree_dialog.dart';
import 'package:zako_viewer/shared/widgets/local_file_info_dialog.dart';
import 'package:zako_viewer/shared/widgets/multi_select_top_bar.dart';
import 'package:zako_viewer/shared/widgets/video_action_menu.dart';
import 'package:zako_viewer/shared/widgets/wavy_progress_slider.dart';
import 'package:zako_viewer/shared/widgets/zako_page_topbar.dart';
import 'package:zako_viewer/shared/widgets/zako_shell_nav.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';
import 'package:zako_viewer/shared/widgets/zako_window_title_bar.dart';

import 'support/seed_fixtures.dart';

class _DesktopWindowBridge extends NoopWindowBridge {
  @override
  bool get usesCustomTitleBar => true;
}

Widget _wrapWithTheme({
  required Widget child,
  AppVisualStyle style = AppVisualStyle.material3,
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
  );
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: scheme,
    visualStyle: style,
    supportsNativeWindowEffects: false,
  );
  return ProviderScope(
    child: MaterialApp(
      theme: theme,
      home: child,
    ),
  );
}

void main() {
  testWidgets(
    'desktop title bar persists on pushed routes and hides in fullscreen',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);

      final container = ProviderContainer(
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
          windowBridgeProvider.overrideWithValue(_DesktopWindowBridge()),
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

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const ZakoViewerApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ZakoWindowTitleBar), findsOneWidget);

      // Verify WinUI 3 expanded (156) vs medium (92) side nav widths.
      container.read(visualStyleProvider.notifier).setStyle(
            AppVisualStyle.fluentMica,
          );
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(ZakoAdaptiveSideNav)).width, 156.0);

      tester.view.physicalSize = const Size(800, 720);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(ZakoAdaptiveSideNav)).width, 92.0);

      // Navigate to subpage and ensure ZakoWindowTitleBar stays visible.
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观风格'));
      await tester.pumpAndSettle();
      expect(find.byType(ZakoWindowTitleBar), findsOneWidget);

      // Enter player fullscreen and verify title bar hides.
      container.read(fullscreenPlayerModeProvider.notifier).setFullscreen(true);
      await tester.pumpAndSettle();
      expect(find.byType(ZakoWindowTitleBar), findsNothing);
    },
  );

  testWidgets(
    'custom seed color updates theme and cover blur toggles ImageFiltered',
    (tester) async {
      final container = ProviderContainer(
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
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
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
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const ZakoViewerApp(),
        ),
      );
      await tester.pumpAndSettle();

      final initialPrimary = Theme.of(
        tester.element(find.byType(ZakoVideoCard).first),
      ).colorScheme.primary;

      container
          .read(settingsProvider.notifier)
          .setCustomSeedColor(0xFF009688);
      await tester.pumpAndSettle();

      final updatedPrimary = Theme.of(
        tester.element(find.byType(ZakoVideoCard).first),
      ).colorScheme.primary;
      expect(updatedPrimary, isNot(equals(initialPrimary)));

      expect(find.byType(ImageFiltered), findsNothing);
      container.read(settingsProvider.notifier).setCoverBlurEnabled(true);
      await tester.pumpAndSettle();
      expect(find.byType(ImageFiltered), findsWidgets);
    },
  );

  testWidgets(
    'shared Pass 1 widgets render and interact properly',
    (tester) async {
      Offset? batchMenuOffset;
      var selectAllTapped = false;
      String? chosenFolderId;
      double seekedValue = 0.0;
      var isPlaying = true;

      await tester.pumpWidget(
        _wrapWithTheme(
          child: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              appBar: const ZakoPageTopBar(title: '测试页'),
              body: Column(
                children: [
                  MultiSelectTopBar(
                    selectedCount: 2,
                    allSelected: false,
                    onExitSelection: () {},
                    onToggleSelectAll: () => selectAllTapped = true,
                    onOpenBatchMenu: (offset) {
                      batchMenuOffset = offset;
                      showStandardVideoBatchMenu(
                        context: context,
                        globalPosition: offset,
                        onAddToFavorite: () {},
                        onAddToWatchLater: () {},
                      );
                    },
                  ),
                  WavyProgressSlider(
                    progress: 0.35,
                    bufferedProgress: 0.65,
                    isPlaying: isPlaying,
                    onChangeEnd: (val) => seekedValue = val,
                  ),
                  ElevatedButton(
                    onPressed: () => setState(() => isPlaying = false),
                    child: const Text('PauseSlider'),
                  ),
                  ElevatedButton(
                    onPressed: () => ZakoToast.show(context, '提示胶囊'),
                    child: const Text('Toast'),
                  ),
                  ElevatedButton(
                    onPressed: () => showLocalFileInfoDialog(
                      context: context,
                      data: const LocalFileInfoData(
                        title: '测试视频',
                        filePath: './data/cache/test.mp4',
                        sizeLabel: '100 MB',
                        resolution: '1080P',
                        duration: '05:00',
                        statusLabel: '已完成',
                      ),
                    ),
                    child: const Text('Info'),
                  ),
                  ElevatedButton(
                    onPressed: () async {
                      chosenFolderId = await showFolderTreeDialog(
                        context: context,
                        folders: const [
                          FavoriteFolder(
                            id: 'root',
                            parentId: null,
                            name: '全部收藏',
                            createdAt: '2026-11-01',
                          ),
                          FavoriteFolder(
                            id: 'sub',
                            parentId: 'root',
                            name: '精选子目录',
                            createdAt: '2026-11-10',
                          ),
                        ],
                      );
                    },
                    child: const Text('Folder'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Pause wavy slider so pumpAndSettle can settle for modal dialogs.
      await tester.tap(find.text('PauseSlider'));
      await tester.pumpAndSettle();

      // MultiSelectTopBar + BatchMenu
      expect(find.text('已选 2 项'), findsOneWidget);
      await tester.tap(find.text('全选'));
      expect(selectAllTapped, isTrue);

      await tester.tap(find.byIcon(AppIcons.material.moreVert));
      await tester.pumpAndSettle();
      expect(batchMenuOffset, isNotNull);
      expect(find.text('加入收藏'), findsOneWidget);
      expect(find.text('稍后再看'), findsOneWidget);
      expect(find.text('批量多选'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // WavyProgressSlider tap seek
      await tester.tap(find.byType(WavyProgressSlider));
      await tester.pumpAndSettle();
      expect(seekedValue, greaterThan(0.0));

      // ZakoToast
      await tester.tap(find.text('Toast'));
      await tester.pump();
      expect(find.text('提示胶囊'), findsOneWidget);
      ZakoToast.dismiss();
      await tester.pumpAndSettle();

      // LocalFileInfoDialog
      await tester.tap(find.text('Info'));
      await tester.pumpAndSettle();
      expect(find.text('本地文件信息'), findsOneWidget);
      await tester.tap(find.text('我知道了'));
      await tester.pumpAndSettle();

      // FolderTreeDialog hierarchical selection
      await tester.tap(find.text('Folder'));
      await tester.pumpAndSettle();
      expect(find.text('全部收藏'), findsOneWidget);
      await tester.tap(find.text('精选子目录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认选择'));
      await tester.pumpAndSettle();
      expect(chosenFolderId, 'sub');
    },
  );
}
