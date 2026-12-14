import 'package:flutter/foundation.dart';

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
