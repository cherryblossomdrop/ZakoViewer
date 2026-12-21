import 'dart:async' show Timer, unawaited;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_acrylic/flutter_acrylic.dart' as acrylic;
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart' as wm;

import 'platform_capability_models.dart';

/// Native window backdrop effect independent of upper theme abstractions.
enum WindowBackdropStyle { solid, mica, acrylic }

/// Preferred screen orientation targets for platforms supporting rotation.
enum ScreenOrientationMode { systemDefault, landscape, portrait }

/// Resolves the target fullscreen orientation from decoded video dimensions.
///
/// Vertical videos (`height > width`) open in portrait; horizontal videos
/// (`width >= height`) and unprobed videos default to landscape.
ScreenOrientationMode preferredFullscreenOrientationForSize({
  required int? width,
  required int? height,
}) {
  if (width != null && height != null && width > 0 && height > 0 && height > width) {
    return ScreenOrientationMode.portrait;
  }
  return ScreenOrientationMode.landscape;
}

/// Coordinates fullscreen orientation transitions and timed portrait unlocks
/// so phones return cleanly to portrait without permanently locking rotation
/// and tablets always unlock straight to free system orientation.
class ScreenOrientationCoordinator {
  ScreenOrientationCoordinator(
    this._bridge, {
    this.portraitUnlockDelay = defaultPortraitUnlockDelay,
  });

  static const Duration defaultPortraitUnlockDelay = Duration(milliseconds: 400);

  final PlatformWindowBridge _bridge;
  final Duration portraitUnlockDelay;

  Timer? _pendingUnlockTimer;
  int _generation = 0;
  bool _disposed = false;

  Future<void> applyOrientation(ScreenOrientationMode mode) async {
    if (_disposed || !_bridge.supportsScreenOrientation) return;
    _cancelPendingUnlock();
    await _bridge.setPreferredScreenOrientation(mode);
  }

  Future<void> restoreAfterFullscreenExit({
    required bool isLargeScreen,
    required bool enteredInPortrait,
    required bool lockedLandscapeInFullscreen,
  }) async {
    if (_disposed || !_bridge.supportsScreenOrientation) return;
    final gen = _cancelPendingUnlock();
    if (!isLargeScreen && enteredInPortrait && lockedLandscapeInFullscreen) {
      await _bridge.setPreferredScreenOrientation(ScreenOrientationMode.portrait);
      if (_disposed || gen != _generation) return;
      _pendingUnlockTimer = Timer(portraitUnlockDelay, () {
        if (_disposed || gen != _generation) return;
        _pendingUnlockTimer = null;
        unawaited(
          _bridge.setPreferredScreenOrientation(
            ScreenOrientationMode.systemDefault,
          ),
        );
      });
      return;
    }
    await _bridge.setPreferredScreenOrientation(
      ScreenOrientationMode.systemDefault,
    );
  }

  Future<void> resetToSystemDefault() async {
    if (_disposed || !_bridge.supportsScreenOrientation) return;
    _cancelPendingUnlock();
    await _bridge.setPreferredScreenOrientation(
      ScreenOrientationMode.systemDefault,
    );
  }

  int _cancelPendingUnlock() {
    _pendingUnlockTimer?.cancel();
    _pendingUnlockTimer = null;
    return ++_generation;
  }

  void dispose() {
    _disposed = true;
    _cancelPendingUnlock();
  }
}

/// Pure Dart abstraction over platform window chrome and native surface effects.
abstract interface class PlatformWindowBridge {
  WindowBackdropStyle get defaultBackdropStyle;
  bool get usesCustomTitleBar;
  bool get supportsNativeWindowEffects;
  bool get supportsScreenOrientation;
  Size get minimumWindowSize;
  String? get primarySystemFontFamily;
  List<String> get systemFontFallback;

  Future<void> initialize();
  Future<void> applyBackdropStyle(
    WindowBackdropStyle style,
    Brightness brightness,
  );
  Future<void> setPreferredScreenOrientation(ScreenOrientationMode mode);
  Future<void> minimize();
  Future<void> toggleMaximize();
  Future<bool> isMaximized();
  Future<void> close();
  Future<void> startDragging();
}

/// Factory returning the active platform's [PlatformWindowBridge].
PlatformWindowBridge createPlatformWindowBridge({
  PlatformDiagnosticLogger? onDiagnostic,
}) {
  if (kIsWeb) {
    return NoopWindowBridge();
  }
  if (Platform.isWindows) {
    return WindowsWindowBridge(onDiagnostic: onDiagnostic);
  }
  if (Platform.isAndroid) {
    return AndroidWindowBridge();
  }
  return NoopWindowBridge();
}

class WindowsWindowBridge implements PlatformWindowBridge {
  WindowsWindowBridge({this.onDiagnostic});

  final PlatformDiagnosticLogger? onDiagnostic;

  bool _acrylicReady = false;
  bool _windowConfigured = false;
  WindowBackdropStyle _lastBackdropStyle = WindowBackdropStyle.mica;
  Brightness _lastBrightness = Brightness.light;

  @override
  WindowBackdropStyle get defaultBackdropStyle => WindowBackdropStyle.mica;

  @override
  bool get usesCustomTitleBar => true;

  @override
  bool get supportsNativeWindowEffects => true;

  @override
  bool get supportsScreenOrientation => false;

  @override
  Size get minimumWindowSize => const Size(360, 540);

  @override
  String? get primarySystemFontFamily => 'Microsoft YaHei UI';

  @override
  List<String> get systemFontFallback => const [
    'Segoe UI',
    'Microsoft YaHei',
    'sans-serif',
  ];

  wm.Window? _resolveWindow() {
    try {
      final current = wm.WindowManager.instance.getCurrent();
      if (current != null) return current;
      final all = wm.WindowManager.instance.getAll();
      return all.isNotEmpty ? all.first : null;
    } catch (_) {
      return null;
    }
  }

  void _configureWindowIfAvailable() {
    if (_windowConfigured) return;
    final window = _resolveWindow();
    if (window == null) return;

    window.title = 'ZakoViewer';
    window.titleBarStyle = wm.TitleBarStyle.hidden;
    window.backgroundColor = Colors.transparent.toNative();
    window.minimumSize = minimumWindowSize.toNative();
    if (_acrylicReady) {
      unawaited(acrylic.Window.hideWindowControls().catchError((_) {}));
    }
    _windowConfigured = true;
  }

  @override
  Future<void> initialize() async {
    try {
      await acrylic.Window.initialize();
      _acrylicReady = true;
      try {
        await acrylic.Window.hideWindowControls();
      } catch (_) {}
    } catch (error) {
      onDiagnostic?.call(
        PlatformDiagnosticLevel.warn,
        'WindowBridge',
        'WindowsWindowBridge acrylic init failed: $error',
      );
    }

    _configureWindowIfAvailable();
    if (!_windowConfigured) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _configureWindowIfAvailable();
        applyBackdropStyle(_lastBackdropStyle, _lastBrightness);
      });
    }
  }

  @override
  Future<void> applyBackdropStyle(
    WindowBackdropStyle style,
    Brightness brightness,
  ) async {
    _lastBackdropStyle = style;
    _lastBrightness = brightness;
    _configureWindowIfAvailable();

    if (!_acrylicReady) return;
    final isDark = brightness == Brightness.dark;
    if (style != WindowBackdropStyle.solid) {
      _resolveWindow()?.backgroundColor = Colors.transparent.toNative();
    }

    switch (style) {
      case WindowBackdropStyle.solid:
        await _trySetEffect(
          effect: acrylic.WindowEffect.solid,
          color: isDark ? const Color(0xFF202020) : const Color(0xFFF3F3F3),
          dark: isDark,
        );
      case WindowBackdropStyle.mica:
        final appliedMica = await _trySetEffect(
          effect: acrylic.WindowEffect.mica,
          color: Colors.transparent,
          dark: isDark,
        );
        if (!appliedMica) {
          final appliedAcrylic = await _trySetEffect(
            effect: acrylic.WindowEffect.acrylic,
            color: isDark ? const Color(0xCC202020) : const Color(0xCCF3F3F3),
            dark: isDark,
          );
          if (!appliedAcrylic) {
            await _trySetEffect(
              effect: acrylic.WindowEffect.solid,
              color: isDark ? const Color(0xFF202020) : const Color(0xFFF3F3F3),
              dark: isDark,
            );
          }
        }
      case WindowBackdropStyle.acrylic:
        final appliedAcrylic = await _trySetEffect(
          effect: acrylic.WindowEffect.acrylic,
          color: isDark ? const Color(0x88202020) : const Color(0x62F3F3F3),
          dark: isDark,
        );
        if (!appliedAcrylic) {
          await _trySetEffect(
            effect: acrylic.WindowEffect.solid,
            color: isDark ? const Color(0xFF202020) : const Color(0xFFF3F3F3),
            dark: isDark,
          );
        }
    }
  }

  Future<bool> _trySetEffect({
    required acrylic.WindowEffect effect,
    required Color color,
    required bool dark,
  }) async {
    try {
      await acrylic.Window.setEffect(
        effect: effect,
        color: color,
        dark: dark,
      );
      try {
        await acrylic.Window.hideWindowControls();
      } catch (_) {}
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setPreferredScreenOrientation(ScreenOrientationMode mode) async {}

  @override
  Future<void> minimize() async {
    _resolveWindow()?.minimize();
  }

  @override
  Future<void> toggleMaximize() async {
    final window = _resolveWindow();
    if (window == null) return;
    if (window.isMaximized) {
      window.unmaximize();
    } else {
      window.maximize();
    }
  }

  @override
  Future<bool> isMaximized() async {
    return _resolveWindow()?.isMaximized ?? false;
  }

  @override
  Future<void> close() async {
    _resolveWindow()?.close();
  }

  @override
  Future<void> startDragging() async {
    _resolveWindow()?.startDragging();
  }
}

class AndroidWindowBridge implements PlatformWindowBridge {
  @override
  WindowBackdropStyle get defaultBackdropStyle => WindowBackdropStyle.solid;

  @override
  bool get usesCustomTitleBar => false;

  @override
  bool get supportsNativeWindowEffects => false;

  @override
  bool get supportsScreenOrientation => true;

  @override
  Size get minimumWindowSize => const Size(360, 540);

  @override
  String? get primarySystemFontFamily => null;

  @override
  List<String> get systemFontFallback => const [];

  @override
  Future<void> initialize() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _applySystemBars(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
  }

  @override
  Future<void> applyBackdropStyle(
    WindowBackdropStyle style,
    Brightness brightness,
  ) async {
    _applySystemBars(brightness);
  }

  @override
  Future<void> setPreferredScreenOrientation(ScreenOrientationMode mode) async {
    final orientations = switch (mode) {
      ScreenOrientationMode.systemDefault => const <DeviceOrientation>[],
      ScreenOrientationMode.landscape => const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
      ScreenOrientationMode.portrait => const [DeviceOrientation.portraitUp],
    };
    await SystemChrome.setPreferredOrientations(orientations);
  }

  void _applySystemBars(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        systemNavigationBarIconBrightness:
            isDark ? Brightness.light : Brightness.dark,
      ),
    );
  }

  @override
  Future<void> minimize() async {}

  @override
  Future<void> toggleMaximize() async {}

  @override
  Future<bool> isMaximized() async => false;

  @override
  Future<void> close() async {
    await SystemNavigator.pop();
  }

  @override
  Future<void> startDragging() async {}
}

class NoopWindowBridge implements PlatformWindowBridge {
  WindowBackdropStyle? lastAppliedBackdropStyle;
  Brightness? lastAppliedBrightness;
  int applyCount = 0;
  bool supportsOrientationOverride = false;
  ScreenOrientationMode? lastOrientationMode;
  final List<ScreenOrientationMode> orientationHistory = [];
  int orientationCallCount = 0;

  @override
  WindowBackdropStyle get defaultBackdropStyle => WindowBackdropStyle.solid;

  @override
  bool get usesCustomTitleBar => false;

  @override
  bool get supportsNativeWindowEffects => false;

  @override
  bool get supportsScreenOrientation => supportsOrientationOverride;

  @override
  Size get minimumWindowSize => const Size(360, 540);

  @override
  String? get primarySystemFontFamily => null;

  @override
  List<String> get systemFontFallback => const [];

  @override
  Future<void> initialize() async {}

  @override
  Future<void> applyBackdropStyle(
    WindowBackdropStyle style,
    Brightness brightness,
  ) async {
    lastAppliedBackdropStyle = style;
    lastAppliedBrightness = brightness;
    applyCount += 1;
  }

  @override
  Future<void> setPreferredScreenOrientation(ScreenOrientationMode mode) async {
    lastOrientationMode = mode;
    orientationHistory.add(mode);
    orientationCallCount += 1;
  }

  @override
  Future<void> minimize() async {}

  @override
  Future<void> toggleMaximize() async {}

  @override
  Future<bool> isMaximized() async => false;

  @override
  Future<void> close() async {}

  @override
  Future<void> startDragging() async {}
}
