import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/platform/platform_media_control_bridge.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../core/player/player_api.dart';
import '../../../../data/models/library_models.dart';
import '../../../../data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/player_gesture_surface.dart';
import '../../../detail/detail_api.dart'
    show
        applyBrightnessStep,
        clampPlayerSeekSeconds,
        fetchAndCacheRemoteVideoDetail,
        healVideoDurationOnProbe,
        syncInitialDeviceMedia;
import '../presentation/player_viewport.dart' show isVideoVipEarlyAccessLocked;

export '../../../../core/player/player_api.dart'
    show PlayerFullscreenReturnPayload, PlayerHudKind, PlayerHudState,
        PlayerSessionArgs, PlayerSessionState, PlayerVideoSize, kPlayerAspectRatioLabels;

int parsePlayerDurationSeconds(String duration) => parsePlaybackDurationSeconds(duration);
String formatPlayerTimestamp(double totalSeconds) => formatPlaybackTimestamp(totalSeconds);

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

  PlayerKernelCallbacks _buildKernelCallbacks() => PlayerKernelCallbacks(
        onPosition: (sec) {
          if (!ref.mounted || state.isHorizontalSeeking || state.scrubSeconds != null || _seekGuard.shouldIgnore(sec)) return;
          _lastPositionSeconds = sec;
          state = state.copyWith(currentSeconds: sec);
        },
        onDuration: (total) { if (ref.mounted) _applyProbedDuration(total); },
        onBuffer: (buf) { if (ref.mounted) state = state.copyWith(bufferedSeconds: buf); },
        onPlaying: (playing) { if (ref.mounted) state = state.copyWith(isPlaying: playing); },
        onBuffering: (b) { if (ref.mounted) state = state.copyWith(isBuffering: b); },
        onVideoSize: (size) { if (ref.mounted) state = state.copyWith(videoSize: size); },
        onPreparedChanged: (prepared) { if (ref.mounted) state = state.copyWith(isPrepared: prepared); },
        onPendingSeekFlushed: (target) { if (ref.mounted) _seekGuard.arm(target); },
        onAudioExcluded: () {
          if (!ref.mounted) return;
          _timers.cancelPlayback();
          _timers.cancelOverlayHide();
          if (state.isPlaying) state = state.copyWith(isPlaying: false);
        },
        onCompleted: () {
          if (!ref.mounted) return;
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
    final parsed = parsePlayerDurationSeconds(video?.duration ?? '');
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
    final hasStreams = video != null &&
        (video.videoLines.isNotEmpty || video.mp4Lines.isNotEmpty || video.namedLines.isNotEmpty);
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
          Future.microtask(() {
            if (ref.mounted) _coordinator.claimActivePlayback(sessionId);
          });
          _armControlsAutoHide();
        }
        if (!handoff.controller.hasOpened) {
          Future.microtask(() {
            if (!ref.mounted) return;
            if (liveMode && !isLocal && !hasStreams) {
              unawaited(_fetchRemoteDetailAndOpen(resumeSeconds: handoff.currentSeconds));
            } else {
              unawaited(_openResolvedSource(resumeSeconds: handoff.currentSeconds));
            }
          });
        }
        return PlayerSessionState(
          args: args, isPlaying: handoff.isPlaying, isBuffering: handoff.controller.isBuffering,
          aspectIndex: handoff.aspectIndex, playbackSpeed: handoff.speed,
          totalSeconds: handoffTotal, currentSeconds: handoff.currentSeconds,
          bufferedSeconds: handoff.bufferedSeconds, hasKernel: true,
          isPrepared: handoff.controller.isPrepared, videoSize: handoff.videoSize,
          isLocalFileOverride: handoff.isLocalFileOverride,
          selectedCdnNode: handoff.selectedCdnNode,
          activeNodeLabel: handoff.activeNodeLabel ?? initialLines.firstOrNull?.name,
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
      Future.microtask(() {
        if (!ref.mounted) return;
        if (liveMode && !isLocal && !hasStreams) {
          unawaited(_fetchRemoteDetailAndOpen(resumeSeconds: savedSeconds));
        } else {
          unawaited(_openResolvedSource(resumeSeconds: savedSeconds));
        }
      });
    } else {
      _offlineSessionId = 'player_offline_${identityHashCode(this)}';
      _coordinator.registerSession(
        _offlineSessionId!,
        onForcePause: () {
          if (!ref.mounted) return;
          _timers.cancelPlayback();
          _timers.cancelOverlayHide();
          if (state.isPlaying) state = state.copyWith(isPlaying: false);
        },
      );
      final offlineId = _offlineSessionId!;
      Future.microtask(() {
        if (ref.mounted) _coordinator.claimActivePlayback(offlineId);
      });
      _startPlaybackTimer();
    }
    _armControlsAutoHide();

    return PlayerSessionState(
      args: args, totalSeconds: totalSeconds, currentSeconds: currentSeconds,
      hasKernel: hasKernel, activeNodeLabel: initialLines.firstOrNull?.name,
    );
  }

  void _applyProbedDuration(double total) {
    final knownSec = math.max(state.totalSeconds, parsePlayerDurationSeconds(_activeVideo?.duration ?? '').toDouble());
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
    if (_adoptedFromHandoff) {
      final nodeChanged = normalizedNode != null &&
          normalizedNode != (state.selectedCdnNode ?? state.activeNodeLabel);
      if (initialSpeed != null) _gesture.preLongPressSpeed = initialSpeed;
      state = state.copyWith(
        selectedCdnNode: nodeChanged ? normalizedNode : null,
        activeNodeLabel: nodeChanged ? normalizedNode : null,
        playbackSpeed: initialSpeed, aspectIndex: initialAspectIndex,
        isPlaying: initialPlaying,
      );
      if (initialPlaying == false) _timers.cancelOverlayHide();
      if (initialPlaying == true) scheduleControlsAutoHide();
      final ctrl = _kernelController;
      if (ctrl != null && ctrl.hasOpened) {
        if (initialSpeed != null && (initialSpeed - ctrl.playbackRate).abs() > 0.001) {
          ctrl.setRate(initialSpeed);
        }
        if (nodeChanged) {
          ctrl.resetOpenedFlag();
          unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
        } else if (initialPlaying != null && initialPlaying != ctrl.isPlaying) {
          initialPlaying ? ctrl.play() : ctrl.pause();
        }
      }
      return;
    }

    double? clamped;
    if (startSeconds != null) {
      clamped = clampPlayerSeekSeconds(startSeconds, state.totalSeconds);
      _pendingHandoffSeconds = clamped;
      _lastPositionSeconds = clamped;
      _hasSavedPosition = clamped > 0;
    }
    final nodeChanged = normalizedNode != null && normalizedNode != state.selectedCdnNode;
    if (initialSpeed != null) _gesture.preLongPressSpeed = initialSpeed;
    state = state.copyWith(
      currentSeconds: clamped, clearScrub: clamped != null,
      selectedCdnNode: nodeChanged ? normalizedNode : null,
      activeNodeLabel: nodeChanged ? normalizedNode : null,
      playbackSpeed: initialSpeed, aspectIndex: initialAspectIndex, isPlaying: initialPlaying,
    );
    if (initialPlaying == false) _timers.cancelOverlayHide();
    if (initialPlaying == true) scheduleControlsAutoHide();
    final controller = _kernelController;
    if (controller != null && controller.hasOpened) {
      _pendingHandoffSeconds = null;
      if (initialSpeed != null) controller.setRate(initialSpeed);
      if (nodeChanged) {
        controller.resetOpenedFlag();
        unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
      } else {
        if (startSeconds != null) controller.seekSeconds(state.currentSeconds);
        if (initialPlaying != null) initialPlaying ? controller.play() : controller.pause();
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
      _coordinator.stageReturnHandoff(FullscreenSessionHandoff(
        controller: ctrl, fromOwner: this, videoId: args.videoId,
        isPlaying: state.isPlaying, currentSeconds: state.currentSeconds,
        totalSeconds: state.totalSeconds, bufferedSeconds: state.bufferedSeconds,
        speed: state.playbackSpeed, aspectIndex: state.aspectIndex,
        selectedCdnNode: state.selectedCdnNode, activeNodeLabel: state.activeNodeLabel,
        isLocalFileOverride: state.isLocalFileOverride, videoSize: state.videoSize,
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
      state = state.copyWith(
        isBuffering: false,
        isVipLocked: false,
        playbackError: res.errorMessage ?? '当前线路解析失败，请切换节点或重试',
      );
      return;
    }
    _activeVideo = normalized;
    final parsed = parsePlayerDurationSeconds(normalized.duration);
    final nextTotal = (state.totalSeconds <= 0 && parsed > 0) ? parsed.toDouble() : state.totalSeconds;
    _lastTotalSeconds = nextTotal;
    state = state.copyWith(
      totalSeconds: nextTotal, activeNodeLabel: state.selectedCdnNode == null ? res.preferredNodeName : null,
    );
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
      if (isVideoVipEarlyAccessLocked(_activeVideo)) {
        state = state.copyWith(
          isBuffering: false,
          isPlaying: false,
          isVipLocked: true,
          clearPlaybackError: true,
        );
      } else {
        state = state.copyWith(
          isBuffering: false,
          isVipLocked: false,
          playbackError: '当前线路解析失败，请切换节点或重试',
        );
      }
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
    final v = _activeVideo;
    final hasStreams = v != null && (v.videoLines.isNotEmpty || v.mp4Lines.isNotEmpty || v.namedLines.isNotEmpty);
    if (liveMode && !state.isLocalPlayback && !hasStreams) {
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
    if (_offlineSessionId != null) {
      _coordinator.unregisterSession(_offlineSessionId!);
    }
    if (_activeVideo != null && (_hasSavedPosition || _lastPositionSeconds > 0)) {
      persistWatchHistoryProgress(
        incognitoMode: _incognitoAtSession, video: _activeVideo,
        positionSeconds: _lastPositionSeconds, totalSeconds: _lastTotalSeconds,
        currentEntries: _cachedHistoryEntries, historyRepository: _historyRepo,
      );
    }
    final controller = _kernelController;
    _kernelController = null;
    if (controller != null && !_releasedForReturn) {
      if (_adoptedFromHandoff) {
        _coordinator.releaseAdoptedControllerOnDispose(controller, this);
      } else if (controller.isOwnedBy(this)) {
        unawaited(controller.dispose());
      }
    }
    unawaited(_mediaBridge.resetBrightness());
  }

  void _startPlaybackTimer() {
    _timers.startPlaybackTicker(() {
      if (!ref.mounted || !state.isPlaying || state.isHorizontalSeeking) return;
      final advanced = state.currentSeconds + state.playbackSpeed;
      if (state.totalSeconds > 0 && advanced >= state.totalSeconds) {
        _lastPositionSeconds = state.totalSeconds;
        _timers.cancelOverlayHide();
        state = state.copyWith(currentSeconds: state.totalSeconds, isPlaying: false, showControls: true);
      } else {
        _lastPositionSeconds = advanced;
        state = state.copyWith(currentSeconds: advanced);
      }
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

  void scheduleControlsAutoHide() {
    _timers.cancelOverlayHide();
    if (state.isPlaying) _armControlsAutoHide();
  }

  void cancelControlsAutoHide() => _timers.cancelOverlayHide();
  void onPointerHover() {
    if (!state.showControls) state = state.copyWith(showControls: true);
    scheduleControlsAutoHide();
  }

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

  void beginScrub(double seconds) {
    if (!_canSeekNow) return;
    _timers.cancelOverlayHide();
    state = state.copyWith(scrubSeconds: clampPlayerSeekSeconds(seconds, state.totalSeconds));
  }

  void updateScrub(double seconds) => beginScrub(seconds);

  void commitScrub(double seconds) {
    if (!_canSeekNow) return;
    final committed = clampPlayerSeekSeconds(seconds, state.totalSeconds);
    if (state.isPrepared || !state.hasKernel) _seekGuard.arm(committed);
    state = state.copyWith(currentSeconds: committed, clearScrub: true);
    _kernelController?.seekSeconds(committed);
    _recordCurrentProgress(committed);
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
    final committed = state.scrubSeconds ?? state.currentSeconds;
    if (state.isPrepared || !state.hasKernel) _seekGuard.arm(committed);
    state = state.copyWith(isHorizontalSeeking: false, currentSeconds: committed, clearScrub: true);
    _kernelController?.seekSeconds(committed);
    _recordCurrentProgress(committed);
  }

  void seekBySeconds(double deltaSeconds) {
    if (state.isLocked || !_canSeekNow) return;
    final anchor = state.currentSeconds;
    final next = clampPlayerSeekSeconds(anchor + deltaSeconds, state.totalSeconds);
    if (state.isPrepared || !state.hasKernel) _seekGuard.arm(next);
    state = state.copyWith(currentSeconds: next, clearScrub: true);
    _kernelController?.seekSeconds(next);
    _recordCurrentProgress(next);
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
