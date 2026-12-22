import 'dart:async';

import 'package:flutter/foundation.dart' show protected;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'player_gesture_timers.dart';
import 'player_kernel_adapter.dart';
import 'player_session_coordinator.dart';
import 'player_video_surface.dart';

/// Shared playback, gesture, HUD, and timer control base for inline & fullscreen
/// player notifiers without merging divergent handoff or route lifecycles.
mixin PlayerSessionControlMixin<S extends PlayerSessionControlView> on Notifier<S> {
  @protected
  final PlayerSessionTimers sessionTimers = PlayerSessionTimers();
  @protected
  final PlayerGestureMath gestureMath = PlayerGestureMath();
  @protected
  final SeekBounceGuard seekBounceGuard = SeekBounceGuard();

  @protected
  PlayerKernelSessionController? kernelController;
  @protected
  late PlayerSessionCoordinator sessionCoordinator;
  @protected
  late PlatformMediaControlBridge mediaControlBridge;
  @protected
  String? offlineSessionId;
  @protected
  double lastTrackedPositionSeconds = 0.0, lastTrackedTotalSeconds = 0.0;
  @protected
  bool hasUserManuallySought = false;

  bool _hasUserAdjustedBrightness = false, _hasUserAdjustedVolume = false;

  /// Active video surface handle exposed to the player stage.
  PlayerVideoHandle? get videoController => kernelController?.videoController;

  @protected
  bool get canSeekNow => !state.hasKernel || state.isPrepared || state.totalSeconds > 0;

  @protected
  bool get revealOverlayOnPlayPauseToggle => false;

  @protected
  void onPlayPauseInteracted() {}

  @protected
  void onProbedDuration(double totalSeconds);

  @protected
  void recordSessionProgress(
    double seconds, {
    bool isManualSeek = false,
    bool isStartupAutoRecord = false,
  });

  @protected
  void onStartupPlaybackFailure(String reason) {}

  @protected
  void onPlaybackCompleted() {}

  @protected
  void updateControlState({
    bool? isPlaying, bool? isBuffering, bool? isLocked, bool? isOverlayVisible,
    int? aspectIndex, double? speed, bool? isLongPressSpeeding,
    double? brightness, double? volume, bool? softwareBrightnessVeil,
    double? currentSeconds, double? bufferedSeconds, bool? isPrepared,
    PlayerVideoSize? videoSize, double? scrubSeconds, bool clearScrub = false,
    bool? isHorizontalSeeking, PlayerHudState? hud, bool clearHud = false,
    int? bufferingSpeedBytesPerSec, bool clearBufferingSpeed = false,
  });

  @protected
  void initSessionControlBindings() {
    sessionCoordinator = ref.read(playerSessionCoordinatorProvider);
    mediaControlBridge = ref.read(platformMediaControlBridgeProvider);
    offlineSessionId = null;
    hasUserManuallySought = false;
    _hasUserAdjustedBrightness = false;
    _hasUserAdjustedVolume = false;
  }

  @protected
  void syncInitialSessionDeviceMedia() {
    unawaited(syncInitialDeviceMedia(
      bridge: mediaControlBridge, isMounted: () => ref.mounted,
      onApply: (b, v) => updateControlState(
        brightness: (!_hasUserAdjustedBrightness && b != null) ? b : null,
        volume: (!_hasUserAdjustedVolume && v != null) ? v : null,
      ),
    ));
  }

  @protected
  PlayerKernelCallbacks buildSessionKernelCallbacks() => buildPlayerKernelCallbacks(
        isMounted: () => ref.mounted,
        shouldIgnorePosition: () => state.isHorizontalSeeking || state.scrubSeconds != null,
        onPosition: (sec) {
          if (seekBounceGuard.shouldIgnore(sec)) return;
          lastTrackedPositionSeconds = sec;
          updateControlState(currentSeconds: sec);
        },
        onDuration: onProbedDuration,
        onBuffer: (buf) => updateControlState(bufferedSeconds: buf),
        onPlaying: (playing) => updateControlState(isPlaying: playing),
        onBuffering: (b) => updateControlState(
          isBuffering: b,
          clearBufferingSpeed: !b,
        ),
        onBufferingSpeed: (bps) => updateControlState(
          bufferingSpeedBytesPerSec: bps,
          clearBufferingSpeed: bps == null,
        ),
        onVideoSize: (size) => updateControlState(videoSize: size),
        onPreparedChanged: (prepared) => updateControlState(isPrepared: prepared),
        onPendingSeekFlushed: seekBounceGuard.arm,
        onAudioExcluded: () {
          sessionTimers..cancelPlayback()..cancelOverlayHide();
          if (state.isPlaying) updateControlState(isPlaying: false);
        },
        onCompleted: () {
          sessionTimers.cancelOverlayHide();
          updateControlState(isPlaying: false, isOverlayVisible: true);
          onPlaybackCompleted();
        },
        onStartupPlaybackFailure: onStartupPlaybackFailure,
      );

  @protected
  String registerOfflineAudioSession(String prefix) {
    final id = '${prefix}_${identityHashCode(this)}';
    offlineSessionId = id;
    sessionCoordinator.registerSession(id, onForcePause: () {
      if (!ref.mounted) return;
      sessionTimers..cancelPlayback()..cancelOverlayHide();
      if (state.isPlaying) updateControlState(isPlaying: false);
    });
    return id;
  }

  @protected
  void startOfflinePlaybackTicker() {
    sessionTimers.startPlaybackTicker(() {
      if (!ref.mounted || !state.isPlaying || state.isHorizontalSeeking) return;
      final tick = advanceOfflinePlaybackTick(
        currentSeconds: state.currentSeconds, totalSeconds: state.totalSeconds, speed: state.currentSpeed,
      );
      lastTrackedPositionSeconds = tick.nextSeconds;
      if (tick.completed) sessionTimers..cancelOverlayHide()..cancelPlayback();
      updateControlState(
        currentSeconds: tick.nextSeconds,
        isPlaying: tick.completed ? false : null,
        isOverlayVisible: tick.completed ? true : null,
      );
      if (tick.completed) onPlaybackCompleted();
    });
  }

  @protected
  void showTransientHud(PlayerHudState hud) {
    updateControlState(hud: hud);
    sessionTimers.armHud(() {
      if (ref.mounted && !state.isLongPressSpeeding) updateControlState(clearHud: true);
    });
  }

  /// Arms the auto-hide timer without reading [state] synchronously so it is
  /// safe to invoke inside `Notifier.build()`.
  @protected
  void armSessionOverlayAutoHide() => sessionTimers.armOverlayAutoHide(() {
        if (ref.mounted && state.isPlaying) updateControlState(isOverlayVisible: false);
      });

  @protected
  void scheduleSessionOverlayAutoHide() {
    sessionTimers.cancelOverlayHide();
    if (state.isPlaying) armSessionOverlayAutoHide();
  }

  @protected
  void cancelSessionOverlayAutoHide() => sessionTimers.cancelOverlayHide();

  @protected
  void toggleSessionOverlay() {
    final nextShow = !state.isOverlayVisible;
    updateControlState(isOverlayVisible: nextShow);
    nextShow ? scheduleSessionOverlayAutoHide() : sessionTimers.cancelOverlayHide();
  }

  @protected
  void applySessionSpeed(double speed) {
    gestureMath.preLongPressSpeed = speed;
    updateControlState(speed: speed, isLongPressSpeeding: false);
    kernelController?.setRate(speed);
    scheduleSessionOverlayAutoHide();
  }

  void _commitSeekTarget(double target) {
    hasUserManuallySought = true;
    if (state.isPrepared || !state.hasKernel) seekBounceGuard.arm(target);
    updateControlState(isHorizontalSeeking: false, currentSeconds: target, clearScrub: true);
    kernelController?.seekSeconds(target);
    recordSessionProgress(target, isManualSeek: true);
  }

  void onPointerHover() {
    if (!state.isOverlayVisible) updateControlState(isOverlayVisible: true);
    scheduleSessionOverlayAutoHide();
  }

  void togglePlayPause() {
    onPlayPauseInteracted();
    final nextPlaying = !state.isPlaying;
    var nextCurrent = state.currentSeconds;
    if (nextPlaying && state.totalSeconds > 0 && nextCurrent >= state.totalSeconds) {
      hasUserManuallySought = true;
      nextCurrent = 0.0;
      kernelController?.seekSeconds(0);
    }
    lastTrackedPositionSeconds = nextCurrent;
    updateControlState(
      isPlaying: nextPlaying, currentSeconds: nextCurrent,
      isOverlayVisible: revealOverlayOnPlayPauseToggle ? true : null,
    );
    showTransientHud(gestureMath.playPauseHud(nextPlaying));
    nextPlaying ? scheduleSessionOverlayAutoHide() : sessionTimers.cancelOverlayHide();

    if (state.hasKernel) {
      nextPlaying ? kernelController?.play() : kernelController?.pause();
      if (!nextPlaying) recordSessionProgress(nextCurrent);
    } else if (nextPlaying) {
      if (offlineSessionId != null) sessionCoordinator.claimActivePlayback(offlineSessionId!);
      startOfflinePlaybackTicker();
    } else {
      sessionTimers.cancelPlayback();
      recordSessionProgress(nextCurrent);
    }
  }

  void handleDoubleTap() {
    if (!state.isLocked && ref.read(settingsProvider).doubleTapPause) togglePlayPause();
  }

  void toggleLock() {
    final nextLocked = !state.isLocked;
    updateControlState(isLocked: nextLocked, isOverlayVisible: true);
    showTransientHud(gestureMath.lockHud(nextLocked));
    scheduleSessionOverlayAutoHide();
  }

  String cycleAspectRatio() {
    final nextIndex = (state.aspectIndex + 1) % kPlayerAspectRatioLabels.length;
    updateControlState(aspectIndex: nextIndex);
    scheduleSessionOverlayAutoHide();
    return kPlayerAspectRatioLabels[nextIndex];
  }

  void startLongPressSpeed() {
    if (state.isLocked || state.isLongPressSpeeding) return;
    final boostSpeed = ref.read(settingsProvider).longPressSpeed;
    gestureMath.preLongPressSpeed = state.currentSpeed;
    sessionTimers.cancelHud();
    updateControlState(
      isLongPressSpeeding: true, speed: boostSpeed, hud: gestureMath.speedBoostHud(boostSpeed),
    );
    kernelController?.setRate(boostSpeed);
  }

  void stopLongPressSpeed() {
    if (!ref.mounted || !state.isLongPressSpeeding) return;
    updateControlState(isLongPressSpeeding: false, speed: gestureMath.preLongPressSpeed, clearHud: true);
    kernelController?.setRate(gestureMath.preLongPressSpeed);
  }

  void beginScrub(double seconds) {
    if (!canSeekNow) return;
    sessionTimers.cancelOverlayHide();
    updateControlState(scrubSeconds: clampPlayerSeekSeconds(seconds, state.totalSeconds));
  }

  void commitScrub(double seconds) {
    if (!canSeekNow) return;
    _commitSeekTarget(clampPlayerSeekSeconds(seconds, state.totalSeconds));
    scheduleSessionOverlayAutoHide();
  }

  void beginHorizontalSeek() {
    if (state.isLocked || !canSeekNow) return;
    gestureMath.beginHorizontal(state.currentSeconds);
    updateControlState(isHorizontalSeeking: true, scrubSeconds: state.currentSeconds);
  }

  void updateHorizontalSeek(double deltaPx, double viewportWidth) {
    if (state.isLocked || !state.isHorizontalSeeking || !canSeekNow) return;
    final res = gestureMath.updateHorizontal(deltaPx, viewportWidth, state.totalSeconds);
    updateControlState(scrubSeconds: res.target);
    showTransientHud(res.hud);
  }

  void endHorizontalSeek() {
    if (!state.isHorizontalSeeking) return;
    _commitSeekTarget(state.scrubSeconds ?? state.currentSeconds);
  }

  void seekBySeconds(double deltaSeconds) {
    if (state.isLocked || !canSeekNow) return;
    final anchor = state.currentSeconds;
    final next = clampPlayerSeekSeconds(anchor + deltaSeconds, state.totalSeconds);
    _commitSeekTarget(next);
    showTransientHud(gestureMath.cumulativeSeekHud(anchor, next, state.totalSeconds));
    scheduleSessionOverlayAutoHide();
  }

  void beginVerticalAdjust(bool isLeftSide) {
    if (!state.isLocked && ref.read(settingsProvider).swipeBrightnessVolume) {
      gestureMath.isLeftVerticalDrag = isLeftSide;
    }
  }

  void updateVerticalAdjust(double deltaPx, double viewportHeight) {
    if (state.isLocked || !ref.read(settingsProvider).swipeBrightnessVolume) return;
    final delta = gestureMath.verticalDelta(deltaPx, viewportHeight);
    gestureMath.isLeftVerticalDrag ? stepBrightness(delta) : stepVolume(delta);
  }

  void stepBrightness(double delta) {
    if (state.isLocked) return;
    _hasUserAdjustedBrightness = true;
    applyBrightnessStep(
      bridge: mediaControlBridge, delta: delta, currentBrightness: state.brightness,
      softwareVeil: state.softwareBrightnessVeil, isMounted: () => ref.mounted,
      onUpdate: (brightness, veil) {
        updateControlState(brightness: brightness, softwareBrightnessVeil: veil);
        showTransientHud(gestureMath.brightnessHud(brightness));
      },
    );
  }

  void stepVolume(double delta) {
    if (state.isLocked) return;
    _hasUserAdjustedVolume = true;
    final nextVolume = (state.volume + delta).clamp(0.0, 1.0);
    updateControlState(volume: nextVolume);
    unawaited(mediaControlBridge.setVolume(nextVolume));
    kernelController?.setVolume(nextVolume);
    showTransientHud(gestureMath.volumeHud(nextVolume));
  }
}
