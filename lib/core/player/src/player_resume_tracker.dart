import 'dart:async';

/// Initial-resume landing state machine for one playback session.
///
/// After opening at a resume position, the kernel may report positions near
/// zero before the seek lands. This tracker suppresses those reports (the
/// owner checks [hasPending]/[retriesExhausted]) until the observed position
/// lands within tolerance of the target, retrying the seek up to
/// [kMaxInitialResumeRetries] times before giving up and letting positions
/// flow through again. A manual seek cancels tracking immediately.
class InitialResumeTracker {
  InitialResumeTracker({
    required this.retryDelay,
    required this._clampTarget,
    required this._isReady,
    required this._isDisposed,
    required this._generation,
    required this._onLanded,
    required this._onRetry,
    required this._onPosition,
    required this._onPendingSeekFlushed,
    required this._seekTo,
  });

  static const double kLandingToleranceSeconds = 5.0;
  static const double kSmallTargetLandingToleranceSeconds = 1.5;
  static const double kDeviatedLowThresholdSeconds = 2.0;
  static const int kMaxInitialResumeRetries = 2;

  final Duration retryDelay;
  final double Function(double rawTarget) _clampTarget;
  final bool Function() _isReady;
  final bool Function() _isDisposed;
  final int Function() _generation;
  final void Function(double targetSec, double actualSec, int retries)
  _onLanded;
  final void Function(int attempt, double targetSec, double actualSec) _onRetry;
  final void Function(double seconds) _onPosition;
  final void Function(double seconds) _onPendingSeekFlushed;
  final void Function(double seconds) _seekTo;

  double? _targetSeconds;
  bool _landed = false;
  int _retryCount = 0;
  bool _retriesExhausted = false;
  Timer? _retryTimer;
  bool _userManuallySought = false;

  /// Last position reported by the kernel, in seconds.
  double? lastObservedSeconds;

  double? get targetSeconds => _targetSeconds;
  bool get landed => _landed;
  bool get retriesExhausted => _retriesExhausted;
  bool get userManuallySought => _userManuallySought;
  bool get hasPending =>
      _targetSeconds != null && !_landed && !_userManuallySought;
  double? get pendingSeconds => hasPending ? _targetSeconds : null;

  void reset() {
    cancelTimer();
    _targetSeconds = null;
    _landed = false;
    _retryCount = 0;
    _retriesExhausted = false;
    lastObservedSeconds = null;
    _userManuallySought = false;
  }

  /// Starts tracking a resume landing toward [targetSeconds].
  void beginTarget(double targetSeconds) {
    _targetSeconds = targetSeconds;
  }

  /// A manual seek supersedes the initial resume target.
  void markManualSeek() {
    _userManuallySought = true;
    cancelTimer();
    _targetSeconds = null;
    _landed = false;
    _retriesExhausted = false;
  }

  void cancelTimer() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  bool _isPositionLanded(double actualSec, double targetSec) {
    if (targetSec >= 5.0) {
      return actualSec >= kDeviatedLowThresholdSeconds &&
          (actualSec - targetSec).abs() <= kLandingToleranceSeconds;
    }
    return (actualSec - targetSec).abs() <=
        kSmallTargetLandingToleranceSeconds;
  }

  void _markLanded(double actualSec, double targetSec) {
    _landed = true;
    _targetSeconds = null;
    cancelTimer();
    _onLanded(targetSec, actualSec, _retryCount);
  }

  void _scheduleExhaustedCheck(int gen) {
    _retryTimer = Timer(retryDelay * 2, () {
      _retryTimer = null;
      if (_isDisposed() || gen != _generation() || !hasPending) return;
      final lastPos = lastObservedSeconds;
      final latestTarget = _clampTarget(_targetSeconds!);
      if (lastPos != null && _isPositionLanded(lastPos, latestTarget)) {
        _markLanded(lastPos, latestTarget);
        _onPosition(lastPos);
        return;
      }
      _retriesExhausted = true;
    });
  }

  /// Evaluates one observed position against the pending resume target,
  /// scheduling a seek retry when the landing has clearly missed.
  void evaluate(double actualSec) {
    final rawTarget = _targetSeconds;
    if (rawTarget == null || _landed || _userManuallySought) return;
    final target = _clampTarget(rawTarget);
    if (_isPositionLanded(actualSec, target)) {
      _markLanded(actualSec, target);
      return;
    }
    if (!_isReady()) return;
    if (_retryTimer != null) return;
    if (_retryCount >= kMaxInitialResumeRetries) {
      if (!_retriesExhausted) {
        _scheduleExhaustedCheck(_generation());
      }
      return;
    }
    final gen = _generation();
    _retryTimer = Timer(retryDelay, () {
      _retryTimer = null;
      if (_isDisposed() || gen != _generation() || !hasPending) return;
      final latestTarget = _clampTarget(_targetSeconds!);
      final lastPos = lastObservedSeconds;
      if (lastPos != null && _isPositionLanded(lastPos, latestTarget)) {
        _markLanded(lastPos, latestTarget);
        _onPosition(lastPos);
        return;
      }
      _retryCount++;
      _onPendingSeekFlushed(latestTarget);
      _onRetry(_retryCount, latestTarget, lastPos ?? actualSec);
      _seekTo(latestTarget);
      if (_retryCount >= kMaxInitialResumeRetries) {
        _scheduleExhaustedCheck(gen);
      }
    });
  }
}
