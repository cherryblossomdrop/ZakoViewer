import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/player_gesture_surface.dart';
import '../presentation/player_viewport.dart' show isVideoVipEarlyAccessLocked;
import 'player_session_handoff_helper.dart';

/// State machine owning playback kernel, timeline, gestures, HUD, & watch history.
class PlayerSessionNotifier extends Notifier<PlayerSessionState> {
  PlayerSessionNotifier(this.args);

  final PlayerSessionArgs args;
  final PlayerSessionTimers _timers = PlayerSessionTimers();
  final PlayerGestureMath _gesture = PlayerGestureMath();
  final SeekBounceGuard _seekGuard = SeekBounceGuard();
  PlayerKernelSessionController? _kernelController;
  late PlayerSessionCoordinator _coordinator;

  late PlatformMediaControlBridge _mediaBridge;
  late HistoryRepository _historyRepo;
  VideoItem? _activeVideo;
  List<WatchHistoryEntry> _cachedHistoryEntries = const [];
  String? _offlineSessionId;
  bool _incognitoAtSession = false, _hasSavedPosition = false,
      _hasUserAdjustedBrightness = false, _hasUserAdjustedVolume = false,
      _adoptedFromHandoff = false, _releasedForReturn = false;
  double _lastPositionSeconds = 0.0, _lastTotalSeconds = 0.0;
  double? _pendingHandoffSeconds;
  CancelToken? _detailCancelToken;

  VideoController? get videoController => _kernelController?.videoController;
  bool get _canSeekNow => !state.hasKernel || state.isPrepared || state.totalSeconds > 0;

  PlayerKernelCallbacks _buildKernelCallbacks() => buildFullscreenKernelCallbacks(
        isMounted: () => ref.mounted,
        shouldIgnorePosition: () => state.isHorizontalSeeking || state.scrubSeconds != null,
        onPosition: (sec) {
          if (_seekGuard.shouldIgnore(sec)) return;
          _lastPositionSeconds = sec;
          state = state.copyWith(currentSeconds: sec);
        },
        onDuration: _applyProbedDuration,
        onBuffer: (buf) => state = state.copyWith(bufferedSeconds: buf),
        onPlaying: (playing) => state = state.copyWith(isPlaying: playing),
        onBuffering: (b) => state = state.copyWith(isBuffering: b),
        onVideoSize: (size) => state = state.copyWith(videoSize: size),
        onPreparedChanged: (prepared) => state = state.copyWith(isPrepared: prepared),
        onPendingSeekFlushed: _seekGuard.arm,
        onAudioExcluded: () {
          _timers.cancelPlayback();
          _timers.cancelOverlayHide();
          if (state.isPlaying) state = state.copyWith(isPlaying: false);
        },
        onCompleted: () {
          state = state.copyWith(isPlaying: false, showControls: true);
          _timers.cancelOverlayHide();
        },
      );

  @override
  PlayerSessionState build() {
    _coordinator = ref.read(playerSessionCoordinatorProvider);
    _mediaBridge = ref.read(platformMediaControlBridgeProvider);
    _historyRepo = ref.read(historyRepositoryProvider);
    _cachedHistoryEntries = ref.read(watchHistoryStoreProvider);
    _incognitoAtSession = ref.read(settingsProvider).incognitoMode;

    ref.listen<String>(settingsProvider.select((s) => s.hwDecMode), (_, n) => _kernelController?.setHardwareDecoding(n));
    ref.listen<String>(settingsProvider.select((s) => s.defaultEngine), (p, n) {
      if (p != null && p != n && _kernelController != null && _kernelController!.isOwnedBy(this)) {
        _kernelController!.resetOpenedFlag();
        unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
      }
    });
    ref.listen<bool>(settingsProvider.select((s) => s.incognitoMode), (_, n) => _incognitoAtSession = n);
    ref.onDispose(_cleanupSession);

    final liveMode = ref.watch(liveNetworkModeProvider);
    final video = ref.read(videosByIdProvider)[args.videoId] ??
        (liveMode ? null : ref.read(catalogVideosProvider).firstOrNull);
    _activeVideo = video;

    final kernelFactory = ref.read(playerKernelFactoryProvider);
    final hasKernel = kernelFactory != null;
    final parsed = parsePlaybackDurationSeconds(video?.duration ?? '');
    final totalSeconds = parsed > 0 ? parsed.toDouble() : ((!liveMode && !hasKernel) ? 522.0 : 0.0);

    _adoptedFromHandoff = false;
    _releasedForReturn = false;
    _pendingHandoffSeconds = null;
    _hasUserAdjustedBrightness = false;
    _hasUserAdjustedVolume = false;

    if (liveMode) {
      unawaited(syncInitialDeviceMedia(
        bridge: _mediaBridge, isMounted: () => ref.mounted,
        onApply: (b, v) => state = state.copyWith(
          brightness: (!_hasUserAdjustedBrightness && b != null) ? b : null,
          volume: (!_hasUserAdjustedVolume && v != null) ? v : null,
        ),
      ));
    }

    final initialLines = PlaybackSourceCoordinator.collectCandidateLines(video);
    final hasStreams = hasPlayablePlayerStreams(video);
    final isLocal = args.localPath.trim().isNotEmpty && !args.forceOnline;

    if (hasKernel) {
      final handoff = _coordinator.claimFullscreenHandoff(
        videoId: args.videoId, forceOnline: args.forceOnline,
        localPath: args.localPath, newOwner: this,
      );
      if (handoff != null) {
        _adoptedFromHandoff = true;
        _kernelController = handoff.controller..attachCallbacks(this, _buildKernelCallbacks());
        _gesture.preLongPressSpeed = handoff.speed;
        final handoffTotal = handoff.totalSeconds > 0 ? handoff.totalSeconds : totalSeconds;
        _lastPositionSeconds = handoff.currentSeconds;
        _lastTotalSeconds = handoffTotal;
        _hasSavedPosition = handoff.currentSeconds > 0;
        if (handoff.isPlaying) {
          final sessionId = handoff.controller.sessionId;
          Future.microtask(() { if (ref.mounted) _coordinator.claimActivePlayback(sessionId); });
          _armControlsAutoHide();
        }
        if (!handoff.controller.hasOpened) {
          _scheduleInitialOpen(
            fetchRemote: liveMode && !isLocal && !hasStreams,
            resumeSeconds: handoff.currentSeconds,
          );
        }
        return buildPlayerStateFromAdoptedHandoff(
          args: args, handoff: handoff, totalSeconds: handoffTotal,
          fallbackNodeLabel: initialLines.firstOrNull?.name,
        );
      }
    }

    final savedSeconds = resolveSavedPlaybackSeconds(
      videoId: args.videoId, storeEntries: _cachedHistoryEntries,
      repoEntries: _historyRepo.loadEntries(), maxSeconds: totalSeconds,
    );
    _hasSavedPosition = savedSeconds != null && savedSeconds > 0;
    final currentSeconds = savedSeconds ?? 0.0;
    _lastPositionSeconds = currentSeconds;
    _lastTotalSeconds = totalSeconds;

    if (hasKernel) {
      _kernelController = PlayerKernelSessionController(
        kernel: kernelFactory(), streamProxy: ref.read(localStreamProxyProvider),
        videoId: args.videoId, owner: this, coordinator: _coordinator, callbacks: _buildKernelCallbacks(),
      );
      _scheduleInitialOpen(
        fetchRemote: liveMode && !isLocal && !hasStreams,
        resumeSeconds: savedSeconds,
      );
    } else {
      _offlineSessionId = 'player_offline_${identityHashCode(this)}';
      _coordinator.registerSession(_offlineSessionId!, onForcePause: () {
        if (!ref.mounted) return;
        _timers..cancelPlayback()..cancelOverlayHide();
        if (state.isPlaying) state = state.copyWith(isPlaying: false);
      });
      final offlineId = _offlineSessionId!;
      Future.microtask(() { if (ref.mounted) _coordinator.claimActivePlayback(offlineId); });
      _startPlaybackTimer();
    }
    _armControlsAutoHide();

    return PlayerSessionState(
      args: args, totalSeconds: totalSeconds, currentSeconds: currentSeconds,
      hasKernel: hasKernel, activeNodeLabel: initialLines.firstOrNull?.name,
    );
  }

  void _scheduleInitialOpen({required bool fetchRemote, double? resumeSeconds}) {
    Future.microtask(() {
      if (!ref.mounted) return;
      unawaited(fetchRemote
          ? _fetchRemoteDetailAndOpen(resumeSeconds: resumeSeconds)
          : _openResolvedSource(resumeSeconds: resumeSeconds));
    });
  }

  void _applyProbedDuration(double total) {
    final knownSec = math.max(state.totalSeconds, parsePlaybackDurationSeconds(_activeVideo?.duration ?? '').toDouble());
    if (isSuspiciousDurationCollapse(probedSeconds: total, knownSeconds: knownSec)) return;
    _lastTotalSeconds = total;
    state = state.copyWith(totalSeconds: total);
    healVideoDurationOnProbe(
      ref: ref, videoId: args.videoId, activeVideo: _activeVideo,
      totalSeconds: total, onUpdatedVideo: (v) => _activeVideo = v,
      knownDurationSeconds: knownSec, isLocalFile: state.isLocalPlayback,
    );
  }

  void applyInitialHandoff({
    double? startSeconds, String? cdnNode, double? initialSpeed,
    int? initialAspectIndex, bool? initialPlaying,
  }) {
    final normalizedNode = (cdnNode != null && cdnNode.trim().isNotEmpty) ? cdnNode.trim() : null;
    if (initialSpeed != null) _gesture.preLongPressSpeed = initialSpeed;
    if (initialPlaying == false) _timers.cancelOverlayHide();
    if (initialPlaying == true) scheduleControlsAutoHide();

    if (_adoptedFromHandoff) {
      final resolved = resolveAdoptedInitialHandoffUpdate(
        state: state, normalizedNode: normalizedNode, initialSpeed: initialSpeed,
        initialAspectIndex: initialAspectIndex, initialPlaying: initialPlaying,
      );
      state = resolved.nextState;
      final ctrl = _kernelController;
      if (ctrl != null && ctrl.hasOpened && applyOpenedControllerHandoff(
        controller: ctrl, adoptedFromHandoff: true, nodeChanged: resolved.nodeChanged,
        initialSpeed: initialSpeed, hasStartSeconds: false,
        currentSeconds: state.currentSeconds, initialPlaying: initialPlaying,
      )) {
        unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
      }
      return;
    }

    final resolved = resolveColdInitialHandoffUpdate(
      state: state, startSeconds: startSeconds, normalizedNode: normalizedNode,
      initialSpeed: initialSpeed, initialAspectIndex: initialAspectIndex, initialPlaying: initialPlaying,
    );
    if (resolved.clampedStartSeconds != null) {
      _pendingHandoffSeconds = resolved.clampedStartSeconds;
      _lastPositionSeconds = resolved.clampedStartSeconds!;
      _hasSavedPosition = resolved.clampedStartSeconds! > 0;
    }
    state = resolved.nextState;
    final controller = _kernelController;
    if (controller != null && controller.hasOpened) {
      _pendingHandoffSeconds = null;
      if (applyOpenedControllerHandoff(
        controller: controller, adoptedFromHandoff: false, nodeChanged: resolved.nodeChanged,
        initialSpeed: initialSpeed, hasStartSeconds: startSeconds != null,
        currentSeconds: state.currentSeconds, initialPlaying: initialPlaying,
      )) {
        unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
      }
    }
  }

  /// Releases the active kernel seamlessly back to [VideoDetailNotifier]
  /// without pausing or disposing the underlying media stream.
  void releaseForDetailReturn() {
    _releasedForReturn = true;
    _timers.cancelPlayback();
    _timers.cancelOverlayHide();
    final ctrl = _kernelController;
    if (state.hasKernel && ctrl != null && ctrl.isOwnedBy(this)) {
      _coordinator.stageReturnHandoff(buildPlayerReturnHandoff(
        controller: ctrl, fromOwner: this, videoId: args.videoId, state: state,
      ));
      ctrl.detachCallbacks(this);
    }
  }

  Future<void> _fetchRemoteDetailAndOpen({double? resumeSeconds}) async {
    if (!ref.mounted) return;
    state = state.copyWith(isBuffering: true, isVipLocked: false, clearPlaybackError: true);
    final token = CancelToken();
    _detailCancelToken = token;
    final res = await fetchAndCacheRemoteVideoDetail(
      ref: ref, videoId: args.videoId, hasExistingVideo: _activeVideo != null, cancelToken: token,
    );
    if (!ref.mounted || token.isCancelled) return;
    final normalized = res.video;
    if (normalized == null) {
      state = applyMissingRemotePlayerState(state, errorMessage: res.errorMessage);
      return;
    }
    _activeVideo = normalized;
    final loaded = applyLoadedRemotePlayerState(
      state: state, normalized: normalized, preferredNodeName: res.preferredNodeName,
    );
    _lastTotalSeconds = loaded.nextTotal;
    state = loaded.nextState;
    await _openResolvedSource(resumeSeconds: resumeSeconds);
  }

  Future<void> _openResolvedSource({double? resumeSeconds}) async {
    final controller = _kernelController;
    if (!ref.mounted || controller == null) return;
    final effectiveResume = _pendingHandoffSeconds ?? resumeSeconds;
    _pendingHandoffSeconds = null;

    final isLive = ref.read(liveNetworkModeProvider);
    state = state.copyWith(isBuffering: isLive, isVipLocked: false, clearPlaybackError: true);
    final source = await ref.read(playbackSourceCoordinatorProvider).resolve(
      videoId: args.videoId, localPath: args.localPath, forceOnline: args.forceOnline,
      video: _activeVideo, overrideCdnNode: state.selectedCdnNode,
    );
    if (!ref.mounted || !identical(_kernelController, controller)) return;
    if (source == null) {
      state = applyMissingPlayerSourceState(
        state, isVipLocked: isVideoVipEarlyAccessLocked(_activeVideo),
      );
      return;
    }
    final resolvedDur = source.resolvedDurationSeconds;
    if (resolvedDur != null && resolvedDur > 0 && state.totalSeconds <= 0) _applyProbedDuration(resolvedDur);

    final targetSeconds = effectiveResume ?? state.currentSeconds;
    _lastPositionSeconds = targetSeconds;
    _hasSavedPosition = _hasSavedPosition || targetSeconds > 0;
    state = state.copyWith(
      hasKernel: true, isBuffering: false, isVipLocked: false, clearPlaybackError: true,
      currentSeconds: targetSeconds, isLocalFileOverride: source.isLocalFile,
      activeNodeLabel: source.selectedNode?.name, clearActiveNodeLabel: source.selectedNode == null,
    );
    await controller.openResolvedSource(
      source: source, hwDecMode: ref.read(settingsProvider).hwDecMode,
      autoPlay: state.isPlaying, resumeSeconds: targetSeconds > 0 ? targetSeconds : null,
    );
    if (ref.mounted && state.playbackSpeed != 1.0) controller.setRate(state.playbackSpeed);
    if (ref.mounted && (_lastPositionSeconds > 0 || _hasSavedPosition)) _recordCurrentProgress(_lastPositionSeconds);
  }

  Future<void> retryPlayback() async {
    state = state.copyWith(isVipLocked: false, clearPlaybackError: true);
    _kernelController?.resetOpenedFlag();
    final liveMode = ref.read(liveNetworkModeProvider);
    if (liveMode && !state.isLocalPlayback && !hasPlayablePlayerStreams(_activeVideo)) {
      await _fetchRemoteDetailAndOpen(resumeSeconds: state.currentSeconds);
    } else {
      await _openResolvedSource(resumeSeconds: state.currentSeconds);
    }
  }

  void selectCdnNode(String node) {
    state = state.copyWith(selectedCdnNode: node, activeNodeLabel: node, isVipLocked: false, clearPlaybackError: true);
    final controller = _kernelController;
    if (controller != null) {
      controller.resetOpenedFlag();
      unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
    }
  }

  void _cleanupSession() {
    _timers.cancelAll();
    _detailCancelToken?.cancel('PlayerSessionNotifier disposed');
    _detailCancelToken = null;
    if (_offlineSessionId != null) _coordinator.unregisterSession(_offlineSessionId!);
    if (_activeVideo != null && (_hasSavedPosition || _lastPositionSeconds > 0)) {
      persistWatchHistoryProgress(
        incognitoMode: _incognitoAtSession, video: _activeVideo,
        positionSeconds: _lastPositionSeconds, totalSeconds: _lastTotalSeconds,
        currentEntries: _cachedHistoryEntries, historyRepository: _historyRepo,
      );
    }
    final controller = _kernelController;
    _kernelController = null;
    releasePlayerKernelOnDispose(
      controller: controller, coordinator: _coordinator, owner: this,
      releasedForReturn: _releasedForReturn, adoptedFromHandoff: _adoptedFromHandoff,
      trackFuture: unawaited,
    );
    unawaited(_mediaBridge.resetBrightness());
  }

  void _startPlaybackTimer() {
    _timers.startPlaybackTicker(() {
      if (!ref.mounted || !state.isPlaying || state.isHorizontalSeeking) return;
      final tick = advanceOfflinePlaybackTick(
        currentSeconds: state.currentSeconds, totalSeconds: state.totalSeconds, speed: state.playbackSpeed,
      );
      _lastPositionSeconds = tick.nextSeconds;
      if (tick.completed) _timers.cancelOverlayHide();
      state = state.copyWith(
        currentSeconds: tick.nextSeconds,
        isPlaying: tick.completed ? false : null,
        showControls: tick.completed ? true : null,
      );
    });
  }

  void _armControlsAutoHide() => _timers.armOverlayAutoHide(() {
    if (ref.mounted && state.isPlaying) state = state.copyWith(showControls: false);
  });

  void _recordCurrentProgress(double seconds) {
    _lastPositionSeconds = seconds;
    _lastTotalSeconds = state.totalSeconds;
    _hasSavedPosition = true;
    final video = _activeVideo ??
        ref.read(videosByIdProvider)[args.videoId] ??
        (ref.read(liveNetworkModeProvider) ? null : ref.read(catalogVideosProvider).firstOrNull);
    if (video == null) return;
    _activeVideo = video;
    _cachedHistoryEntries = ref.read(watchHistoryStoreProvider);
    persistWatchHistoryProgress(
      incognitoMode: ref.read(settingsProvider).incognitoMode, video: video,
      positionSeconds: seconds, totalSeconds: state.totalSeconds,
      watchHistoryNotifier: ref.read(watchHistoryStoreProvider.notifier),
      currentEntries: _cachedHistoryEntries, historyRepository: _historyRepo,
    );
  }

  void _showTransientHud(PlayerHudState hud) {
    state = state.copyWith(hud: hud);
    _timers.armHud(() { if (ref.mounted && !state.isLongPressSpeeding) state = state.copyWith(clearHud: true); });
  }

  void scheduleControlsAutoHide() { _timers.cancelOverlayHide(); if (state.isPlaying) _armControlsAutoHide(); }
  void cancelControlsAutoHide() => _timers.cancelOverlayHide();
  void onPointerHover() { if (!state.showControls) state = state.copyWith(showControls: true); scheduleControlsAutoHide(); }
  void toggleControls() {
    final nextShow = !state.showControls;
    state = state.copyWith(showControls: nextShow);
    nextShow ? scheduleControlsAutoHide() : _timers.cancelOverlayHide();
  }

  void togglePlayPause() {
    final nextPlaying = !state.isPlaying;
    var nextCurrent = state.currentSeconds;
    if (nextPlaying && state.totalSeconds > 0 && nextCurrent >= state.totalSeconds) {
      nextCurrent = 0.0;
      _kernelController?.seekSeconds(0);
    }
    _lastPositionSeconds = nextCurrent;
    state = state.copyWith(isPlaying: nextPlaying, currentSeconds: nextCurrent);
    if (state.hasKernel) {
      nextPlaying ? _kernelController?.play() : _kernelController?.pause();
    } else if (nextPlaying && _offlineSessionId != null) {
      _coordinator.claimActivePlayback(_offlineSessionId!);
    }
    _showTransientHud(_gesture.playPauseHud(nextPlaying));
    if (nextPlaying) {
      scheduleControlsAutoHide();
    } else {
      _timers.cancelOverlayHide();
      _recordCurrentProgress(nextCurrent);
    }
  }

  void handleDoubleTap() { if (!state.isLocked && ref.read(settingsProvider).doubleTapPause) togglePlayPause(); }

  void toggleLock() {
    final nextLocked = !state.isLocked;
    state = state.copyWith(isLocked: nextLocked, showControls: true);
    _showTransientHud(_gesture.lockHud(nextLocked));
    scheduleControlsAutoHide();
  }

  String cycleAspectRatio() {
    final nextIndex = (state.aspectIndex + 1) % kPlayerAspectRatioLabels.length;
    state = state.copyWith(aspectIndex: nextIndex);
    scheduleControlsAutoHide();
    return kPlayerAspectRatioLabels[nextIndex];
  }

  void setPlaybackSpeed(double speed) {
    _gesture.preLongPressSpeed = speed;
    state = state.copyWith(playbackSpeed: speed, isLongPressSpeeding: false);
    _kernelController?.setRate(speed);
    scheduleControlsAutoHide();
  }

  void startLongPressSpeed() {
    if (state.isLocked || state.isLongPressSpeeding) return;
    final boostSpeed = ref.read(settingsProvider).longPressSpeed;
    _gesture.preLongPressSpeed = state.playbackSpeed;
    _timers.cancelHud();
    state = state.copyWith(isLongPressSpeeding: true, playbackSpeed: boostSpeed, hud: _gesture.speedBoostHud(boostSpeed));
    _kernelController?.setRate(boostSpeed);
  }

  void stopLongPressSpeed() {
    if (!ref.mounted || !state.isLongPressSpeeding) return;
    state = state.copyWith(isLongPressSpeeding: false, playbackSpeed: _gesture.preLongPressSpeed, clearHud: true);
    _kernelController?.setRate(_gesture.preLongPressSpeed);
  }

  void _commitSeekTarget(double target) {
    commitPlayerSeekTarget(
      controller: _kernelController, seekGuard: _seekGuard,
      armGuard: state.isPrepared || !state.hasKernel, targetSeconds: target,
    );
    state = state.copyWith(isHorizontalSeeking: false, currentSeconds: target, clearScrub: true);
    _recordCurrentProgress(target);
  }

  void beginScrub(double seconds) {
    if (!_canSeekNow) return;
    _timers.cancelOverlayHide();
    state = state.copyWith(scrubSeconds: clampPlayerSeekSeconds(seconds, state.totalSeconds));
  }

  void updateScrub(double seconds) => beginScrub(seconds);

  void commitScrub(double seconds) {
    if (!_canSeekNow) return;
    _commitSeekTarget(clampPlayerSeekSeconds(seconds, state.totalSeconds));
    scheduleControlsAutoHide();
  }

  void beginHorizontalSeek() {
    if (state.isLocked || !_canSeekNow) return;
    _gesture.beginHorizontal(state.currentSeconds);
    state = state.copyWith(isHorizontalSeeking: true, scrubSeconds: state.currentSeconds);
  }

  void updateHorizontalSeek(double deltaPx, double viewportWidth) {
    if (state.isLocked || !state.isHorizontalSeeking || !_canSeekNow) return;
    final res = _gesture.updateHorizontal(deltaPx, viewportWidth, state.totalSeconds);
    state = state.copyWith(scrubSeconds: res.target);
    _showTransientHud(res.hud);
  }

  void endHorizontalSeek() {
    if (!state.isHorizontalSeeking) return;
    _commitSeekTarget(state.scrubSeconds ?? state.currentSeconds);
  }

  void seekBySeconds(double deltaSeconds) {
    if (state.isLocked || !_canSeekNow) return;
    final anchor = state.currentSeconds;
    final next = clampPlayerSeekSeconds(anchor + deltaSeconds, state.totalSeconds);
    _commitSeekTarget(next);
    _showTransientHud(_gesture.cumulativeSeekHud(anchor, next, state.totalSeconds));
    scheduleControlsAutoHide();
  }

  void beginVerticalAdjust(bool isLeftSide) {
    if (!state.isLocked && ref.read(settingsProvider).swipeBrightnessVolume) {
      _gesture.isLeftVerticalDrag = isLeftSide;
    }
  }

  void updateVerticalAdjust(double deltaPx, double viewportHeight) {
    if (state.isLocked || !ref.read(settingsProvider).swipeBrightnessVolume) return;
    final delta = _gesture.verticalDelta(deltaPx, viewportHeight);
    _gesture.isLeftVerticalDrag ? stepBrightness(delta) : stepVolume(delta);
  }

  void stepBrightness(double delta) {
    if (state.isLocked) return;
    _hasUserAdjustedBrightness = true;
    applyBrightnessStep(
      bridge: _mediaBridge, delta: delta, currentBrightness: state.brightness,
      softwareVeil: state.softwareBrightnessVeil, isMounted: () => ref.mounted,
      onUpdate: (brightness, veil) {
        state = state.copyWith(brightness: brightness, softwareBrightnessVeil: veil);
        _showTransientHud(_gesture.brightnessHud(brightness));
      },
    );
  }

  void stepVolume(double delta) {
    if (state.isLocked) return;
    _hasUserAdjustedVolume = true;
    final nextVolume = (state.volume + delta).clamp(0.0, 1.0);
    state = state.copyWith(volume: nextVolume);
    unawaited(_mediaBridge.setVolume(nextVolume));
    _kernelController?.setVolume(nextVolume);
    _showTransientHud(_gesture.volumeHud(nextVolume));
  }
}

final playerSessionProvider = NotifierProvider.autoDispose
    .family<PlayerSessionNotifier, PlayerSessionState, PlayerSessionArgs>(PlayerSessionNotifier.new);
