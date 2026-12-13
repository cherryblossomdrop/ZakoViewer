import 'dart:async' show unawaited;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../core/platform/platform_window_bridge.dart';
import '../../../../core/player/player_api.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_tokens.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/player_gesture_surface.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/player_session_notifier.dart';
import 'player_controls_and_hud.dart';
import 'player_dialogs.dart';
import 'player_gesture_hud.dart';
import 'player_viewport.dart';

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
  late String _activeVideoId;
  late String _activeLocalPath;
  late bool _activeForceOnline;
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
    unawaited(_windowBridge.setPreferredScreenOrientation(target));
  }

  void _restorePortraitOnExit() {
    if (_restoredOrientationOnExit || !_windowBridge.supportsScreenOrientation) {
      return;
    }
    _restoredOrientationOnExit = true;
    _activeOrientationMode = ScreenOrientationMode.portrait;
    unawaited(
      _windowBridge.setPreferredScreenOrientation(ScreenOrientationMode.portrait),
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
    final hasHandoff = widget.initialSeconds != null ||
        (widget.initialCdnNode?.trim().isNotEmpty ?? false) ||
        widget.initialSpeed != null ||
        widget.initialAspectIndex != null ||
        widget.initialPlaying != null;
    Future.microtask(() {
      if (!mounted) return;
      _fullscreenNotifier.setFullscreen(true);
      final notifier = ref.read(playerSessionProvider(_sessionArgs).notifier);
      if (hasHandoff) {
        notifier.applyInitialHandoff(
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
    Future.microtask(() => _fullscreenNotifier.setFullscreen(false));
    _restorePortraitOnExit();
    super.dispose();
  }

  void _exitPlayer() {
    final session = ref.read(playerSessionProvider(_sessionArgs));
    ref.read(playerSessionProvider(_sessionArgs).notifier).releaseForDetailReturn();
    _restorePortraitOnExit();
    final payload = PlayerFullscreenReturnPayload(
      videoId: _activeVideoId,
      seconds: session.currentSeconds,
      speed: session.playbackSpeed,
      aspectIndex: session.aspectIndex,
      selectedCdnNode: session.selectedCdnNode ?? session.activeNodeLabel,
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
    await _windowBridge.setPreferredScreenOrientation(nextMode);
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
      nextNotifier.applyInitialHandoff(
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

  Future<void> _openCdnDialog(
    PlayerSessionNotifier notifier,
    PlayerSessionState session,
    VideoItem? video,
  ) async {
    notifier.cancelControlsAutoHide();
    final sourceId = resolveVideoSourceId(
      video,
      videoId: _activeVideoId,
      fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
    );
    final selected = await showCdnNodeSelectorDialog(
      context: context,
      ref: ref,
      isLocalPlayback: session.isLocalPlayback,
      candidateLines: PlaybackSourceCoordinator.collectCandidateLines(video),
      currentSelectedNode: session.selectedCdnNode ?? session.activeNodeLabel,
      sourceId: sourceId,
    );
    if (selected != null && mounted) {
      notifier.selectCdnNode(selected);
      ZakoToast.show(context, '已切换线路: $selected');
    }
    notifier.scheduleControlsAutoHide();
  }

  Future<void> _openSpeedDialog(
    PlayerSessionNotifier notifier,
    double currentSpeed,
  ) async {
    notifier.cancelControlsAutoHide();
    final next = await showPlaybackSpeedDialog(
      context: context,
      currentSpeed: currentSpeed,
    );
    if (next != null && mounted) {
      notifier.setPlaybackSpeed(next);
      ZakoToast.show(context, '已切换倍速: ${next}x');
    } else {
      notifier.scheduleControlsAutoHide();
    }
  }

  Future<void> _handleMoreMenu(
    PlayerSessionNotifier notifier,
    PlayerSessionState session,
    String action,
    VideoItem? video,
  ) async {
    notifier.cancelControlsAutoHide();
    try {
      switch (action) {
        case 'favorite':
          final folders = ref.read(favoritesStoreProvider).folders;
          final folderId = await showFolderTreeDialog(
            context: context,
            folders: folders,
            onCreateFolder: (name, parentId) async => ref
                .read(favoritesStoreProvider.notifier)
                .createFolder(name, parentId: parentId),
          );
          if (folderId != null && mounted) {
            ref
                .read(favoritesStoreProvider.notifier)
                .addVideoToFolder(_activeVideoId, folderId);
            ZakoToast.show(context, '已加入收藏夹');
          }
        case 'watch_later':
          if (video != null) {
            ref.read(watchLaterStoreProvider.notifier).add(video);
            ZakoToast.show(context, '已加入稍后再看');
          }
        case 'detail':
          context.push('/video/$_activeVideoId');
        case 'external':
          await launchExternalVideoPlayer(
            context: context,
            ref: ref,
            videoId: _activeVideoId,
            video: video,
            localPath: _activeLocalPath,
            forceOnline: _activeForceOnline,
            selectedCdnNode: session.selectedCdnNode ?? session.activeNodeLabel,
          );
        case 'cdn_speed_test':
          final lines = PlaybackSourceCoordinator.collectCandidateLines(video);
          final sourceId = resolveVideoSourceId(
            video,
            videoId: _activeVideoId,
            fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
          );
          if (lines.isEmpty) {
            ZakoToast.show(context, '当前视频暂无可测速在线线路');
          } else {
            ZakoToast.show(context, '正在测速选线...');
            final best = await ref.read(cdnProbeProvider.notifier).runSpeedTest(
              isLocalPlayback: session.isLocalPlayback,
              candidateLines: lines,
              sourceId: sourceId,
            );
            if (best != null && mounted) {
              notifier.selectCdnNode(best);
              ZakoToast.show(context, '已优选最快线路: $best');
            }
          }
        case 'cdn_select':
          await _openCdnDialog(notifier, session, video);
          return;
        case 'engine':
          await showPlayerEngineDialog(context: context, ref: ref);
        case 'hwdec':
          await showPlayerHwDecDialog(context: context, ref: ref);
      }
    } finally {
      if (mounted) notifier.scheduleControlsAutoHide();
    }
  }

  double _viewportAspectRatio(
    int aspectIndex,
    BoxConstraints constraints,
    double naturalAspectRatio,
  ) =>
      switch (aspectIndex) {
        0 => naturalAspectRatio,
        1 => constraints.maxWidth /
            (constraints.maxHeight > 0 ? constraints.maxHeight : 1),
        2 => 16.0 / 9.0,
        _ => 4.0 / 3.0,
      };

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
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

    final liveMode = ref.watch(liveNetworkModeProvider);
    final coverBlur = ref.watch(coverBlurEnabledProvider);
    final windowBridge = ref.watch(windowBridgeProvider);
    final neighbors = ref.watch(playbackNeighborsProvider(_activeVideoId));
    final video = ref.watch(videosByIdProvider)[_activeVideoId] ??
        (liveMode ? null : ref.watch(catalogVideosProvider).firstOrNull);
    final videoSourceId = resolveVideoSourceId(
      video,
      videoId: _activeVideoId,
      fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
    );
    final (defaultEngine, preferredCdnNode, hwDecMode, swipeBrightnessVolume) =
        ref.watch(
          settingsProvider.select(
            (s) => (
              s.defaultEngine,
              s.preferredNodeForSource(videoSourceId),
              s.hwDecMode,
              s.swipeBrightnessVolume,
            ),
          ),
        );
    final isCdnTesting = ref.watch(cdnProbeProvider.select((p) => p.isTesting));

    final activeNode = session.activeNodeLabel ?? preferredCdnNode;
    final sourceBadge = session.isLocalPlayback
        ? '本地缓存 · $defaultEngine'
        : '在线线路 · $activeNode · $hwDecMode';
    final moreMenuItems = buildPlayerMoreMenuItems(
      icons: icons,
      isCdnTesting: isCdnTesting,
      defaultEngine: defaultEngine,
      hwDecMode: hwDecMode,
      isLocalPlayback: session.isLocalPlayback,
      includeVideoDetail: true,
    );
    final showStatusOverlay =
        session.isVipLocked || session.playbackError != null;
    final showTopBar =
        showStatusOverlay || (session.showControls && !session.isLocked);
    final showBottomControls =
        !showStatusOverlay && session.showControls && !session.isLocked;
    final opaqueBlack = tokens.badgeBgColor.withValues(alpha: 1.0);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exitPlayer();
      },
      child: Scaffold(
        backgroundColor: opaqueBlack,
        body: LayoutBuilder(
        builder: (_, constraints) {
          return PlayerGestureSurface(
            isLocked: session.isLocked,
            swipeBrightnessVolumeEnabled: swipeBrightnessVolume,
            autofocus: true,
            onTap: notifier.toggleControls,
            onDoubleTapLeft: () => notifier.seekBySeconds(-10.0),
            onDoubleTapCenter: notifier.handleDoubleTap,
            onDoubleTapRight: () => notifier.seekBySeconds(10.0),
            onMouseDoubleClick: () {
              if (!session.isLocked) _exitPlayer();
            },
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
            onSeekStepSeconds: notifier.seekBySeconds,
            onPointerHover: notifier.onPointerHover,
            onEscapePressed: _exitPlayer,
            videoChild: PlayerViewportCanvas(
              aspectRatio: _viewportAspectRatio(
                session.aspectIndex,
                constraints,
                session.videoAspectRatio,
              ),
              fillViewport: session.aspectIndex == 1,
              brightness: session.brightness,
              isPlaying: session.isPlaying,
              videoId: _activeVideoId,
              video: video,
              isLocalPlayback: session.isLocalPlayback,
              localPath: _activeLocalPath,
              opaqueBlack: opaqueBlack,
              softwareBrightnessVeil: session.softwareBrightnessVeil,
              videoController: notifier.videoController,
              fit: playerBoxFitForAspect(session.aspectIndex),
              isBuffering: session.isBuffering,
              coverUrl: video?.coverUrl ?? '',
              coverBlurEnabled: coverBlur,
              isVipLocked: session.isVipLocked,
              vipUnlockDays: video?.vipUnlockDays,
              playbackError: session.playbackError,
              onRetry: notifier.retryPlayback,
              reserveTopBarSpace: true,
              useSafeArea: true,
            ),
            hudChild: session.hud == null
                ? null
                : GestureHudOverlay(
                    key: ValueKey(session.hud!.kind),
                    kind: session.hud!.kind,
                    icon: playerHudIconFor(
                      icons,
                      session.hud!.kind,
                      session.isPlaying,
                    ),
                    label: session.hud!.label,
                    progress: session.hud!.progress,
                    topBarVisible: showTopBar,
                    useSafeArea: true,
                  ),
            overlayChild: Stack(
              fit: StackFit.expand,
              children: [
                if (!showStatusOverlay)
                  AnimatedOpacity(
                    opacity: session.showControls ? 1.0 : 0.0,
                    duration: AppMotion.fast,
                    child: IgnorePointer(
                      ignoring: !session.showControls,
                      child: PlayerLockOverlayButton(
                        isLocked: session.isLocked,
                        onToggleLock: notifier.toggleLock,
                      ),
                    ),
                  ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AnimatedOpacity(
                    opacity: showTopBar ? 1.0 : 0.0,
                    duration: AppMotion.fast,
                    child: IgnorePointer(
                      ignoring: !showTopBar,
                      child: PlayerTopBar(
                        title: video?.title ?? '正在播放',
                        sourceBadge: sourceBadge,
                        aspectRatioLabel: session.aspectLabel,
                        isLocalPlayback: session.isLocalPlayback,
                        onBack: _exitPlayer,
                        onCycleAspectRatio: () => ZakoToast.show(
                          context,
                          '画面比例: ${notifier.cycleAspectRatio()}',
                        ),
                        moreMenuItems: moreMenuItems,
                        onMoreAction: (action) => _handleMoreMenu(
                          notifier,
                          session,
                          action,
                          video,
                        ),
                        onMenuOpened: notifier.cancelControlsAutoHide,
                        onMenuClosed: notifier.scheduleControlsAutoHide,
                      ),
                    ),
                  ),
                ),
                if (!showStatusOverlay)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: AnimatedOpacity(
                      opacity: showBottomControls ? 1.0 : 0.0,
                      duration: AppMotion.fast,
                      child: IgnorePointer(
                        ignoring: !showBottomControls,
                        child: PlayerBottomControls(
                          progress: session.progress,
                          bufferedProgress: session.bufferedProgress,
                          isPlaying: session.isPlaying,
                          currentLabel: session.formattedCurrent,
                          durationLabel: session.formattedDurationLabel(video?.duration ?? ''),
                          speed: session.playbackSpeed,
                          onTogglePlayPause: notifier.togglePlayPause,
                          onSeekChanged: (ratio) {
                            if (session.totalSeconds <= 0) return;
                            final sec = ratio * session.totalSeconds;
                            session.scrubSeconds == null
                                ? notifier.beginScrub(sec)
                                : notifier.updateScrub(sec);
                          },
                          onSeekEnd: (ratio) {
                            if (session.totalSeconds <= 0) return;
                            notifier.commitScrub(ratio * session.totalSeconds);
                          },
                          onOpenSpeedDialog: () =>
                              _openSpeedDialog(notifier, session.playbackSpeed),
                          onToggleFullscreen: _exitPlayer,
                          onSkipPrevious: neighbors.previous == null
                              ? null
                              : () => _switchToNeighbor(
                                    neighbors.previous!,
                                    session,
                                  ),
                          onSkipNext: neighbors.next == null
                              ? null
                              : () => _switchToNeighbor(
                                    neighbors.next!,
                                    session,
                                  ),
                          onRotateOrientation:
                              windowBridge.supportsScreenOrientation
                                  ? _toggleScreenOrientation
                                  : null,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
      ),
    );
  }
}
