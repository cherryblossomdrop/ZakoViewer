import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'player_session_models.dart';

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

/// Global single-active audio coordinator across all live player sessions.
///
/// Ensures at most one player session outputs audio at a time so switching to
/// another video immediately pauses the previous session without orphan audio.
class PlayerSessionCoordinator implements PlaybackSessionRegistry {
  PlayerSessionCoordinator({this.onLog});

  static const String _tag = 'PlayerCoordinator';

  final void Function(ZakoLogLevel level, String tag, String message)? onLog;
  final Map<String, _RegisteredPlaybackSession> _sessions = {};
  String? _activeAudioSessionId;

  String? get activeAudioSessionId => _activeAudioSessionId;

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
  /// or resumes playback.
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

  /// Clears all registered audio sessions when the provider container closes.
  void clear() {
    _sessions.clear();
    _activeAudioSessionId = null;
  }
}

/// Per-container global single-active audio exclusion coordinator.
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
    coordinator.clear();
  });
  return coordinator;
});
