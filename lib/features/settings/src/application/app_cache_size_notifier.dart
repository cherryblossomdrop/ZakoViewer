import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';

/// Shared immutable snapshot of the measured application cache size.
@immutable
class AppCacheSizeState {
  const AppCacheSizeState({
    this.cachedBytes,
    this.formattedLabel = '',
    this.isRefreshing = false,
    this.hasMeasured = false,
  });

  final int? cachedBytes;
  final String formattedLabel;
  final bool isRefreshing;
  final bool hasMeasured;

  AppCacheSizeState copyWith({
    int? cachedBytes,
    String? formattedLabel,
    bool? isRefreshing,
    bool? hasMeasured,
  }) {
    return AppCacheSizeState(
      cachedBytes: cachedBytes ?? this.cachedBytes,
      formattedLabel: formattedLabel ?? this.formattedLabel,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      hasMeasured: hasMeasured ?? this.hasMeasured,
    );
  }
}

/// Shared cache size controller reused by `ProfilePage` and `SettingsHubPage`.
///
/// Preserves the last valid [AppCacheSizeState.cachedBytes] and
/// [AppCacheSizeState.formattedLabel] during refreshes to prevent capsule
/// flicker, and performs zero disk I/O in `build()`.
class AppCacheSizeNotifier extends Notifier<AppCacheSizeState> {
  static const Duration defaultResumeCooldown = Duration(seconds: 30);

  Future<void>? _inFlightRefresh;
  DateTime? _lastMeasuredAt;
  int _epoch = 0;

  @override
  AppCacheSizeState build() {
    final initialLabel = ref.read(settingsProvider).cacheSizeLabel;
    ref.listen<String>(
      settingsProvider.select((s) => s.cacheSizeLabel),
      (prev, next) {
        if (next.isNotEmpty && next != state.formattedLabel) {
          state = state.copyWith(formattedLabel: next, hasMeasured: true);
        }
      },
    );
    return AppCacheSizeState(formattedLabel: initialLabel);
  }

  /// Ensures cache size has been measured once without triggering duplicate scans.
  Future<void> ensureLoaded() {
    if (state.hasMeasured) return Future<void>.value();
    if (_inFlightRefresh != null) return _inFlightRefresh!;
    return refresh();
  }

  /// Refreshes only when the last measurement is missing or older than [cooldown].
  Future<void> refreshIfStale({
    Duration cooldown = defaultResumeCooldown,
    DateTime? now,
  }) {
    if (_inFlightRefresh != null) return _inFlightRefresh!;
    final last = _lastMeasuredAt;
    if (state.hasMeasured &&
        last != null &&
        (now ?? DateTime.now()).difference(last) < cooldown) {
      return Future<void>.value();
    }
    return refresh(now: now);
  }

  /// Refreshes the disk cache measurement while keeping previous values visible.
  Future<void> refresh({DateTime? now}) {
    if (_inFlightRefresh != null) return _inFlightRefresh!;
    final future = _runRefresh(now: now);
    _inFlightRefresh = future;
    return future;
  }

  Future<void> _runRefresh({DateTime? now}) async {
    final epoch = ++_epoch;
    state = state.copyWith(isRefreshing: true);
    try {
      final bytes = await ref
          .read(coverCacheManagerProvider)
          .computeCacheBytes();
      if (!ref.mounted || epoch != _epoch) return;
      _lastMeasuredAt = now ?? DateTime.now();
      final currentSettingsLabel = ref.read(settingsProvider).cacheSizeLabel;
      final adoptMeasured =
          bytes > 0 || currentSettingsLabel.isEmpty || state.hasMeasured;
      final nextLabel = adoptMeasured
          ? StorageByteFormatter.formatBytes(bytes)
          : currentSettingsLabel;
      state = state.copyWith(
        cachedBytes: bytes,
        formattedLabel: nextLabel,
        isRefreshing: false,
        hasMeasured: true,
      );
    } catch (_) {
      if (!ref.mounted || epoch != _epoch) return;
      state = state.copyWith(isRefreshing: false);
    } finally {
      if (epoch == _epoch) {
        _inFlightRefresh = null;
      }
    }
  }

  /// Synchronously resets visible state to `0 B`, clears disk cache, and
  /// updates once with the actual post-clear remaining bytes.
  Future<void> clearCache({DateTime? now}) async {
    final epoch = ++_epoch;
    _inFlightRefresh = null;
    _lastMeasuredAt = now ?? DateTime.now();
    state = state.copyWith(
      cachedBytes: 0,
      formattedLabel: '0 B',
      isRefreshing: false,
      hasMeasured: true,
    );
    final remainingBytes = await ref
        .read(settingsProvider.notifier)
        .clearCacheAsync();
    if (!ref.mounted || epoch != _epoch) return;
    _lastMeasuredAt = now ?? DateTime.now();
    state = state.copyWith(
      cachedBytes: remainingBytes,
      formattedLabel: StorageByteFormatter.formatBytes(remainingBytes),
      isRefreshing: false,
      hasMeasured: true,
    );
  }
}

final appCacheSizeProvider =
    NotifierProvider<AppCacheSizeNotifier, AppCacheSizeState>(
      AppCacheSizeNotifier.new,
    );
