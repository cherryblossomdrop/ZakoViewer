import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart'
    show StreamQualityOption, dataSourceRegistryProvider;
import '../presentation/player_viewport.dart' show isVideoVipEarlyAccessLocked;
import 'player_session_handoff_helper.dart';

/// State machine owning playback kernel, timeline, gestures, HUD, & watch history.
class PlayerSessionNotifier extends Notifier<PlayerSessionState>
    with PlayerSessionControlMixin<PlayerSessionState> {
  PlayerSessionNotifier(this.args);

  static const String _tag = 'PlayerSession';

  final PlayerSessionArgs args;
  late HistoryRepository _historyRepo;
  VideoItem? _activeVideo;
  ResolvedPlaybackSource? _activeResolvedSource;
  List<WatchHistoryEntry> _cachedHistoryEntries = const [];
  Set<String> _cachedAliasIds = const {};
  bool _hasKernelAtSession = false;
  bool _startupFailedAtSession = false;

  ResolvedPlaybackSource? get activeResolvedSource => _activeResolvedSource;
  int _resolveGeneration = 0;
  bool _incognitoAtSession = false,
      _hasSavedPosition = false,
      _hasStartedPlayback = false,
      _adoptedFromHandoff = false,
      _releasedForReturn = false,
      _isDisposed = false;
  double? _pendingHandoffSeconds;
  RequestCancelToken? _detailCancelToken;
  RequestCancelToken? _resolveCancelToken;

  Set<String> _collectAliasIds([VideoItem? video]) => <String>{
    ..._cachedAliasIds,
    if (args.videoId.trim().isNotEmpty) args.videoId.trim(),
    if (video != null && video.id.trim().isNotEmpty) video.id.trim(),
    if (_activeVideo != null && _activeVideo!.id.trim().isNotEmpty)
      _activeVideo!.id.trim(),
  };

  void _refreshAliasIds([VideoItem? video]) {
    if (!ref.mounted) return;
    _cachedAliasIds = ref
        .read(videoIdAliasIndexProvider)
        .expandAll(
          [args.videoId, ?video?.id, ?_activeVideo?.id],
          sourceId: video?.sourceId ?? _activeVideo?.sourceId ?? '',
        );
  }

  void _persistWatch(
    VideoItem video,
    double posSec,
    double totalSec, {
    WatchHistoryStoreNotifier? notifier,
    bool isManualSeek = false,
    bool isStartupAutoRecord = false,
  }) {
    final aliasIds = _collectAliasIds(video);
    final aligned = alignVideoIdForWatchHistory(
      video: video,
      requestedVideoId: args.videoId,
      currentEntries: _cachedHistoryEntries,
    );
    final ctrl = kernelController;
    final hasPendingResume = ctrl?.hasPendingInitialResume ?? false;
    final hasFirstFrame = !_hasKernelAtSession || (ctrl?.hasFirstFrame ?? false);
    final startupFailed = _startupFailedAtSession && !hasFirstFrame;
    final allowZeroOverwrite =
        isManualSeek ||
        hasUserManuallySought ||
        (ctrl?.userManuallySought ?? false);
    persistWatchHistoryProgress(
      incognitoMode: notifier != null
          ? ref.read(settingsProvider).incognitoMode
          : _incognitoAtSession,
      video: aligned,
      positionSeconds: posSec,
      totalSeconds: totalSec,
      watchHistoryNotifier: notifier,
      currentEntries: _cachedHistoryEntries,
      aliasVideoIds: aliasIds,
      historyRepository: _historyRepo,
      onLog: _kernelLogger(),
      allowZeroOverwrite: allowZeroOverwrite,
      hasPendingInitialResume: hasPendingResume,
      isStartupAutoRecord: isStartupAutoRecord,
      hasFirstFrame: hasFirstFrame,
      startupFailed: startupFailed,
    );
  }

  final PlayerStartupFailoverTracker _startupFailover = PlayerStartupFailoverTracker();

  @override
  void onStartupPlaybackFailure(String reason) {
    if (_isDisposed || !ref.mounted || state.isLocalPlayback) return;
    final failedName = _activeResolvedSource?.selectedNode?.name ?? state.activeNodeLabel;
    final nextName = _startupFailover.recordFailureAndPickNext(
      video: _activeVideo, failedName: failedName, failedUrl: _activeResolvedSource?.selectedNode?.url,
    );
    ref.read(cdnSmartRouterProvider).invalidateHostCache();
    final ctrl = kernelController;
    if (nextName != null && ctrl != null && ctrl.isOwnedBy(this)) {
      _log(ZakoLogLevel.warn, 'startupFailover: ${formatLogFields({'videoId': args.videoId, 'failedLine': failedName ?? '', 'nextLine': nextName, 'reason': reason})}');
      _activeResolvedSource = null;
      state = state.copyWith(selectedCdnNode: nextName, activeNodeLabel: nextName, isBuffering: true, isVipLocked: false, clearPlaybackError: true, clearBufferingSpeed: true);
      ctrl.resetOpenedFlag();
      unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
      return;
    }
    _log(ZakoLogLevel.error, 'startupExhausted: ${formatLogFields({'videoId': args.videoId, 'failedCount': _startupFailover.failedNames.length, 'reason': reason})}');
    _startupFailedAtSession = true;
    ctrl?.pause();
    state = state.copyWith(isPlaying: false, isBuffering: false, clearBufferingSpeed: true, playbackError: PlayerStartupFailoverTracker.formatExhaustedError(reason));
  }

  void _log(ZakoLogLevel level, String message) => Future.microtask(() { if (ref.mounted) ref.read(logsProvider.notifier).appendLog(level.label, _tag, message); });
  PlayerDiagnosticLogger _kernelLogger() => (level, tag, message) { if (ref.mounted) ref.read(logsProvider.notifier).appendLog(level.label, tag, message); };

  @override
  void updateControlState({
    bool? isPlaying, bool? isBuffering, bool? isLocked, bool? isOverlayVisible,
    int? aspectIndex, double? speed, bool? isLongPressSpeeding,
    double? brightness, double? volume, bool? softwareBrightnessVeil,
    double? currentSeconds, double? bufferedSeconds, bool? isPrepared,
    PlayerVideoSize? videoSize, double? scrubSeconds, bool clearScrub = false,
    bool? isHorizontalSeeking, PlayerHudState? hud, bool clearHud = false,
    int? bufferingSpeedBytesPerSec, bool clearBufferingSpeed = false,
  }) =>
      state = state.copyWith(
        isPlaying: isPlaying, isBuffering: isBuffering, isLocked: isLocked,
        showControls: isOverlayVisible, aspectIndex: aspectIndex, playbackSpeed: speed,
        isLongPressSpeeding: isLongPressSpeeding, brightness: brightness, volume: volume,
        softwareBrightnessVeil: softwareBrightnessVeil, currentSeconds: currentSeconds,
        bufferedSeconds: bufferedSeconds, isPrepared: isPrepared, videoSize: videoSize,
        scrubSeconds: scrubSeconds, clearScrub: clearScrub,
        isHorizontalSeeking: isHorizontalSeeking, hud: hud, clearHud: clearHud,
        bufferingSpeedBytesPerSec: bufferingSpeedBytesPerSec,
        clearBufferingSpeed: clearBufferingSpeed,
      );

  @override
  PlayerSessionState build() {
    initSessionControlBindings();
    _historyRepo = ref.read(historyRepositoryProvider);
    _cachedHistoryEntries = ref.read(watchHistoryStoreProvider);
    _incognitoAtSession = ref.read(settingsProvider).incognitoMode;

    ref.listen<String>(settingsProvider.select((s) => s.hwDecMode),
        (_, n) => kernelController?.setHardwareDecoding(n));
    ref.listen<String>(settingsProvider.select((s) => s.defaultEngine), (p, n) {
      final ctrl = kernelController;
      if (p != null && p != n && ctrl != null && ctrl.isOwnedBy(this)) {
        final factory = ref.read(playerKernelFactoryProvider);
        if (factory != null) {
          ctrl.replaceKernel(factory());
        } else {
          ctrl.resetOpenedFlag();
        }
        unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
      }
    });
    ref.listen<bool>(settingsProvider.select((s) => s.incognitoMode), (_, n) => _incognitoAtSession = n);
    ref.listen(videoIdAliasIndexProvider, (_, _) => _refreshAliasIds(_activeVideo));
    ref.onDispose(_cleanupSession);

    final liveMode = ref.watch(liveNetworkModeProvider);
    final video = resolveVideoForWatchHistory(
          ref,
          args.videoId,
          localPath: args.localPath,
        ) ??
        (liveMode ? null : ref.read(catalogVideosProvider).firstOrNull);
    _activeVideo = video;
    _refreshAliasIds(video);

    final kernelFactory = ref.read(playerKernelFactoryProvider);
    final hasKernel = kernelFactory != null;
    _hasKernelAtSession = hasKernel;
    _startupFailedAtSession = false;
    final parsed = parsePlaybackDurationSeconds(video?.duration ?? '');
    final totalSeconds = parsed > 0 ? parsed.toDouble() : ((!liveMode && !hasKernel) ? 522.0 : 0.0);

    _adoptedFromHandoff = false;
    _releasedForReturn = false;
    _hasStartedPlayback = false;
    _isDisposed = false;
    _activeResolvedSource = null;
    _resolveGeneration = 0;
    _pendingHandoffSeconds = null;

    if (liveMode) syncInitialSessionDeviceMedia();

    final initialLines = PlaybackSourceCoordinator.collectCandidateLines(video);
    final hasStreams = hasPlayablePlayerStreams(video);
    final isLocal = args.localPath.trim().isNotEmpty && !args.forceOnline;

    if (hasKernel) {
      final handoff = sessionCoordinator.claimFullscreenHandoff(
        videoId: args.videoId, forceOnline: args.forceOnline,
        localPath: args.localPath, newOwner: this,
      );
      if (handoff != null) {
        _adoptedFromHandoff = true;
        _activeResolvedSource = handoff.resolvedSource;
        kernelController = handoff.controller..attachCallbacks(this, buildSessionKernelCallbacks());
        gestureMath.preLongPressSpeed = handoff.speed;
        final handoffTotal = handoff.totalSeconds > 0 ? handoff.totalSeconds : totalSeconds;
        lastTrackedPositionSeconds = handoff.currentSeconds;
        lastTrackedTotalSeconds = handoffTotal;
        _hasSavedPosition = handoff.currentSeconds > 0;
        if (handoff.isPlaying) {
          final sessionId = handoff.controller.sessionId;
          Future.microtask(() { if (!_isDisposed && ref.mounted) sessionCoordinator.claimActivePlayback(sessionId); });
          armSessionOverlayAutoHide();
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
      videoId: args.videoId,
      aliasVideoIds: _collectAliasIds(video),
      storeEntries: _cachedHistoryEntries,
      repoEntries: _historyRepo.loadEntries(),
      maxSeconds: totalSeconds,
    );
    _hasSavedPosition = savedSeconds != null && savedSeconds > 0;
    final currentSeconds = savedSeconds ?? 0.0;
    lastTrackedPositionSeconds = currentSeconds;
    lastTrackedTotalSeconds = totalSeconds;

    if (hasKernel) {
      kernelController = PlayerKernelSessionController(
        kernel: kernelFactory(), streamProxy: ref.read(localStreamProxyProvider),
        videoId: args.videoId, owner: this, coordinator: sessionCoordinator,
        callbacks: buildSessionKernelCallbacks(), onLog: _kernelLogger(),
      );
      _scheduleInitialOpen(
        fetchRemote: liveMode && !isLocal && !hasStreams,
        resumeSeconds: savedSeconds,
      );
    } else {
      final offlineId = registerOfflineAudioSession('player_offline');
      Future.microtask(() { if (!_isDisposed && ref.mounted) sessionCoordinator.claimActivePlayback(offlineId); });
      startOfflinePlaybackTicker();
    }
    armSessionOverlayAutoHide();

    return PlayerSessionState(
      args: args, totalSeconds: totalSeconds, currentSeconds: currentSeconds,
      hasKernel: hasKernel, activeNodeLabel: initialLines.firstOrNull?.name,
    );
  }

  void _scheduleInitialOpen({required bool fetchRemote, double? resumeSeconds}) {
    Future.microtask(() {
      if (_isDisposed || !ref.mounted) return;
      unawaited(fetchRemote
          ? _fetchRemoteDetailAndOpen(resumeSeconds: resumeSeconds)
          : _openResolvedSource(resumeSeconds: resumeSeconds));
    });
  }

  @override
  void onProbedDuration(double total) {
    final knownSec = math.max(state.totalSeconds, parsePlaybackDurationSeconds(_activeVideo?.duration ?? '').toDouble());
    if (isSuspiciousDurationCollapse(probedSeconds: total, knownSeconds: knownSec)) return;
    lastTrackedTotalSeconds = total;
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
    if (initialSpeed != null) gestureMath.preLongPressSpeed = initialSpeed;
    if (initialPlaying == false) sessionTimers.cancelOverlayHide();
    if (initialPlaying == true) scheduleControlsAutoHide();

    if (_adoptedFromHandoff) {
      final resolved = resolveAdoptedInitialHandoffUpdate(
        state: state, normalizedNode: normalizedNode, initialSpeed: initialSpeed,
        initialAspectIndex: initialAspectIndex, initialPlaying: initialPlaying,
      );
      state = resolved.nextState;
      final ctrl = kernelController;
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
      lastTrackedPositionSeconds = resolved.clampedStartSeconds!;
      _hasSavedPosition = resolved.clampedStartSeconds! > 0;
    }
    state = resolved.nextState;
    final controller = kernelController;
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

  /// Pauses playback when another route is pushed on top of [PlayerPage].
  void pauseForRouteCovered() {
    if (_isDisposed) return;
    _log(ZakoLogLevel.info, 'routePause: ${formatLogFields({'videoId': args.videoId})}');
    sessionTimers..cancelPlayback()..cancelOverlayHide();
    if (state.hasKernel && kernelController?.isOwnedBy(this) == true) {
      kernelController?.pause();
    }
    if (state.isPlaying) {
      state = state.copyWith(isPlaying: false);
    }
    if (_hasSavedPosition || _hasStartedPlayback || lastTrackedPositionSeconds > 0) {
      recordSessionProgress(state.currentSeconds);
    }
  }

  /// Releases the active kernel back to [VideoDetailNotifier] when an alive
  /// detail page exists underneath; otherwise stops and disposes immediately
  /// so no orphan background audio can leak.
  void releaseForDetailReturn() {
    sessionTimers.cancelPlayback();
    sessionTimers.cancelOverlayHide();
    final ctrl = kernelController;
    final canHandoffToDetail =
        _adoptedFromHandoff || sessionCoordinator.hasAnyAliveDetailOwner;
    if (canHandoffToDetail && state.hasKernel && ctrl != null && ctrl.isOwnedBy(this)) {
      _releasedForReturn = true;
      sessionCoordinator.stageReturnHandoff(buildPlayerReturnHandoff(
        controller: ctrl, fromOwner: this, videoId: args.videoId, state: state,
        resolvedSource: _activeResolvedSource,
      ));
      ctrl.detachCallbacks(this);
      return;
    }

    _releasedForReturn = false;
    _isDisposed = true;
    _resolveGeneration++;
    _detailCancelToken?.cancel('PlayerPage exited without detail receiver');
    _detailCancelToken = null;
    _resolveCancelToken?.cancel('PlayerPage exited without detail receiver');
    _resolveCancelToken = null;
    if (offlineSessionId != null) {
      sessionCoordinator.unregisterSession(offlineSessionId!);
    }
    if (_activeVideo != null && (_hasSavedPosition || _hasStartedPlayback || lastTrackedPositionSeconds > 0)) {
      _persistWatch(_activeVideo!, lastTrackedPositionSeconds, lastTrackedTotalSeconds);
    }
    kernelController = null;
    if (ctrl != null) {
      releasePlayerKernelOnDispose(
        controller: ctrl, coordinator: sessionCoordinator, owner: this,
        releasedForReturn: false, adoptedFromHandoff: _adoptedFromHandoff,
        trackFuture: unawaited, reason: 'player_exit_no_detail',
      );
    }
  }

  Future<void> _fetchRemoteDetailAndOpen({double? resumeSeconds}) async {
    if (_isDisposed || !ref.mounted) return;
    state = state.copyWith(isBuffering: true, isVipLocked: false, clearPlaybackError: true);
    final token = RequestCancelToken();
    _detailCancelToken = token;
    final res = await fetchAndCacheRemoteVideoDetail(
      ref: ref, videoId: args.videoId, hasExistingVideo: _activeVideo != null, cancelToken: token,
    );
    if (_isDisposed || !ref.mounted || token.isCancelled) return;
    final normalized = res.video;
    if (normalized == null) {
      state = applyMissingRemotePlayerState(state, errorMessage: res.errorMessage);
      return;
    }
    _activeVideo = normalized;
    _refreshAliasIds(normalized);
    final loaded = applyLoadedRemotePlayerState(
      state: state, normalized: normalized, preferredNodeName: res.preferredNodeName,
    );
    lastTrackedTotalSeconds = loaded.nextTotal;
    state = loaded.nextState;
    final effectiveResume = resumeSeconds ??
        (_hasSavedPosition ? null : resolveSavedPlaybackSeconds(
          videoId: args.videoId, aliasVideoIds: _collectAliasIds(normalized),
          storeEntries: ref.read(watchHistoryStoreProvider), repoEntries: _historyRepo.loadEntries(),
          maxSeconds: loaded.nextTotal,
        ));
    await _openResolvedSource(resumeSeconds: effectiveResume);
  }

  Future<void> _openResolvedSource({double? resumeSeconds}) async {
    final controller = kernelController;
    if (_isDisposed || !ref.mounted || controller == null || !controller.isOwnedBy(this)) {
      return;
    }
    _resolveCancelToken?.cancel('superseded_open');
    final resolveToken = RequestCancelToken();
    _resolveCancelToken = resolveToken;
    final gen = ++_resolveGeneration;
    final effectiveResume = _pendingHandoffSeconds ?? resumeSeconds;
    _pendingHandoffSeconds = null;

    try {
      final isLive = ref.read(liveNetworkModeProvider);
      state = state.copyWith(isBuffering: isLive, isVipLocked: false, clearPlaybackError: true);
      final resolvedVideo = resolveVideoForWatchHistory(
        ref, args.videoId, primary: _activeVideo, localPath: args.localPath,
      );
      _activeVideo = resolvedVideo;
      _refreshAliasIds(resolvedVideo);

      final source = await ref.read(playbackSourceCoordinatorProvider).resolve(
        videoId: args.videoId, localPath: args.localPath, forceOnline: args.forceOnline,
        video: resolvedVideo, overrideCdnNode: state.selectedCdnNode,
        excludedLineNames: _startupFailover.failedNames, excludedLineUrls: _startupFailover.failedUrls,
        cancelToken: resolveToken,
      );
      if (_isDisposed || !ref.mounted || gen != _resolveGeneration ||
          !identical(kernelController, controller) || !controller.isOwnedBy(this)) {
        _log(ZakoLogLevel.warn, 'Discarded late player resolve: ${formatLogFields({'videoId': args.videoId, 'disposed': _isDisposed})}');
        if (_isDisposed && controller.isOwnedBy(this)) {
          unawaited(controller.dispose(reason: 'late_player_resolve_after_dispose'));
        }
        return;
      }
      if (source == null) {
        state = applyMissingPlayerSourceState(
          state, isVipLocked: isVideoVipEarlyAccessLocked(_activeVideo),
        );
        return;
      }
      final resolvedDur = source.resolvedDurationSeconds;
      if (resolvedDur != null && resolvedDur > 0 && state.totalSeconds <= 0) onProbedDuration(resolvedDur);

      final targetSeconds = effectiveResume ?? state.currentSeconds;
      lastTrackedPositionSeconds = targetSeconds;
      _hasSavedPosition = _hasSavedPosition || targetSeconds > 0;
      _activeResolvedSource = source;
      final effectiveQualities = source.isLocalFile ? const <StreamQualityOption>[] : source.qualities;
      state = state.copyWith(
        hasKernel: true, isBuffering: false, isVipLocked: false, clearPlaybackError: true,
        clearBufferingSpeed: true,
        currentSeconds: targetSeconds, isLocalFileOverride: source.isLocalFile,
        activeNodeLabel: source.selectedNode?.name, clearActiveNodeLabel: source.selectedNode == null,
        availableQualities: effectiveQualities,
        selectedQualityId: effectiveQualities.firstOrNull?.id,
        clearSelectedQualityId: effectiveQualities.isEmpty,
        resolvedEstimatedBytes: source.estimatedBytes,
        clearResolvedEstimatedBytes: source.estimatedBytes == null,
      );
      final explicitSourceId = _activeVideo?.sourceId.trim() ?? '';
      final sourceId = explicitSourceId.isNotEmpty
          ? explicitSourceId
          : (ref
                    .read(dataSourceRegistryProvider)
                    .resolveSourceForVideoId(args.videoId)
                    ?.id ??
                ref.read(settingsProvider).activeSourceId);
      final opened = await controller.openResolvedSource(
        source: source, hwDecMode: ref.read(settingsProvider).hwDecMode,
        autoPlay: state.isPlaying && !_isDisposed,
        resumeSeconds: targetSeconds > 0 ? targetSeconds : null,
        sourceId: sourceId,
        qualityLabel: effectiveQualities.firstOrNull?.label,
      );
      if (_isDisposed || !ref.mounted || gen != _resolveGeneration ||
          !identical(kernelController, controller) || !controller.isOwnedBy(this)) {
        _log(ZakoLogLevel.warn, 'Disposing orphan player kernel after late open: ${formatLogFields({'videoId': args.videoId})}');
        controller.pause();
        if (_isDisposed && controller.isOwnedBy(this)) {
          unawaited(controller.dispose(reason: 'late_player_open_after_dispose'));
        }
        return;
      }
      if (!opened) return;
      _hasStartedPlayback = true;
      if (state.playbackSpeed != 1.0) controller.setRate(state.playbackSpeed);
      recordSessionProgress(lastTrackedPositionSeconds, isStartupAutoRecord: true);
    } finally {
      if (identical(_resolveCancelToken, resolveToken)) {
        _resolveCancelToken = null;
      }
    }
  }

  Future<void> retryPlayback() async {
    if (_isDisposed || !ref.mounted) return;
    _startupFailover.clear();
    _startupFailedAtSession = false;
    state = state.copyWith(isVipLocked: false, clearPlaybackError: true);
    kernelController?.resetOpenedFlag();
    final liveMode = ref.read(liveNetworkModeProvider);
    if (liveMode && !state.isLocalPlayback && !hasPlayablePlayerStreams(_activeVideo)) {
      await _fetchRemoteDetailAndOpen(resumeSeconds: state.currentSeconds);
    } else {
      await _openResolvedSource(resumeSeconds: state.currentSeconds);
    }
  }

  void selectCdnNode(String node) {
    _startupFailover.clear();
    _activeResolvedSource = null;
    state = state.copyWith(
      selectedCdnNode: node, activeNodeLabel: node, isVipLocked: false,
      clearPlaybackError: true, availableQualities: const [],
      clearSelectedQualityId: true, clearBufferingSpeed: true, clearResolvedEstimatedBytes: true,
    );
    final controller = kernelController;
    if (controller != null) {
      controller.resetOpenedFlag();
      unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
    }
  }

  /// Switches playback quality seamlessly while preserving current position and play state.
  Future<void> selectQuality(String qualityId) async {
    if (_isDisposed || !ref.mounted || state.isLocalPlayback) return;
    final target = state.availableQualities.where((q) => q.id == qualityId).firstOrNull;
    if (target == null || target.id == state.selectedQualityId) return;
    final controller = kernelController;
    final resumeSeconds = state.currentSeconds;
    final wasPlaying = state.isPlaying;
    state = state.copyWith(
      selectedQualityId: target.id, isBuffering: true,
      clearBufferingSpeed: true, clearPlaybackError: true,
      resolvedEstimatedBytes: target.estimatedBytes,
    );
    showTransientHud(PlayerHudState(kind: PlayerHudKind.quality, label: '已切换至 ${target.label}'));
    if (controller == null) return;
    final currentSource = _activeResolvedSource ??
        ResolvedPlaybackSource(
          uriOrPath: target.url, isLocalFile: false, selectedNode: null,
          qualities: state.availableQualities, estimatedBytes: target.estimatedBytes,
        );
    final nextSource = await ref.read(playbackSourceCoordinatorProvider).buildQualityOverrideSource(
      videoId: args.videoId, currentSource: currentSource, quality: target,
    );
    if (_isDisposed || !ref.mounted || !identical(kernelController, controller) || !controller.isOwnedBy(this)) {
      return;
    }
    _activeResolvedSource = nextSource;
    controller.resetOpenedFlag();
    final sourceId = resolveVideoSourceId(
      _activeVideo,
      videoId: args.videoId,
      fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
    );
    final opened = await controller.openResolvedSource(
      source: nextSource, hwDecMode: ref.read(settingsProvider).hwDecMode,
      autoPlay: wasPlaying && !_isDisposed,
      resumeSeconds: resumeSeconds > 0 ? resumeSeconds : null, sourceId: sourceId,
    );
    if (_isDisposed || !ref.mounted || !opened) return;
    if (state.playbackSpeed != 1.0) controller.setRate(state.playbackSpeed);
    state = state.copyWith(isBuffering: controller.isBuffering);
  }

  void _cleanupSession() {
    _isDisposed = true;
    _resolveGeneration++;
    sessionTimers.cancelAll();
    _detailCancelToken?.cancel('PlayerSessionNotifier disposed');
    _detailCancelToken = null;
    _resolveCancelToken?.cancel('PlayerSessionNotifier disposed');
    _resolveCancelToken = null;
    if (offlineSessionId != null) sessionCoordinator.unregisterSession(offlineSessionId!);
    if (_activeVideo != null && (_hasSavedPosition || _hasStartedPlayback || lastTrackedPositionSeconds > 0)) {
      _persistWatch(_activeVideo!, lastTrackedPositionSeconds, lastTrackedTotalSeconds);
    }
    final controller = kernelController;
    kernelController = null;
    releasePlayerKernelOnDispose(
      controller: controller, coordinator: sessionCoordinator, owner: this,
      releasedForReturn: _releasedForReturn, adoptedFromHandoff: _adoptedFromHandoff,
      trackFuture: unawaited, reason: 'player_dispose',
    );
    unawaited(mediaControlBridge.resetBrightness());
  }

  @override
  void recordSessionProgress(
    double seconds, {
    bool isManualSeek = false,
    bool isStartupAutoRecord = false,
  }) {
    if (isManualSeek) hasUserManuallySought = true;
    final ctrl = kernelController;
    final hasPendingResume = ctrl?.hasPendingInitialResume ?? false;
    final hasFirstFrame = !state.hasKernel || (ctrl?.hasFirstFrame ?? false);
    final startupFailed = state.playbackError != null && !hasFirstFrame;
    final allowZeroOverwrite =
        isManualSeek ||
        hasUserManuallySought ||
        (ctrl?.userManuallySought ?? false);
    final protectTracked =
        !allowZeroOverwrite &&
        seconds < 3.0 &&
        lastTrackedPositionSeconds >= 3.0 &&
        (isStartupAutoRecord || hasPendingResume || startupFailed || !hasFirstFrame);
    if (!protectTracked) {
      lastTrackedPositionSeconds = seconds;
    }
    lastTrackedTotalSeconds = state.totalSeconds;
    _hasSavedPosition = true;
    final video = resolveVideoForWatchHistory(
          ref, args.videoId, primary: _activeVideo, localPath: args.localPath,
        ) ??
        (ref.read(liveNetworkModeProvider) ? null : ref.read(catalogVideosProvider).firstOrNull);
    if (video == null) {
      _log(ZakoLogLevel.warn, 'WatchHistory skipped: reason=missing_video, videoId=${args.videoId}');
      return;
    }
    _activeVideo = video;
    _refreshAliasIds(video);
    _cachedHistoryEntries = ref.read(watchHistoryStoreProvider);
    _persistWatch(
      video,
      protectTracked ? lastTrackedPositionSeconds : seconds,
      state.totalSeconds,
      notifier: ref.read(watchHistoryStoreProvider.notifier),
      isManualSeek: isManualSeek,
      isStartupAutoRecord: isStartupAutoRecord,
    );
  }

  void scheduleControlsAutoHide() => scheduleSessionOverlayAutoHide();
  void cancelControlsAutoHide() => cancelSessionOverlayAutoHide();
  void toggleControls() => toggleSessionOverlay();
  void setPlaybackSpeed(double speed) => applySessionSpeed(speed);

  @override
  void onPlaybackCompleted() {
    if (_isDisposed || !ref.mounted) return;
    if (state.playbackError != null || state.isVipLocked) return;
    if (state.hasKernel && !state.isPrepared) return;
    state = state.copyWith(playbackCompletedSeq: state.playbackCompletedSeq + 1);
  }
}

final playerSessionProvider = NotifierProvider.autoDispose
    .family<PlayerSessionNotifier, PlayerSessionState, PlayerSessionArgs>(PlayerSessionNotifier.new);
