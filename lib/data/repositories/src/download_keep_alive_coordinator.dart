import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

/// Returns `true` when [task] should keep the Android foreground service alive.
bool isActiveKeepAliveDownloadTask(DownloadTask task) {
  if (task.isCompleted || task.isPaused || task.isError) return false;
  return switch (task.phase) {
    DownloadTaskPhase.resolving ||
    DownloadTaskPhase.connecting ||
    DownloadTaskPhase.downloading => true,
    _ => false,
  };
}

/// Builds a concise, human-readable notification payload for active download tasks.
DownloadNotificationPayload buildDownloadNotificationPayload(
  List<DownloadTask> activeTasks,
) {
  if (activeTasks.isEmpty) {
    return const DownloadNotificationPayload(title: '正在下载视频', subtitle: '');
  }

  if (activeTasks.length == 1) {
    final task = activeTasks.first;
    final title = task.title.trim().isNotEmpty ? task.title.trim() : '正在下载视频';
    final downloaded = math.max(0, task.downloadedBytes);
    final total = math.max(0, task.totalBytes);
    final downloadedStr = StorageByteFormatter.formatBytes(downloaded);
    final speedStr = task.speedBytesPerSec > 0
        ? '${StorageByteFormatter.formatBytes(task.speedBytesPerSec)}/s'
        : task.speedLabel.trim();

    if (total > 0) {
      final ratio = downloaded > 0
          ? (downloaded / total).clamp(0.0, 1.0)
          : task.progress.clamp(0.0, 1.0);
      final pct = (ratio * 100).round().clamp(0, 100);
      final totalStr = StorageByteFormatter.formatBytes(total);
      final subtitle = speedStr.isNotEmpty
          ? '$downloadedStr / $totalStr · $speedStr · $pct%'
          : '$downloadedStr / $totalStr · $pct%';
      return DownloadNotificationPayload(
        title: title,
        subtitle: subtitle,
        progress: pct,
        max: 100,
        indeterminate: false,
      );
    }

    final subtitle = downloaded > 0
        ? (speedStr.isNotEmpty ? '$downloadedStr · $speedStr' : downloadedStr)
        : (speedStr.isNotEmpty ? speedStr : '正在下载…');
    return DownloadNotificationPayload(
      title: title,
      subtitle: subtitle,
      progress: 0,
      max: 100,
      indeterminate: true,
    );
  }

  final count = activeTasks.length;
  var totalSpeedBps = 0;
  var allHaveTotal = true;
  var anyHasProgress = false;
  var sumDownloaded = 0;
  var sumTotal = 0;
  var progressSum = 0.0;

  for (final task in activeTasks) {
    if (task.speedBytesPerSec > 0) {
      totalSpeedBps += task.speedBytesPerSec;
    }
    final downloaded = math.max(0, task.downloadedBytes);
    final total = math.max(0, task.totalBytes);
    if (total > 0) {
      anyHasProgress = true;
      sumDownloaded += downloaded;
      sumTotal += total;
      progressSum += (downloaded / total).clamp(0.0, 1.0);
    } else {
      allHaveTotal = false;
      final clamped = task.progress.clamp(0.0, 1.0);
      if (clamped > 0) anyHasProgress = true;
      progressSum += clamped;
    }
  }

  final speedStr = totalSpeedBps > 0
      ? '${StorageByteFormatter.formatBytes(totalSpeedBps)}/s'
      : '正在连接…';

  if (allHaveTotal && sumTotal > 0) {
    final pct = ((sumDownloaded / sumTotal).clamp(0.0, 1.0) * 100)
        .round()
        .clamp(0, 100);
    return DownloadNotificationPayload(
      title: '正在下载 $count 个视频',
      subtitle: '$speedStr · $pct%',
      progress: pct,
      max: 100,
      indeterminate: false,
    );
  }

  if (anyHasProgress) {
    final pct = ((progressSum / count).clamp(0.0, 1.0) * 100)
        .round()
        .clamp(0, 100);
    return DownloadNotificationPayload(
      title: '正在下载 $count 个视频',
      subtitle: '$speedStr · $pct%',
      progress: pct,
      max: 100,
      indeterminate: false,
    );
  }

  return DownloadNotificationPayload(
    title: '正在下载 $count 个视频',
    subtitle: speedStr,
    progress: 0,
    max: 100,
    indeterminate: true,
  );
}

/// Throttles native foreground-notification updates and guarantees safe teardown
/// when active download tasks drop to zero or the OS triggers `onTimeout`.
class DownloadKeepAliveCoordinator {
  DownloadKeepAliveCoordinator({
    required this.bridge,
    DateTime Function()? clock,
    this.minUpdateInterval = const Duration(milliseconds: 800),
    this.onLog,
  }) : _clock = clock ?? DateTime.now;

  final DownloadKeepAliveBridge bridge;
  final DateTime Function() _clock;
  final Duration minUpdateInterval;
  final void Function(ZakoLogLevel level, String tag, String message)? onLog;

  bool _permissionRequested = false;
  bool _serviceRunning = false;
  bool _disposed = false;
  int _generation = 0;
  DateTime? _lastDispatchAt;
  int _lastActiveCount = 0;
  int? _lastPercent;
  bool? _lastIndeterminate;
  String _lastTitle = '';

  bool get isServiceRunning => _serviceRunning;

  void syncTasks(List<DownloadTask> allTasks) {
    if (_disposed || !bridge.isSupported) return;
    final activeTasks = [
      for (final task in allTasks)
        if (isActiveKeepAliveDownloadTask(task)) task,
    ];

    if (activeTasks.isEmpty) {
      if (_serviceRunning) {
        _resetRunningState();
        unawaited(_safeStop());
      }
      return;
    }

    final payload = buildDownloadNotificationPayload(activeTasks);
    final now = _clock();
    final firstStart = !_serviceRunning;
    final countChanged = activeTasks.length != _lastActiveCount;
    final indeterminateChanged = payload.indeterminate != _lastIndeterminate;
    final titleChanged = payload.title != _lastTitle;
    final percentChanged =
        !payload.indeterminate &&
        (_lastPercent == null || (payload.progress - _lastPercent!).abs() >= 1);
    final intervalElapsed =
        _lastDispatchAt == null ||
        now.difference(_lastDispatchAt!) >= minUpdateInterval;

    if (!firstStart &&
        !countChanged &&
        !indeterminateChanged &&
        !titleChanged &&
        !percentChanged &&
        !intervalElapsed) {
      return;
    }

    _serviceRunning = true;
    _lastDispatchAt = now;
    _lastActiveCount = activeTasks.length;
    _lastPercent = payload.indeterminate ? null : payload.progress;
    _lastIndeterminate = payload.indeterminate;
    _lastTitle = payload.title;
    final gen = ++_generation;
    unawaited(_dispatchStartOrUpdate(gen, payload, isFirstStart: firstStart));
  }

  /// Called when Android 15+ reports foreground-service timeout via native callback.
  void handleServiceTimeout(int fgsType) {
    _resetRunningState();
    onLog?.call(
      ZakoLogLevel.warn,
      'DownloadKeepAlive',
      'Foreground service timed out by OS (fgsType=$fgsType); released keep-alive state',
    );
  }

  void _resetRunningState() {
    _generation++;
    _serviceRunning = false;
    _lastDispatchAt = null;
    _lastActiveCount = 0;
    _lastPercent = null;
    _lastIndeterminate = null;
    _lastTitle = '';
  }

  Future<void> _dispatchStartOrUpdate(
    int gen,
    DownloadNotificationPayload payload, {
    required bool isFirstStart,
  }) async {
    if (!_permissionRequested) {
      _permissionRequested = true;
      try {
        final granted = await bridge.requestNotificationPermissionIfNeeded();
        if (!granted) {
          onLog?.call(
            ZakoLogLevel.warn,
            'DownloadKeepAlive',
            'Notification permission denied; continuing download without alert',
          );
        }
      } catch (e) {
        onLog?.call(
          ZakoLogLevel.warn,
          'DownloadKeepAlive',
          'Notification permission request failed: $e',
        );
      }
    }
    if (_disposed || gen != _generation || !_serviceRunning) return;
    try {
      final ok = await bridge.startOrUpdate(payload);
      if (!ok) {
        onLog?.call(
          ZakoLogLevel.warn,
          'DownloadKeepAlive',
          'Foreground service startOrUpdate returned false (title=${payload.title})',
        );
      } else if (isFirstStart) {
        onLog?.call(
          ZakoLogLevel.info,
          'DownloadKeepAlive',
          'Foreground service active (tasks=$_lastActiveCount)',
        );
      }
    } catch (e) {
      onLog?.call(
        ZakoLogLevel.warn,
        'DownloadKeepAlive',
        'Foreground notification update failed: $e',
      );
    }
  }

  Future<void> _safeStop() async {
    try {
      await bridge.stop();
      onLog?.call(
        ZakoLogLevel.info,
        'DownloadKeepAlive',
        'Foreground service stopped (no active downloads)',
      );
    } catch (e) {
      onLog?.call(
        ZakoLogLevel.warn,
        'DownloadKeepAlive',
        'Foreground notification stop failed: $e',
      );
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final wasRunning = _serviceRunning;
    _resetRunningState();
    if (wasRunning) {
      unawaited(_safeStop());
    }
  }
}

/// Shared coordinator syncing active download queue state with [downloadKeepAliveBridgeProvider].
final downloadKeepAliveCoordinatorProvider =
    Provider<DownloadKeepAliveCoordinator>((ref) {
      final bridge = ref.watch(downloadKeepAliveBridgeProvider);
      final coordinator = DownloadKeepAliveCoordinator(
        bridge: bridge,
        onLog: (level, tag, message) =>
            ref.read(logsProvider.notifier).appendLog(level.label, tag, message),
      );
      ref.onDispose(coordinator.dispose);
      return coordinator;
    });
