import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/source/source_api.dart' show StreamQualityOption;
import 'playback_source_coordinator.dart' show ResolvedPlaybackSource;
import 'player_kernel_adapter.dart';

/// Snapshot of a live playback session transferred seamlessly between
/// inline detail player and fullscreen [PlayerPage] without reloading media.
@immutable
class FullscreenSessionHandoff {
  const FullscreenSessionHandoff({
    required this.controller,
    required this.fromOwner,
    required this.videoId,
    required this.isPlaying,
    required this.currentSeconds,
    required this.totalSeconds,
    required this.bufferedSeconds,
    required this.speed,
    required this.aspectIndex,
    this.selectedCdnNode,
    this.activeNodeLabel,
    this.isLocalFileOverride,
    this.videoSize,
    this.availableQualities = const [],
    this.selectedQualityId,
    this.bufferingSpeedBytesPerSec,
    this.resolvedEstimatedBytes,
    this.resolvedSource,
  });

  final PlayerKernelSessionController controller;
  final Object fromOwner;
  final String videoId;
  final bool isPlaying;
  final double currentSeconds;
  final double totalSeconds;
  final double bufferedSeconds;
  final double speed;
  final int aspectIndex;
  final String? selectedCdnNode;
  final String? activeNodeLabel;
  final bool? isLocalFileOverride;
  final PlayerVideoSize? videoSize;
  final List<StreamQualityOption> availableQualities;
  final String? selectedQualityId;
  final int? bufferingSpeedBytesPerSec;
  final int? resolvedEstimatedBytes;
  final ResolvedPlaybackSource? resolvedSource;
}

class _RegisteredPlaybackSession {
  const _RegisteredPlaybackSession({
    required this.sessionId,
    this.audioSession,
    this.onForcePause,
  });

  final String sessionId;
  final AudioExcludableSession? audioSession;
  final VoidCallback? onForcePause;
}

/// Global single-active audio coordinator and fullscreen kernel handoff registry.
///
/// Ensures at most one player session is actively outputting audio at a time,
/// while preserving continuity when the same [PlayerKernelSessionController]
/// moves seamlessly between `VideoDetailNotifier` and `PlayerSessionNotifier`.
class PlayerSessionCoordinator implements PlaybackSessionRegistry {
  PlayerSessionCoordinator({
    this.onLog,
    this.handoffReapTimeout = const Duration(milliseconds: 1500),
  });

  static const String _tag = 'PlayerCoordinator';

  final PlayerDiagnosticLogger? onLog;
  final Duration handoffReapTimeout;
  final Map<String, _RegisteredPlaybackSession> _sessions = {};
  final Map<String, FullscreenSessionHandoff> _fullscreenHandoffs = {};
  final Map<String, FullscreenSessionHandoff> _returnHandoffs = {};
  final Map<String, Timer> _handoffTimers = {};
  final Map<String, Object> _originOwners = {};
  final Map<Object, String> _aliveDetailOwners = Map<Object, String>.identity();
  final Set<Object> _aliveOwners = Set<Object>.identity();
  String? _activeAudioSessionId;

  bool get hasAnyAliveDetailOwner => _aliveDetailOwners.isNotEmpty;

  bool hasAliveDetailOwnerFor(String videoId) =>
      _aliveDetailOwners.values.contains(videoId);

  void registerOwnerAlive(Object owner, {String? videoId}) {
    _aliveOwners.add(owner);
    if (videoId != null) {
      _aliveDetailOwners[owner] = videoId;
    }
  }

  void markOwnerDisposed(Object owner) {
    _aliveOwners.remove(owner);
    _aliveDetailOwners.remove(owner);
  }

  @override
  void registerAudioSession(AudioExcludableSession session) {
    _sessions[session.sessionId] = _RegisteredPlaybackSession(
      sessionId: session.sessionId,
      audioSession: session,
    );
  }

  void registerSession(
    String sessionId, {
    AudioExcludableSession? audioSession,
    VoidCallback? onForcePause,
  }) {
    _sessions[sessionId] = _RegisteredPlaybackSession(
      sessionId: sessionId,
      audioSession: audioSession,
      onForcePause: onForcePause,
    );
  }

  @override
  void unregisterSession(String sessionId) {
    _sessions.remove(sessionId);
    if (_activeAudioSessionId == sessionId) {
      _activeAudioSessionId = null;
    }
  }

  /// Pauses all other registered playback sessions when [sessionId] starts
  /// or resumes playback. Safe across fullscreen handoff because the handed-off
  /// controller keeps the same [sessionId].
  @override
  void claimActivePlayback(String sessionId) {
    _activeAudioSessionId = sessionId;
    final entries = _sessions.values.toList(growable: false);
    var preempted = 0;
    for (final entry in entries) {
      if (entry.sessionId == sessionId) continue;
      preempted++;
      entry.audioSession?.pauseByAudioExclusion();
      entry.onForcePause?.call();
    }
    if (preempted > 0) {
      onLog?.call(
        ZakoLogLevel.info,
        _tag,
        'audioPreempt: ${formatLogFields({'winner': sessionId, 'preempted': preempted})}',
      );
    }
  }

  void _cancelHandoffTimer(String key) {
    _handoffTimers.remove(key)?.cancel();
  }

  void _armHandoffReap({
    required String timerKey,
    required Map<String, FullscreenSessionHandoff> bucket,
    required String videoId,
    required FullscreenSessionHandoff handoff,
    required String kind,
  }) {
    _cancelHandoffTimer(timerKey);
    _handoffTimers[timerKey] = Timer(handoffReapTimeout, () {
      _handoffTimers.remove(timerKey);
      final stale = bucket[videoId];
      if (!identical(stale, handoff)) return;
      bucket.remove(videoId);
      onLog?.call(
        ZakoLogLevel.warn,
        _tag,
        'Reaping unclaimed $kind handoff: ${formatLogFields({'videoId': videoId, 'session': handoff.controller.sessionId})}',
      );
      unawaited(handoff.controller.dispose(reason: 'unclaimed_${kind}_timeout'));
    });
  }

  /// Stages an inline session for seamless takeover by fullscreen `PlayerPage`.
  void stageFullscreenHandoff(FullscreenSessionHandoff handoff) {
    final existing = _fullscreenHandoffs.remove(handoff.videoId);
    _cancelHandoffTimer('fs:${handoff.videoId}');
    if (existing != null &&
        !identical(existing.controller, handoff.controller) &&
        !_aliveOwners.contains(existing.fromOwner)) {
      unawaited(existing.controller.dispose(reason: 'replaced_fullscreen_handoff'));
    }
    _fullscreenHandoffs[handoff.videoId] = handoff;
    onLog?.call(
      ZakoLogLevel.info,
      _tag,
      'handoff staged (to_fullscreen): ${formatLogFields({'videoId': handoff.videoId, 'session': handoff.controller.sessionId})}',
    );
    _armHandoffReap(
      timerKey: 'fs:${handoff.videoId}',
      bucket: _fullscreenHandoffs,
      videoId: handoff.videoId,
      handoff: handoff,
      kind: 'fullscreen',
    );
  }

  /// Claims a pending fullscreen handoff for [newOwner] when target stream
  /// parameters match (`forceOnline` / `localPath` compatibility).
  FullscreenSessionHandoff? claimFullscreenHandoff({
    required String videoId,
    required bool forceOnline,
    required String localPath,
    required Object newOwner,
  }) {
    final pending = _fullscreenHandoffs[videoId];
    if (pending == null) return null;
    final isLocalOverride = pending.isLocalFileOverride ?? false;
    if (forceOnline && isLocalOverride) {
      return null;
    }
    final trimmedLocal = localPath.trim();
    if (trimmedLocal.isNotEmpty && !isLocalOverride && !forceOnline) {
      return null;
    }
    _fullscreenHandoffs.remove(videoId);
    _cancelHandoffTimer('fs:$videoId');
    pending.controller.transferOwnership(newOwner);
    _originOwners[pending.controller.sessionId] = pending.fromOwner;
    onLog?.call(
      ZakoLogLevel.info,
      _tag,
      'handoff claimed (to_fullscreen): ${formatLogFields({'videoId': videoId, 'session': pending.controller.sessionId})}',
    );
    return pending;
  }

  void cancelFullscreenHandoffIfUnclaimed(String videoId, Object fromOwner) {
    final pending = _fullscreenHandoffs[videoId];
    if (pending != null && identical(pending.fromOwner, fromOwner)) {
      _fullscreenHandoffs.remove(videoId);
      _cancelHandoffTimer('fs:$videoId');
    }
  }

  /// Stages a fullscreen session for seamless return to `VideoDetailPage`.
  void stageReturnHandoff(FullscreenSessionHandoff handoff) {
    final existing = _returnHandoffs.remove(handoff.videoId);
    _cancelHandoffTimer('ret:${handoff.videoId}');
    if (existing != null && !identical(existing.controller, handoff.controller)) {
      unawaited(existing.controller.dispose(reason: 'replaced_return_handoff'));
    }
    _returnHandoffs[handoff.videoId] = handoff;
    onLog?.call(
      ZakoLogLevel.info,
      _tag,
      'handoff staged (to_detail): ${formatLogFields({'videoId': handoff.videoId, 'session': handoff.controller.sessionId})}',
    );
    _armHandoffReap(
      timerKey: 'ret:${handoff.videoId}',
      bucket: _returnHandoffs,
      videoId: handoff.videoId,
      handoff: handoff,
      kind: 'return',
    );
  }

  /// Claims a staged return handoff for [newOwner] and updates controller owner.
  FullscreenSessionHandoff? claimReturnHandoff({
    required String videoId,
    required Object newOwner,
  }) {
    final staged = _returnHandoffs.remove(videoId);
    if (staged == null) return null;
    _cancelHandoffTimer('ret:$videoId');
    staged.controller.transferOwnership(newOwner);
    _originOwners.remove(staged.controller.sessionId);
    onLog?.call(
      ZakoLogLevel.info,
      _tag,
      'handoff claimed (to_detail): ${formatLogFields({'videoId': videoId, 'session': staged.controller.sessionId})}',
    );
    return staged;
  }

  /// Called when an adopted fullscreen session is disposed WITHOUT explicitly
  /// staging a return (e.g., user switched to a neighbor video in fullscreen).
  void releaseAdoptedControllerOnDispose(
    PlayerKernelSessionController controller,
    Object currentOwner,
  ) {
    final originOwner = _originOwners.remove(controller.sessionId);
    if (originOwner != null && _aliveOwners.contains(originOwner)) {
      controller.pause();
      controller.detachCallbacks(currentOwner);
      controller.transferOwnership(originOwner);
      return;
    }
    if (controller.isOwnedBy(currentOwner)) {
      unawaited(controller.dispose(reason: 'adopted_release_no_origin'));
    }
  }

  /// Disposes any orphaned staged controllers when the provider container closes.
  void disposeAllOrphaned() {
    for (final timer in _handoffTimers.values) {
      timer.cancel();
    }
    _handoffTimers.clear();
    final all = <PlayerKernelSessionController>{
      for (final h in _fullscreenHandoffs.values) h.controller,
      for (final h in _returnHandoffs.values) h.controller,
    };
    _fullscreenHandoffs.clear();
    _returnHandoffs.clear();
    _originOwners.clear();
    _sessions.clear();
    _aliveDetailOwners.clear();
    _aliveOwners.clear();
    for (final ctrl in all) {
      unawaited(ctrl.dispose(reason: 'coordinator_dispose'));
    }
  }
}

/// Per-container global playback audio exclusion & fullscreen handoff coordinator.
final playerSessionCoordinatorProvider = Provider<PlayerSessionCoordinator>((
  ref,
) {
  final logs = ref.read(logsProvider.notifier);
  var disposed = false;
  final coordinator = PlayerSessionCoordinator(
    onLog: (level, tag, message) => Future.microtask(() {
      if (!disposed) {
        logs.appendLog(level.label, tag, message);
      }
    }),
  );
  ref.onDispose(() {
    disposed = true;
    coordinator.disposeAllOrphaned();
  });
  return coordinator;
});
