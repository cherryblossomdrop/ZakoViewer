import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/platform/platform_capabilities_bridge.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/core/theme/app_icons.dart';
import 'package:zako_viewer/core/theme/app_layout.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_tokens.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';
import 'package:zako_viewer/shared/widgets/zako_controls.dart';
import 'package:zako_viewer/shared/widgets/zako_page_topbar.dart';
import 'package:zako_viewer/shared/widgets/zako_text_field.dart';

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
    expect(WindowsWindowBridge().defaultVisualStyle, AppVisualStyle.fluentMica);
    expect(AndroidWindowBridge().defaultVisualStyle, AppVisualStyle.material3);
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
    expect(mica.cardOpacity, 0.64);
    expect(acrylic.cardOpacity, 0.50);
    expect(acrylic.windowBaseVeilColor.a, greaterThanOrEqualTo(0.40));
    expect(acrylic.layer1SurfaceColor.a, greaterThanOrEqualTo(0.60));
    expect(acrylic.layer1SurfaceColor.a, greaterThan(acrylic.cardColor.a));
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
              settings: AppSettingsState(
                cosAvUnlocked: true,
                longPressShareUnlocked: true,
              ),
            ),
          ),
        ),
        windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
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

  testWidgets('Fluent ZakoPageTopBar integrates transparently at rest and tints on scroll', (tester) async {
    for (final style in [AppVisualStyle.fluentMica, AppVisualStyle.fluentAcrylic]) {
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
        await tester.pumpAndSettle();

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
        await tester.pumpAndSettle();

        final scrolledBox = tester.widget<AnimatedContainer>(
          find.descendant(
            of: topBarFinder,
            matching: find.byType(AnimatedContainer),
          ).first,
        );
        expect(
          (scrolledBox.decoration! as BoxDecoration).color,
          tokens.topBarScrolledColor,
        );
        expect(tester.takeException(), isNull);
      }
    }
  });
}
