import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  final Map<String, _RegisteredPlaybackSession> _sessions = {};
  final Map<String, FullscreenSessionHandoff> _fullscreenHandoffs = {};
  final Map<String, FullscreenSessionHandoff> _returnHandoffs = {};
  final Map<String, Object> _originOwners = {};
  final Set<Object> _aliveOwners = Set<Object>.identity();
  String? _activeAudioSessionId;

  String? get activeAudioSessionId => _activeAudioSessionId;

  void registerOwnerAlive(Object owner) {
    _aliveOwners.add(owner);
  }

  void markOwnerDisposed(Object owner) {
    _aliveOwners.remove(owner);
  }

  bool isOwnerAlive(Object owner) => _aliveOwners.contains(owner);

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
    for (final entry in entries) {
      if (entry.sessionId == sessionId) continue;
      entry.audioSession?.pauseByAudioExclusion();
      entry.onForcePause?.call();
    }
  }

  /// Stages an inline session for seamless takeover by fullscreen `PlayerPage`.
  void stageFullscreenHandoff(FullscreenSessionHandoff handoff) {
    final existing = _fullscreenHandoffs.remove(handoff.videoId);
    if (existing != null &&
        !identical(existing.controller, handoff.controller) &&
        !_aliveOwners.contains(existing.fromOwner)) {
      unawaited(existing.controller.dispose());
    }
    _fullscreenHandoffs[handoff.videoId] = handoff;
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
    pending.controller.transferOwnership(newOwner);
    _originOwners[pending.controller.sessionId] = pending.fromOwner;
    return pending;
  }

  void cancelFullscreenHandoffIfUnclaimed(String videoId, Object fromOwner) {
    final pending = _fullscreenHandoffs[videoId];
    if (pending != null && identical(pending.fromOwner, fromOwner)) {
      _fullscreenHandoffs.remove(videoId);
    }
  }

  /// Stages a fullscreen session for seamless return to `VideoDetailPage`.
  void stageReturnHandoff(FullscreenSessionHandoff handoff) {
    final existing = _returnHandoffs.remove(handoff.videoId);
    if (existing != null && !identical(existing.controller, handoff.controller)) {
      unawaited(existing.controller.dispose());
    }
    _returnHandoffs[handoff.videoId] = handoff;
  }

  /// Claims a staged return handoff for [newOwner] and updates controller owner.
  FullscreenSessionHandoff? claimReturnHandoff({
    required String videoId,
    required Object newOwner,
  }) {
    final staged = _returnHandoffs.remove(videoId);
    if (staged == null) return null;
    staged.controller.transferOwnership(newOwner);
    _originOwners.remove(staged.controller.sessionId);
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
      unawaited(controller.dispose());
    }
  }

  /// Disposes any orphaned staged controllers when the provider container closes.
  void disposeAllOrphaned() {
    final all = <PlayerKernelSessionController>{
      for (final h in _fullscreenHandoffs.values) h.controller,
      for (final h in _returnHandoffs.values) h.controller,
    };
    _fullscreenHandoffs.clear();
    _returnHandoffs.clear();
    _originOwners.clear();
    _sessions.clear();
    _aliveOwners.clear();
    for (final ctrl in all) {
      unawaited(ctrl.dispose());
    }
  }
}

/// Per-container global playback audio exclusion & fullscreen handoff coordinator.
final playerSessionCoordinatorProvider = Provider<PlayerSessionCoordinator>((
  ref,
) {
  final coordinator = PlayerSessionCoordinator();
  ref.onDispose(coordinator.disposeAllOrphaned);
  return coordinator;
});
