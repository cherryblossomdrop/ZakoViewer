import 'package:dynamic_color/dynamic_color.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'core/player/player_api.dart';
import 'core/router/router_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'shared/widgets/zako_window_title_bar.dart';

/// Maps theme-layer [AppVisualStyle] to platform-layer [WindowBackdropStyle].
WindowBackdropStyle windowBackdropForVisualStyle(AppVisualStyle style) =>
    switch (style) {
      AppVisualStyle.material3 => WindowBackdropStyle.solid,
      AppVisualStyle.fluentMica => WindowBackdropStyle.mica,
      AppVisualStyle.fluentAcrylic => WindowBackdropStyle.acrylic,
    };

/// Maps platform-layer [WindowBackdropStyle] to default [AppVisualStyle].
AppVisualStyle visualStyleForWindowBackdrop(WindowBackdropStyle style) =>
    switch (style) {
      WindowBackdropStyle.solid => AppVisualStyle.material3,
      WindowBackdropStyle.mica => AppVisualStyle.fluentMica,
      WindowBackdropStyle.acrylic => AppVisualStyle.fluentAcrylic,
    };

/// Single-root application shell keeping MaterialApp.router intact across style,
/// theme-mode, and live window-resize transitions with bounded density $d(w, h)$.
class ZakoViewerApp extends ConsumerStatefulWidget {
  const ZakoViewerApp({super.key});

  @override
  ConsumerState<ZakoViewerApp> createState() => _ZakoViewerAppState();
}

class _ZakoViewerAppState extends ConsumerState<ZakoViewerApp> {
  AppVisualStyle? _lastSyncedStyle;
  Brightness? _lastSyncedBrightness;
  bool _warmedUpKernel = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _warmedUpKernel) return;
      _warmedUpKernel = true;
      if (ref.read(liveNetworkModeProvider) &&
          ref.read(playerKernelFactoryProvider) != null) {
        Future.microtask(() {
          try {
            MediaKitPlayerKernel.ensureInitialized();
          } catch (_) {}
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final visualStyle = ref.watch(visualStyleProvider);
    final themeMode = ref.watch(themeModeProvider);
    final (useDynamicColor, customSeedArgb) = ref.watch(
      settingsProvider.select((s) => (s.dynamicColor, s.customSeedColor)),
    );
    final isPlayerFullscreen = ref.watch(fullscreenPlayerModeProvider);
    final windowBridge = ref.watch(windowBridgeProvider);
    final capabilitiesBridge = ref.watch(platformCapabilitiesBridgeProvider);
    final allowColorCustomization =
        capabilitiesBridge.supportsThemeColorCustomization;
    final supportsNativeEffects = windowBridge.supportsNativeWindowEffects;
    final fontFamily = windowBridge.primarySystemFontFamily;
    final fontFamilyFallback = windowBridge.systemFontFallback;
    final customSeedColor =
        customSeedArgb != null ? Color(customSeedArgb) : null;

    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    final effectiveBrightness = switch (themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => platformBrightness,
    };
    if (_lastSyncedStyle != visualStyle ||
        _lastSyncedBrightness != effectiveBrightness) {
      _lastSyncedStyle = visualStyle;
      _lastSyncedBrightness = effectiveBrightness;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          windowBridge.applyBackdropStyle(
            windowBackdropForVisualStyle(visualStyle),
            effectiveBrightness,
          );
        }
      });
    }

    return LayoutBuilder(
      builder: (context, rootConstraints) {
        final viewportSize = rootConstraints.biggest;
        final density = AppDensitySpec.resolve(
          viewportSize: viewportSize,
          isDesktopPointer: windowBridge.usesCustomTitleBar,
        );

        return DynamicColorBuilder(
          builder: (lightDynamic, darkDynamic) {
            final lightScheme = AppThemeBuilder.resolveColorScheme(
              brightness: Brightness.light,
              dynamicScheme: lightDynamic,
              useDynamicColor: useDynamicColor,
              customSeedColor: customSeedColor,
              visualStyle: visualStyle,
              allowColorCustomization: allowColorCustomization,
            );
            final darkScheme = AppThemeBuilder.resolveColorScheme(
              brightness: Brightness.dark,
              dynamicScheme: darkDynamic,
              useDynamicColor: useDynamicColor,
              customSeedColor: customSeedColor,
              visualStyle: visualStyle,
              allowColorCustomization: allowColorCustomization,
            );

            final lightMaterialTheme = AppThemeBuilder.buildMaterialTheme(
              colorScheme: lightScheme,
              visualStyle: visualStyle,
              supportsNativeWindowEffects: supportsNativeEffects,
              density: density,
              fontFamily: fontFamily,
              fontFamilyFallback: fontFamilyFallback,
            );
            final darkMaterialTheme = AppThemeBuilder.buildMaterialTheme(
              colorScheme: darkScheme,
              visualStyle: visualStyle,
              supportsNativeWindowEffects: supportsNativeEffects,
              density: density,
              fontFamily: fontFamily,
              fontFamilyFallback: fontFamilyFallback,
            );

            return MaterialApp.router(
              title: 'ZakoViewer',
              debugShowCheckedModeBanner: false,
              locale: const Locale('zh', 'CN'),
              supportedLocales: const [
                Locale('zh', 'CN'),
                Locale('en', 'US'),
              ],
              localizationsDelegates: const [
                ...GlobalMaterialLocalizations.delegates,
                fluent.FluentLocalizations.delegate,
              ],
              routerConfig: router,
              themeMode: themeMode,
              theme: lightMaterialTheme,
              darkTheme: darkMaterialTheme,
              themeAnimationDuration: AppMotion.themeSwitch,
              themeAnimationCurve: AppMotion.emphasized,
              scrollBehavior: ZakoScrollBehavior(
                isDesktopPointer: windowBridge.usesCustomTitleBar,
              ),
              builder: (context, child) {
                final mq = MediaQuery.of(context);
                final clampedMq = mq.copyWith(
                  textScaler: density.clampTextScaler(mq.textScaler),
                );
                final activeTheme = Theme.of(context);
                final fluentTheme = AppThemeBuilder.buildFluentTheme(
                  colorScheme: activeTheme.colorScheme,
                  visualStyle: visualStyle,
                  supportsNativeWindowEffects: supportsNativeEffects,
                  density: density,
                  fontFamily: fontFamily,
                  fontFamilyFallback: fontFamilyFallback,
                );

                final activeTokens = activeTheme.extension<AppTokens>();
                final shellColumn = Column(
                  children: [
                    if (!isPlayerFullscreen) const ZakoWindowTitleBar(),
                    Expanded(
                      child: child ?? const SizedBox.shrink(),
                    ),
                  ],
                );
                final Widget rootContent = activeTokens == null
                    ? shellColumn
                    : _RootBackdropHost(
                        routerDelegate: router.routerDelegate,
                        visualStyle: visualStyle,
                        supportsNativeEffects: supportsNativeEffects,
                        tokens: activeTokens,
                        useSideNav: AppLayoutSpec.fromSize(mq.size).useSideNav,
                        child: shellColumn,
                      );

                return MediaQuery(
                  data: clampedMq,
                  child: fluent.FluentTheme(
                    data: fluentTheme,
                    child: rootContent,
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

class _RootBackdropHost extends StatefulWidget {
  const _RootBackdropHost({
    required this.routerDelegate,
    required this.visualStyle,
    required this.supportsNativeEffects,
    required this.tokens,
    required this.useSideNav,
    required this.child,
  });

  final GoRouterDelegate routerDelegate;
  final AppVisualStyle visualStyle;
  final bool supportsNativeEffects;
  final AppTokens tokens;
  final bool useSideNav;
  final Widget child;

  @override
  State<_RootBackdropHost> createState() => _RootBackdropHostState();
}

class _RootBackdropHostState extends State<_RootBackdropHost> {
  late bool _isShellTab;

  static bool _isShellPath(String path) =>
      path == '/home' || path == '/favorites' || path == '/profile';

  @override
  void initState() {
    super.initState();
    final path = widget.routerDelegate.currentConfiguration.uri.path;
    _isShellTab = path.isEmpty || _isShellPath(path);
    widget.routerDelegate.addListener(_handleRouteChange);
  }

  @override
  void didUpdateWidget(covariant _RootBackdropHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.routerDelegate != widget.routerDelegate) {
      oldWidget.routerDelegate.removeListener(_handleRouteChange);
      final path = widget.routerDelegate.currentConfiguration.uri.path;
      _isShellTab = path.isEmpty || _isShellPath(path);
      widget.routerDelegate.addListener(_handleRouteChange);
    }
  }

  void _handleRouteChange() {
    if (!mounted) return;
    final path = widget.routerDelegate.currentConfiguration.uri.path;
    final nextIsShell = path.isEmpty || _isShellPath(path);
    if (nextIsShell == _isShellTab) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final latestPath = widget.routerDelegate.currentConfiguration.uri.path;
        final latest = latestPath.isEmpty || _isShellPath(latestPath);
        if (latest != _isShellTab) {
          setState(() => _isShellTab = latest);
        }
      });
    } else {
      setState(() => _isShellTab = nextIsShell);
    }
  }

  @override
  void dispose() {
    widget.routerDelegate.removeListener(_handleRouteChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final BoxDecoration decoration;
    if (widget.visualStyle == AppVisualStyle.material3) {
      decoration = BoxDecoration(color: widget.tokens.surfaceColor);
    } else if (widget.supportsNativeEffects) {
      decoration = BoxDecoration(color: widget.tokens.windowBaseVeilColor);
    } else {
      final ambientColors = [
        widget.tokens.ambientStartColor,
        widget.tokens.ambientMidColor,
        widget.tokens.ambientEndColor,
      ];
      decoration = BoxDecoration(
        gradient: widget.visualStyle == AppVisualStyle.fluentMica
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: ambientColors,
              )
            : RadialGradient(
                center: const Alignment(-0.7, -0.8),
                radius: 1.5,
                colors: ambientColors,
              ),
      );
    }
    return DecoratedBox(decoration: decoration, child: widget.child);
  }
}
