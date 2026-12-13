import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/platform/platform_media_control_bridge.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../core/player/player_api.dart';
import '../../../../data/models/library_models.dart';
import '../../../../data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/player_gesture_surface.dart';
import '../../../player/player_api.dart' show isVideoVipEarlyAccessLocked;
import 'video_detail_session_state.dart';

export 'video_detail_session_state.dart';

/// State machine owning the inline player kernel/timer and UI session state.
class VideoDetailNotifier extends Notifier<VideoDetailSessionState> {
  VideoDetailNotifier(this.videoId);

  final String videoId;
  final PlayerSessionTimers _timers = PlayerSessionTimers();
  final PlayerGestureMath _gesture = PlayerGestureMath();
  final SeekBounceGuard _seekGuard = SeekBounceGuard();
  CancelToken? _detailCancelToken;
  Future<void>? _inFlightDetail;

  PlayerKernelSessionController? _kernelController;
  late PlayerSessionCoordinator _coordinator;
  late PlatformMediaControlBridge _mediaBridge;
  late HistoryRepository _historyRepo;
  VideoItem? _activeVideo;
  List<WatchHistoryEntry> _cachedHistoryEntries = const [];
  String? _offlineSessionId;
  bool _incognitoAtSession = false, _hasUserInteracted = false, _hasUserAdjustedBrightness = false,
      _hasUserAdjustedVolume = false, _isInFullscreenHandoff = false;
  double _lastPositionSeconds = 0.0, _lastTotalSeconds = 0.0;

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
          _timers.cancelOverlayHide();
          state = state.copyWith(isPlaying: false, showOverlay: true);
        },
      );

  @override
  VideoDetailSessionState build() {
    _coordinator = ref.read(playerSessionCoordinatorProvider);
    _coordinator.registerOwnerAlive(this);
    _mediaBridge = ref.read(platformMediaControlBridgeProvider);
    _historyRepo = ref.read(historyRepositoryProvider);
    _cachedHistoryEntries = ref.read(watchHistoryStoreProvider);
    _incognitoAtSession = ref.read(settingsProvider).incognitoMode;

    ref.listen<String>(settingsProvider.select((s) => s.hwDecMode), (_, n) => _kernelController?.setHardwareDecoding(n));
    ref.listen<String>(settingsProvider.select((s) => s.defaultEngine), (p, n) {
      final ctrl = _kernelController;
      if (p != null && p != n && ctrl != null && ctrl.hasOpened && ctrl.isOwnedBy(this)) {
        ctrl.resetOpenedFlag();
        unawaited(_openResolvedSource());
      }
    });
    ref.listen<bool>(settingsProvider.select((s) => s.incognitoMode), (_, n) => _incognitoAtSession = n);
    ref.onDispose(_cleanup);

    final existing = ref.read(videosByIdProvider)[videoId];
    _activeVideo = existing;
    final liveMode = ref.watch(liveNetworkModeProvider);
    final dataSource = ref.watch(activeDataSourceProvider);
    final kernelFactory = ref.read(playerKernelFactoryProvider);
    final hasKernel = kernelFactory != null;
    final parsed = parseDetailDurationSeconds(existing?.duration ?? '');
    final totalSeconds = parsed > 0 ? parsed.toDouble() : ((!liveMode && !hasKernel) ? 522.0 : 0.0);
    _hasUserInteracted = false;
    _hasUserAdjustedBrightness = false;
    _hasUserAdjustedVolume = false;
    _isInFullscreenHandoff = false;
    _lastPositionSeconds = 0.0;
    _lastTotalSeconds = totalSeconds;

    if (liveMode) {
      unawaited(syncInitialDeviceMedia(
        bridge: _mediaBridge, isMounted: () => ref.mounted,
        onApply: (b, v) => state = state.copyWith(
          brightness: (!_hasUserAdjustedBrightness && b != null) ? b : null,
          volume: (!_hasUserAdjustedVolume && v != null) ? v : null,
        ),
      ));
    }

    final initialLines = PlaybackSourceCoordinator.collectCandidateLines(existing);
    final hasStreams = existing != null &&
        (existing.videoLines.isNotEmpty || existing.mp4Lines.isNotEmpty || existing.namedLines.isNotEmpty);
    final needsRemoteDetail = liveMode && dataSource != null &&
        (existing == null || !hasStreams || existing.comments.isEmpty || existing.relatedVideos.isEmpty);
    if (needsRemoteDetail) {
      Future.microtask(() { if (ref.mounted) unawaited(refreshRemoteDetail()); });
    }

    if (hasKernel) {
      final reclaimed = _coordinator.claimReturnHandoff(videoId: videoId, newOwner: this);
      if (reclaimed != null) {
        _kernelController = reclaimed.controller..attachCallbacks(this, _buildKernelCallbacks());
        _gesture.preLongPressSpeed = reclaimed.speed;
        _lastPositionSeconds = reclaimed.currentSeconds;
        _lastTotalSeconds = reclaimed.totalSeconds > 0 ? reclaimed.totalSeconds : totalSeconds;
        if (reclaimed.isPlaying) {
          _timers.armOverlayAutoHide(() { if (ref.mounted && state.isPlaying) state = state.copyWith(showOverlay: false); });
        }
        return VideoDetailSessionState(
          videoId: videoId, isPlaying: reclaimed.isPlaying, isBuffering: reclaimed.controller.isBuffering,
          aspectIndex: reclaimed.aspectIndex, speed: reclaimed.speed,
          totalSeconds: _lastTotalSeconds, currentSeconds: reclaimed.currentSeconds,
          bufferedSeconds: reclaimed.bufferedSeconds, hasKernel: true,
          isPrepared: reclaimed.controller.isPrepared, videoSize: reclaimed.videoSize,
          isLocalFileOverride: reclaimed.isLocalFileOverride,
          selectedCdnNode: reclaimed.selectedCdnNode,
          activeNodeLabel: reclaimed.activeNodeLabel ?? initialLines.firstOrNull?.name,
          isLoadingDetail: needsRemoteDetail,
        );
      }

      _kernelController = PlayerKernelSessionController(
        kernel: kernelFactory(), streamProxy: ref.read(localStreamProxyProvider),
        videoId: videoId, owner: this, coordinator: _coordinator, callbacks: _buildKernelCallbacks(),
      );
      _timers.armOverlayAutoHide(() { if (ref.mounted && state.isPlaying) state = state.copyWith(showOverlay: false); });
      Future.microtask(() => _openResolvedSource(deferIfEmpty: !hasStreams && needsRemoteDetail));
    } else {
      _offlineSessionId = 'detail_offline_${identityHashCode(this)}';
      _coordinator.registerSession(
        _offlineSessionId!,
        onForcePause: () {
          if (!ref.mounted) return;
          _timers.cancelPlayback();
          _timers.cancelOverlayHide();
          if (state.isPlaying) state = state.copyWith(isPlaying: false);
        },
      );
    }

    return VideoDetailSessionState(
      videoId: videoId, isPlaying: hasKernel, totalSeconds: totalSeconds,
      currentSeconds: 0.0, hasKernel: hasKernel,
      activeNodeLabel: initialLines.firstOrNull?.name, isLoadingDetail: needsRemoteDetail,
    );
  }

  void _applyProbedDuration(double total) {
    final knownSec = math.max(state.totalSeconds, parseDetailDurationSeconds(_activeVideo?.duration ?? '').toDouble());
    if (isSuspiciousDurationCollapse(probedSeconds: total, knownSeconds: knownSec)) return;
    _lastTotalSeconds = total;
    state = state.copyWith(totalSeconds: total);
    healVideoDurationOnProbe(
      ref: ref, videoId: videoId, activeVideo: _activeVideo,
      totalSeconds: total, onUpdatedVideo: (v) => _activeVideo = v,
      knownDurationSeconds: knownSec, isLocalFile: state.isLocalPlayback,
    );
  }

  Future<void> _openResolvedSource({double? resumeSeconds, bool deferIfEmpty = false}) async {
    final controller = _kernelController;
    if (!ref.mounted || controller == null || controller.hasOpened || !controller.isOwnedBy(this)) return;
    final video = _activeVideo ?? ref.read(videosByIdProvider)[videoId];
    _activeVideo = video;
    final isLive = ref.read(liveNetworkModeProvider);
    state = state.copyWith(isBuffering: isLive, isVipLocked: false, clearPlaybackError: true);
    final source = await ref.read(playbackSourceCoordinatorProvider).resolve(
      videoId: videoId, forceOnline: false, video: video, overrideCdnNode: state.selectedCdnNode,
    );
    if (!ref.mounted || !identical(_kernelController, controller)) return;
    if (source == null) {
      if (!deferIfEmpty) {
        if (isVideoVipEarlyAccessLocked(video)) {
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
      } else if (isLive) {
        state = state.copyWith(isBuffering: false);
      }
      return;
    }
    final resolvedDur = source.resolvedDurationSeconds;
    if (resolvedDur != null && resolvedDur > 0 && state.totalSeconds <= 0) _applyProbedDuration(resolvedDur);
    final effectiveResume = resumeSeconds ??
        ((_hasUserInteracted && state.currentSeconds > 0) ? state.currentSeconds : null);
    state = state.copyWith(
      hasKernel: true, isBuffering: false, isVipLocked: false, clearPlaybackError: true,
      isLocalFileOverride: source.isLocalFile,
      activeNodeLabel: source.selectedNode?.name, clearActiveNodeLabel: source.selectedNode == null,
    );
    await controller.openResolvedSource(
      source: source, hwDecMode: ref.read(settingsProvider).hwDecMode,
      autoPlay: state.isPlaying && !_isInFullscreenHandoff, resumeSeconds: effectiveResume,
    );
    if (_isInFullscreenHandoff && ref.mounted) controller.pause();
  }

  Future<void> retryPlayback() async {
    state = state.copyWith(isVipLocked: false, clearPlaybackError: true);
    _kernelController?.resetOpenedFlag();
    final liveMode = ref.read(liveNetworkModeProvider);
    final v = _activeVideo ?? ref.read(videosByIdProvider)[videoId];
    final hasStreams = v != null && (v.videoLines.isNotEmpty || v.mp4Lines.isNotEmpty || v.namedLines.isNotEmpty);
    if (liveMode && !state.isLocalPlayback && !hasStreams && ref.read(activeDataSourceProvider) != null) {
      await refreshRemoteDetail();
    } else {
      await _openResolvedSource();
    }
  }

  void _cleanup() {
    _timers.cancelAll();
    _detailCancelToken?.cancel('VideoDetailNotifier disposed');
    _detailCancelToken = null;
    _coordinator.markOwnerDisposed(this);
    _coordinator.cancelFullscreenHandoffIfUnclaimed(videoId, this);
    if (_offlineSessionId != null) {
      _coordinator.unregisterSession(_offlineSessionId!);
    }
    unawaited(_mediaBridge.resetBrightness());
    if (_activeVideo != null && _hasUserInteracted) {
      persistWatchHistoryProgress(
        incognitoMode: _incognitoAtSession, video: _activeVideo,
        positionSeconds: _lastPositionSeconds, totalSeconds: _lastTotalSeconds,
        currentEntries: _cachedHistoryEntries, historyRepository: _historyRepo,
      );
    }
    final controller = _kernelController;
    _kernelController = null;
    if (controller != null && controller.isOwnedBy(this)) {
      unawaited(controller.dispose());
    }
  }

  Future<void> refreshRemoteDetail() {
    final active = _inFlightDetail;
    if (active != null) return active;
    final future = _performRefreshRemoteDetail();
    _inFlightDetail = future;
    return future.whenComplete(() {
      if (identical(_inFlightDetail, future)) _inFlightDetail = null;
    });
  }

  Future<void> _performRefreshRemoteDetail() async {
    if (!ref.mounted || !ref.read(liveNetworkModeProvider)) return;
    final token = CancelToken();
    _detailCancelToken = token;
    final existing = ref.read(videosByIdProvider)[videoId];
    state = state.copyWith(isLoadingDetail: true, clearDetailError: true);

    final res = await fetchAndCacheRemoteVideoDetail(
      ref: ref, videoId: videoId, hasExistingVideo: existing != null, cancelToken: token,
    );
    if (!ref.mounted || token.isCancelled) return;
    final normalized = res.video;
    if (normalized == null) {
      final hasExistingStreams = existing != null &&
          (existing.videoLines.isNotEmpty || existing.mp4Lines.isNotEmpty || existing.namedLines.isNotEmpty);
      final shouldSurfacePlaybackError =
          !hasExistingStreams && _kernelController != null && !_kernelController!.hasOpened;
      state = state.copyWith(
        isLoadingDetail: false,
        isBuffering: shouldSurfacePlaybackError ? false : null,
        isVipLocked: shouldSurfacePlaybackError ? false : null,
        detailError: res.errorMessage,
        playbackError: shouldSurfacePlaybackError
            ? (res.errorMessage ?? '当前线路解析失败，请切换节点或重试')
            : null,
      );
      return;
    }

    _activeVideo = normalized;
    final applyNode = !(_kernelController?.hasOpened ?? false) &&
        state.selectedCdnNode == null &&
        res.preferredNodeName != null;
    final parsed = parseDetailDurationSeconds(normalized.duration);
    final nextTotal = parsed > 0 ? parsed.toDouble() : state.totalSeconds;
    _lastTotalSeconds = nextTotal;
    state = state.copyWith(
      totalSeconds: nextTotal,
      currentSeconds: nextTotal > 0 ? state.currentSeconds.clamp(0.0, nextTotal) : state.currentSeconds,
      activeNodeLabel: applyNode ? res.preferredNodeName : null,
      isLoadingDetail: false, clearDetailError: true,
    );
    if (_kernelController != null && !_kernelController!.hasOpened) await _openResolvedSource();
  }

  void _recordProgress(double seconds) {
    _lastPositionSeconds = seconds;
    _lastTotalSeconds = state.totalSeconds;
    _hasUserInteracted = true;
    final video = _activeVideo ?? ref.read(videosByIdProvider)[videoId];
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

  void scheduleOverlayAutoHide() {
    _timers.cancelOverlayHide();
    if (!state.isPlaying) return;
    _timers.armOverlayAutoHide(() { if (ref.mounted && state.isPlaying) state = state.copyWith(showOverlay: false); });
  }

  void cancelOverlayAutoHide() => _timers.cancelOverlayHide();
  void onPointerHover() {
    if (!state.showOverlay) state = state.copyWith(showOverlay: true);
    scheduleOverlayAutoHide();
  }

  void toggleOverlay() {
    final nextShow = !state.showOverlay;
    state = state.copyWith(showOverlay: nextShow);
    nextShow ? scheduleOverlayAutoHide() : _timers.cancelOverlayHide();
  }

  void toggleLock() {
    final nextLocked = !state.isLocked;
    state = state.copyWith(isLocked: nextLocked, showOverlay: true);
    _showTransientHud(_gesture.lockHud(nextLocked));
    scheduleOverlayAutoHide();
  }

  void _startOfflineTicker() {
    _timers.startPlaybackTicker(() {
      if (!ref.mounted || !state.isPlaying || state.isHorizontalSeeking) return;
      final advanced = state.currentSeconds + state.speed;
      if (state.totalSeconds > 0 && advanced >= state.totalSeconds) {
        _lastPositionSeconds = state.totalSeconds;
        _timers.cancelOverlayHide();
        _timers.cancelPlayback();
        state = state.copyWith(currentSeconds: state.totalSeconds, isPlaying: false, showOverlay: true);
      } else {
        _lastPositionSeconds = advanced;
        state = state.copyWith(currentSeconds: advanced);
      }
    });
  }

  void togglePlayPause() {
    _hasUserInteracted = true;
    final nextPlaying = !state.isPlaying;
    var nextCurrent = state.currentSeconds;
    if (nextPlaying && state.totalSeconds > 0 && nextCurrent >= state.totalSeconds) {
      nextCurrent = 0.0;
      _kernelController?.seekSeconds(0);
    }
    _lastPositionSeconds = nextCurrent;
    state = state.copyWith(isPlaying: nextPlaying, currentSeconds: nextCurrent, showOverlay: true);
    _showTransientHud(_gesture.playPauseHud(nextPlaying));
    nextPlaying ? scheduleOverlayAutoHide() : _timers.cancelOverlayHide();

    if (state.hasKernel) {
      nextPlaying ? _kernelController?.play() : _kernelController?.pause();
      if (!nextPlaying) _recordProgress(nextCurrent);
    } else if (nextPlaying) {
      if (_offlineSessionId != null) _coordinator.claimActivePlayback(_offlineSessionId!);
      _startOfflineTicker();
    } else {
      _timers.cancelPlayback();
      _recordProgress(nextCurrent);
    }
  }

  void handleDoubleTap() { if (!state.isLocked && ref.read(settingsProvider).doubleTapPause) togglePlayPause(); }

  void startLongPressSpeed() {
    if (state.isLocked || state.isLongPressSpeeding) return;
    final boostSpeed = ref.read(settingsProvider).longPressSpeed;
    _gesture.preLongPressSpeed = state.speed;
    _timers.cancelHud();
    state = state.copyWith(isLongPressSpeeding: true, speed: boostSpeed, hud: _gesture.speedBoostHud(boostSpeed));
    _kernelController?.setRate(boostSpeed);
  }

  void stopLongPressSpeed() {
    if (!ref.mounted || !state.isLongPressSpeeding) return;
    state = state.copyWith(isLongPressSpeeding: false, speed: _gesture.preLongPressSpeed, clearHud: true);
    _kernelController?.setRate(_gesture.preLongPressSpeed);
  }

  String cycleAspectRatio() {
    final nextIndex = (state.aspectIndex + 1) % kPlayerAspectRatioLabels.length;
    state = state.copyWith(aspectIndex: nextIndex);
    scheduleOverlayAutoHide();
    return kPlayerAspectRatioLabels[nextIndex];
  }

  void setSpeed(double speed) {
    _gesture.preLongPressSpeed = speed;
    state = state.copyWith(speed: speed, isLongPressSpeeding: false);
    _kernelController?.setRate(speed);
    scheduleOverlayAutoHide();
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
    _recordProgress(committed);
    scheduleOverlayAutoHide();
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
    _recordProgress(committed);
  }

  void seekBySeconds(double deltaSeconds) {
    if (state.isLocked || !_canSeekNow) return;
    final anchor = state.currentSeconds;
    final next = clampPlayerSeekSeconds(anchor + deltaSeconds, state.totalSeconds);
    if (state.isPrepared || !state.hasKernel) _seekGuard.arm(next);
    state = state.copyWith(currentSeconds: next, clearScrub: true);
    _kernelController?.seekSeconds(next);
    _recordProgress(next);
    _showTransientHud(_gesture.cumulativeSeekHud(anchor, next, state.totalSeconds));
    scheduleOverlayAutoHide();
  }

  void seekByDelta(double deltaSeconds) => seekBySeconds(deltaSeconds);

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

  void selectCdnNode(String node) {
    state = state.copyWith(selectedCdnNode: node, activeNodeLabel: node, isVipLocked: false, clearPlaybackError: true);
    final controller = _kernelController;
    if (controller != null && controller.hasOpened) {
      controller.resetOpenedFlag();
      unawaited(_openResolvedSource());
    }
  }

  void toggleCommentsExpanded() => state = state.copyWith(areCommentsExpanded: !state.areCommentsExpanded);

  /// Stages the active kernel for seamless zero-reload fullscreen takeover.
  void prepareFullscreenHandoff() {
    _isInFullscreenHandoff = true;
    _timers.cancelPlayback();
    _timers.cancelOverlayHide();
    final ctrl = _kernelController;
    if (state.hasKernel && ctrl != null && ctrl.isOwnedBy(this)) {
      _coordinator.stageFullscreenHandoff(FullscreenSessionHandoff(
        controller: ctrl, fromOwner: this, videoId: videoId,
        isPlaying: state.isPlaying, currentSeconds: state.currentSeconds,
        totalSeconds: state.totalSeconds, bufferedSeconds: state.bufferedSeconds,
        speed: state.speed, aspectIndex: state.aspectIndex,
        selectedCdnNode: state.selectedCdnNode, activeNodeLabel: state.activeNodeLabel,
        isLocalFileOverride: state.isLocalFileOverride, videoSize: state.videoSize,
      ));
    } else if (state.isPlaying) {
      state = state.copyWith(isPlaying: false);
    }
    if (_hasUserInteracted) _recordProgress(state.currentSeconds);
  }

  void cancelFullscreenHandoffIfUnclaimed() {
    _isInFullscreenHandoff = false;
    _coordinator.cancelFullscreenHandoffIfUnclaimed(videoId, this);
  }

  /// Pauses inline playback when another PageRoute covers this detail page.
  void pauseForRouteCovered() {
    if (_isInFullscreenHandoff) return;
    _timers.cancelPlayback();
    _timers.cancelOverlayHide();
    Future.microtask(() {
      if (!ref.mounted || _isInFullscreenHandoff) return;
      if (state.hasKernel && _kernelController?.isOwnedBy(this) == true) {
        _kernelController?.pause();
      }
      if (state.isPlaying) state = state.copyWith(isPlaying: false);
      if (_hasUserInteracted) _recordProgress(state.currentSeconds);
    });
  }

  void pauseForFullscreen() {
    _isInFullscreenHandoff = true;
    _timers.cancelPlayback();
    _timers.cancelOverlayHide();
    if (state.hasKernel) _kernelController?.pause();
    if (state.isPlaying) state = state.copyWith(isPlaying: false);
    if (_hasUserInteracted) _recordProgress(state.currentSeconds);
  }

  void syncFromFullscreen(Object? result) {
    _isInFullscreenHandoff = false;
    _coordinator.cancelFullscreenHandoffIfUnclaimed(videoId, this);
    final reclaimed = _coordinator.claimReturnHandoff(videoId: videoId, newOwner: this);
    final payload = parseFullscreenReturnPayload(
      result, currentSpeed: state.speed, currentAspectIndex: state.aspectIndex,
    );

    if (reclaimed != null) {
      _kernelController = reclaimed.controller..attachCallbacks(this, _buildKernelCallbacks());
      final speed = payload?.speed ?? reclaimed.speed;
      final aspectIndex = payload?.aspectIndex ?? reclaimed.aspectIndex;
      final nextSec = clampPlayerSeekSeconds(
        payload?.seconds ?? reclaimed.currentSeconds,
        reclaimed.totalSeconds > 0 ? reclaimed.totalSeconds : state.totalSeconds,
      );
      final nextPlaying = payload?.isPlaying ?? reclaimed.isPlaying;
      final normNode = (payload?.selectedCdnNode ?? reclaimed.selectedCdnNode ?? '').trim();
      final nextTotal = reclaimed.totalSeconds > 0 ? reclaimed.totalSeconds : state.totalSeconds;
      _gesture.preLongPressSpeed = speed;
      _lastPositionSeconds = nextSec;
      _lastTotalSeconds = nextTotal;
      state = state.copyWith(
        currentSeconds: nextSec, totalSeconds: nextTotal, bufferedSeconds: reclaimed.bufferedSeconds,
        clearScrub: true, speed: speed, aspectIndex: aspectIndex,
        selectedCdnNode: normNode.isNotEmpty ? normNode : null,
        activeNodeLabel: reclaimed.activeNodeLabel ?? (normNode.isNotEmpty ? normNode : null),
        isLocalFileOverride: reclaimed.isLocalFileOverride, videoSize: reclaimed.videoSize,
        isPrepared: reclaimed.controller.isPrepared, isPlaying: nextPlaying,
      );
      if (nextPlaying) scheduleOverlayAutoHide();
      _recordProgress(nextSec);
      return;
    }

    if (payload == null) return;
    final clamped = clampPlayerSeekSeconds(payload.seconds, state.totalSeconds);
    _seekGuard.arm(clamped);
    final normNode = (payload.selectedCdnNode ?? '').trim();
    final currentNode = state.selectedCdnNode ?? state.activeNodeLabel;
    final nodeChanged = normNode.isNotEmpty && normNode != currentNode;
    _gesture.preLongPressSpeed = payload.speed;
    _kernelController?.setRate(payload.speed);
    state = state.copyWith(
      currentSeconds: clamped, clearScrub: true, speed: payload.speed, aspectIndex: payload.aspectIndex,
      selectedCdnNode: nodeChanged ? normNode : null, activeNodeLabel: nodeChanged ? normNode : null,
      isPlaying: payload.isPlaying ? true : null,
    );
    if (nodeChanged && _kernelController != null) {
      _kernelController!.resetOpenedFlag();
      unawaited(_openResolvedSource(resumeSeconds: clamped));
    } else {
      _kernelController?.seekSeconds(clamped);
      if (payload.isPlaying) {
        state.hasKernel ? _kernelController?.play() : _startOfflineTicker();
        scheduleOverlayAutoHide();
      }
    }
    _recordProgress(clamped);
  }
}

final videoDetailSessionProvider = NotifierProvider.autoDispose
    .family<VideoDetailNotifier, VideoDetailSessionState, String>(VideoDetailNotifier.new);
