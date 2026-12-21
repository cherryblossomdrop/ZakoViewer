import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_capability_models.dart';

/// Immutable notification payload rendered by the Android foreground download service.
@immutable
class DownloadNotificationPayload {
  const DownloadNotificationPayload({
    required this.title,
    required this.subtitle,
    this.progress = 0,
    this.max = 100,
    this.indeterminate = true,
  });

  final String title;
  final String subtitle;
  final int progress;
  final int max;
  final bool indeterminate;

  Map<String, Object?> toChannelMap() => {
    'title': title,
    'subtitle': subtitle,
    'progress': progress,
    'max': max,
    'indeterminate': indeterminate,
  };
}

/// Platform abstraction for Android foreground download keep-alive notifications.
abstract interface class DownloadKeepAliveBridge {
  bool get isSupported;

  Future<bool> requestNotificationPermissionIfNeeded();

  Future<bool> startOrUpdate(DownloadNotificationPayload payload);

  Future<void> stop();

  Future<String?> consumeInitialRoute();

  void setEventHandlers({
    void Function(String route)? onNavigateRoute,
    void Function(int fgsType)? onServiceTimeout,
  });

  void dispose();
}

/// No-op implementation used on Windows, desktop, and default test environments.
class NoopDownloadKeepAliveBridge implements DownloadKeepAliveBridge {
  @override
  bool get isSupported => false;

  @override
  Future<bool> requestNotificationPermissionIfNeeded() async => true;

  @override
  Future<bool> startOrUpdate(DownloadNotificationPayload payload) async => false;

  @override
  Future<void> stop() async {}

  @override
  Future<String?> consumeInitialRoute() async => null;

  @override
  void setEventHandlers({
    void Function(String route)? onNavigateRoute,
    void Function(int fgsType)? onServiceTimeout,
  }) {}

  @override
  void dispose() {}
}

/// Android implementation backed by `moe.zako.viewer/download_keep_alive`.
class AndroidDownloadKeepAliveBridge implements DownloadKeepAliveBridge {
  AndroidDownloadKeepAliveBridge({this.onDiagnostic});

  static const String _tag = 'DownloadKeepAlive';
  static const MethodChannel _channel = MethodChannel(
    'moe.zako.viewer/download_keep_alive',
  );

  final PlatformDiagnosticLogger? onDiagnostic;
  void Function(String route)? _onNavigateRoute;
  void Function(int fgsType)? _onServiceTimeout;
  bool _handlerInstalled = false;

  @override
  bool get isSupported => true;

  void _log(PlatformDiagnosticLevel level, String message) =>
      onDiagnostic?.call(level, _tag, message);

  @override
  void setEventHandlers({
    void Function(String route)? onNavigateRoute,
    void Function(int fgsType)? onServiceTimeout,
  }) {
    _onNavigateRoute = onNavigateRoute;
    _onServiceTimeout = onServiceTimeout;
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Future<Object?> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onNavigateRoute':
        final route = call.arguments?.toString().trim() ?? '';
        if (route.isNotEmpty) {
          _onNavigateRoute?.call(route);
        }
      case 'onServiceTimeout':
        final args = call.arguments;
        final fgsType = args is Map && args['fgsType'] is int
            ? args['fgsType'] as int
            : 0;
        _log(
          PlatformDiagnosticLevel.warn,
          'Native service timeout callback (fgsType=$fgsType)',
        );
        _onServiceTimeout?.call(fgsType);
      case 'onNativeDiagnostic':
        final args = call.arguments;
        if (args is Map) {
          final levelStr = (args['level'] ?? 'INFO').toString().toUpperCase();
          final message = (args['message'] ?? '').toString().trim();
          if (message.isNotEmpty) {
            final level = switch (levelStr) {
              'ERROR' => PlatformDiagnosticLevel.error,
              'WARN' || 'WARNING' => PlatformDiagnosticLevel.warn,
              _ => PlatformDiagnosticLevel.info,
            };
            _log(level, message);
          }
        }
    }
    return null;
  }

  @override
  Future<bool> requestNotificationPermissionIfNeeded() async {
    try {
      final granted = await _channel.invokeMethod<bool>(
        'requestNotificationPermissionIfNeeded',
      );
      final ok = granted ?? false;
      if (!ok) {
        _log(PlatformDiagnosticLevel.warn, 'Notification permission denied');
      }
      return ok;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      _log(
        PlatformDiagnosticLevel.warn,
        'requestNotificationPermissionIfNeeded failed: ${e.message}',
      );
      return false;
    } catch (e) {
      _log(
        PlatformDiagnosticLevel.warn,
        'requestNotificationPermissionIfNeeded error: $e',
      );
      return false;
    }
  }

  @override
  Future<bool> startOrUpdate(DownloadNotificationPayload payload) async {
    try {
      final ok = await _channel.invokeMethod<bool>(
        'startOrUpdate',
        payload.toChannelMap(),
      );
      final started = ok ?? false;
      if (!started) {
        _log(
          PlatformDiagnosticLevel.warn,
          'startOrUpdate returned false (service degraded or denied)',
        );
      }
      return started;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'startOrUpdate failed: ${e.message}');
      return false;
    } catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'startOrUpdate error: $e');
      return false;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<bool>('stop');
    } on MissingPluginException {
      // Ignored in non-host environments.
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'stop failed: ${e.message}');
    } catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'stop error: $e');
    }
  }

  @override
  Future<String?> consumeInitialRoute() async {
    try {
      final route = await _channel.invokeMethod<String>('consumeInitialRoute');
      final trimmed = route?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      _log(
        PlatformDiagnosticLevel.warn,
        'consumeInitialRoute failed: ${e.message}',
      );
      return null;
    } catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'consumeInitialRoute error: $e');
      return null;
    }
  }

  @override
  void dispose() {
    _onNavigateRoute = null;
    _onServiceTimeout = null;
    if (_handlerInstalled) {
      _handlerInstalled = false;
      _channel.setMethodCallHandler(null);
    }
  }
}

/// Instantiates the platform-appropriate [DownloadKeepAliveBridge].
DownloadKeepAliveBridge createDownloadKeepAliveBridge({
  PlatformDiagnosticLogger? onDiagnostic,
}) {
  if (!kIsWeb && Platform.isAndroid) {
    return AndroidDownloadKeepAliveBridge(onDiagnostic: onDiagnostic);
  }
  return NoopDownloadKeepAliveBridge();
}
