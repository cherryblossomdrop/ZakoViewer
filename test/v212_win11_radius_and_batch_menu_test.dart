import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/favorites/favorites_api.dart';
import 'package:zako_viewer/shared/widgets/batch_action_menu.dart';
import 'package:zako_viewer/shared/widgets/folder_tree_dialog.dart';
import 'package:zako_viewer/shared/widgets/multi_select_top_bar.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_dropdown.dart';
import 'package:zako_viewer/shared/widgets/zako_glass_surface.dart';
import 'package:zako_viewer/shared/widgets/zako_shell_nav.dart';
import 'package:zako_viewer/shared/widgets/zako_shell_scaffold.dart';

import 'support/seed_fixtures.dart';

class _FluentDesktopWindowBridge extends NoopWindowBridge {
  @override
  bool get usesCustomTitleBar => true;

  @override
  bool get supportsNativeWindowEffects => true;
}

Widget _wrapWithStyle({
  required Widget child,
  AppVisualStyle style = AppVisualStyle.fluentMica,
  Brightness brightness = Brightness.light,
  ProviderContainer? container,
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: brightness,
    visualStyle: style,
  );
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: scheme,
    visualStyle: style,
    supportsNativeWindowEffects: true,
  );
  final app = MaterialApp(
    theme: theme,
    home: Scaffold(body: child),
  );
  if (container != null) {
    return UncontrolledProviderScope(container: container, child: app);
  }
  return ProviderScope(child: app);
}

void main() {
  test('Win11 Fluent Mica & Acrylic corner radii follow hierarchy without altering MD3', () {
    final md3Scheme = AppThemeBuilder.resolveColorScheme(
      brightness: Brightness.dark,
      visualStyle: AppVisualStyle.material3,
    );
    final fluentScheme = AppThemeBuilder.resolveColorScheme(
      brightness: Brightness.dark,
      visualStyle: AppVisualStyle.fluentMica,
    );

    final md3 = AppTokens.fromScheme(
      colorScheme: md3Scheme,
      style: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
    );
    final micaStd = AppTokens.fromScheme(
      colorScheme: fluentScheme,
      style: AppVisualStyle.fluentMica,
      supportsNativeWindowEffects: true,
    );
    final acrylicStd = AppTokens.fromScheme(
      colorScheme: fluentScheme,
      style: AppVisualStyle.fluentAcrylic,
      supportsNativeWindowEffects: true,
    );
    final compactDensity = AppDensitySpec.resolve(
      viewportSize: const Size(360, 540),
      isDesktopPointer: true,
    );
    final micaCompact = AppTokens.fromScheme(
      colorScheme: fluentScheme,
      style: AppVisualStyle.fluentMica,
      supportsNativeWindowEffects: true,
      density: compactDensity,
    );

    expect(md3.controlRadius, 999.0);
    expect(md3.cardRadius, 16.0);
    expect(md3.cardInnerRadius, 12.0);
    expect(md3.groupOuterRadius, 20.0);
    expect(md3.dialogRadius, 28.0);
    expect(md3.sheetRadius, 28.0);
    expect(md3.toastRadius, 999.0);

    for (final tokens in [micaStd, acrylicStd]) {
      expect(tokens.controlRadius, 6.0);
      expect(tokens.navItemRadius, 6.0);
      expect(tokens.searchRadius, 6.0);
      expect(tokens.inputRadius, 6.0);
      expect(tokens.cardInnerRadius, 5.0);
      expect(tokens.cardRadius, 8.0);
      expect(tokens.groupOuterRadius, 8.0);
      expect(tokens.groupInnerRadius, 4.0);
      expect(tokens.menuRadius, 8.0);
      expect(tokens.heroCardRadius, 10.0);
      expect(tokens.layer1Radius, 10.0);
      expect(tokens.toastRadius, 10.0);
      expect(tokens.dialogRadius, 12.0);
      expect(tokens.sheetRadius, 12.0);
    }

    expect(micaCompact.controlRadius, inInclusiveRange(4.0, 6.0));
    expect(micaCompact.cardInnerRadius, inInclusiveRange(4.0, 5.0));
  });

  testWidgets('Fluent controls and glass surfaces apply Win11 rounded corners and clipping', (tester) async {
    await tester.pumpWidget(
      _wrapWithStyle(
        style: AppVisualStyle.fluentAcrylic,
        child: Column(
          children: [
            ZakoButton(label: '确定按钮', onPressed: () {}),
            ZakoDropdown<String>(
              options: const [
                ZakoDropdownOption(value: 'a', label: '选项 A'),
              ],
              selectedValue: 'a',
              onSelected: (_) {},
            ),
            const ZakoGlassSurface(
              child: Text('容器内容'),
            ),
          ],
        ),
      ),
    );

    final btnBox = tester
        .widget<AnimatedContainer>(
          find.descendant(
            of: find.byType(ZakoButton),
            matching: find.byType(AnimatedContainer),
          ).first,
        )
        .decoration! as BoxDecoration;
    expect(btnBox.borderRadius, BorderRadius.circular(6.0));

    final glassClip = tester.widget<ClipRRect>(
      find.descendant(
        of: find.byType(ZakoGlassSurface),
        matching: find.byType(ClipRRect),
      ).first,
    );
    expect(glassClip.borderRadius, BorderRadius.circular(7.0));
  });

  testWidgets('showZakoBatchActionMenu disables actions when selectedCount == 0 and enforces double confirm on delete', (tester) async {
    var favCalls = 0;
    var selectAllCalls = 0;
    var deleteConfirmedCalls = 0;

    await tester.pumpWidget(
      _wrapWithStyle(
        child: Builder(
          builder: (context) => Column(
            children: [
              ElevatedButton(
                onPressed: () => showZakoBatchActionMenu(
                  context: context,
                  globalPosition: const Offset(200, 80),
                  selectedCount: 0,
                  onToggleSelectAll: () => selectAllCalls++,
                  onAddToFavorite: () => favCalls++,
                  onAddToWatchLater: () {},
                  destructiveConfig: BatchDestructiveConfig(
                    confirmTitle: '确认批量删除',
                    confirmMessage: '删除不可恢复',
                    onConfirmed: () => deleteConfirmedCalls++,
                  ),
                ),
                child: const Text('ZeroMenu'),
              ),
              ElevatedButton(
                onPressed: () => showZakoBatchActionMenu(
                  context: context,
                  globalPosition: const Offset(200, 80),
                  selectedCount: 2,
                  allSelected: false,
                  excluded: const {BatchMenuAction.watchLater},
                  onToggleSelectAll: () => selectAllCalls++,
                  onAddToFavorite: () => favCalls++,
                  extraActions: [
                    BatchExtraAction(
                      id: 'move',
                      label: '移动视频',
                      icon: AppIcons.fluent.driveFileMove,
                      onSelected: () {},
                    ),
                  ],
                  destructiveConfig: BatchDestructiveConfig(
                    confirmTitle: '确认批量删除',
                    confirmMessage: '确定要删除选中的 2 个项目吗？',
                    onConfirmed: () => deleteConfirmedCalls++,
                  ),
                ),
                child: const Text('ActiveMenu'),
              ),
            ],
          ),
        ),
      ),
    );

    // Zero selection: actions disabled except toggleSelectAll.
    await tester.tap(find.text('ZeroMenu'));
    await tester.pumpAndSettle();
    expect(find.text('全部选中'), findsOneWidget);
    expect(find.text('加入收藏'), findsOneWidget);
    expect(find.text('批量删除'), findsOneWidget);

    await tester.tap(find.text('加入收藏'));
    await tester.pumpAndSettle();
    expect(favCalls, 0);

    await tester.tap(find.text('全部选中'));
    await tester.pumpAndSettle();
    expect(selectAllCalls, 1);

    // Active selection with watchLater excluded + extra action + cancel delete.
    await tester.tap(find.text('ActiveMenu'));
    await tester.pumpAndSettle();
    expect(find.text('稍后再看'), findsNothing);
    expect(find.text('移动视频'), findsOneWidget);
    await tester.tap(find.text('批量删除'));
    await tester.pumpAndSettle();
    expect(find.text('确认批量删除'), findsOneWidget);
    await tester.tap(find.text('取消操作'));
    await tester.pumpAndSettle();
    expect(deleteConfirmedCalls, 0);

    // Confirm delete executes callback.
    await tester.tap(find.text('ActiveMenu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认删除'));
    await tester.pumpAndSettle();
    expect(deleteConfirmedCalls, 1);
  });

  testWidgets('FavoritesPage uses unified batch Zygote menu across 3-state selection', (tester) async {
    final container = ProviderContainer(
      overrides: [
        windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
        storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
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
        ...seedRepositoryOverrides(),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      _wrapWithStyle(
        container: container,
        child: const FavoritesPage(),
      ),
    );
    await tester.pumpAndSettle();

    // Enter multi-select via top bar button.
    await tester.tap(find.byTooltip('批量多选'));
    await tester.pumpAndSettle();
    expect(find.byType(MultiSelectTopBar), findsOneWidget);

    // Select all -> triggers mixed selection (folder + video) or folders/videos.
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('取消全选'), findsNWidgets(2));
    expect(find.text('批量移动'), findsOneWidget);
    expect(find.text('批量删除'), findsOneWidget);
  });

  testWidgets('ZakoShellScaffold Layer 1 clips with antiAlias and narrowed Fluent sidebar has zero overflow', (tester) async {
    addTearDown(tester.view.reset);
    const destinations = [
      ZakoShellDestination(
        label: '推荐视频',
        icon: Icons.home_outlined,
        selectedIcon: Icons.home,
      ),
      ZakoShellDestination(
        label: '我的收藏',
        icon: Icons.bookmarks_outlined,
        selectedIcon: Icons.bookmarks,
      ),
      ZakoShellDestination(
        label: '个人中心',
        icon: Icons.person_outline,
        selectedIcon: Icons.person,
      ),
    ];

    for (final style in [AppVisualStyle.fluentMica, AppVisualStyle.fluentAcrylic]) {
      for (final size in [
        const Size(1000, 720),
        const Size(1280, 800),
        const Size(1920, 1080),
      ]) {
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = size;

        final container = ProviderContainer(
          overrides: [
            windowBridgeProvider.overrideWithValue(_FluentDesktopWindowBridge()),
            storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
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
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppThemeBuilder.buildMaterialTheme(
                colorScheme: AppThemeBuilder.resolveColorScheme(
                  brightness: Brightness.dark,
                  visualStyle: style,
                ),
                visualStyle: style,
                supportsNativeWindowEffects: true,
              ),
              home: MediaQuery(
                data: const MediaQueryData(
                  textScaler: TextScaler.linear(1.20),
                ),
                child: ZakoShellScaffold(
                  destinations: destinations,
                  currentIndex: 0,
                  onSelectIndex: (_) {},
                  body: const Center(child: Text('Body')),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final sideNavWidth = tester.getSize(find.byType(ZakoAdaptiveSideNav)).width;
        expect(sideNavWidth, inInclusiveRange(148.0, 164.0));
        expect(find.text('推荐视频'), findsOneWidget);
        expect(find.text('我的收藏'), findsOneWidget);
        expect(find.text('个人中心'), findsOneWidget);

        final layer1Clips = tester.widgetList<ClipRRect>(
          find.descendant(
            of: find.byType(ZakoShellScaffold),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is ClipRRect &&
                  w.borderRadius ==
                      const BorderRadius.only(topLeft: Radius.circular(10.0)),
            ),
          ),
        );
        expect(layer1Clips, hasLength(1));
        expect(layer1Clips.single.clipBehavior, Clip.antiAlias);
        expect(
          find.descendant(
            of: find.byType(ZakoShellScaffold),
            matching: find.byType(RepaintBoundary),
          ),
          findsWidgets,
        );
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('Zygote folder context menu toggles custom NSFW flag and syncs FavoritesPage & FolderTreeDialog with SFW Only', (tester) async {
    tester.view
      ..devicePixelRatio = 1.0
      ..physicalSize = const Size(420, 840);
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [
        favoritesRepositoryProvider.overrideWithValue(
          InMemoryFavoritesRepository(
            seedFolders: const [
              FavoriteFolder(id: 'root', parentId: null, name: '根目录', createdAt: '2026-12-01'),
              FavoriteFolder(id: 'f_vr', parentId: 'root', name: 'VR', createdAt: '2026-12-01'),
              FavoriteFolder(id: 'f_vr_child', parentId: 'f_vr', name: 'VR精选', createdAt: '2026-12-01'),
              FavoriteFolder(id: 'f_safe', parentId: 'root', name: '公开合集', createdAt: '2026-12-01'),
            ],
            seedItems: const [],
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
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      _wrapWithStyle(
        style: AppVisualStyle.material3,
        container: container,
        child: const FavoritesPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('VR'), findsOneWidget);
    expect(find.text('NSFW'), findsNothing);

    // Long-press subfolder opens global Zygote folder menu with '标记为NSFW'.
    await tester.longPress(find.text('VR'));
    await tester.pumpAndSettle();
    expect(find.text('批量多选'), findsOneWidget);
    expect(find.text('重命名项'), findsOneWidget);
    expect(find.text('移动目录'), findsOneWidget);
    expect(find.text('标记为NSFW'), findsOneWidget);
    expect(find.text('删除目录'), findsOneWidget);

    await tester.tap(find.text('标记为NSFW'));
    await tester.pumpAndSettle();
    expect(
      container.read(favoritesStoreProvider).folders.singleWhere((f) => f.id == 'f_vr').isNsfw,
      isTrue,
    );
    expect(find.text('NSFW'), findsOneWidget);

    // Long-pressing again shows '取消NSFW'.
    await tester.longPress(find.text('VR'));
    await tester.pumpAndSettle();
    expect(find.text('取消NSFW'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Enabling SFW Only hides VR subfolder completely from FavoritesPage.
    container.read(settingsProvider.notifier).setSfwOnly(true);
    await tester.pumpAndSettle();
    expect(find.text('VR'), findsNothing);
    expect(find.text('公开合集'), findsOneWidget);

    // Global FolderTreeDialog also hides NSFW folder and its nested children under SFW Only.
    final ctx = tester.element(find.byType(FavoritesPage));
    final dialogFuture = showFolderTreeDialog(
      context: ctx,
      folders: container.read(favoritesStoreProvider).folders,
    );
    await tester.pumpAndSettle();
    expect(find.text('公开合集'), findsWidgets);
    expect(find.text('VR'), findsNothing);
    expect(find.text('VR精选'), findsNothing);
    await tester.tap(find.text('取消操作'));
    await tester.pumpAndSettle();
    expect(await dialogFuture, isNull);
    await tester.pump(const Duration(seconds: 4));
  });
}
