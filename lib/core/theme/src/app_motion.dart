import 'package:flutter/animation.dart';

/// Centralized motion durations and easing curves.
abstract final class AppMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration topBar = Duration(milliseconds: 180);
  static const Duration medium = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 320);
  static const Duration themeSwitch = Duration(milliseconds: 280);
  static const Duration carouselAutoPlay = Duration(milliseconds: 4500);

  static const Curve standard = Curves.easeInOutCubic;
  static const Curve emphasized = Curves.easeOutCubic;
  static const Curve decelerate = Curves.decelerate;
}
