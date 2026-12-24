import 'dart:async' show unawaited;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/player_session_notifier.dart';
import 'player_dialogs.dart';
import 'player_more_menu.dart' show PlayerMoreMenuItem;
import 'player_stage_shell.dart';

/// Fullscreen immersive player screen backed by [playerSessionProvider].
class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({
    super.key,
    required this.videoId,
    this.localPath = '',
    this.forceOnline = false,
    this.initialSeconds,
    this.initialCdnNode,
    this.initialSpeed,
    this.initialAspectIndex,
    this.initialPlaying,
  });

  final String videoId;
  final String localPath;
  final bool forceOnline;
  final double? initialSeconds;
  final String? initialCdnNode;
  final double? initialSpeed;
  final int? initialAspectIndex;
  final bool? initialPlaying;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> {
  late final FullscreenPlayerModeNotifier _fullscreenNotifier;
  late final PlatformWindowBridge _windowBridge;
  late final ScreenOrientationCoordinator _orientationCoordinator;
  PlayerSessionNotifier? _attachedNotifier;
  late String _activeVideoId;
  late String _activeLocalPath;
  late bool _activeForceOnline;
  bool _capturedEntryMetrics = false;
  bool _enteredOnLargeScreen = false;
  bool _enteredInPortrait = false;
  bool _lockedLandscapeInFullscreen = false;
  bool _userOverrodeOrientation = false;
  bool _autoCorrectedOrientationAfterProbe = false;
  bool _restoredOrientationOnExit = false;
  ScreenOrientationMode? _activeOrientationMode;

  PlayerSessionArgs get _sessionArgs => PlayerSessionArgs(
    videoId: _activeVideoId,
    localPath: _activeLocalPath,
    forceOnline: _activeForceOnline,
  );

  void _applyAutoOrientation(
    PlayerVideoSize? size, {
    required bool isProbeCorrection,
  }) {
    if (!_windowBridge.supportsScreenOrientation || _userOverrodeOrientation) {
      return;
    }
    if (isProbeCorrection && _autoCorrectedOrientationAfterProbe) {
      return;
    }
    final target = preferredFullscreenOrientationForSize(
      width: size?.width,
      height: size?.height,
    );
    if (isProbeCorrection || (size != null && size.isValid)) {
      _autoCorrectedOrientationAfterProbe = true;
    }
    if (target == _activeOrientationMode) return;
    _activeOrientationMode = target;
    if (target == ScreenOrientationMode.landscape) {
      _lockedLandscapeInFullscreen = true;
    }
    unawaited(_orientationCoordinator.applyOrientation(target));
  }

  void _restoreOrientationOnExit() {
    if (_restoredOrientationOnExit || !_windowBridge.supportsScreenOrientation) {
      return;
    }
    _restoredOrientationOnExit = true;
    if (!_capturedEntryMetrics) {
      final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
      if (view != null && view.devicePixelRatio > 0) {
        final logicalSize = view.physicalSize / view.devicePixelRatio;
        _enteredOnLargeScreen = logicalSize.shortestSide >= 600.0;
        _enteredInPortrait = logicalSize.height >= logicalSize.width;
      }
    }
    final needsPortraitRestore =
        _lockedLandscapeInFullscreen &&
        _activeOrientationMode == ScreenOrientationMode.landscape;
    _activeOrientationMode = needsPortraitRestore && !_enteredOnLargeScreen && _enteredInPortrait
        ? ScreenOrientationMode.portrait
        : ScreenOrientationMode.systemDefault;
    unawaited(
      _orientationCoordinator.restoreAfterFullscreenExit(
        isLargeScreen: _enteredOnLargeScreen,
        enteredInPortrait: _enteredInPortrait,
        lockedLandscapeInFullscreen: needsPortraitRestore,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _activeVideoId = widget.videoId;
    _activeLocalPath = widget.localPath;
    _activeForceOnline = widget.forceOnline;
    _fullscreenNotifier = ref.read(fullscreenPlayerModeProvider.notifier);
    _windowBridge = ref.read(windowBridgeProvider);
    _orientationCoordinator = ref.read(screenOrientationCoordinatorProvider);
    final hasInitialParams = widget.initialSeconds != null ||
        (widget.initialCdnNode?.trim().isNotEmpty ?? false) ||
        widget.initialSpeed != null ||
        widget.initialAspectIndex != null ||
        widget.initialPlaying != null;
    Future.microtask(() {
      if (!mounted) return;
      _fullscreenNotifier.setFullscreen(true);
      final notifier = ref.read(playerSessionProvider(_sessionArgs).notifier);
      _attachedNotifier = notifier;
      notifier.attachView(PlayerViewHost.fullscreen);
      if (hasInitialParams) {
        notifier.applyInitialParams(
          startSeconds: widget.initialSeconds,
          cdnNode: widget.initialCdnNode,
          initialSpeed: widget.initialSpeed,
          initialAspectIndex: widget.initialAspectIndex,
          initialPlaying: widget.initialPlaying,
        );
      }
      final currentSession = ref.read(playerSessionProvider(_sessionArgs));
      _applyAutoOrientation(currentSession.videoSize, isProbeCorrection: false);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_capturedEntryMetrics) {
      final size = MediaQuery.sizeOf(context);
      _enteredOnLargeScreen = size.shortestSide >= 600.0;
      _enteredInPortrait = size.height >= size.width;
      _capturedEntryMetrics = true;
    }
  }

  @override
  void didUpdateWidget(covariant PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoId != widget.videoId ||
        oldWidget.localPath != widget.localPath ||
        oldWidget.forceOnline != widget.forceOnline) {
      _activeVideoId = widget.videoId;
      _activeLocalPath = widget.localPath;
      _activeForceOnline = widget.forceOnline;
    }
  }

  @override
  void dispose() {
    final notifier = _attachedNotifier;
    _attachedNotifier = null;
    if (notifier != null) {
      Future.microtask(() => notifier.detachView(PlayerViewHost.fullscreen));
    }
    Future.microtask(() => _fullscreenNotifier.setFullscreen(false));
    _restoreOrientationOnExit();
    super.dispose();
  }

  void _exitPlayer() {
    final session = ref.read(playerSessionProvider(_sessionArgs));
    final PlayerSessionNotifier notifier = _attachedNotifier ??
        ref.read(playerSessionProvider(_sessionArgs).notifier);
    _attachedNotifier = null;
    notifier.detachView(PlayerViewHost.fullscreen);
    _restoreOrientationOnExit();
    final payload = PlayerFullscreenReturnPayload(
      videoId: _activeVideoId,
      seconds: session.currentSeconds,
      speed: session.playbackSpeed,
      aspectIndex: session.aspectIndex,
      selectedCdnNode: session.selectedCdnNode ?? session.activeNodeLabel,
      selectedQualityId: session.selectedQualityId,
      isPlaying: session.isPlaying,
    );
    context.canPop()
        ? context.pop<PlayerFullscreenReturnPayload>(payload)
        : context.go('/video/$_activeVideoId');
  }

  Future<void> _toggleScreenOrientation() async {
    _userOverrodeOrientation = true;
    final currentIsPortrait = _activeOrientationMode != null
        ? _activeOrientationMode == ScreenOrientationMode.portrait
        : MediaQuery.orientationOf(context) == Orientation.portrait;
    final nextMode = currentIsPortrait
        ? ScreenOrientationMode.landscape
        : ScreenOrientationMode.portrait;
    _activeOrientationMode = nextMode;
    if (nextMode == ScreenOrientationMode.landscape) {
      _lockedLandscapeInFullscreen = true;
    }
    await _orientationCoordinator.applyOrientation(nextMode);
    if (!mounted) return;
    ZakoToast.show(
      context,
      nextMode == ScreenOrientationMode.landscape ? '已切换横屏' : '已切换竖屏',
    );
  }

  void _switchToNeighbor(
    PlaybackQueueItem target,
    PlayerSessionState currentSession,
  ) {
    final related = ref.read(relatedVideosProvider(_activeVideoId));
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).activateRelatedFallbackIfNeeded(
      _activeVideoId,
      related,
      completedDownloads: completed,
    );
    final catalogVideo = ref.read(videosByIdProvider)[target.videoId];
    if (catalogVideo != null && !ref.read(settingsProvider).incognitoMode) {
      ref.read(watchHistoryStoreProvider.notifier).recordWatch(catalogVideo);
    }
    final nextLocalPath = target.localPath.isNotEmpty
        ? target.localPath
        : (completed[target.videoId]?.savePath ?? '');
    final savedSpeed = currentSession.playbackSpeed;
    final savedAspect = currentSession.aspectIndex;
    final prevNotifier = _attachedNotifier;
    _attachedNotifier = null;
    prevNotifier?.detachView(
      PlayerViewHost.fullscreen,
      pauseIfStillAttached: true,
    );
    setState(() {
      _activeVideoId = target.videoId;
      _activeLocalPath = nextLocalPath;
      _activeForceOnline = false;
      _userOverrodeOrientation = false;
      _autoCorrectedOrientationAfterProbe = false;
    });
    Future.microtask(() {
      if (!mounted) return;
      final nextNotifier = ref.read(playerSessionProvider(_sessionArgs).notifier);
      _attachedNotifier = nextNotifier;
      nextNotifier.attachView(PlayerViewHost.fullscreen);
      nextNotifier.applyInitialParams(
        initialSpeed: savedSpeed,
        initialAspectIndex: savedAspect,
        initialPlaying: true,
      );
      _applyAutoOrientation(
        ref.read(playerSessionProvider(_sessionArgs)).videoSize,
        isProbeCorrection: false,
      );
    });
  }

  Future<void> _handleMoreMenu(
    PlayerSessionNotifier notifier,
    PlayerSessionState session,
    String action,
    VideoItem? video,
  ) async {
    if (action == 'detail') {
      notifier.pauseForRouteCovered();
      await context.push('/video/$_activeVideoId');
      return;
    }
    if (action == 'download' && video != null) {
      notifier.cancelControlsAutoHide();
      try {
        await promptAndEnqueueVideoDownload(
          context: context,
          ref: ref,
          video: video,
          preResolvedSource: notifier.activeResolvedSource,
          aliasVideoId: _activeVideoId,
        );
      } finally {
        if (mounted) notifier.scheduleControlsAutoHide();
      }
      return;
    }
    await executeSharedPlayerMoreAction(
      context: context,
      ref: ref,
      action: action,
      videoId: _activeVideoId,
      video: video,
      isLocalPlayback: session.isLocalPlayback,
      localPath: _activeLocalPath,
      forceOnline: _activeForceOnline,
      currentSelectedCdnNode: session.selectedCdnNode ?? session.activeNodeLabel,
      onSelectCdnNode: notifier.selectCdnNode,
      availableQualities: session.availableQualities,
      selectedQualityId: session.selectedQualityId,
      onSelectQuality: notifier.selectQuality,
      onCancelAutoHide: notifier.cancelControlsAutoHide,
      onScheduleAutoHide: notifier.scheduleControlsAutoHide,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    ref.listen<PlayerVideoSize?>(
      playerSessionProvider(_sessionArgs).select((s) => s.videoSize),
      (_, next) {
        if (next != null && next.isValid) {
          _applyAutoOrientation(next, isProbeCorrection: true);
        }
      },
    );
    final session = ref.watch(playerSessionProvider(_sessionArgs));
    final notifier = ref.read(playerSessionProvider(_sessionArgs).notifier);
    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);

    final liveMode = ref.watch(liveNetworkModeProvider);
    final windowBridge = ref.watch(windowBridgeProvider);
    final neighbors = ref.watch(playbackNeighborsProvider(_activeVideoId));
    final catalogVideo = ref.watch(videosByIdProvider)[_activeVideoId];
    final aliasIndex = ref.watch(videoIdAliasIndexProvider);
    final localTask = catalogVideo == null
        ? ref.watch(
            downloadsStoreProvider.select(
              (s) => findMatchingDownloadTask(
                s.tasks,
                [_activeVideoId],
                aliasIndex: aliasIndex,
              ),
            ),
          )
        : null;
    final video = catalogVideo ??
        (localTask != null && localTask.isCompleted
            ? buildVideoItemFromDownloadTask(localTask)
            : (liveMode ? null : ref.watch(catalogVideosProvider).firstOrNull));
    final hiddenBySfw =
        sfwOnly && ((video?.isNsfw ?? false) || (localTask?.isNsfw ?? false));
    final opaqueBlack = tokens.badgeBgColor.withValues(alpha: 1.0);

    if (hiddenBySfw) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exitPlayer();
        },
        child: Scaffold(
          backgroundColor: tokens.surfaceColor,
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '当前已开启仅 SFW 模式，该内容已隐藏',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                SizedBox(height: tokens.md),
                ZakoButton(
                  label: '返回上级',
                  onPressed: _exitPlayer,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exitPlayer();
      },
      child: Scaffold(
        backgroundColor: opaqueBlack,
        body: ZakoPlayerStage(
          isFullscreen: true,
          useSafeArea: true,
          autofocus: true,
          includeVideoDetailAction: true,
          extraMoreMenuItems: [
            if (!session.isLocalPlayback && video != null)
              PlayerMoreMenuItem(
                id: 'download',
                label: '离线下载',
                icon: AppIcons.of(context).downloadOffline,
              ),
          ],
          data: ZakoPlayerStageData(
            videoId: _activeVideoId,
            video: video,
            title: video?.title ?? '正在播放',
            localPath: _activeLocalPath,
            isLocalPlayback: session.isLocalPlayback,
            activeNodeLabel: session.activeNodeLabel,
            videoController: notifier.videoController,
            isPlaying: session.isPlaying,
            isBuffering: session.isBuffering,
            isLocked: session.isLocked,
            showControls: session.showControls,
            aspectIndex: session.aspectIndex,
            aspectLabel: session.aspectLabel,
            videoAspectRatio: session.videoAspectRatio,
            speed: session.playbackSpeed,
            brightness: session.brightness,
            softwareBrightnessVeil: session.softwareBrightnessVeil,
            totalSeconds: session.totalSeconds,
            progress: session.progress,
            bufferedProgress: session.bufferedProgress,
            currentLabel: session.formattedCurrent,
            durationLabel: session.formattedDurationLabel(video?.duration ?? ''),
            hud: session.hud,
            isVipLocked: session.isVipLocked,
            playbackError: session.playbackError,
            availableQualities: session.availableQualities,
            selectedQualityId: session.selectedQualityId,
            bufferingSpeedBytesPerSec: session.bufferingSpeedBytesPerSec,
            playbackCompletedSeq: session.playbackCompletedSeq,
          ),
          callbacks: ZakoPlayerStageCallbacks(
            onTap: notifier.toggleControls,
            onDoubleTapCenter: notifier.handleDoubleTap,
            onSeekBySeconds: notifier.seekBySeconds,
            onLongPressStart: notifier.startLongPressSpeed,
            onLongPressEnd: notifier.stopLongPressSpeed,
            onVerticalDragStart: notifier.beginVerticalAdjust,
            onVerticalDragUpdate: notifier.updateVerticalAdjust,
            onHorizontalDragStart: notifier.beginHorizontalSeek,
            onHorizontalDragUpdate: notifier.updateHorizontalSeek,
            onHorizontalDragEnd: notifier.endHorizontalSeek,
            onBrightnessStep: notifier.stepBrightness,
            onVolumeStep: notifier.stepVolume,
            onTogglePlayPause: notifier.togglePlayPause,
            onPointerHover: notifier.onPointerHover,
            onToggleLock: notifier.toggleLock,
            onRetry: notifier.retryPlayback,
            onBack: _exitPlayer,
            onCycleAspectRatio: notifier.cycleAspectRatio,
            onBeginScrub: notifier.beginScrub,
            onCommitScrub: notifier.commitScrub,
            onSelectSpeed: notifier.setPlaybackSpeed,
            onSelectQuality: notifier.selectQuality,
            onSelectPlaylistEntry: (entry) {
              if (entry.id == _activeVideoId) return;
              final completed = ref.read(completedDownloadsProvider);
              _switchToNeighbor(
                PlaybackQueueItem(
                  videoId: entry.id,
                  localPath: completed[entry.id]?.savePath ?? '',
                ),
                session,
              );
            },
            onToggleFullscreen: _exitPlayer,
            onMoreAction: (action) =>
                _handleMoreMenu(notifier, session, action, video),
            onCancelAutoHide: notifier.cancelControlsAutoHide,
            onScheduleAutoHide: notifier.scheduleControlsAutoHide,
            onSkipPrevious: neighbors.previous == null
                ? null
                : () => _switchToNeighbor(neighbors.previous!, session),
            onSkipNext: neighbors.next == null
                ? null
                : () => _switchToNeighbor(neighbors.next!, session),
            onRotateOrientation: windowBridge.supportsScreenOrientation
                ? _toggleScreenOrientation
                : null,
            onEscapePressed: _exitPlayer,
          ),
        ),
      ),
    );
  }
}
