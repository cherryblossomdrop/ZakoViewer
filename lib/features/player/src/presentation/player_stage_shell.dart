import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart' show StreamQualityOption;
import '../../../../shared/widgets/player_gesture_surface.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'player_controls_and_hud.dart';
import 'player_dialogs.dart';
import 'player_gesture_hud.dart';
import 'player_more_menu.dart';
import 'player_playlist_sheet.dart';
import 'player_viewport.dart';
import 'playlist_batch_download_dialog.dart';

/// Immutable presentation snapshot consumed by [ZakoPlayerStage].
@immutable
class ZakoPlayerStageData {
  const ZakoPlayerStageData({
    required this.videoId,
    required this.video,
    required this.title,
    this.localPath = '',
    required this.isLocalPlayback,
    this.activeNodeLabel,
    required this.videoController,
    required this.isPlaying,
    required this.isBuffering,
    required this.isLocked,
    required this.showControls,
    required this.aspectIndex,
    required this.aspectLabel,
    required this.videoAspectRatio,
    required this.speed,
    required this.brightness,
    required this.softwareBrightnessVeil,
    required this.totalSeconds,
    required this.progress,
    required this.bufferedProgress,
    required this.currentLabel,
    required this.durationLabel,
    this.hud,
    this.accessLock,
    this.playbackError,
    this.availableQualities = const [],
    this.selectedQualityId,
    this.bufferingSpeedBytesPerSec,
    this.playbackCompletedSeq = 0,
  });

  final String videoId;
  final VideoItem? video;
  final String title;
  final String localPath;
  final bool isLocalPlayback;
  final String? activeNodeLabel;
  final PlayerVideoHandle? videoController;
  final bool isPlaying;
  final bool isBuffering;
  final bool isLocked;
  final bool showControls;
  final int aspectIndex;
  final String aspectLabel;
  final double videoAspectRatio;
  final double speed;
  final double brightness;
  final bool softwareBrightnessVeil;
  final double totalSeconds;
  final double progress;
  final double bufferedProgress;
  final String currentLabel;
  final String durationLabel;
  final PlayerHudState? hud;
  final MediaAccessLock? accessLock;
  final String? playbackError;
  final List<StreamQualityOption> availableQualities;
  final String? selectedQualityId;
  final int? bufferingSpeedBytesPerSec;
  final int playbackCompletedSeq;
}

/// Callback bundle wiring gestures, bars, and overlay controls to [ZakoPlayerStage].
@immutable
class ZakoPlayerStageCallbacks {
  const ZakoPlayerStageCallbacks({
    required this.onTap,
    required this.onDoubleTapCenter,
    required this.onSeekBySeconds,
    required this.onLongPressStart,
    required this.onLongPressEnd,
    required this.onVerticalDragStart,
    required this.onVerticalDragUpdate,
    required this.onHorizontalDragStart,
    required this.onHorizontalDragUpdate,
    required this.onHorizontalDragEnd,
    required this.onBrightnessStep,
    required this.onVolumeStep,
    required this.onTogglePlayPause,
    required this.onPointerHover,
    required this.onToggleLock,
    required this.onRetry,
    required this.onBack,
    required this.onCycleAspectRatio,
    required this.onBeginScrub,
    required this.onCommitScrub,
    required this.onSelectSpeed,
    required this.onToggleFullscreen,
    required this.onMoreAction,
    required this.onCancelAutoHide,
    required this.onScheduleAutoHide,
    this.onSkipPrevious,
    this.onSkipNext,
    this.onRotateOrientation,
    this.onEscapePressed,
    this.onMouseDoubleClick,
    this.onSelectQuality,
    this.onSelectPlaylistEntry,
  });

  final VoidCallback onTap;
  final VoidCallback onDoubleTapCenter;
  final ValueChanged<double> onSeekBySeconds;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;
  final ValueChanged<bool> onVerticalDragStart;
  final void Function(double deltaPx, double viewportHeight) onVerticalDragUpdate;
  final VoidCallback onHorizontalDragStart;
  final void Function(double deltaPx, double viewportWidth) onHorizontalDragUpdate;
  final VoidCallback onHorizontalDragEnd;
  final ValueChanged<double> onBrightnessStep;
  final ValueChanged<double> onVolumeStep;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onPointerHover;
  final VoidCallback onToggleLock;
  final VoidCallback onRetry;
  final VoidCallback onBack;
  final String Function() onCycleAspectRatio;
  final ValueChanged<double> onBeginScrub;
  final ValueChanged<double> onCommitScrub;
  final ValueChanged<double> onSelectSpeed;
  final VoidCallback onToggleFullscreen;
  final ValueChanged<String> onMoreAction;
  final VoidCallback onCancelAutoHide;
  final VoidCallback onScheduleAutoHide;
  final VoidCallback? onSkipPrevious;
  final VoidCallback? onSkipNext;
  final VoidCallback? onRotateOrientation;
  final VoidCallback? onEscapePressed;
  final VoidCallback? onMouseDoubleClick;
  final ValueChanged<String>? onSelectQuality;
  final ValueChanged<VideoPlaylistEntry>? onSelectPlaylistEntry;
}

/// Unified video playback stage shared by inline detail & fullscreen players.
class ZakoPlayerStage extends ConsumerWidget {
  const ZakoPlayerStage({
    super.key,
    required this.data,
    required this.callbacks,
    this.isFullscreen = false,
    this.useSafeArea,
    this.autofocus,
    this.includeVideoDetailAction = false,
    this.extraMoreMenuItems = const [],
    this.extraOverlay,
  });

  final ZakoPlayerStageData data;
  final ZakoPlayerStageCallbacks callbacks;
  final bool isFullscreen;
  final bool? useSafeArea;
  final bool? autofocus;
  final bool includeVideoDetailAction;
  final List<PlayerMoreMenuItem> extraMoreMenuItems;
  final Widget? extraOverlay;

  Future<void> _openSpeedDialog(BuildContext context) async {
    callbacks.onCancelAutoHide();
    final next = await showPlaybackSpeedDialog(
      context: context,
      currentSpeed: data.speed,
    );
    if (next != null && context.mounted) {
      callbacks.onSelectSpeed(next);
      ZakoToast.show(context, '已切换倍速: ${next}x');
    } else if (context.mounted) {
      callbacks.onScheduleAutoHide();
    }
  }

  Future<void> _openQualityDialog(BuildContext context) async {
    if (data.availableQualities.length <= 1 || callbacks.onSelectQuality == null) {
      return;
    }
    callbacks.onCancelAutoHide();
    final nextId = await showStreamQualityDialog(
      context: context,
      qualities: data.availableQualities,
      selectedQualityId: data.selectedQualityId,
    );
    if (!context.mounted) return;
    if (nextId != null) {
      callbacks.onSelectQuality!(nextId);
    }
    callbacks.onScheduleAutoHide();
  }

  Future<void> _openPlaylistSheet(
    BuildContext context,
    WidgetRef ref,
    VideoPlaylist playlist,
  ) async {
    if (!playlist.hasMultiple || callbacks.onSelectPlaylistEntry == null) {
      return;
    }
    callbacks.onCancelAutoHide();
    final parentVideo = data.video;
    final chosen = await showPlayerPlaylistSheet(
      context: context,
      playlist: playlist,
      currentVideoId: data.videoId,
      onBatchDownload: parentVideo == null
          ? null
          : () => showPlaylistBatchDownloadDialog(
              context: context,
              ref: ref,
              playlist: playlist,
              parentVideo: parentVideo,
              qualityLabels: [
                for (final q in data.availableQualities)
                  if (!q.isAuto) q.label,
              ],
            ),
    );
    if (!context.mounted) return;
    if (chosen != null) {
      callbacks.onSelectPlaylistEntry!(chosen);
    } else {
      callbacks.onScheduleAutoHide();
    }
  }

  double _resolveViewportAspectRatio(BoxConstraints constraints) =>
      switch (data.aspectIndex) {
        0 => data.videoAspectRatio,
        1 => constraints.maxHeight > 0
            ? constraints.maxWidth / constraints.maxHeight
            : (16.0 / 9.0),
        3 => 4.0 / 3.0,
        _ => 16.0 / 9.0,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final coverBlur = ref.watch(coverBlurEnabledProvider);
    final videoSourceId = resolveVideoSourceId(
      data.video,
      videoId: data.videoId,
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

    final activeNode = data.activeNodeLabel ?? preferredCdnNode;
    final playlist = data.video?.playlist;
    final hasPlaylist = playlist != null &&
        playlist.hasMultiple &&
        callbacks.onSelectPlaylistEntry != null;
    final hasMultiQuality = !data.isLocalPlayback &&
        data.availableQualities.length > 1 &&
        callbacks.onSelectQuality != null;
    final activeQualityLabel = hasMultiQuality
        ? (data.availableQualities
                .where((q) => q.id == data.selectedQualityId)
                .firstOrNull
                ?.label ??
            data.availableQualities.first.label)
        : null;
    final sourceBadge = data.isLocalPlayback
        ? '本地缓存 · $defaultEngine'
        : '在线线路 · $activeNode · $hwDecMode';
    final moreMenuItems = <PlayerMoreMenuItem>[
      ...buildPlayerMoreMenuItems(
        icons: icons,
        isCdnTesting: isCdnTesting,
        defaultEngine: defaultEngine,
        hwDecMode: hwDecMode,
        isLocalPlayback: data.isLocalPlayback,
        includeVideoDetail: includeVideoDetailAction,
        activeQualityLabel: activeQualityLabel,
      ),
      ...extraMoreMenuItems,
    ];

    final effectiveUseSafeArea = useSafeArea ?? isFullscreen;
    final effectiveAutofocus = autofocus ?? isFullscreen;
    final showStatusOverlay =
        data.accessLock != null || data.playbackError != null;
    final showTopBar = showStatusOverlay || (data.showControls && !data.isLocked);
    final showBottomControls =
        !showStatusOverlay && data.showControls && !data.isLocked;
    final opaqueBlack = tokens.badgeBgColor.withValues(alpha: 1.0);

    return ColoredBox(
      color: opaqueBlack,
      child: LayoutBuilder(
        builder: (_, constraints) {
          return PlayerGestureSurface(
            isLocked: data.isLocked,
            swipeBrightnessVolumeEnabled: swipeBrightnessVolume,
            autofocus: effectiveAutofocus,
            onTap: callbacks.onTap,
            onDoubleTapLeft: () => callbacks.onSeekBySeconds(-10.0),
            onDoubleTapCenter: callbacks.onDoubleTapCenter,
            onDoubleTapRight: () => callbacks.onSeekBySeconds(10.0),
            onMouseDoubleClick: callbacks.onMouseDoubleClick ??
                () {
                  if (!data.isLocked) callbacks.onToggleFullscreen();
                },
            onLongPressStart: callbacks.onLongPressStart,
            onLongPressEnd: callbacks.onLongPressEnd,
            onVerticalDragStart: callbacks.onVerticalDragStart,
            onVerticalDragUpdate: callbacks.onVerticalDragUpdate,
            onHorizontalDragStart: callbacks.onHorizontalDragStart,
            onHorizontalDragUpdate: callbacks.onHorizontalDragUpdate,
            onHorizontalDragEnd: callbacks.onHorizontalDragEnd,
            onBrightnessStep: callbacks.onBrightnessStep,
            onVolumeStep: callbacks.onVolumeStep,
            onTogglePlayPause: callbacks.onTogglePlayPause,
            onSeekStepSeconds: callbacks.onSeekBySeconds,
            onPointerHover: callbacks.onPointerHover,
            onEscapePressed: callbacks.onEscapePressed,
            videoChild: PlayerViewportCanvas(
              aspectRatio: _resolveViewportAspectRatio(constraints),
              fillViewport: data.aspectIndex == 1,
              brightness: data.brightness,
              isPlaying: data.isPlaying,
              videoId: data.videoId,
              video: data.video,
              isLocalPlayback: data.isLocalPlayback,
              localPath: data.localPath,
              opaqueBlack: opaqueBlack,
              softwareBrightnessVeil: data.softwareBrightnessVeil,
              videoController: data.videoController,
              fit: playerBoxFitForAspect(data.aspectIndex),
              isBuffering: data.isBuffering,
              bufferingSpeedBytesPerSec: data.bufferingSpeedBytesPerSec,
              coverUrl: data.video?.coverUrl ?? '',
              coverBlurEnabled: coverBlur,
              accessLock: data.accessLock,
              playbackError: data.playbackError,
              onRetry: callbacks.onRetry,
              reserveTopBarSpace: true,
              useSafeArea: effectiveUseSafeArea,
            ),
            hudChild: data.hud == null
                ? null
                : GestureHudOverlay(
                    key: ValueKey(data.hud!.kind),
                    kind: data.hud!.kind,
                    icon: playerHudIconFor(
                      icons,
                      data.hud!.kind,
                      data.isPlaying,
                    ),
                    label: data.hud!.label,
                    progress: data.hud!.progress,
                    topBarVisible: showTopBar,
                    useSafeArea: effectiveUseSafeArea,
                  ),
            overlayChild: Stack(
              fit: StackFit.expand,
              children: [
                if (!showStatusOverlay)
                  AnimatedOpacity(
                    opacity: data.showControls ? 1.0 : 0.0,
                    duration: AppMotion.fast,
                    child: IgnorePointer(
                      ignoring: !data.showControls,
                      child: PlayerLockOverlayButton(
                        isLocked: data.isLocked,
                        onToggleLock: callbacks.onToggleLock,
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
                        title: data.title,
                        sourceBadge: sourceBadge,
                        aspectRatioLabel: data.aspectLabel,
                        isLocalPlayback: data.isLocalPlayback,
                        isFullscreen: isFullscreen,
                        useSafeArea: effectiveUseSafeArea,
                        onBack: callbacks.onBack,
                        onCycleAspectRatio: () => ZakoToast.show(
                          context,
                          '画面比例: ${callbacks.onCycleAspectRatio()}',
                        ),
                        moreMenuItems: moreMenuItems,
                        onMoreAction: callbacks.onMoreAction,
                        onMenuOpened: callbacks.onCancelAutoHide,
                        onMenuClosed: callbacks.onScheduleAutoHide,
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
                          progress: data.progress,
                          bufferedProgress: data.bufferedProgress,
                          isPlaying: data.isPlaying,
                          currentLabel: data.currentLabel,
                          durationLabel: data.durationLabel,
                          speed: data.speed,
                          qualityLabel: activeQualityLabel,
                          onOpenQualityDialog: hasMultiQuality
                              ? () => _openQualityDialog(context)
                              : null,
                          onOpenPlaylist: hasPlaylist
                              ? () => _openPlaylistSheet(context, ref, playlist)
                              : null,
                          isFullscreen: isFullscreen,
                          useSafeArea: effectiveUseSafeArea,
                          onTogglePlayPause: callbacks.onTogglePlayPause,
                          onSeekChanged: (ratio) {
                            if (data.totalSeconds <= 0) return;
                            callbacks.onBeginScrub(ratio * data.totalSeconds);
                          },
                          onSeekEnd: (ratio) {
                            if (data.totalSeconds <= 0) return;
                            callbacks.onCommitScrub(ratio * data.totalSeconds);
                          },
                          onOpenSpeedDialog: () => _openSpeedDialog(context),
                          onToggleFullscreen: callbacks.onToggleFullscreen,
                          onSkipPrevious: callbacks.onSkipPrevious,
                          onSkipNext: callbacks.onSkipNext,
                          onRotateOrientation: callbacks.onRotateOrientation,
                        ),
                      ),
                    ),
                  ),
                if (hasPlaylist && !showStatusOverlay)
                  PlayerAutoNextBanner(
                    videoId: data.videoId,
                    completedSeq: data.playbackCompletedSeq,
                    isPlaying: data.isPlaying,
                    nextEntry: playlist.nextEntryFor(data.videoId),
                    onTriggerNext: callbacks.onSelectPlaylistEntry!,
                  ),
                ?extraOverlay,
              ],
            ),
          );
        },
      ),
    );
  }
}
