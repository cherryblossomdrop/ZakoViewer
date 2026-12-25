part of 'player_session_notifier.dart';

/// Internal playback, gesture, HUD, and overlay-timer controls for [PlayerSessionNotifier].
mixin _PlayerSessionControls on Notifier<PlayerSessionState> {
  final PlayerSessionTimers _timers = PlayerSessionTimers();
  final PlayerGestureMath _gestureMath = PlayerGestureMath();
  final SeekBounceGuard _seekBounceGuard = SeekBounceGuard();

  late PlayerSessionCoordinator _coordinator;
  late PlatformMediaControlBridge _mediaControlBridge;
  PlayerKernelSessionController? _kernelController;
  String? _offlineSessionId;
  double _lastTrackedPositionSeconds = 0.0;
  bool _hasUserInteracted = false;
  bool _hasUserManuallySought = false;
  bool _hasUserAdjustedBrightness = false;
  bool _hasUserAdjustedVolume = false;

  bool get _canSeekNow => !state.hasKernel || state.isPrepared || state.totalSeconds > 0;

  void _onPlaybackCompleted();
  void recordSessionProgress(
    double seconds, {
    bool isManualSeek = false,
    bool isStartupAutoRecord = false,
  });

  void _resetControlState() {
    _offlineSessionId = null;
    _hasUserInteracted = false;
    _hasUserManuallySought = false;
    _hasUserAdjustedBrightness = false;
    _hasUserAdjustedVolume = false;
  }

  void _startOfflinePlaybackTicker() {
    _timers.startPlaybackTicker(() {
      if (!ref.mounted || !state.isPlaying || state.isHorizontalSeeking) return;
      final tick = advanceOfflinePlaybackTick(
        currentSeconds: state.currentSeconds,
        totalSeconds: state.totalSeconds,
        speed: state.playbackSpeed,
      );
      _lastTrackedPositionSeconds = tick.nextSeconds;
      if (tick.completed) _timers..cancelOverlayHide()..cancelPlayback();
      state = state.copyWith(
        currentSeconds: tick.nextSeconds,
        isPlaying: tick.completed ? false : null,
        showControls: tick.completed ? true : null,
      );
      if (tick.completed) _onPlaybackCompleted();
    });
  }

  void _showTransientHud(PlayerHudState hud) {
    state = state.copyWith(hud: hud);
    _timers.armHud(() {
      if (ref.mounted && !state.isLongPressSpeeding) state = state.copyWith(clearHud: true);
    });
  }

  void _armOverlayAutoHide() => _timers.armOverlayAutoHide(() {
    if (ref.mounted && state.isPlaying) state = state.copyWith(showControls: false);
  });

  void scheduleControlsAutoHide() {
    _timers.cancelOverlayHide();
    if (state.isPlaying) _armOverlayAutoHide();
  }

  void cancelControlsAutoHide() => _timers.cancelOverlayHide();

  void toggleControls() {
    final nextShow = !state.showControls;
    state = state.copyWith(showControls: nextShow);
    nextShow ? scheduleControlsAutoHide() : _timers.cancelOverlayHide();
  }

  void setPlaybackSpeed(double speed) {
    _gestureMath.preLongPressSpeed = speed;
    state = state.copyWith(playbackSpeed: speed, isLongPressSpeeding: false);
    _kernelController?.setRate(speed);
    scheduleControlsAutoHide();
  }

  void _commitSeekTarget(double target) {
    _hasUserManuallySought = true;
    if (state.isPrepared || !state.hasKernel) _seekBounceGuard.arm(target);
    state = state.copyWith(isHorizontalSeeking: false, currentSeconds: target, clearScrub: true);
    _kernelController?.seekSeconds(target);
    recordSessionProgress(target, isManualSeek: true);
  }

  void onPointerHover() {
    if (!state.showControls) state = state.copyWith(showControls: true);
    scheduleControlsAutoHide();
  }

  void togglePlayPause() {
    _hasUserInteracted = true;
    final nextPlaying = !state.isPlaying;
    var nextCurrent = state.currentSeconds;
    if (nextPlaying && state.totalSeconds > 0 && nextCurrent >= state.totalSeconds) {
      _hasUserManuallySought = true;
      nextCurrent = 0.0;
      _kernelController?.seekSeconds(0);
    }
    _lastTrackedPositionSeconds = nextCurrent;
    state = state.copyWith(
      isPlaying: nextPlaying,
      currentSeconds: nextCurrent,
      showControls: state.activeHost == PlayerViewHost.inline ? true : null,
    );
    _showTransientHud(_gestureMath.playPauseHud(nextPlaying));
    nextPlaying ? scheduleControlsAutoHide() : _timers.cancelOverlayHide();
    if (state.hasKernel) {
      nextPlaying ? _kernelController?.play() : _kernelController?.pause();
      if (!nextPlaying) recordSessionProgress(nextCurrent);
    } else if (nextPlaying) {
      if (_offlineSessionId != null) _coordinator.claimActivePlayback(_offlineSessionId!);
      _startOfflinePlaybackTicker();
    } else {
      _timers.cancelPlayback();
      recordSessionProgress(nextCurrent);
    }
  }

  void handleDoubleTap() {
    if (!state.isLocked && ref.read(settingsProvider).doubleTapPause) togglePlayPause();
  }

  void toggleLock() {
    final nextLocked = !state.isLocked;
    state = state.copyWith(isLocked: nextLocked, showControls: true);
    _showTransientHud(_gestureMath.lockHud(nextLocked));
    scheduleControlsAutoHide();
  }

  String cycleAspectRatio() {
    final nextIndex = (state.aspectIndex + 1) % kPlayerAspectRatioLabels.length;
    state = state.copyWith(aspectIndex: nextIndex);
    scheduleControlsAutoHide();
    return kPlayerAspectRatioLabels[nextIndex];
  }

  void startLongPressSpeed() {
    if (state.isLocked || state.isLongPressSpeeding) return;
    final boostSpeed = ref.read(settingsProvider).longPressSpeed;
    _gestureMath.preLongPressSpeed = state.playbackSpeed;
    _timers.cancelHud();
    state = state.copyWith(
      isLongPressSpeeding: true,
      playbackSpeed: boostSpeed,
      hud: _gestureMath.speedBoostHud(boostSpeed),
    );
    _kernelController?.setRate(boostSpeed);
  }

  void stopLongPressSpeed() {
    if (!ref.mounted || !state.isLongPressSpeeding) return;
    state = state.copyWith(
      isLongPressSpeeding: false,
      playbackSpeed: _gestureMath.preLongPressSpeed,
      clearHud: true,
    );
    _kernelController?.setRate(_gestureMath.preLongPressSpeed);
  }

  void beginScrub(double seconds) {
    if (!_canSeekNow) return;
    _timers.cancelOverlayHide();
    state = state.copyWith(scrubSeconds: clampPlayerSeekSeconds(seconds, state.totalSeconds));
  }

  void commitScrub(double seconds) {
    if (!_canSeekNow) return;
    _commitSeekTarget(clampPlayerSeekSeconds(seconds, state.totalSeconds));
    scheduleControlsAutoHide();
  }

  void beginHorizontalSeek() {
    if (state.isLocked || !_canSeekNow) return;
    _gestureMath.beginHorizontal(state.currentSeconds);
    state = state.copyWith(isHorizontalSeeking: true, scrubSeconds: state.currentSeconds);
  }

  void updateHorizontalSeek(double deltaPx, double viewportWidth) {
    if (state.isLocked || !state.isHorizontalSeeking || !_canSeekNow) return;
    final res = _gestureMath.updateHorizontal(deltaPx, viewportWidth, state.totalSeconds);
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
    _showTransientHud(_gestureMath.cumulativeSeekHud(anchor, next, state.totalSeconds));
    scheduleControlsAutoHide();
  }

  void beginVerticalAdjust(bool isLeftSide) {
    if (!state.isLocked && ref.read(settingsProvider).swipeBrightnessVolume) {
      _gestureMath.isLeftVerticalDrag = isLeftSide;
    }
  }

  void updateVerticalAdjust(double deltaPx, double viewportHeight) {
    if (state.isLocked || !ref.read(settingsProvider).swipeBrightnessVolume) return;
    final delta = _gestureMath.verticalDelta(deltaPx, viewportHeight);
    _gestureMath.isLeftVerticalDrag ? stepBrightness(delta) : stepVolume(delta);
  }

  void stepBrightness(double delta) {
    if (state.isLocked) return;
    _hasUserAdjustedBrightness = true;
    applyBrightnessStep(
      bridge: _mediaControlBridge,
      delta: delta,
      currentBrightness: state.brightness,
      softwareVeil: state.softwareBrightnessVeil,
      isMounted: () => ref.mounted,
      onUpdate: (brightness, veil) {
        state = state.copyWith(brightness: brightness, softwareBrightnessVeil: veil);
        _showTransientHud(_gestureMath.brightnessHud(brightness));
      },
    );
  }

  void stepVolume(double delta) {
    if (state.isLocked) return;
    _hasUserAdjustedVolume = true;
    final nextVolume = (state.volume + delta).clamp(0.0, 1.0);
    state = state.copyWith(volume: nextVolume);
    unawaited(_mediaControlBridge.setVolume(nextVolume));
    _kernelController?.setVolume(nextVolume);
    _showTransientHud(_gestureMath.volumeHud(nextVolume));
  }

  PlayerSessionNotifier get _owner => this as PlayerSessionNotifier;

  Future<void> _fetchRemoteDetailAndOpen({double? resumeSeconds}) async {
    final o = _owner;
    if (o._isDisposed || !ref.mounted) return;
    state = state.copyWith(isBuffering: true, clearAccessLock: true, clearPlaybackError: true);
    final token = RequestCancelToken();
    o._detailCancelToken = token;
    final res = await fetchAndCacheRemoteVideoDetail(
      ref: ref,
      videoId: o.args.videoId,
      hasExistingVideo: o._activeVideo != null,
      cancelToken: token,
    );
    if (o._isDisposed || !ref.mounted || token.isCancelled) return;
    final normalized = res.video;
    if (normalized == null) {
      if (!o.args.forceOnline) {
        final localSource = await ref.read(playbackSourceCoordinatorProvider).resolve(
          videoId: o.args.videoId,
          localPath: o.args.localPath,
          forceOnline: false,
          video: o._activeVideo,
        );
        if (localSource != null && localSource.isLocalFile) {
          await o._openResolvedSource(resumeSeconds: resumeSeconds);
          return;
        }
      }
      state = state.copyWith(
        isBuffering: false,
        clearAccessLock: true,
        playbackError: resolveNoSourcePlaybackError(
          explicitLocalMissing: isExplicitLocalFileMissing(
            localPath: o.args.localPath,
            forceOnline: o.args.forceOnline,
          ),
          hasOnlineLines: hasPlayablePlayerStreams(o._activeVideo),
          fallback: res.errorMessage,
        ),
      );
      return;
    }
    o._activeVideo = normalized;
    o._refreshAliasIds(normalized);
    final parsed = parsePlaybackDurationSeconds(normalized.duration);
    final nextTotal =
        (state.totalSeconds <= 0 && parsed > 0) ? parsed.toDouble() : state.totalSeconds;
    o._lastTrackedTotalSeconds = nextTotal;
    state = state.copyWith(
      totalSeconds: nextTotal,
      activeNodeLabel: state.selectedCdnNode == null ? res.preferredNodeName : null,
    );
    final effectiveResume = resumeSeconds ??
        (o._hasSavedPosition
            ? null
            : resolveSavedPlaybackSeconds(
                videoId: o.args.videoId,
                aliasVideoIds: o._collectAliasIds(normalized),
                storeEntries: ref.read(watchHistoryStoreProvider),
                repoEntries: o._historyRepo.loadEntries(),
                maxSeconds: nextTotal,
              ));
    await o._openResolvedSource(resumeSeconds: effectiveResume);
  }

  void _onProbedDuration(double total) {
    final o = _owner;
    final knownSec = math.max(
      state.totalSeconds,
      parsePlaybackDurationSeconds(o._activeVideo?.duration ?? '').toDouble(),
    );
    if (isSuspiciousDurationCollapse(probedSeconds: total, knownSeconds: knownSec)) return;
    o._lastTrackedTotalSeconds = total;
    state = state.copyWith(totalSeconds: total);
    healVideoDurationOnProbe(
      ref: ref, videoId: o.args.videoId, activeVideo: o._activeVideo,
      totalSeconds: total, onUpdatedVideo: (v) => o._activeVideo = v,
      knownDurationSeconds: knownSec, isLocalFile: state.isLocalPlayback,
    );
  }

  void _onStartupPlaybackFailure(String reason) {
    final o = _owner;
    if (o._isDisposed || !ref.mounted || state.isLocalPlayback) return;
    final failedName = o._activeResolvedSource?.selectedNode?.name ?? state.activeNodeLabel;
    final nextName = o._startupFailover.recordFailureAndPickNext(
      video: o._activeVideo,
      failedName: failedName,
      failedUrl: o._activeResolvedSource?.selectedNode?.url,
    );
    ref.read(cdnSmartRouterProvider).invalidateHostCache();
    final ctrl = _kernelController;
    if (nextName != null && ctrl != null && ctrl.isOwnedBy(o)) {
      o._log(ZakoLogLevel.warn, 'startupFailover: ${formatLogFields({'videoId': o.args.videoId, 'failedLine': failedName ?? '', 'nextLine': nextName, 'reason': reason})}');
      o._activeResolvedSource = null;
      state = state.copyWith(
        selectedCdnNode: nextName, activeNodeLabel: nextName, isBuffering: true,
        clearAccessLock: true, clearPlaybackError: true, clearBufferingSpeed: true,
      );
      ctrl.resetOpenedFlag();
      unawaited(o._openResolvedSource(resumeSeconds: state.currentSeconds));
      return;
    }
    o._log(ZakoLogLevel.error, 'startupExhausted: ${formatLogFields({'videoId': o.args.videoId, 'failedCount': o._startupFailover.failedNames.length, 'reason': reason})}');
    o._startupFailedAtSession = true;
    ctrl?.pause();
    state = state.copyWith(
      isPlaying: false, isBuffering: false, clearBufferingSpeed: true,
      playbackError: StartupFailoverTracker.formatExhaustedError(reason),
    );
  }

  Future<void> retryPlayback() async {
    final o = _owner;
    if (o._isDisposed || !ref.mounted) return;
    o._startupFailover.clear();
    o._startupFailedAtSession = false;
    state = state.copyWith(clearAccessLock: true, clearPlaybackError: true);
    _kernelController?.resetOpenedFlag();
    final liveMode = ref.read(liveNetworkModeProvider);
    if (liveMode && !state.isLocalPlayback && !hasPlayablePlayerStreams(o._activeVideo)) {
      await _fetchRemoteDetailAndOpen(resumeSeconds: state.currentSeconds);
    } else {
      await o._openResolvedSource(resumeSeconds: state.currentSeconds);
    }
  }

  void selectCdnNode(String node) {
    final o = _owner;
    o._startupFailover.clear();
    o._activeResolvedSource = null;
    state = state.copyWith(
      selectedCdnNode: node, activeNodeLabel: node, clearAccessLock: true,
      clearPlaybackError: true, availableQualities: const [],
      clearSelectedQualityId: true, clearBufferingSpeed: true, clearResolvedEstimatedBytes: true,
    );
    final controller = _kernelController;
    if (controller != null) {
      controller.resetOpenedFlag();
      unawaited(o._openResolvedSource(resumeSeconds: state.currentSeconds));
    }
  }

  Future<void> selectQuality(String qualityId) async {
    final o = _owner;
    if (o._isDisposed || !ref.mounted || state.isLocalPlayback) return;
    final target = state.availableQualities.where((q) => q.id == qualityId).firstOrNull;
    if (target == null || target.id == state.selectedQualityId) return;
    final controller = _kernelController;
    final resumeSeconds = state.currentSeconds;
    final wasPlaying = state.isPlaying;
    state = state.copyWith(
      selectedQualityId: target.id, isBuffering: true,
      clearBufferingSpeed: true, clearPlaybackError: true,
      resolvedEstimatedBytes: target.estimatedBytes,
    );
    _showTransientHud(PlayerHudState(kind: PlayerHudKind.quality, label: '已切换至 ${target.label}'));
    if (controller == null) return;
    final currentSource = o._activeResolvedSource ??
        ResolvedPlaybackSource(
          uriOrPath: target.url, isLocalFile: false, selectedNode: null,
          qualities: state.availableQualities, estimatedBytes: target.estimatedBytes,
        );
    final nextSource = await ref.read(playbackSourceCoordinatorProvider).buildQualityOverrideSource(
      videoId: o.args.videoId, currentSource: currentSource, quality: target,
    );
    if (o._isDisposed || !ref.mounted || !identical(_kernelController, controller) || !controller.isOwnedBy(o)) {
      return;
    }
    o._activeResolvedSource = nextSource;
    controller.resetOpenedFlag();
    final sourceId = resolveVideoSourceId(
      o._activeVideo, videoId: o.args.videoId,
      fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
    );
    final opened = await controller.openResolvedSource(
      source: nextSource, hwDecMode: ref.read(settingsProvider).hwDecMode,
      autoPlay: wasPlaying && !o._isDisposed,
      resumeSeconds: resumeSeconds > 0 ? resumeSeconds : null,
      sourceId: sourceId, qualityLabel: target.label,
    );
    if (o._isDisposed || !ref.mounted || !opened) return;
    if (state.playbackSpeed != 1.0) controller.setRate(state.playbackSpeed);
    state = state.copyWith(isBuffering: controller.isBuffering);
  }
}
