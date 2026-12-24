import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';
import 'package:zako_viewer/shared/widgets/zako_controls.dart';
import 'package:zako_viewer/shared/widgets/zako_glass_surface.dart';
import 'package:zako_viewer/shared/widgets/zako_page_topbar.dart';
import 'package:zako_viewer/shared/widgets/zako_text_field.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';
import 'support/seed_fixtures.dart';
Widget _wrapTheme(
  Widget child, {
  AppVisualStyle style = AppVisualStyle.material3,
  Brightness brightness = Brightness.light,
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: brightness,
    visualStyle: style,
  );
  return MaterialApp(
    theme: AppThemeBuilder.buildMaterialTheme(
      colorScheme: scheme,
      visualStyle: style,
      supportsNativeWindowEffects: style != AppVisualStyle.material3,
    ),
    home: child is Scaffold ? child : Scaffold(body: Center(child: child)),
  );
}

void main() {
  testWidgets('ZakoCard swallows tap, hover, long-press, and secondary-click', (tester) async {
    var tapped = 0;
    final contextPositions = <Offset?>[];

    await tester.pumpWidget(
      _wrapTheme(
        ZakoCard(
          onTap: () => tapped++,
          onContextMenu: contextPositions.add,
          child: const SizedBox(width: 140, height: 60, child: Center(child: Text('Card'))),
        ),
      ),
    );

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('Card')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Card'));
    await tester.pumpAndSettle();
    expect(tapped, 1);

    await tester.longPress(find.text('Card'));
    await tester.pumpAndSettle();
    expect(contextPositions.length, 1);
    expect(contextPositions.first, isNull);

    await tester.tap(find.text('Card'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(contextPositions.length, 2);
    expect(contextPositions.last, isNotNull);
  });

  testWidgets('ZakoButton variants and ZakoIconButton handle press and disabled state', (tester) async {
    var taps = 0;
    var iconTaps = 0;

    await tester.pumpWidget(
      _wrapTheme(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final v in ZakoButtonVariant.values)
              ZakoButton(label: v.name, variant: v, onPressed: () => taps++),
            ZakoButton(label: 'disabled', onPressed: null),
            ZakoIconButton(icon: Icons.star, tooltip: '星标', onPressed: () => iconTaps++),
            const ZakoIconButton(icon: Icons.block, tooltip: '禁用', onPressed: null),
          ],
        ),
      ),
    );

    for (final v in ZakoButtonVariant.values) {
      await tester.tap(find.text(v.name));
    }
    await tester.tap(find.text('disabled'));
    await tester.tap(find.byTooltip('星标'));
    await tester.tap(find.byTooltip('禁用'));
    await tester.pumpAndSettle();

    expect(taps, ZakoButtonVariant.values.length);
    expect(iconTaps, 1);
  });

  test('AppTokens f(x) lookup & lerp and AppLayoutSpec g(w) are orthogonal', () {
    final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.light);
    final md3 = AppTokens.fromScheme(
      colorScheme: scheme,
      style: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
    );
    final mica = AppTokens.fromScheme(
      colorScheme: scheme,
      style: AppVisualStyle.fluentMica,
      supportsNativeWindowEffects: true,
    );
    final acrylic = AppTokens.fromScheme(
      colorScheme: scheme,
      style: AppVisualStyle.fluentAcrylic,
      supportsNativeWindowEffects: true,
    );

    expect(md3.layer1Radius, 16.0);
    expect(mica.layer1Radius, 10.0);
    expect(
      resolveDefaultVisualStyle(TargetPlatform.windows),
      AppVisualStyle.fluentMica,
    );
    expect(
      resolveDefaultVisualStyle(TargetPlatform.android),
      AppVisualStyle.material3,
    );
    expect(WindowsWindowBridge().defaultBackdropStyle, WindowBackdropStyle.mica);
    expect(AndroidWindowBridge().defaultBackdropStyle, WindowBackdropStyle.solid);
    expect(md3.toastRadius, 999.0);
    expect(acrylic.toastRadius, 10.0);
    expect(md3.chromeBorderWidth, 0.0);
    expect(mica.chromeBorderWidth, 1.0);
    expect(md3.cardShadows, isEmpty);
    expect(mica.cardShadows, isEmpty);
    expect(acrylic.cardShadows, isEmpty);
    expect(md3.floatingShadows.single.blurRadius, 16.0);
    expect(md3.floatingShadows.single.blurStyle, BlurStyle.outer);
    expect(md3.floatingShadows.single.offset, Offset.zero);
    expect(mica.floatingShadows.single.blurRadius, 18.0);
    expect(mica.floatingShadows.single.blurStyle, BlurStyle.outer);
    expect(mica.floatingShadows.single.offset, Offset.zero);
    expect(acrylic.floatingShadows.single.blurRadius, 24.0);
    expect(acrylic.floatingShadows.single.blurStyle, BlurStyle.outer);
    expect(acrylic.floatingShadows.single.offset, Offset.zero);
    expect(md3.cardOpacity, 1.0);
    expect(mica.cardOpacity, 0.70);
    expect(acrylic.cardOpacity, 0.56);
    expect(
      acrylic.windowBaseVeilColor.a,
      lessThanOrEqualTo(0x14 / 255.0 + 0.001),
    );
    expect(acrylic.layer1SurfaceColor.a, inInclusiveRange(0.30, 0.38));
    expect(acrylic.cardColor.a, inInclusiveRange(0.52, 0.60));
    expect(acrylic.cardColor.a, greaterThan(acrylic.layer1SurfaceColor.a));
    expect(
      (acrylic.heroCardColor.a - acrylic.cardColor.a).abs(),
      lessThanOrEqualTo(0.06),
    );
    expect(md3.inkSplashOpacity, 0.10);
    expect(mica.inkSplashOpacity, 0.04);
    expect(md3.groupOuterRadius, 20.0);
    expect(mica.groupOuterRadius, 8.0);
    expect(acrylic.groupOuterRadius, 8.0);
    expect(md3.inputRadius, 12.0);
    expect(mica.inputRadius, 6.0);
    expect(acrylic.inputRadius, 6.0);
    expect(acrylic.surfaceColor.a, greaterThan(0.0));
    expect(acrylic.surfaceColor.computeLuminance(), greaterThan(0.7));
    expect(acrylic.cardColor.computeLuminance(), greaterThan(0.7));
    expect(
      acrylic.specularHighlightColor.toARGB32() & 0x00FFFFFF,
      isNot(0x00FFFFFF),
    );
    expect(AppIcons.fluent.themeSystem, isNot(AppIcons.fluent.themeLight));
    expect(AppIcons.fluent.profile, isNot(AppIcons.fluent.profileSelected));

    final lerped = md3.lerp(acrylic, 0.5);
    expect(lerped.cardShadows, isEmpty);
    expect(lerped.floatingShadows.single.blurRadius, closeTo(20.0, 0.01));

    final compact = AppLayoutSpec.fromWidth(420);
    final medium = AppLayoutSpec.fromWidth(720);
    final expanded = AppLayoutSpec.fromWidth(1280);
    expect(compact.isCompact, isTrue);
    expect(compact.gridColumns(), 2);
    expect(medium.isMedium, isTrue);
    expect(medium.gridColumns(), 3);
    expect(expanded.isExpanded, isTrue);
    expect(expanded.isSplitDetail, isTrue);
    expect(expanded.isSideNavExtended, isTrue);
    expect(expanded.gridColumns(minItemWidth: 184.0), greaterThanOrEqualTo(4));
  });

  testWidgets('Hot-switching f(x) preserves HomePage Element, scroll, and SearchBar focus', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(420, 720);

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
        ...seedRepositoryOverrides(), windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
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
      UncontrolledProviderScope(container: container, child: const ZakoViewerApp()),
    );
    await tester.pumpAndSettle();

    final homeElementBefore = tester.element(find.byType(HomePage));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await tester.pumpAndSettle();
    final scrollBefore = tester
        .state<ScrollableState>(
          find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)),
        )
        .position
        .pixels;
    expect(scrollBefore, greaterThan(0));

    for (final nextStyle in [
      AppVisualStyle.fluentMica,
      AppVisualStyle.fluentAcrylic,
      AppVisualStyle.material3,
    ]) {
      container.read(visualStyleProvider.notifier).setStyle(nextStyle);
      await tester.pumpAndSettle();

      expect(identical(tester.element(find.byType(HomePage)), homeElementBefore), isTrue);
      final scrollNow = tester
          .state<ScrollableState>(
            find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)),
          )
          .position
          .pixels;
      expect(scrollNow, closeTo(scrollBefore, 0.5));
    }

    final textFieldFinder = find.byType(TextField);
    final textFieldElementBefore = tester.element(textFieldFinder);
    await tester.tap(textFieldFinder);
    await tester.enterText(textFieldFinder, 'Zako');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(textFieldFinder).focusNode?.hasFocus, isTrue);

    for (final nextStyle in [
      AppVisualStyle.fluentMica,
      AppVisualStyle.fluentAcrylic,
      AppVisualStyle.material3,
    ]) {
      container.read(visualStyleProvider.notifier).setStyle(nextStyle);
      await tester.pumpAndSettle();

      expect(identical(tester.element(find.byType(HomePage)), homeElementBefore), isTrue);
      expect(identical(tester.element(textFieldFinder), textFieldElementBefore), isTrue);
      expect(tester.widget<TextField>(textFieldFinder).controller?.text, 'Zako');
      expect(tester.widget<TextField>(textFieldFinder).focusNode?.hasFocus, isTrue);
    }
  });

  testWidgets('ZakoTextField renders and preserves input in both MD3 and Fluent modes', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _wrapTheme(
        const ZakoTextField(
          labelText: '目录名称',
          hintText: '输入名称',
        ),
        style: AppVisualStyle.material3,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('目录名称'), findsOneWidget);

    await tester.pumpWidget(
      _wrapTheme(
        ZakoTextField(
          controller: controller,
          labelText: '目录名称',
          hintText: '输入名称',
          errorText: '格式有误',
        ),
        style: AppVisualStyle.fluentAcrylic,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('目录名称'), findsOneWidget);
    expect(find.text('格式有误'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'WinUI');
    expect(controller.text, 'WinUI');
  });

  testWidgets('Fluent ZakoSwitch renders full pill radius and Win11 thumb proportions', (tester) async {
    await tester.pumpWidget(
      _wrapTheme(
        ZakoSwitch(value: true, onChanged: (_) {}),
        style: AppVisualStyle.fluentMica,
      ),
    );
    await tester.pumpAndSettle();

    final containers = tester.widgetList<AnimatedContainer>(
      find.descendant(of: find.byType(ZakoSwitch), matching: find.byType(AnimatedContainer)),
    ).toList();
    expect(containers.length, 2);
    final trackBox = containers[0].decoration! as BoxDecoration;
    final thumbBox = containers[1].decoration! as BoxDecoration;
    final trackRadius = (trackBox.borderRadius! as BorderRadius).topLeft.x;
    final thumbRadius = (thumbBox.borderRadius! as BorderRadius).topLeft.x;
    expect(trackRadius, greaterThanOrEqualTo(20.0 / 2));
    expect(thumbRadius, greaterThanOrEqualTo(20.0 / 2));

    final thumbRenderBox = tester.renderObject<RenderBox>(
      find.descendant(of: find.byType(ZakoSwitch), matching: find.byType(AnimatedContainer)).last,
    );
    expect(thumbRenderBox.size, const Size(12.0, 12.0));

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: tester.getCenter(find.byType(ZakoSwitch)));
    await tester.pumpAndSettle();
    expect(thumbRenderBox.size, const Size(14.0, 14.0));
  });

  test('AndroidCapabilitiesBridge maps seed colors by HSV hue to all 8 Monet aliases', () {
    expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(false, 0xFFEC407A), 'default');
    expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(true, null), 'monet');
    expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(true, 0xFF888888), 'monet');
    final swatches = <String, double>{
      'pink': 340,
      'blue': 210,
      'green': 152,
      'yellow': 36,
      'purple': 268,
      'red': 4,
      'teal': 186,
    };
    for (final entry in swatches.entries) {
      final argb = HSVColor.fromAHSV(1.0, entry.value, 0.70, 0.86).toColor().toARGB32();
      expect(AndroidCapabilitiesBridge.resolveLauncherIconPreset(true, argb), entry.key);
    }
  });

  testWidgets('ZakoPageTopBar integrates transparently at rest and tints on scroll across MD3 and Fluent', (tester) async {
    for (final style in AppVisualStyle.values) {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          _wrapTheme(
            style: style,
            brightness: brightness,
            Scaffold(
              key: ValueKey('${style.name}_${brightness.name}'),
              appBar: const ZakoPageTopBar(title: '我的', showBackButton: false),
              body: ListView.builder(
                itemCount: 30,
                itemBuilder: (_, index) => SizedBox(
                  height: 60,
                  child: Text('Item $index'),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 220));

        final topBarFinder = find.byType(ZakoPageTopBar);
        final tokens = AppTokens.of(tester.element(topBarFinder));
        expect(
          find.descendant(of: topBarFinder, matching: find.byType(BackdropFilter)),
          findsNothing,
        );

        final restBox = tester.widget<AnimatedContainer>(
          find.descendant(
            of: topBarFinder,
            matching: find.byType(AnimatedContainer),
          ).first,
        );
        expect((restBox.decoration! as BoxDecoration).color, tokens.transparent);

        await tester.drag(find.byType(ListView), const Offset(0, -180));
        await tester.pump(const Duration(milliseconds: 260));

        final scrolledBox = tester.widget<AnimatedContainer>(
          find.descendant(of: topBarFinder, matching: find.byType(AnimatedContainer)).first,
        );
        final scrolledBorder = (scrolledBox.foregroundDecoration! as BoxDecoration).border! as Border;
        expect(
          (scrolledBox.decoration! as BoxDecoration).color,
          style == AppVisualStyle.material3 ? tokens.transparent : tokens.topBarScrolledColor,
        );
        expect(
          scrolledBorder.bottom.color,
          style == AppVisualStyle.material3 ? tokens.dividerColor : tokens.borderColor,
        );
        expect(tester.takeException(), isNull);
      }
    }
  });

  test('Outlined download icon, chevron scale, and outer-only glass card shadow tokens', () {
    final lightScheme = AppThemeBuilder.resolveColorScheme(
      brightness: Brightness.light,
      visualStyle: AppVisualStyle.material3,
    );
    final md3 = AppTokens.fromScheme(
      colorScheme: lightScheme,
      style: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
    );
    final mica = AppTokens.fromScheme(
      colorScheme: lightScheme,
      style: AppVisualStyle.fluentMica,
      supportsNativeWindowEffects: true,
    );
    final acrylic = AppTokens.fromScheme(
      colorScheme: lightScheme,
      style: AppVisualStyle.fluentAcrylic,
      supportsNativeWindowEffects: true,
    );

    expect(AppIcons.material.download, Icons.download_outlined);
    expect(md3.iconChevron, 18.0);
    expect(md3.glassCardShadows, isNotEmpty);
    expect(md3.glassCardShadows.single.blurStyle, BlurStyle.outer);
    expect(md3.glassCardShadows.single.offset, Offset.zero);
    expect(mica.glassCardShadows, isEmpty);
    expect(acrylic.glassCardShadows, isEmpty);
    expect(md3.lerp(mica, 0.5).glassCardShadows.single.blurStyle, BlurStyle.outer);
  });

  testWidgets('ZakoAmbientHaloBackdrop renders in MD3 and passes through in Fluent', (tester) async {
    for (final style in AppVisualStyle.values) {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          _wrapTheme(
            style: style,
            brightness: brightness,
            ZakoAmbientHaloBackdrop(
              key: ValueKey('halo_${style.name}_${brightness.name}'),
              child: const Scaffold(
                backgroundColor: Colors.transparent,
                body: Center(child: Text('HaloChild')),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 260));

        expect(find.text('HaloChild'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        if (style == AppVisualStyle.material3) {
          expect(find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey), findsOneWidget);
          expect(
            find.ancestor(
              of: find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey),
              matching: find.byType(ZakoAmbientHaloBackdrop),
            ),
            findsOneWidget,
          );
        } else {
          expect(find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey), findsNothing);
        }
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('SettingsHubPage verifies dual-line subtitles, pills, unlock gate, dividers, and viewports', (tester) async {
    addTearDown(tester.view.reset);
    final tempDir = Directory.systemTemp.createTempSync('zako_hub_cache_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    final cacheDir = path.join(tempDir.path, 'cache');
    final sampleFile = File(path.join(cacheDir, 'covers', 'thumb.bin'));
    sampleFile.parent.createSync(recursive: true);
    sampleFile.writeAsBytesSync(Uint8List(2048));

    final container = ProviderContainer(
      overrides: [
        windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
        storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
        storagePathsProvider.overrideWithValue(
          AppStoragePaths(
            rootDir: tempDir.path,
            dbDir: path.join(tempDir.path, 'db'),
            cacheDir: cacheDir,
            logsDir: path.join(tempDir.path, 'logs'),
            configDir: path.join(tempDir.path, 'config'),
          ),
        ),
        activeContentSourceProvider.overrideWithValue(
          const ActiveContentSource(
            kind: ActiveContentSourceKind.video,
            sourceId: 'demo.alpha',
            displayName: 'Alpha 视频',
            isJsPlugin: true,
          ),
        ),
        enabledContentSourcesProvider.overrideWithValue(const []),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(
                externalPluginsUnlocked: false,
                downloadThreads: 16,
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    Future<void> pumpUntil(bool Function() condition) async {
      for (var i = 0; i < 40 && !condition(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    tester.view
      ..devicePixelRatio = 1.0
      ..physicalSize = const Size(420, 860);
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
          home: const SettingsHubPage(),
        ),
      ),
    );
    await pumpUntil(() => find.text('2.0 KB').evaluate().isNotEmpty);

    expect(find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    for (final subtitle in [
      '主题、配色与双视觉风格',
      '封面模糊、无痕浏览与防扫描',
      '链接分享与暗号口令配置',
      '解码内核、硬解与手势控制',
      '并发线程、保存目录与权限',
      '图片与网络临时缓存',
      '导入导出 ZIP 数据与跨端备份',
      '查看与导出应用诊断日志',
    ]) {
      expect(find.text(subtitle), findsOneWidget);
    }
    expect(find.text('Material 3'), findsOneWidget);
    expect(find.text('libmpv'), findsOneWidget);
    expect(find.text('16 线程'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);
    expect(find.text('插件管理'), findsNothing);

    final divider = tester.widget<Divider>(find.byType(Divider).first);
    expect(divider.indent, inInclusiveRange(52.0, 56.0));
    expect(divider.endIndent, 16.0);

    expect(AppIcons.material.log, Icons.terminal_rounded);
    expect(AppIcons.fluent.log, isNot(AppIcons.material.log));
    container.read(settingsProvider.notifier).unlockExternalPlugins();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('插件管理'), findsOneWidget);
    expect(find.text('插件启停、数据源与线路'), findsOneWidget);
    expect(
      tester.getSize(find.text('插件启停、数据源与线路')).height,
      lessThanOrEqualTo(24.0),
    );
    expect(find.text('已启用 1 个'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('清理缓存'), 200);
    await tester.tap(find.text('清理缓存'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('确认清理'));
    await pumpUntil(() => find.text('0 B').evaluate().isNotEmpty);
    expect(find.text('0 B'), findsOneWidget);
    ZakoToast.dismiss();

    for (final style in [AppVisualStyle.material3, AppVisualStyle.fluentMica]) {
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
              supportsNativeWindowEffects: style != AppVisualStyle.material3,
            ),
            home: const SettingsHubPage(),
          ),
        ),
      );
      for (final size in [const Size(360, 540), const Size(844, 390)]) {
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = size;
        await tester.pump(const Duration(milliseconds: 260));
        expect(find.byType(SettingsHubPage), findsOneWidget);
        if (size.width == 360) {
          expect(
            tester.getSize(find.text('插件启停、数据源与线路')).height,
            lessThanOrEqualTo(24.0),
          );
        }
        expect(
          find.byKey(ZakoAmbientHaloBackdrop.backdropLayerKey),
          style == AppVisualStyle.material3 ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('ZakoPageTopBar enforces 8px threshold and isolates scroll updates from body/action builds', (tester) async {
    var actionBuildCount = 0;
    var bodyBuildCount = 0;

    final actionWidget = Builder(
      builder: (_) {
        actionBuildCount++;
        return const SizedBox(width: 24, height: 24);
      },
    );
    final bodyWidget = Builder(
      builder: (_) {
        bodyBuildCount++;
        return ListView.builder(
          itemCount: 30,
          itemBuilder: (_, index) => SizedBox(
            height: 60,
            child: Text('Row $index'),
          ),
        );
      },
    );

    await tester.pumpWidget(
      _wrapTheme(
        Scaffold(
          appBar: ZakoPageTopBar(
            title: '滚动阈值测试',
            showBackButton: false,
            actions: [actionWidget],
          ),
          body: bodyWidget,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 220));

    final topBarFinder = find.byType(ZakoPageTopBar);
    final tokens = AppTokens.of(tester.element(topBarFinder));
    AnimatedContainer currentTopBarBox() => tester.widget<AnimatedContainer>(
          find.descendant(
            of: topBarFinder,
            matching: find.byType(AnimatedContainer),
          ).first,
        );
    Color? currentTopBarColor() =>
        (currentTopBarBox().decoration! as BoxDecoration).color;
    BorderSide currentBottomBorder() =>
        ((currentTopBarBox().foregroundDecoration! as BoxDecoration).border! as Border).bottom;

    expect(actionBuildCount, 1);
    expect(bodyBuildCount, 1);
    expect(currentTopBarColor(), tokens.transparent);
    expect(currentBottomBorder().color.a, 0.0);

    // Small jitter within 8.0px threshold keeps top bar transparent without hairline.
    await tester.drag(find.byType(ListView), const Offset(0, -4));
    await tester.pump(const Duration(milliseconds: 260));
    expect(currentTopBarColor(), tokens.transparent);
    expect(currentBottomBorder().color.a, 0.0);
    expect(actionBuildCount, 1);
    expect(bodyBuildCount, 1);

    // Scroll past threshold -> stays transparent with hairline, then back to top -> hairline hides.
    await tester.drag(find.byType(ListView), const Offset(0, -180));
    await tester.pump(const Duration(milliseconds: 260));
    expect(currentTopBarColor(), tokens.transparent);
    expect(currentBottomBorder().color, tokens.dividerColor);
    expect(actionBuildCount, 1);
    expect(bodyBuildCount, 1);

    await tester.drag(find.byType(ListView), const Offset(0, 220));
    await tester.pump(const Duration(milliseconds: 260));
    expect(currentTopBarColor(), tokens.transparent);
    expect(currentBottomBorder().color.a, 0.0);
    expect(actionBuildCount, 1);
    expect(bodyBuildCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ProfilePage and SettingsHubPage share cache size with 0 scroll scans, no waiting flicker, and synced clear', (tester) async {
    addTearDown(tester.view.reset);
    tester.view
      ..devicePixelRatio = 1.0
      ..physicalSize = const Size(420, 720);

    final dio = Dio();
    addTearDown(dio.close);
    final fakeCache = _CountingCoverCacheManager(
      initialBytes: 2 * 1024 * 1024,
      coverDio: dio,
    );

    final container = ProviderContainer(
      overrides: [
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
        coverCacheManagerProvider.overrideWithValue(fakeCache),
        activeContentSourceProvider.overrideWithValue(
          const ActiveContentSource.none(),
        ),
        enabledContentSourcesProvider.overrideWithValue(const []),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(externalPluginsUnlocked: false),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    Widget wrapPage(Widget page) {
      final scheme = AppThemeBuilder.resolveColorScheme(
        brightness: Brightness.light,
        visualStyle: AppVisualStyle.material3,
      );
      return UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppThemeBuilder.buildMaterialTheme(
            colorScheme: scheme,
            visualStyle: AppVisualStyle.material3,
            supportsNativeWindowEffects: false,
          ),
          home: page,
        ),
      );
    }

    await tester.pumpWidget(wrapPage(const ProfilePage()));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(fakeCache.computeCallCount, 1);
    await tester.scrollUntilVisible(find.text('清理缓存'), 180);
    expect(find.text('已缓存 2.0 MB'), findsOneWidget);

    // Scrolling repeatedly and changing unrelated settings must not rescan or clear badge.
    await tester.drag(find.byType(ListView), const Offset(0, 200));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.drag(find.byType(ListView), const Offset(0, -240));
    await tester.pump(const Duration(milliseconds: 120));
    container.read(settingsProvider.notifier).unlockExternalPlugins();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.scrollUntilVisible(find.text('清理缓存'), 180);
    expect(fakeCache.computeCallCount, 1);
    expect(find.text('已缓存 2.0 MB'), findsOneWidget);

    // In-flight refresh must keep displaying last valid value without waiting blanking.
    final pendingRefresh = Completer<int>();
    fakeCache.nextComputeCompleter = pendingRefresh;
    final refreshFuture = container.read(appCacheSizeProvider.notifier).refresh();
    await tester.pump(const Duration(milliseconds: 60));
    expect(container.read(appCacheSizeProvider).isRefreshing, isTrue);
    expect(find.text('已缓存 2.0 MB'), findsOneWidget);
    expect(fakeCache.computeCallCount, 2);

    pendingRefresh.complete(3 * 1024 * 1024);
    await refreshFuture;
    await tester.pump(const Duration(milliseconds: 60));
    expect(container.read(appCacheSizeProvider).isRefreshing, isFalse);
    expect(find.text('已缓存 3.0 MB'), findsOneWidget);

    // Mounting SettingsHubPage reuses shared state immediately with 0 extra scans.
    await tester.pumpWidget(wrapPage(const SettingsHubPage()));
    await tester.pump(const Duration(milliseconds: 60));
    expect(fakeCache.computeCallCount, 2);
    await tester.scrollUntilVisible(find.text('清理缓存'), 200);
    expect(find.text('3.0 MB'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 220));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.drag(find.byType(ListView), const Offset(0, -260));
    await tester.pump(const Duration(milliseconds: 120));
    expect(fakeCache.computeCallCount, 2);
    expect(find.text('3.0 MB'), findsOneWidget);

    // Clearing cache updates disk once and syncs shared state cleanly to 0 B.
    await tester.tap(find.text('清理缓存'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('确认清理'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(fakeCache.clearCallCount, 1);
    expect(fakeCache.computeCallCount, 3);
    expect(find.text('0 B'), findsOneWidget);
    expect(container.read(appCacheSizeProvider).formattedLabel, '0 B');
    ZakoToast.dismiss();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tablet ProfilePage keeps cache pill stable across scroll/overscroll and enforces 30s resume cooldown', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    final dio = Dio();
    addTearDown(dio.close);
    final fakeCache = _CountingCoverCacheManager(initialBytes: 2 * 1024 * 1024, coverDio: dio);
    final container = ProviderContainer(
      overrides: [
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
        coverCacheManagerProvider.overrideWithValue(fakeCache),
        activeContentSourceProvider.overrideWithValue(const ActiveContentSource.none()),
        enabledContentSourcesProvider.overrideWithValue(const []),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
        ),
      ],
    );
    addTearDown(container.dispose);

    Future<void> pumpTablet(Size size) async {
      tester.view.physicalSize = size;
      final scheme = AppThemeBuilder.resolveColorScheme(
        brightness: Brightness.light,
        visualStyle: AppVisualStyle.material3,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppThemeBuilder.buildMaterialTheme(
              colorScheme: scheme,
              visualStyle: AppVisualStyle.material3,
              supportsNativeWindowEffects: false,
            ),
            home: const ProfilePage(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 60));
    }

    await pumpTablet(const Size(1280, 800));
    expect(fakeCache.computeCallCount, 1);
    expect(find.text('已缓存 2.0 MB'), findsOneWidget);

    // Repeated drags, jitter (<8px), and overscroll notifications must never rescan or hide badge.
    for (final delta in [-4.0, 4.0, -120.0, 160.0, -3.0, 60.0]) {
      await tester.dragFrom(const Offset(64, 300), Offset(0, delta));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('已缓存 2.0 MB'), findsOneWidget);
    }
    final scrollElem = tester.element(find.byType(ListView));
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 200,
      pixels: 0,
      viewportDimension: 600,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1.0,
    );
    OverscrollNotification(metrics: metrics, context: scrollElem, overscroll: -24.0).dispatch(scrollElem);
    await tester.pump(const Duration(milliseconds: 60));
    expect(fakeCache.computeCallCount, 1);
    expect(find.text('已缓存 2.0 MB'), findsOneWidget);

    // Tablet portrait also preserves cached pill with 0 extra scans.
    await pumpTablet(const Size(800, 1280));
    expect(fakeCache.computeCallCount, 1);
    expect(find.text('已缓存 2.0 MB'), findsOneWidget);

    // Cooldown skips resume scan within 30s and runs stale refresh keeping previous label visible.
    final now = DateTime.now();
    await container.read(appCacheSizeProvider.notifier).refreshIfStale(now: now.add(const Duration(seconds: 10)));
    expect(fakeCache.computeCallCount, 1);
    final pending = Completer<int>();
    fakeCache.nextComputeCompleter = pending;
    final staleFuture = container.read(appCacheSizeProvider.notifier).refreshIfStale(now: now.add(const Duration(seconds: 31)));
    await tester.pump(const Duration(milliseconds: 40));
    expect(fakeCache.computeCallCount, 2);
    expect(find.text('已缓存 2.0 MB'), findsOneWidget);
    pending.complete(4 * 1024 * 1024);
    await staleFuture;
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.text('已缓存 4.0 MB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _CountingCoverCacheManager extends CoverCacheManager {
  _CountingCoverCacheManager({
    required int initialBytes,
    required super.coverDio,
  })  : _bytes = initialBytes,
        super(cacheDir: './data/cache');

  int _bytes;
  int computeCallCount = 0;
  int clearCallCount = 0;
  Completer<int>? nextComputeCompleter;

  @override
  Future<int> computeCacheBytes() async {
    computeCallCount++;
    final pending = nextComputeCompleter;
    if (pending != null) {
      nextComputeCompleter = null;
      _bytes = await pending.future;
      return _bytes;
    }
    return _bytes;
  }

  @override
  Future<void> clearCacheDirectory() async {
    clearCallCount++;
    _bytes = 0;
  }
}
