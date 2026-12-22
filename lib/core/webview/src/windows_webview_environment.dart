import 'package:flutter/services.dart';
import 'package:webview_windows/webview_windows.dart' as win_webview;

import 'package:zako_viewer/core/network/network_api.dart';

/// Builds Chromium proxy command-line arguments matching [config] for portable
/// Windows WebView2 initialization.
String? buildWindowsWebViewProxyArgs(NetworkProxyConfig config) {
  switch (config.mode) {
    case NetworkProxyMode.direct:
      return '--no-proxy-server';
    case NetworkProxyMode.system:
      return null;
    case NetworkProxyMode.custom:
      if (!config.isValid) return '--no-proxy-server';
      return '--proxy-server=http://${config.hostPort} '
          '--proxy-bypass-list=localhost;127.0.0.1;[::1]';
  }
}

/// Manages single-shot portable WebView2 environment initialization on Windows
/// so `WebChallengeDialog`, `WindowsCapabilitiesBridge`, and offscreen WebView
/// transport all share the exact same `./data/cache/webview` directory and
/// proxy flags (avoiding `ERROR_INVALID_STATE`).
class WindowsWebViewEnvironmentManager {
  WindowsWebViewEnvironmentManager._();

  static Future<void>? _initFuture;
  static bool _initialized = false;
  static String? _userDataPath;
  static String? _additionalArguments;

  static bool get isInitialized => _initialized;
  static String? get activeUserDataPath => _userDataPath;
  static String? get activeAdditionalArguments => _additionalArguments;

  /// Returns `true` when WebView2 environment is already live in this process
  /// and [nextConfig] requires a different `--proxy-server` / `--no-proxy-server`
  /// startup argument (applied on next app restart).
  static bool requiresRestartForProxy(NetworkProxyConfig nextConfig) {
    if (!_initialized) return false;
    return buildWindowsWebViewProxyArgs(nextConfig) != _additionalArguments;
  }

  /// Lazily initializes the shared portable WebView2 environment once.
  static Future<void> ensureInitialized({
    required String userDataPath,
    NetworkProxyConfig? proxyConfig,
  }) {
    final existing = _initFuture;
    if (existing != null) return existing;
    final desiredArgs = buildWindowsWebViewProxyArgs(
      proxyConfig ?? NetworkProxyRuntime.current,
    );
    _userDataPath = userDataPath;
    _additionalArguments = desiredArgs;
    return _initFuture = _initializeImpl(
      userDataPath: userDataPath,
      additionalArguments: desiredArgs,
    );
  }

  static Future<void> _initializeImpl({
    required String userDataPath,
    required String? additionalArguments,
  }) async {
    try {
      await win_webview.WebviewController.initializeEnvironment(
        userDataPath: userDataPath,
        additionalArguments: additionalArguments,
      );
      _initialized = true;
    } on PlatformException catch (e) {
      if ((e.message ?? '').toLowerCase().contains('already initialized')) {
        _initialized = true;
        return;
      }
      _initFuture = null;
      _initialized = false;
      rethrow;
    } catch (_) {
      _initFuture = null;
      _initialized = false;
      rethrow;
    }
  }
}
