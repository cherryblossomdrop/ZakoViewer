import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'log_sanitizer.dart';
import 'zako_logger.dart';

/// Summarizes the first [maxFrames] non-empty frames of [stack], passing the
/// result through [redactLogMessage] so sensitive URLs never leak in crashes.
String summarizeErrorStack(StackTrace? stack, {int maxFrames = 6}) {
  if (stack == null) return '';
  final lines = stack
      .toString()
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .take(maxFrames)
      .toList();
  return redactLogMessage(lines.join(' | '));
}

/// Installs global `FlutterError.onError` and `PlatformDispatcher.onError`
/// hooks that record redacted error summaries to [logSink] while preserving
/// existing handlers. Returns a restore callback for tests.
VoidCallback installGlobalErrorHooks({required ZakoLogSink logSink}) {
  final prevFlutterOnError = FlutterError.onError;
  final prevPlatformOnError = PlatformDispatcher.instance.onError;

  FlutterError.onError = (FlutterErrorDetails details) {
    final msg = formatLogFields({
      'source': 'FlutterError',
      'library': details.library,
      'context': details.context?.toDescription(),
      'errorType': details.exception.runtimeType,
      'error': redactLogMessage(details.exceptionAsString()),
      'stack': summarizeErrorStack(details.stack),
    });
    unawaited(
      logSink.append(
        LogRecord.now(level: 'ERROR', tag: 'GlobalError', message: msg),
      ),
    );
    if (prevFlutterOnError != null) {
      prevFlutterOnError(details);
    } else {
      FlutterError.presentError(details);
    }
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    final msg = formatLogFields({
      'source': 'PlatformDispatcher',
      'errorType': error.runtimeType,
      'error': redactLogMessage(error.toString()),
      'stack': summarizeErrorStack(stack),
    });
    unawaited(
      logSink.append(
        LogRecord.now(level: 'ERROR', tag: 'GlobalError', message: msg),
      ),
    );
    return prevPlatformOnError?.call(error, stack) ?? false;
  };

  return () {
    FlutterError.onError = prevFlutterOnError;
    PlatformDispatcher.instance.onError = prevPlatformOnError;
  };
}

/// Lightweight Riverpod observer that records only provider failures and
/// initial `AsyncError` transitions—never ordinary `didUpdateProvider` noise.
final class ZakoProviderErrorObserver extends ProviderObserver {
  ZakoProviderErrorObserver(this._logSink);

  final ZakoLogSink _logSink;

  @override
  void providerDidFail(
    ProviderObserverContext context,
    Object error,
    StackTrace stackTrace,
  ) {
    final providerName =
        context.provider.name ?? context.provider.runtimeType.toString();
    final msg = formatLogFields({
      'provider': providerName,
      'errorType': error.runtimeType,
      'error': redactLogMessage(error.toString()),
      'stack': summarizeErrorStack(stackTrace),
    });
    unawaited(
      _logSink.append(
        LogRecord.now(level: 'ERROR', tag: 'ProviderError', message: msg),
      ),
    );
  }

  @override
  void didUpdateProvider(
    ProviderObserverContext context,
    Object? previousValue,
    Object? newValue,
  ) {
    if (newValue is! AsyncError) return;
    if (previousValue is AsyncError &&
        identical(previousValue.error, newValue.error)) {
      return;
    }
    final providerName =
        context.provider.name ?? context.provider.runtimeType.toString();
    final msg = formatLogFields({
      'provider': providerName,
      'errorType': newValue.error.runtimeType,
      'error': redactLogMessage(newValue.error.toString()),
      'stack': summarizeErrorStack(newValue.stackTrace),
    });
    unawaited(
      _logSink.append(
        LogRecord.now(level: 'ERROR', tag: 'ProviderAsyncError', message: msg),
      ),
    );
  }
}

/// Records `AppLifecycleState` transitions strictly when the state changes.
class AppLifecycleLogObserver with WidgetsBindingObserver {
  AppLifecycleLogObserver({
    required this.onLog,
    AppLifecycleState? initialState,
  }) : _lastState = initialState;

  final void Function(ZakoLogLevel level, String tag, String message) onLog;
  AppLifecycleState? _lastState;

  AppLifecycleState? get lastState => _lastState;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_lastState == state) return;
    final prev = _lastState?.name ?? 'none';
    _lastState = state;
    onLog(
      ZakoLogLevel.info,
      'AppLifecycle',
      formatLogFields({'state': state.name, 'prev': prev}),
    );
  }
}
