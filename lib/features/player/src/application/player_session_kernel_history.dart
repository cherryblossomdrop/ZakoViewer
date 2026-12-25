part of 'player_session_notifier.dart';

/// Kernel-event callbacks, completion signalling, watch-history
/// persistence (with startup anti-overwrite guards), and alias-id
/// alignment for [PlayerSessionNotifier].
/// Members provided by [_PlayerSessionControls] are reached through its
/// interface instead of same-named abstract redeclarations, so references
/// resolve to the concrete controls implementations (no shadowing).
mixin _PlayerSessionKernelHistory on Notifier<PlayerSessionState>
    implements _PlayerSessionControls {
  PlayerSessionArgs get args;
  VideoItem? get _activeVideo;
  set _activeVideo(VideoItem? value);
  bool get _isDisposed;
  bool get _hasKernelAtSession;
  bool get _startupFailedAtSession;
  bool get _incognitoAtSession;
  set _hasSavedPosition(bool value);
  set _lastTrackedTotalSeconds(double value);
  void _log(ZakoLogLevel level, String message);
  PlayerDiagnosticLogger _kernelLogger();

  late HistoryRepository _historyRepo;
  List<WatchHistoryEntry> _cachedHistoryEntries = const [];
  Set<String> _cachedAliasIds = const {};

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
