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

part 'player_session_controls.dart';

/// Honest error shown when an explicitly requested offline file is gone
/// and no online line can take over.
const String kLocalOfflineFileMissingMessage =
    '本地离线文件不存在或已被移除，请重新下载或在线播放';

/// Whether the caller explicitly asked for a local offline file
/// ([localPath] set, not forced online) that no longer exists on disk.
bool isExplicitLocalFileMissing({
  required String localPath,
  required bool forceOnline,
}) =>
    !forceOnline &&
    localPath.trim().isNotEmpty &&
    !localFileExistsSync(localPath.trim());

/// Picks the playback error when no source could be resolved. A missing
/// explicit offline file with no online lines reports the missing file,
/// never a misleading line-resolution failure.
String resolveNoSourcePlaybackError({
  required bool explicitLocalMissing,
  required bool hasOnlineLines,
  String? fallback,
}) => explicitLocalMissing && !hasOnlineLines
    ? kLocalOfflineFileMissingMessage
    : (fallback ?? '当前线路解析失败，请切换节点或重试');

/// Single source of truth for an active playback session shared by both
/// inline `DetailInlinePlayerSection` and fullscreen `PlayerPage`.
///
/// Uses lightweight [PlayerViewHost] ref-counting (`attachView` / `detachView`)
/// so entering/exiting fullscreen reuses the exact same kernel & surface with
/// zero reload, zero ownership handoff, and zero orphan audio.
class PlayerSessionNotifier extends Notifier<PlayerSessionState>
    with _PlayerSessionControls {
  PlayerSessionNotifier(this.args);

  static const String _tag = 'PlayerSession';

  final PlayerSessionArgs args;
  final StartupFailoverTracker _startupFailover = StartupFailoverTracker();
  final Map<PlayerViewHost, int> _attachedCounts = <PlayerViewHost, int>{};

  bool _hasAttached(PlayerViewHost host) => (_attachedCounts[host] ?? 0) > 0;
  bool get _hasAnyAttached => _attachedCounts.values.any((c) => c > 0);

  late HistoryRepository _historyRepo;
  VideoItem? _activeVideo;
  ResolvedPlaybackSource? _activeResolvedSource;
  List<WatchHistoryEntry> _cachedHistoryEntries = const [];
  Set<String> _cachedAliasIds = const {};
  RequestCancelToken? _detailCancelToken;
  RequestCancelToken? _resolveCancelToken;

  double _lastTrackedTotalSeconds = 0.0;
  double? _pendingInitialSeconds;
  int _resolveGeneration = 0;

  bool _hasKernelAtSession = false;
  bool _startupFailedAtSession = false;
  bool _incognitoAtSession = false;
  bool _hasSavedPosition = false;
  bool _hasStartedPlayback = false;
  bool _isTransitioningToFullscreen = false;
  bool _isOpeningSource = false;
  bool _isDisposed = false;

  PlayerVideoHandle? get videoController => _kernelController?.videoController;
  ResolvedPlaybackSource? get activeResolvedSource => _activeResolvedSource;
  PlayerViewHost? get _effectiveActiveHost =>
      _hasAttached(PlayerViewHost.fullscreen)
          ? PlayerViewHost.fullscreen
          : (_hasAttached(PlayerViewHost.inline)
              ? PlayerViewHost.inline
              : null);

  Set<String> _collectAliasIds([VideoItem? video]) => <String>{
    ..._cachedAliasIds,
    if (args.videoId.trim().isNotEmpty) args.videoId.trim(),
    if (video != null && video.id.trim().isNotEmpty) video.id.trim(),
    if (_activeVideo != null && _activeVideo!.id.trim().isNotEmpty)
      _activeVideo!.id.trim(),
  };

  void _refreshAliasIds([VideoItem? video]) {
    if (!ref.mounted) return;
    _cachedAliasIds = ref.read(videoIdAliasIndexProvider).expandAll(
      [args.videoId, ?video?.id, ?_activeVideo?.id],
      sourceId: video?.sourceId ?? _activeVideo?.sourceId ?? '',
    );
  }

  void _log(ZakoLogLevel level, String message) => Future.microtask(() {
    if (ref.mounted) ref.read(logsProvider.notifier).appendLog(level.label, _tag, message);
  });

  PlayerDiagnosticLogger _kernelLogger() => (level, tag, message) => Future.microtask(() {
    if (ref.mounted) ref.read(logsProvider.notifier).appendLog(level.label, tag, message);
  });

  @override
  PlayerSessionState build() {
    _resetControlState();
    _coordinator = ref.read(playerSessionCoordinatorProvider);
    _mediaControlBridge = ref.read(platformMediaControlBridgeProvider);
    _historyRepo = ref.read(historyRepositoryProvider);
    _cachedHistoryEntries = ref.read(watchHistoryStoreProvider);
    _incognitoAtSession = ref.read(settingsProvider).incognitoMode;
    _attachedCounts.clear();
    _hasStartedPlayback = false;
    _isTransitioningToFullscreen = false;
    _isOpeningSource = false;
    _isDisposed = false;
    _activeResolvedSource = null;
    _resolveGeneration = 0;
    _pendingInitialSeconds = null;

    ref.listen<String>(
      settingsProvider.select((s) => s.hwDecMode),
      (_, n) => _kernelController?.setHardwareDecoding(n),
    );
    ref.listen<String>(settingsProvider.select((s) => s.defaultEngine), (p, n) {
      final ctrl = _kernelController;
      if (p != null && p != n && ctrl != null && ctrl.isOwnedBy(this)) {
        final factory = ref.read(playerKernelFactoryProvider);
        factory != null ? ctrl.replaceKernel(factory()) : ctrl.resetOpenedFlag();
        unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
      }
    });
    ref.listen<bool>(
      settingsProvider.select((s) => s.incognitoMode),
      (_, n) => _incognitoAtSession = n,
    );
    ref.listen<bool>(sfwOnlyEnabledProvider, (_, next) {
      if (next && (_activeVideo?.isNsfw ?? false)) _kernelController?.pause();
    });
    ref.listen(videoIdAliasIndexProvider, (_, _) => _refreshAliasIds(_activeVideo));
    ref.listen<VideoItem?>(
      videosByIdProvider.select((map) => map[args.videoId]),
      (_, next) => _onCatalogVideoUpdated(next),
    );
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
    final totalSeconds =
        parsed > 0 ? parsed.toDouble() : ((!liveMode && !hasKernel) ? 522.0 : 0.0);

    if (liveMode) {
      unawaited(syncInitialDeviceMedia(
        bridge: _mediaControlBridge,
        isMounted: () => ref.mounted,
        onApply: (b, v) => state = state.copyWith(
          brightness: (!_hasUserAdjustedBrightness && b != null) ? b : null,
          volume: (!_hasUserAdjustedVolume && v != null) ? v : null,
        ),
      ));
    }

    final initialLines = PlaybackSourceCoordinator.collectCandidateLines(video);
    final hasStreams = hasPlayablePlayerStreams(video);
    final isLocal = args.localPath.trim().isNotEmpty && !args.forceOnline;
    final savedSeconds = resolveSavedPlaybackSeconds(
      videoId: args.videoId,
      aliasVideoIds: _collectAliasIds(video),
      storeEntries: _cachedHistoryEntries,
      repoEntries: _historyRepo.loadEntries(),
      maxSeconds: totalSeconds,
    );
    _hasSavedPosition = savedSeconds != null && savedSeconds > 0;
    final currentSeconds = savedSeconds ?? 0.0;
    _lastTrackedPositionSeconds = currentSeconds;
    _lastTrackedTotalSeconds = totalSeconds;

    if (hasKernel) {
      _kernelController = PlayerKernelSessionController(
        kernel: kernelFactory(),
        streamProxy: ref.read(localStreamProxyProvider),
        videoId: args.videoId,
        owner: this,
        coordinator: _coordinator,
        callbacks: _buildKernelCallbacks(),
        onLog: _kernelLogger(),
      );
      _scheduleInitialOpen(
        fetchRemote: liveMode && !isLocal && !hasStreams,
        resumeSeconds: savedSeconds,
      );
    } else {
      final id = 'player_offline_${identityHashCode(this)}';
      _offlineSessionId = id;
      _coordinator.registerSession(id, onForcePause: () {
        if (!ref.mounted) return;
        _timers..cancelPlayback()..cancelOverlayHide();
        if (state.isPlaying) state = state.copyWith(isPlaying: false);
      });
      Future.microtask(() {
        if (!_isDisposed && ref.mounted) _coordinator.claimActivePlayback(id);
      });
      _startOfflinePlaybackTicker();
    }
    _armOverlayAutoHide();

    return PlayerSessionState(
      args: args,
      totalSeconds: totalSeconds,
      currentSeconds: currentSeconds,
      hasKernel: hasKernel,
      activeNodeLabel: initialLines.firstOrNull?.name,
    );
  }

  void _onCatalogVideoUpdated(VideoItem? next) {
    if (_isDisposed || !ref.mounted || next == null) return;
    _activeVideo = next;
    _refreshAliasIds(next);
    final parsed = parsePlaybackDurationSeconds(next.duration);
    if (parsed > 0 && state.totalSeconds <= 0) {
      final nextTotal = parsed.toDouble();
      _lastTrackedTotalSeconds = nextTotal;
      state = state.copyWith(totalSeconds: nextTotal);
    }
    final ctrl = _kernelController;
    if (ctrl != null && !ctrl.hasOpened && !_isOpeningSource && hasPlayablePlayerStreams(next)) {
      unawaited(_openResolvedSource(
        resumeSeconds: state.currentSeconds > 0 ? state.currentSeconds : null,
      ));
    }
  }

  /// Registers an active [PlayerViewHost] (`inline` or `fullscreen`) on this session.
  void attachView(PlayerViewHost host) {
    if (_isDisposed || !ref.mounted) return;
    _attachedCounts[host] = (_attachedCounts[host] ?? 0) + 1;
    if (host == PlayerViewHost.fullscreen) _isTransitioningToFullscreen = false;
    final nextHost = _effectiveActiveHost;
    if (state.activeHost != nextHost) {
      state = state.copyWith(activeHost: nextHost, clearActiveHost: nextHost == null);
    }
    if (state.isPlaying) scheduleControlsAutoHide();
  }

  /// Marks an imminent inline -> fullscreen push so `didPushNext` does not pause playback.
  void beginFullscreenTransition() {
    if (_isDisposed || !ref.mounted) return;
    _isTransitioningToFullscreen = true;
    _timers.cancelOverlayHide();
    if (_hasUserInteracted || _hasStartedPlayback) {
      recordSessionProgress(state.currentSeconds);
    }
  }

  void cancelFullscreenTransition() => _isTransitioningToFullscreen = false;

  /// Detaches [host]; keeps kernel alive while another view stays attached,
  /// or immediately stops & disposes when the last view detaches.
  void detachView(
    PlayerViewHost host, {
    bool pauseIfStillAttached = false,
    String? disposeReason,
  }) {
    final prevCount = _attachedCounts[host] ?? 0;
    final removed = prevCount > 0;
    if (prevCount <= 1) {
      _attachedCounts.remove(host);
    } else {
      _attachedCounts[host] = prevCount - 1;
    }
    if (host == PlayerViewHost.fullscreen && !_hasAttached(PlayerViewHost.fullscreen)) {
      _isTransitioningToFullscreen = false;
    }
    if (!removed && _hasAnyAttached) return;

    if (!_hasAnyAttached) {
      _stopAndDisposeNow(
        reason: disposeReason ??
            (host == PlayerViewHost.fullscreen ? 'player_exit_no_detail' : 'inline_detach'),
      );
      return;
    }

    final nextHost = _effectiveActiveHost;
    if (!_isDisposed && ref.mounted) {
      Future.microtask(() {
        if (_isDisposed || !ref.mounted) return;
        if (state.activeHost != nextHost) {
          state = state.copyWith(activeHost: nextHost, clearActiveHost: nextHost == null);
        }
        if (pauseIfStillAttached) {
          _pauseAndRecordPlayback();
        } else if (state.isPlaying) {
          scheduleControlsAutoHide();
          recordSessionProgress(state.currentSeconds);
        } else if (_hasSavedPosition || _hasStartedPlayback || _lastTrackedPositionSeconds > 0) {
          recordSessionProgress(state.currentSeconds);
        }
      });
    }
  }

  /// Applies optional route query parameters for direct fullscreen opens or neighbor switches.
  void applyInitialParams({
    double? startSeconds,
    String? cdnNode,
    double? initialSpeed,
    int? initialAspectIndex,
    bool? initialPlaying,
  }) {
    if (_isDisposed || !ref.mounted) return;
    final normNode = (cdnNode != null && cdnNode.trim().isNotEmpty) ? cdnNode.trim() : null;
    if (initialSpeed != null) _gestureMath.preLongPressSpeed = initialSpeed;
    if (initialPlaying == false) _timers.cancelOverlayHide();
    if (initialPlaying == true) scheduleControlsAutoHide();

    final ctrl = _kernelController;
    final alreadyLive = _hasAttached(PlayerViewHost.inline) && (ctrl?.hasOpened ?? false);
    final clamped = (!alreadyLive && startSeconds != null)
        ? clampPlayerSeekSeconds(startSeconds, state.totalSeconds)
        : null;
    final nodeChanged =
        normNode != null && normNode != (state.selectedCdnNode ?? state.activeNodeLabel);

    if (clamped != null) {
      _pendingInitialSeconds = clamped;
      _lastTrackedPositionSeconds = clamped;
      _hasSavedPosition = clamped > 0;
    }
    state = state.copyWith(
      currentSeconds: clamped,
      clearScrub: clamped != null,
      selectedCdnNode: nodeChanged ? normNode : null,
      activeNodeLabel: nodeChanged ? normNode : null,
      playbackSpeed: initialSpeed,
      aspectIndex: initialAspectIndex,
      isPlaying: initialPlaying,
    );
    if (ctrl != null && ctrl.hasOpened) {
      _pendingInitialSeconds = null;
      if (initialSpeed != null && (initialSpeed - ctrl.playbackRate).abs() > 0.001) {
        ctrl.setRate(initialSpeed);
      }
      if (nodeChanged) {
        ctrl.resetOpenedFlag();
        unawaited(_openResolvedSource(resumeSeconds: state.currentSeconds));
        return;
      }
      if (clamped != null) ctrl.seekSeconds(clamped);
      if (initialPlaying != null && initialPlaying != ctrl.isPlaying) {
        initialPlaying ? ctrl.play() : ctrl.pause();
      }
    }
  }

  /// Surfaces a remote detail error on the player stage when no stream could open.
  void notifyDetailError(String? errorMessage) {
    if (_isDisposed || !ref.mounted || errorMessage == null) return;
    if ((_kernelController?.hasOpened ?? false) || _isOpeningSource) return;
    if (hasPlayablePlayerStreams(_activeVideo)) return;
    state = state.copyWith(
      isBuffering: false,
      clearAccessLock: true,
      playbackError: resolveNoSourcePlaybackError(
        explicitLocalMissing: isExplicitLocalFileMissing(
          localPath: args.localPath,
          forceOnline: args.forceOnline,
        ),
        hasOnlineLines: false,
        fallback: errorMessage,
      ),
    );
  }

  void _pauseAndRecordPlayback() {
    if (state.hasKernel && _kernelController?.isOwnedBy(this) == true) {
      _kernelController?.pause();
    }
    if (state.isPlaying) state = state.copyWith(isPlaying: false);
    if (_hasUserInteracted || _hasSavedPosition || _hasStartedPlayback || _lastTrackedPositionSeconds > 0) {
      recordSessionProgress(state.currentSeconds);
    }
  }

  /// Pauses playback when another PageRoute covers the active player route.
  void pauseForRouteCovered({PlayerViewHost? fromHost}) {
    if (_isDisposed) return;
    if (fromHost == PlayerViewHost.inline &&
        (_isTransitioningToFullscreen || _hasAttached(PlayerViewHost.fullscreen))) {
      return;
    }
    _log(ZakoLogLevel.info, 'routePause: ${formatLogFields({'videoId': args.videoId})}');
    if (_isOpeningSource) {
      _resolveGeneration++;
      _resolveCancelToken?.cancel('route_covered');
      _isOpeningSource = false;
    }
    _timers..cancelPlayback()..cancelOverlayHide();
    Future.microtask(() {
      if (_isDisposed || !ref.mounted) return;
      if (fromHost == PlayerViewHost.inline &&
          (_isTransitioningToFullscreen || _hasAttached(PlayerViewHost.fullscreen))) {
        return;
      }
      _pauseAndRecordPlayback();
    });
  }

  void pauseForExternalLaunch() {
    if (_isDisposed || !ref.mounted) return;
    _timers..cancelPlayback()..cancelOverlayHide();
    _pauseAndRecordPlayback();
  }

  void stopForRoutePop({PlayerViewHost? fromHost}) {
    if (fromHost != null) {
      _attachedCounts.remove(fromHost);
      if (_hasAnyAttached) return;
    }
    _log(ZakoLogLevel.info, 'routePop stop: ${formatLogFields({'videoId': args.videoId})}');
    _stopAndDisposeNow(reason: 'detail_route_pop');
  }

  void _stopAndDisposeNow({required String reason}) {
    if (_isDisposed) return;
    _isDisposed = true;
    _resolveGeneration++;
    _isOpeningSource = false;
    _timers.cancelAll();
    _detailCancelToken?.cancel(reason);
    _detailCancelToken = null;
    _resolveCancelToken?.cancel(reason);
    _resolveCancelToken = null;
    if (_offlineSessionId != null) {
      _coordinator.unregisterSession(_offlineSessionId!);
      _offlineSessionId = null;
    }
    if (_activeVideo != null &&
        (_hasUserInteracted || _hasSavedPosition || _hasStartedPlayback || _lastTrackedPositionSeconds > 0)) {
      _persistWatch(_activeVideo!, _lastTrackedPositionSeconds, _lastTrackedTotalSeconds);
    }
    final ctrl = _kernelController;
    _kernelController = null;
    if (ctrl != null && ctrl.isOwnedBy(this)) {
      unawaited(ctrl.dispose(reason: reason));
    }
  }

  void _cleanupSession() {
    _stopAndDisposeNow(reason: 'player_dispose');
    unawaited(_mediaControlBridge.resetBrightness());
  }

  void _scheduleInitialOpen({required bool fetchRemote, double? resumeSeconds}) {
    Future.microtask(() {
      if (_isDisposed || !ref.mounted) return;
      unawaited(fetchRemote
          ? _fetchRemoteDetailAndOpen(resumeSeconds: resumeSeconds)
          : _openResolvedSource(resumeSeconds: resumeSeconds));
    });
  }

  Future<void> _openResolvedSource({double? resumeSeconds}) async {
    final controller = _kernelController;
    if (_isDisposed || !ref.mounted || controller == null || !controller.isOwnedBy(this)) {
      return;
    }
    _resolveCancelToken?.cancel('superseded_open');
    final resolveToken = RequestCancelToken();
    _resolveCancelToken = resolveToken;
    final gen = ++_resolveGeneration;
    _isOpeningSource = true;
    final effectiveResume = _pendingInitialSeconds ?? resumeSeconds;
    _pendingInitialSeconds = null;

    try {
      final isLive = ref.read(liveNetworkModeProvider);
      state = state.copyWith(isBuffering: isLive, clearAccessLock: true, clearPlaybackError: true);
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
          !identical(_kernelController, controller) || !controller.isOwnedBy(this)) {
        _log(ZakoLogLevel.warn, 'Discarded late resolve: ${formatLogFields({'videoId': args.videoId, 'disposed': _isDisposed})}');
        if (_isDisposed && controller.isOwnedBy(this)) {
          unawaited(controller.dispose(reason: 'late_player_resolve_after_dispose'));
        }
        return;
      }
      if (source == null) {
        final locked = _activeVideo?.isAccessLocked ?? false;
        state = locked
            ? state.copyWith(
                isBuffering: false,
                isPlaying: false,
                accessLock: _activeVideo!.accessLock,
                clearPlaybackError: true,
              )
            : state.copyWith(
                isBuffering: false,
                clearAccessLock: true,
                playbackError: resolveNoSourcePlaybackError(
                  explicitLocalMissing: isExplicitLocalFileMissing(
                    localPath: args.localPath,
                    forceOnline: args.forceOnline,
                  ),
                  hasOnlineLines: hasPlayablePlayerStreams(_activeVideo),
                ),
              );
        return;
      }
      final resolvedDur = source.resolvedDurationSeconds;
      if (resolvedDur != null && resolvedDur > 0 && state.totalSeconds <= 0) {
        _onProbedDuration(resolvedDur);
      }

      final targetSeconds = effectiveResume ?? state.currentSeconds;
      _lastTrackedPositionSeconds = targetSeconds;
      _hasSavedPosition = _hasSavedPosition || targetSeconds > 0;
      _activeResolvedSource = source;
      final effectiveQualities = source.isLocalFile ? const <StreamQualityOption>[] : source.qualities;
      state = state.copyWith(
        hasKernel: true, isBuffering: false, clearAccessLock: true,
        clearPlaybackError: true, clearBufferingSpeed: true,
        currentSeconds: targetSeconds, isLocalFileOverride: source.isLocalFile,
        activeNodeLabel: source.selectedNode?.name, clearActiveNodeLabel: source.selectedNode == null,
        availableQualities: effectiveQualities, selectedQualityId: effectiveQualities.firstOrNull?.id,
        clearSelectedQualityId: effectiveQualities.isEmpty,
        resolvedEstimatedBytes: source.estimatedBytes, clearResolvedEstimatedBytes: source.estimatedBytes == null,
      );
      final explicitSourceId = _activeVideo?.sourceId.trim() ?? '';
      final sourceId = explicitSourceId.isNotEmpty
          ? explicitSourceId
          : (ref.read(dataSourceRegistryProvider).resolveSourceForVideoId(args.videoId)?.id ??
              ref.read(settingsProvider).activeSourceId);
      final opened = await controller.openResolvedSource(
        source: source, hwDecMode: ref.read(settingsProvider).hwDecMode,
        autoPlay: state.isPlaying && !_isDisposed,
        resumeSeconds: targetSeconds > 0 ? targetSeconds : null,
        sourceId: sourceId, qualityLabel: effectiveQualities.firstOrNull?.label,
      );
      if (_isDisposed || !ref.mounted || gen != _resolveGeneration ||
          !identical(_kernelController, controller) || !controller.isOwnedBy(this)) {
        _log(ZakoLogLevel.warn, 'Disposing orphan kernel after late open: ${formatLogFields({'videoId': args.videoId})}');
        controller.pause();
        if (_isDisposed && controller.isOwnedBy(this)) {
          unawaited(controller.dispose(reason: 'late_player_open_after_dispose'));
        }
        return;
      }
      if (!opened) return;
      _hasStartedPlayback = true;
      if (state.playbackSpeed != 1.0) controller.setRate(state.playbackSpeed);
      recordSessionProgress(_lastTrackedPositionSeconds, isStartupAutoRecord: true);
    } finally {
      if (identical(_resolveCancelToken, resolveToken)) _resolveCancelToken = null;
      if (gen == _resolveGeneration) _isOpeningSource = false;
    }
  }

  @override
  void _onPlaybackCompleted() {
    if (_isDisposed || !ref.mounted) return;
    if (state.playbackError != null || state.isAccessLocked) return;
    if (state.hasKernel && !state.isPrepared) return;
    state = state.copyWith(playbackCompletedSeq: state.playbackCompletedSeq + 1);
  }

  PlayerKernelCallbacks _buildKernelCallbacks() => buildPlayerKernelCallbacks(
    isMounted: () => ref.mounted,
    shouldIgnorePosition: () => state.isHorizontalSeeking || state.scrubSeconds != null,
    onPosition: (sec) {
      if (_seekBounceGuard.shouldIgnore(sec)) return;
      _lastTrackedPositionSeconds = sec;
      state = state.copyWith(currentSeconds: sec);
    },
    onDuration: _onProbedDuration,
    onBuffer: (buf) => state = state.copyWith(bufferedSeconds: buf),
    onPlaying: (playing) => state = state.copyWith(isPlaying: playing),
    onBuffering: (b) => state = state.copyWith(isBuffering: b, clearBufferingSpeed: !b),
    onBufferingSpeed: (bps) => state = state.copyWith(
      bufferingSpeedBytesPerSec: bps, clearBufferingSpeed: bps == null,
    ),
    onVideoSize: (size) => state = state.copyWith(videoSize: size),
    onPreparedChanged: (prepared) => state = state.copyWith(isPrepared: prepared),
    onPendingSeekFlushed: _seekBounceGuard.arm,
    onAudioExcluded: () {
      _timers..cancelPlayback()..cancelOverlayHide();
      if (state.isPlaying) state = state.copyWith(isPlaying: false);
    },
    onCompleted: () {
      _timers.cancelOverlayHide();
      state = state.copyWith(isPlaying: false, showControls: true);
      _onPlaybackCompleted();
    },
    onStartupPlaybackFailure: _onStartupPlaybackFailure,
  );

  void _persistWatch(
    VideoItem video,
    double posSec,
    double totalSec, {
    WatchHistoryStoreNotifier? notifier,
    bool isManualSeek = false,
    bool isStartupAutoRecord = false,
  }) {
    final ctrl = _kernelController;
    final hasPendingResume = ctrl?.hasPendingInitialResume ?? false;
    final hasFirstFrame = !_hasKernelAtSession || (ctrl?.hasFirstFrame ?? false);
    final startupFailed = _startupFailedAtSession && !hasFirstFrame;
    final allowZeroOverwrite =
        isManualSeek || _hasUserManuallySought || (ctrl?.userManuallySought ?? false);
    persistWatchHistoryProgress(
      incognitoMode: notifier != null
          ? ref.read(settingsProvider).incognitoMode
          : _incognitoAtSession,
      video: alignVideoIdForWatchHistory(
        video: video, requestedVideoId: args.videoId, currentEntries: _cachedHistoryEntries,
      ),
      positionSeconds: posSec, totalSeconds: totalSec,
      watchHistoryNotifier: notifier, currentEntries: _cachedHistoryEntries,
      aliasVideoIds: _collectAliasIds(video), historyRepository: _historyRepo,
      onLog: _kernelLogger(), allowZeroOverwrite: allowZeroOverwrite,
      hasPendingInitialResume: hasPendingResume, isStartupAutoRecord: isStartupAutoRecord,
      hasFirstFrame: hasFirstFrame, startupFailed: startupFailed,
    );
  }

  @override
  void recordSessionProgress(
    double seconds, {
    bool isManualSeek = false,
    bool isStartupAutoRecord = false,
  }) {
    if (isManualSeek) _hasUserManuallySought = true;
    final ctrl = _kernelController;
    final hasPendingResume = ctrl?.hasPendingInitialResume ?? false;
    final hasFirstFrame = !_hasKernelAtSession || (ctrl?.hasFirstFrame ?? false);
    final startupFailed = (_startupFailedAtSession || state.playbackError != null) && !hasFirstFrame;
    final allowZeroOverwrite =
        isManualSeek || _hasUserManuallySought || (ctrl?.userManuallySought ?? false);
    final protectTracked =
        !allowZeroOverwrite &&
        seconds < 3.0 &&
        _lastTrackedPositionSeconds >= 3.0 &&
        (isStartupAutoRecord || hasPendingResume || startupFailed || !hasFirstFrame);
    if (!protectTracked) _lastTrackedPositionSeconds = seconds;
    _lastTrackedTotalSeconds = state.totalSeconds;
    _hasSavedPosition = true;
    _hasUserInteracted = true;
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
      video, protectTracked ? _lastTrackedPositionSeconds : seconds, state.totalSeconds,
      notifier: ref.read(watchHistoryStoreProvider.notifier),
      isManualSeek: isManualSeek, isStartupAutoRecord: isStartupAutoRecord,
    );
  }
}

final playerSessionProvider = NotifierProvider.autoDispose
    .family<PlayerSessionNotifier, PlayerSessionState, PlayerSessionArgs>(
      PlayerSessionNotifier.new,
    );
