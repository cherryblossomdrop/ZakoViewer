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
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../player/player_api.dart' show isVideoVipEarlyAccessLocked;
import 'video_detail_session_state.dart';

export 'video_detail_session_state.dart' show VideoDetailSessionState;

/// State machine owning the inline player kernel/timer and UI session state.
class VideoDetailNotifier extends Notifier<VideoDetailSessionState>
    with PlayerSessionControlMixin<VideoDetailSessionState> {
  VideoDetailNotifier(this.videoId);

  static const String _tag = 'VideoDetail';

  final String videoId;
  RequestCancelToken? _detailCancelToken;
  RequestCancelToken? _resolveCancelToken;
  Future<void>? _inFlightDetail;

  late HistoryRepository _historyRepo;
  VideoItem? _activeVideo;
  ResolvedPlaybackSource? _activeResolvedSource;
  List<WatchHistoryEntry> _cachedHistoryEntries = const [];
  Set<String> _cachedAliasIds = const {};
  bool _hasKernelAtSession = false;
  bool _startupFailedAtSession = false;
  int _resolveGeneration = 0, _detailRequestSeq = 0;

  Set<String> _collectAliasIds([VideoItem? video]) => <String>{
    ..._cachedAliasIds,
    if (videoId.trim().isNotEmpty) videoId.trim(),
    if (video != null && video.id.trim().isNotEmpty) video.id.trim(),
    if (_activeVideo != null && _activeVideo!.id.trim().isNotEmpty)
      _activeVideo!.id.trim(),
  };

  void _refreshAliasIds([VideoItem? video]) {
    if (!ref.mounted) return;
    _cachedAliasIds = ref
        .read(videoIdAliasIndexProvider)
        .expandAll(
          [videoId, ?video?.id, ?_activeVideo?.id],
          sourceId: video?.sourceId ?? _activeVideo?.sourceId ?? '',
        );
  }

  DownloadTask? _findValidLocalDownloadTask([String? altId, VideoItem? video]) {
    final aliasIndex = ref.read(videoIdAliasIndexProvider);
    final tasks = ref.read(downloadsStoreProvider).tasks;
    final sourceId = video?.sourceId ?? _activeVideo?.sourceId ?? '';
    final targetVideo = video ?? _activeVideo;
    final candidates = <String>{
      videoId,
      if (altId != null && altId.trim().isNotEmpty) altId,
      if (targetVideo != null)
        ...discoverOfflineAliasIdsForVideo(
          video: targetVideo,
          downloadTasks: tasks,
        ),
    };
    final task = findMatchingDownloadTask(
      tasks,
      candidates,
      aliasIndex: aliasIndex,
      sourceId: sourceId,
    );
    return hasValidCompletedDownloadFile(task) ? task : null;
  }

  void _persistWatch(
    VideoItem video,
    double posSec,
    double totalSec, {
    WatchHistoryStoreNotifier? notifier,
    bool isManualSeek = false,
    bool isStartupAutoRecord = false,
  }) {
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
      video: alignVideoIdForWatchHistory(
        video: video,
        requestedVideoId: videoId,
        currentEntries: _cachedHistoryEntries,
      ),
      positionSeconds: posSec,
      totalSeconds: totalSec,
      watchHistoryNotifier: notifier,
      currentEntries: _cachedHistoryEntries,
      aliasVideoIds: _collectAliasIds(video),
      historyRepository: _historyRepo,
      onLog: _kernelLogger(),
      allowZeroOverwrite: allowZeroOverwrite,
      hasPendingInitialResume: hasPendingResume,
      isStartupAutoRecord: isStartupAutoRecord,
      hasFirstFrame: hasFirstFrame,
      startupFailed: startupFailed,
    );
  }

  ResolvedPlaybackSource? get activeResolvedSource => _activeResolvedSource;
  bool _incognitoAtSession = false,
      _hasUserInteracted = false,
      _hasStartedPlayback = false,
      _isInFullscreenHandoff = false,
      _isOpeningSource = false,
      _isDisposed = false;

  @override
  bool get revealOverlayOnPlayPauseToggle => true;

  final StartupFailoverTracker _startupFailover = StartupFailoverTracker();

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
      _log(ZakoLogLevel.warn, 'startupFailover: ${formatLogFields({'videoId': videoId, 'failedLine': failedName ?? '', 'nextLine': nextName, 'reason': reason})}');
      _activeResolvedSource = null;
      state = state.copyWith(selectedCdnNode: nextName, activeNodeLabel: nextName, isBuffering: true, isVipLocked: false, clearPlaybackError: true, clearBufferingSpeed: true);
      ctrl.resetOpenedFlag();
      unawaited(_openResolvedSource());
      return;
    }
    _log(ZakoLogLevel.error, 'startupExhausted: ${formatLogFields({'videoId': videoId, 'failedCount': _startupFailover.failedNames.length, 'reason': reason})}');
    _startupFailedAtSession = true;
    ctrl?.pause();
    state = state.copyWith(isPlaying: false, isBuffering: false, clearBufferingSpeed: true, playbackError: StartupFailoverTracker.formatExhaustedError(reason));
  }

  @override
  void onPlayPauseInteracted() => _hasUserInteracted = true;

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
        showOverlay: isOverlayVisible, aspectIndex: aspectIndex, speed: speed,
        isLongPressSpeeding: isLongPressSpeeding, brightness: brightness, volume: volume,
        softwareBrightnessVeil: softwareBrightnessVeil, currentSeconds: currentSeconds,
        bufferedSeconds: bufferedSeconds, isPrepared: isPrepared, videoSize: videoSize,
        scrubSeconds: scrubSeconds, clearScrub: clearScrub,
        isHorizontalSeeking: isHorizontalSeeking, hud: hud, clearHud: clearHud,
        bufferingSpeedBytesPerSec: bufferingSpeedBytesPerSec,
        clearBufferingSpeed: clearBufferingSpeed,
      );

  @override
  VideoDetailSessionState build() {
    initSessionControlBindings();
    sessionCoordinator.registerOwnerAlive(this, videoId: videoId);
    _historyRepo = ref.read(historyRepositoryProvider);
    _cachedHistoryEntries = ref.read(watchHistoryStoreProvider);
    _incognitoAtSession = ref.read(settingsProvider).incognitoMode;

    ref.listen<String>(settingsProvider.select((s) => s.hwDecMode),
        (_, n) => kernelController?.setHardwareDecoding(n));
    ref.listen<String>(settingsProvider.select((s) => s.defaultEngine), (p, n) {
      final ctrl = kernelController;
      if (p != null && p != n && ctrl != null && ctrl.hasOpened && ctrl.isOwnedBy(this)) {
        final factory = ref.read(playerKernelFactoryProvider);
        if (factory != null) {
          ctrl.replaceKernel(factory());
        } else {
          ctrl.resetOpenedFlag();
        }
        unawaited(_openResolvedSource());
      }
    });
    ref.listen<bool>(settingsProvider.select((s) => s.incognitoMode), (_, n) => _incognitoAtSession = n);
    ref.listen<bool>(sfwOnlyEnabledProvider, (_, next) {
      if (next && (_activeVideo?.isNsfw ?? false)) {
        kernelController?.pause();
      }
    });
    ref.listen(videoIdAliasIndexProvider, (_, _) => _refreshAliasIds(_activeVideo));
    ref.onDispose(_cleanup);

    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    final catalogVideo = ref.read(videosByIdProvider)[videoId];
    final localTask = _findValidLocalDownloadTask(catalogVideo?.id, catalogVideo);
    if (catalogVideo != null) {
      _log(ZakoLogLevel.info, 'hit=cache: ${formatLogFields({'videoId': videoId, 'canonicalId': catalogVideo.id})}');
    } else if (localTask != null) {
      _log(ZakoLogLevel.info, 'hit=offline_download_fallback: ${formatLogFields({'videoId': videoId, 'taskId': localTask.videoId})}');
    }
    final existing = catalogVideo ??
        (localTask != null ? buildVideoItemFromDownloadTask(localTask) : resolveVideoForWatchHistory(ref, videoId));
    if (sfwOnly && (existing?.isNsfw ?? false)) {
      _activeVideo = null;
      return VideoDetailSessionState(
        videoId: videoId,
        currentSeconds: 0.0,
        totalSeconds: 0.0,
        detailError: '当前已开启仅 SFW 模式，该内容已隐藏',
      );
    }
    _activeVideo = existing;
    _refreshAliasIds(existing);
    final liveMode = ref.watch(liveNetworkModeProvider);
    final dataSource = ref.read(activeDataSourceProvider);
    final kernelFactory = ref.read(playerKernelFactoryProvider);
    final hasKernel = kernelFactory != null;
    _hasKernelAtSession = hasKernel;
    _startupFailedAtSession = false;
    final parsed = parsePlaybackDurationSeconds(existing?.duration ?? '');
    final totalSeconds = parsed > 0 ? parsed.toDouble() : ((!liveMode && !hasKernel) ? 522.0 : 0.0);
    _hasUserInteracted = false; _hasStartedPlayback = false; _isInFullscreenHandoff = false;
    _isOpeningSource = false; _isDisposed = false; _activeResolvedSource = null; _resolveGeneration = 0;
    lastTrackedPositionSeconds = 0.0;
    lastTrackedTotalSeconds = totalSeconds;

    if (liveMode) syncInitialSessionDeviceMedia();

    final initialLines = PlaybackSourceCoordinator.collectCandidateLines(existing);
    final hasStreams = hasPlayableDetailStreams(existing);
    final needsRemoteDetail = liveMode && dataSource != null &&
        (catalogVideo == null || !hasStreams || catalogVideo.comments.isEmpty || catalogVideo.relatedVideos.isEmpty);
    final initialResolvedVideo = catalogVideo ?? (localTask != null ? existing : null);
    final initialOfflineNotice = (catalogVideo == null && localTask != null && !needsRemoteDetail)
        ? kOfflineDownloadDetailNotice : null;
    if (needsRemoteDetail) {
      Future.microtask(() { if (!_isDisposed && ref.mounted) unawaited(refreshRemoteDetail()); });
    }

    if (hasKernel) {
      final reclaimed = sessionCoordinator.claimReturnHandoff(videoId: videoId, newOwner: this);
      if (reclaimed != null) {
        _activeResolvedSource = reclaimed.resolvedSource;
        kernelController = reclaimed.controller..attachCallbacks(this, buildSessionKernelCallbacks());
        gestureMath.preLongPressSpeed = reclaimed.speed;
        lastTrackedPositionSeconds = reclaimed.currentSeconds;
        lastTrackedTotalSeconds = reclaimed.totalSeconds > 0 ? reclaimed.totalSeconds : totalSeconds;
        if (reclaimed.isPlaying) armSessionOverlayAutoHide();
        return buildDetailStateFromReclaimedHandoff(
          videoId: videoId, reclaimed: reclaimed, totalSeconds: lastTrackedTotalSeconds,
          fallbackNodeLabel: initialLines.firstOrNull?.name, isLoadingDetail: needsRemoteDetail,
          resolvedVideo: initialResolvedVideo, offlineNotice: initialOfflineNotice,
        );
      }

      kernelController = PlayerKernelSessionController(
        kernel: kernelFactory(), streamProxy: ref.read(localStreamProxyProvider),
        videoId: videoId, owner: this, coordinator: sessionCoordinator,
        callbacks: buildSessionKernelCallbacks(), onLog: _kernelLogger(),
      );
      armSessionOverlayAutoHide();
      if (hasStreams || !needsRemoteDetail || localTask != null) {
        Future.microtask(() => _openResolvedSource(deferIfEmpty: !hasStreams && localTask == null && needsRemoteDetail));
      }
    } else {
      registerOfflineAudioSession('detail_offline');
    }

    return VideoDetailSessionState(
      videoId: videoId, isPlaying: hasKernel, totalSeconds: totalSeconds,
      currentSeconds: 0.0, hasKernel: hasKernel,
      activeNodeLabel: initialLines.firstOrNull?.name, isLoadingDetail: needsRemoteDetail,
      resolvedVideo: initialResolvedVideo, offlineNotice: initialOfflineNotice,
    );
  }

  @override
  void onProbedDuration(double total) {
    final knownSec = math.max(state.totalSeconds, parsePlaybackDurationSeconds(_activeVideo?.duration ?? '').toDouble());
    if (isSuspiciousDurationCollapse(probedSeconds: total, knownSeconds: knownSec)) return;
    lastTrackedTotalSeconds = total;
    state = state.copyWith(totalSeconds: total);
    healVideoDurationOnProbe(
      ref: ref, videoId: videoId, activeVideo: _activeVideo,
      totalSeconds: total, onUpdatedVideo: (v) => _activeVideo = v,
      knownDurationSeconds: knownSec, isLocalFile: state.isLocalPlayback,
    );
  }

  Future<void> _openResolvedSource({double? resumeSeconds, bool deferIfEmpty = false}) async {
    final controller = kernelController;
    if (_isDisposed || !ref.mounted || controller == null || controller.hasOpened || !controller.isOwnedBy(this)) {
      return;
    }
    _resolveCancelToken?.cancel('superseded_open');
    final resolveToken = RequestCancelToken();
    _resolveCancelToken = resolveToken;
    final gen = ++_resolveGeneration;
    _isOpeningSource = true;

    try {
      final video = resolveVideoForWatchHistory(ref, videoId, primary: _activeVideo);
      _activeVideo = video;
      _refreshAliasIds(video);
      final isLive = ref.read(liveNetworkModeProvider);
      state = state.copyWith(isBuffering: isLive, isVipLocked: false, clearPlaybackError: true);

      final source = await ref.read(playbackSourceCoordinatorProvider).resolve(
        videoId: videoId, forceOnline: false, video: video,
        overrideCdnNode: state.selectedCdnNode,
        excludedLineNames: _startupFailover.failedNames, excludedLineUrls: _startupFailover.failedUrls,
        cancelToken: resolveToken,
      );
      if (_isDisposed || !ref.mounted || gen != _resolveGeneration ||
          !identical(kernelController, controller) || !controller.isOwnedBy(this)) {
        _log(ZakoLogLevel.warn, 'Discarded late resolve: ${formatLogFields({'videoId': videoId, 'disposed': _isDisposed})}');
        if (_isDisposed && controller.isOwnedBy(this)) {
          unawaited(controller.dispose(reason: 'late_resolve_after_dispose'));
        }
        return;
      }
      if (source == null) {
        if (!deferIfEmpty) {
          state = applyMissingDetailSourceState(state, isVipLocked: isVideoVipEarlyAccessLocked(video));
        } else if (isLive) {
          state = state.copyWith(isBuffering: false);
        }
        return;
      }
      final resolvedDur = source.resolvedDurationSeconds;
      if (resolvedDur != null && resolvedDur > 0 && state.totalSeconds <= 0) onProbedDuration(resolvedDur);
      _activeResolvedSource = source;
      final effectiveQualities = source.isLocalFile ? const <StreamQualityOption>[] : source.qualities;
      final effectiveResume = resumeSeconds ??
          ((_hasUserInteracted && state.currentSeconds > 0) ? state.currentSeconds : null);
      final shouldAutoPlay = state.isPlaying && !_isInFullscreenHandoff && !_isDisposed;
      state = state.copyWith(
        hasKernel: true, isBuffering: false, isVipLocked: false, clearPlaybackError: true,
        clearBufferingSpeed: true,
        isLocalFileOverride: source.isLocalFile,
        activeNodeLabel: source.selectedNode?.name, clearActiveNodeLabel: source.selectedNode == null,
        availableQualities: effectiveQualities,
        selectedQualityId: effectiveQualities.firstOrNull?.id,
        clearSelectedQualityId: effectiveQualities.isEmpty,
        resolvedEstimatedBytes: source.estimatedBytes,
        clearResolvedEstimatedBytes: source.estimatedBytes == null,
      );
      final sourceId = resolveVideoSourceId(
        video, videoId: videoId, fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
      );
      final opened = await controller.openResolvedSource(
        source: source, hwDecMode: ref.read(settingsProvider).hwDecMode,
        autoPlay: shouldAutoPlay, resumeSeconds: effectiveResume, sourceId: sourceId,
        qualityLabel: effectiveQualities.firstOrNull?.label,
      );
      if (_isDisposed || !ref.mounted || gen != _resolveGeneration ||
          !identical(kernelController, controller) || !controller.isOwnedBy(this)) {
        _log(ZakoLogLevel.warn, 'Disposing orphan kernel after late open: ${formatLogFields({'videoId': videoId})}');
        controller.pause();
        if (_isDisposed && controller.isOwnedBy(this)) {
          unawaited(controller.dispose(reason: 'late_open_after_dispose'));
        }
        return;
      }
      if (!opened) return;
      if (_isInFullscreenHandoff || !state.isPlaying) {
        controller.pause();
      } else {
        _hasStartedPlayback = true;
        recordSessionProgress(
          effectiveResume ?? state.currentSeconds,
          isStartupAutoRecord: true,
        );
      }
    } finally {
      if (identical(_resolveCancelToken, resolveToken)) {
        _resolveCancelToken = null;
      }
      if (gen == _resolveGeneration) {
        _isOpeningSource = false;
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
    final v = resolveVideoForWatchHistory(ref, videoId, primary: _activeVideo);
    if (liveMode && !state.isLocalPlayback && !hasPlayableDetailStreams(v) && ref.read(activeDataSourceProvider) != null) {
      await refreshRemoteDetail();
    } else {
      await _openResolvedSource();
    }
  }

  /// Immediately stops inline playback & cancels in-flight resolve when popped.
  void stopForRoutePop() {
    if (_isDisposed) return;
    _isDisposed = true; _resolveGeneration++; _detailRequestSeq++; _isOpeningSource = false;
    sessionTimers.cancelAll();
    _detailCancelToken?.cancel('VideoDetailPage popped'); _detailCancelToken = null;
    _resolveCancelToken?.cancel('VideoDetailPage popped'); _resolveCancelToken = null;
    _log(ZakoLogLevel.info, 'routePop stop: ${formatLogFields({'videoId': videoId})}');
    if (_activeVideo != null && (_hasUserInteracted || _hasStartedPlayback)) {
      _persistWatch(_activeVideo!, lastTrackedPositionSeconds, lastTrackedTotalSeconds);
    }
    final controller = kernelController; kernelController = null;
    releaseDetailKernelOnDispose(
      controller: controller, coordinator: sessionCoordinator, owner: this,
      videoId: videoId, offlineSessionId: offlineSessionId, trackFuture: unawaited,
      reason: 'detail_route_pop',
    );
  }

  void _cleanup() {
    _isDisposed = true; _resolveGeneration++; _detailRequestSeq++; _isOpeningSource = false;
    sessionTimers.cancelAll();
    _detailCancelToken?.cancel('VideoDetailNotifier disposed'); _detailCancelToken = null;
    _resolveCancelToken?.cancel('VideoDetailNotifier disposed'); _resolveCancelToken = null;
    unawaited(mediaControlBridge.resetBrightness());
    if (_activeVideo != null && (_hasUserInteracted || _hasStartedPlayback)) {
      _persistWatch(_activeVideo!, lastTrackedPositionSeconds, lastTrackedTotalSeconds);
    }
    final controller = kernelController; kernelController = null;
    releaseDetailKernelOnDispose(
      controller: controller, coordinator: sessionCoordinator, owner: this,
      videoId: videoId, offlineSessionId: offlineSessionId, trackFuture: unawaited,
      reason: 'detail_dispose',
    );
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
    if (_isDisposed || !ref.mounted || !ref.read(liveNetworkModeProvider)) return;
    _detailCancelToken?.cancel('superseded_detail_refresh');
    final token = _detailCancelToken = RequestCancelToken();
    final reqSeq = ++_detailRequestSeq;
    final existing = ref.read(videosByIdProvider)[videoId] ?? state.resolvedVideo;
    state = state.copyWith(isLoadingDetail: true, clearDetailError: true);
    final res = await fetchAndCacheRemoteVideoDetail(ref: ref, videoId: videoId, hasExistingVideo: existing != null, cancelToken: token);
    if (_isDisposed || !ref.mounted || token.isCancelled || reqSeq != _detailRequestSeq) return;
    final normalized = res.video;
    if (normalized == null) {
      final localTask = _findValidLocalDownloadTask(_activeVideo?.id, _activeVideo);
      if (localTask != null) {
        final fallback = _activeVideo = buildVideoItemFromDownloadTask(localTask, fallbackSourceId: ref.read(settingsProvider).activeSourceId);
        _log(ZakoLogLevel.warn, 'hit=offline_download_fallback: ${formatLogFields({'videoId': videoId, 'canonicalId': fallback.id, 'reason': res.errorCategory ?? res.errorMessage ?? 'remote_unavailable'})}');
        final applied = applyOfflineDownloadFallbackState(state: state, fallbackVideo: fallback, offlineNotice: kOfflineDownloadDetailNotice);
        lastTrackedTotalSeconds = applied.nextTotal;
        state = applied.nextState;
        if (kernelController != null && !kernelController!.hasOpened && !_isOpeningSource) await _openResolvedSource();
        return;
      }
      state = applyMissingRemoteDetailState(state, shouldSurfacePlaybackError: !hasPlayableDetailStreams(existing) && kernelController != null && !kernelController!.hasOpened && !_isOpeningSource, errorMessage: res.errorMessage);
      return;
    }
    _activeVideo = normalized;
    _refreshAliasIds(normalized);
    final loaded = applyLoadedRemoteDetailState(state: state, normalized: normalized, preferredNodeName: res.preferredNodeName, kernelHasOpened: (kernelController?.hasOpened ?? false) || _isOpeningSource);
    lastTrackedTotalSeconds = loaded.nextTotal;
    state = loaded.nextState;
    if (kernelController != null && !kernelController!.hasOpened && !_isOpeningSource) await _openResolvedSource();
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
    final hasFirstFrame = !_hasKernelAtSession || (ctrl?.hasFirstFrame ?? false);
    final startupFailed = _startupFailedAtSession && !hasFirstFrame;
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
    _hasUserInteracted = true;
    final video = resolveVideoForWatchHistory(ref, videoId, primary: _activeVideo);
    if (video == null) {
      _log(ZakoLogLevel.warn, 'WatchHistory skipped: reason=missing_video, videoId=$videoId');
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

  void scheduleOverlayAutoHide() => scheduleSessionOverlayAutoHide();
  void cancelOverlayAutoHide() => cancelSessionOverlayAutoHide();
  void toggleOverlay() => toggleSessionOverlay();
  void setSpeed(double speed) => applySessionSpeed(speed);

  void selectCdnNode(String node) {
    _startupFailover.clear();
    _activeResolvedSource = null;
    state = state.copyWith(
      selectedCdnNode: node, activeNodeLabel: node, isVipLocked: false,
      clearPlaybackError: true, availableQualities: const [],
      clearSelectedQualityId: true, clearBufferingSpeed: true, clearResolvedEstimatedBytes: true,
    );
    final controller = kernelController;
    if (controller != null && controller.hasOpened) {
      controller.resetOpenedFlag();
      unawaited(_openResolvedSource());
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
      videoId: videoId, currentSource: currentSource, quality: target,
    );
    if (_isDisposed || !ref.mounted || !identical(kernelController, controller) || !controller.isOwnedBy(this)) {
      return;
    }
    _activeResolvedSource = nextSource;
    controller.resetOpenedFlag();
    final sourceId = resolveVideoSourceId(
      _activeVideo, videoId: videoId, fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
    );
    final opened = await controller.openResolvedSource(
      source: nextSource, hwDecMode: ref.read(settingsProvider).hwDecMode,
      autoPlay: wasPlaying && !_isInFullscreenHandoff && !_isDisposed,
      resumeSeconds: resumeSeconds > 0 ? resumeSeconds : null, sourceId: sourceId,
      qualityLabel: target.label,
    );
    if (_isDisposed || !ref.mounted || !opened) return;
    if (state.speed != 1.0) controller.setRate(state.speed);
    state = state.copyWith(isBuffering: controller.isBuffering);
  }

  void toggleCommentsExpanded() => state = state.copyWith(areCommentsExpanded: !state.areCommentsExpanded);

  /// Stages the active kernel for seamless zero-reload fullscreen takeover.
  void prepareFullscreenHandoff() {
    _isInFullscreenHandoff = true;
    sessionTimers.cancelPlayback();
    sessionTimers.cancelOverlayHide();
    final ctrl = kernelController;
    if (state.hasKernel && ctrl != null && ctrl.isOwnedBy(this)) {
      sessionCoordinator.stageFullscreenHandoff(buildDetailFullscreenHandoff(
        controller: ctrl, fromOwner: this, videoId: videoId, state: state,
        resolvedSource: _activeResolvedSource,
      ));
    } else if (state.isPlaying) {
      state = state.copyWith(isPlaying: false);
    }
    if (_hasUserInteracted || _hasStartedPlayback) recordSessionProgress(state.currentSeconds);
  }

  void cancelFullscreenHandoffIfUnclaimed() {
    _isInFullscreenHandoff = false;
    sessionCoordinator.cancelFullscreenHandoffIfUnclaimed(videoId, this);
  }

  void _pauseAndRecordPlayback() {
    if (state.hasKernel && kernelController?.isOwnedBy(this) == true) kernelController?.pause();
    if (state.isPlaying) state = state.copyWith(isPlaying: false);
    if (_hasUserInteracted || _hasStartedPlayback) recordSessionProgress(state.currentSeconds);
  }

  /// Pauses inline playback when another PageRoute covers this detail page.
  void pauseForRouteCovered() {
    if (_isInFullscreenHandoff || _isDisposed) return;
    _log(ZakoLogLevel.info, 'routePause: ${formatLogFields({'videoId': videoId})}');
    if (_isOpeningSource) {
      _resolveGeneration++;
      _resolveCancelToken?.cancel('route_covered');
      _isOpeningSource = false;
    }
    sessionTimers..cancelPlayback()..cancelOverlayHide();
    Future.microtask(() { if (!_isDisposed && ref.mounted && !_isInFullscreenHandoff) _pauseAndRecordPlayback(); });
  }

  void pauseForFullscreen() {
    _isInFullscreenHandoff = true;
    sessionTimers..cancelPlayback()..cancelOverlayHide();
    _pauseAndRecordPlayback();
  }

  void syncFromFullscreen(Object? result) {
    _isInFullscreenHandoff = false;
    sessionCoordinator.cancelFullscreenHandoffIfUnclaimed(videoId, this);
    final reclaimed = sessionCoordinator.claimReturnHandoff(videoId: videoId, newOwner: this);
    final payload = parseFullscreenReturnPayload(
      result, currentSpeed: state.speed, currentAspectIndex: state.aspectIndex,
    );

    if (reclaimed != null) {
      _activeResolvedSource = reclaimed.resolvedSource;
      kernelController = reclaimed.controller..attachCallbacks(this, buildSessionKernelCallbacks());
      final resolved = resolveDetailSyncFromReclaimedHandoff(state: state, reclaimed: reclaimed, payload: payload);
      gestureMath.preLongPressSpeed = resolved.speed;
      lastTrackedPositionSeconds = resolved.nextSec;
      lastTrackedTotalSeconds = resolved.nextTotal;
      state = resolved.nextState;
      if (resolved.nextPlaying) scheduleOverlayAutoHide();
      recordSessionProgress(resolved.nextSec);
      return;
    }

    if (payload == null) return;
    final resolved = resolveDetailSyncFromPayload(state: state, payload: payload);
    seekBounceGuard.arm(resolved.clampedSeconds);
    gestureMath.preLongPressSpeed = payload.speed;
    kernelController?.setRate(payload.speed);
    state = resolved.nextState;
    if (resolved.nodeChanged && kernelController != null) {
      kernelController!.resetOpenedFlag();
      unawaited(_openResolvedSource(resumeSeconds: resolved.clampedSeconds));
    } else {
      kernelController?.seekSeconds(resolved.clampedSeconds);
      if (payload.isPlaying) {
        state.hasKernel ? kernelController?.play() : startOfflinePlaybackTicker();
        scheduleOverlayAutoHide();
      }
    }
    recordSessionProgress(resolved.clampedSeconds);
  }

  @override
  void onPlaybackCompleted() {
    if (_isDisposed || !ref.mounted) return;
    if (state.playbackError != null || state.isVipLocked) return;
    if (state.hasKernel && !state.isPrepared) return;
    state = state.copyWith(playbackCompletedSeq: state.playbackCompletedSeq + 1);
  }
}

final videoDetailSessionProvider = NotifierProvider.autoDispose
    .family<VideoDetailNotifier, VideoDetailSessionState, String>(VideoDetailNotifier.new);
