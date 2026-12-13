import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';

/// Global three-state visual style supported across Android and Windows.
enum AppVisualStyle {
  material3('MD3', 'Material 3'),
  fluentMica('Mica', 'Fluent Mica'),
  fluentAcrylic('Acrylic', 'Fluent Acrylic');

  const AppVisualStyle(this.shortLabel, this.displayName);

  final String shortLabel;
  final String displayName;
}

/// Resolves the platform-appropriate default visual style.
AppVisualStyle resolveDefaultVisualStyle([TargetPlatform? platform]) {
  final effective = platform ?? defaultTargetPlatform;
  return effective == TargetPlatform.windows
      ? AppVisualStyle.fluentMica
      : AppVisualStyle.material3;
}

class VisualStyleNotifier extends Notifier<AppVisualStyle> {
  @override
  AppVisualStyle build() {
    final store = ref.watch(appPreferencesStoreProvider);
    return store.current.visualStyle ?? resolveDefaultVisualStyle();
  }

  void setStyle(AppVisualStyle style) {
    if (state != style) {
      state = style;
      unawaited(ref.read(appPreferencesStoreProvider).saveVisualStyle(style));
    }
  }
}

final visualStyleProvider =
    NotifierProvider<VisualStyleNotifier, AppVisualStyle>(
      VisualStyleNotifier.new,
    );

/// Global light / dark / system theme mode notifier orthogonal to [AppVisualStyle].
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.watch(appPreferencesStoreProvider).current.themeMode;

  void setThemeMode(ThemeMode mode) {
    if (state != mode) {
      state = mode;
      unawaited(ref.read(appPreferencesStoreProvider).saveThemeMode(mode));
    }
  }

  void toggleLightDark(Brightness currentEffective) {
    final next = currentEffective == Brightness.light
        ? ThemeMode.dark
        : ThemeMode.light;
    state = next;
    unawaited(ref.read(appPreferencesStoreProvider).saveThemeMode(next));
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);
