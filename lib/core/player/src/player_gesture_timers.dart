import 'dart:async';

import 'player_session_models.dart'
    show PlayerHudKind, PlayerHudState, formatPlaybackTimestamp;

/// Shared timer coordinator for playback ticker, overlay auto-hide, and HUD.
class PlayerSessionTimers {
  Timer? playback;
  Timer? overlayHide;
  Timer? hud;

  void cancelPlayback() {
    playback?.cancel();
    playback = null;
  }

  void cancelOverlayHide() {
    overlayHide?.cancel();
    overlayHide = null;
  }

  void cancelHud() {
    hud?.cancel();
    hud = null;
  }

  void armOverlayAutoHide(void Function() onHide) {
    overlayHide?.cancel();
    overlayHide = Timer(const Duration(seconds: 4), onHide);
  }

  void armHud(void Function() onClear) {
    hud?.cancel();
    hud = Timer(const Duration(milliseconds: 900), onClear);
  }

  void startPlaybackTicker(void Function() onTick) {
    playback?.cancel();
    playback = Timer.periodic(const Duration(seconds: 1), (_) => onTick());
  }

  void cancelAll() {
    cancelPlayback();
    cancelOverlayHide();
    cancelHud();
  }
}

/// Guards against stale pre-seek position ticks bouncing back within 800ms.
class SeekBounceGuard {
  double? _targetSeconds;
  DateTime? _until;

  void arm(double targetSeconds) {
    _targetSeconds = targetSeconds;
    _until = DateTime.now().add(const Duration(milliseconds: 800));
  }

  bool shouldIgnore(double positionSeconds) {
    final until = _until;
    final target = _targetSeconds;
    if (until == null || target == null) return false;
    if (DateTime.now().isAfter(until)) {
      _until = null;
      _targetSeconds = null;
      return false;
    }
    if ((positionSeconds - target).abs() <= 1.5) {
      _until = null;
      _targetSeconds = null;
      return false;
    }
    return true;
  }
}

/// Shared gesture tracking & HUD formatting helper for inline & fullscreen players.
class PlayerGestureMath {
  double dragStartSeconds = 0.0;
  double horizontalDragAccum = 0.0;
  bool isLeftVerticalDrag = true;
  double preLongPressSpeed = 1.0;
  double? _seekStepAnchorSeconds;
  DateTime? _lastSeekStepAt;

  void beginHorizontal(double currentSeconds) {
    dragStartSeconds = currentSeconds;
    horizontalDragAccum = 0.0;
  }

  ({double target, PlayerHudState hud}) updateHorizontal(
    double deltaPx,
    double viewportWidth,
    double totalSeconds,
  ) {
    final effectiveWidth = viewportWidth > 0 ? viewportWidth : 1.0;
    horizontalDragAccum += deltaPx;
    final deltaSec = (horizontalDragAccum / (effectiveWidth * 0.85)) * 120.0;
    final target = (dragStartSeconds + deltaSec).clamp(0.0, totalSeconds);
    return (target: target, hud: seekHud(target, dragStartSeconds, totalSeconds));
  }

  double verticalDelta(double deltaPx, double viewportHeight) {
    final effectiveHeight = viewportHeight > 0 ? viewportHeight : 1.0;
    return -deltaPx / (effectiveHeight * 0.65);
  }

  PlayerHudState cumulativeSeekHud(
    double currentSeconds,
    double nextSeconds,
    double totalSeconds, {
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final withinWindow = _lastSeekStepAt != null &&
        ts.difference(_lastSeekStepAt!) < const Duration(milliseconds: 900);
    if (!withinWindow || _seekStepAnchorSeconds == null) {
      _seekStepAnchorSeconds = currentSeconds;
    }
    _lastSeekStepAt = ts;
    return seekHud(nextSeconds, _seekStepAnchorSeconds!, totalSeconds);
  }

  PlayerHudState seekHud(double target, double anchor, double totalSeconds) {
    final diff = (target - anchor).round();
    final sign = diff >= 0 ? '+' : '';
    final progress = totalSeconds > 0 ? target / totalSeconds : 0.0;
    return PlayerHudState(
      kind: PlayerHudKind.seek,
      label:
          '$sign${diff}s · ${formatPlaybackTimestamp(target)} / ${formatPlaybackTimestamp(totalSeconds)}',
      progress: progress,
    );
  }

  PlayerHudState brightnessHud(double value) => PlayerHudState(
    kind: PlayerHudKind.brightness,
    label: '亮度 ${(value * 100).round()}%',
    progress: value,
  );

  PlayerHudState volumeHud(double value) => PlayerHudState(
    kind: PlayerHudKind.volume,
    label: '音量 ${(value * 100).round()}%',
    progress: value,
  );

  PlayerHudState playPauseHud(bool playing) => PlayerHudState(
    kind: playing ? PlayerHudKind.play : PlayerHudKind.pause,
    label: playing ? '继续播放' : '已暂停',
  );

  PlayerHudState lockHud(bool locked) => PlayerHudState(
    kind: locked ? PlayerHudKind.lock : PlayerHudKind.unlock,
    label: locked ? '屏幕已锁定' : '屏幕已解锁',
  );

  PlayerHudState speedBoostHud(double speed) => PlayerHudState(
    kind: PlayerHudKind.speedBoost,
    label: '${speed}x 倍速播放中',
  );
}
