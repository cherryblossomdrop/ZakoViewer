import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/platform/platform_providers.dart';
import '../../../core/player/playback_source_coordinator.dart';
import '../../../core/share/share_cipher_codec.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../shared/widgets/folder_tree_dialog.dart';
import '../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_controls.dart';
import '../../../shared/widgets/zako_glass_surface.dart';
import '../../../shared/widgets/zako_toast.dart';

/// Video title, VIP badge, 4-column core actions, and clickable metadata tags.
class DetailInfoAndActionsSection extends ConsumerWidget {
  const DetailInfoAndActionsSection({
    super.key,
    required this.video,
  });

  final VideoItem video;

  void _searchTag(BuildContext context, String tag) {
    context.go('/home?q=${Uri.encodeComponent(tag)}');
  }

  Future<void> _launchExternalPlayer(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final resolved = await ref.read(playbackSourceCoordinatorProvider).resolve(
          videoId: video.id,
          forceOnline: false,
          video: video,
          useProxy: false,
        );
    if (!context.mounted) return;
    if (resolved == null) {
      ZakoToast.show(context, '当前视频暂无可播放源');
      return;
    }
    final capabilities = ref.read(platformCapabilitiesBridgeProvider);
    final players = await capabilities.queryExternalPlayers();
    final preferredName = ref.read(settingsProvider).externalPlayerName;
    final matched =
        players.where((p) => p.name == preferredName).firstOrNull;
    final launched = await capabilities.launchExternalPlayer(
      urlOrPath: resolved.uriOrPath,
      playerId: matched?.id,
      title: video.title,
      headers: resolved.headers,
    );
    if (!context.mounted) return;
    ZakoToast.show(
      context,
      launched ? '已唤起外部播放器' : '未检测到可用的外部播放器',
    );
  }

  Future<void> _showShareCipherDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final settings = ref.read(settingsProvider);
    final cipher = ShareCipherCodec.formatShareText(
      videoId: video.id,
      title: video.title,
      sfwCipherShare: settings.sfwCipherShare,
      shareIncludeTitle: settings.shareIncludeTitle,
    );

    final copied = await showDialog<bool>(
      context: context,
      barrierColor: tokens.overlayScrimColor,
      builder: (dialogContext) => ZakoDialogShell(
        icon: icons.share,
        title: '暗号分享',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '已生成 SFW 汉字隐写暗号，在首页搜索框粘贴即可直达本视频：',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: tokens.md),
            ZakoGlassSurface(
              padding: EdgeInsets.all(tokens.md),
              borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
              colorOverride: tokens.controlFillColor,
              child: SelectableText(
                cipher,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: tokens.emphasisWeight,
                ),
              ),
            ),
          ],
        ),
        actions: [
          ZakoButton(
            label: '取消操作',
            variant: ZakoButtonVariant.ghost,
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          ZakoButton(
            label: '复制暗号',
            icon: icons.copy,
            variant: ZakoButtonVariant.filled,
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: cipher));
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop(true);
              }
            },
          ),
        ],
      ),
    );

    if (copied == true && context.mounted) {
      ZakoToast.show(context, '已复制分享暗号');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final isFavorited = ref.watch(
      favoritesStoreProvider.select(
        (s) => s.items.any((i) => i.videoId == video.id),
      ),
    );
    final downloadTask = ref.watch(
      downloadsStoreProvider.select(
        (s) => s.tasks.where((t) => t.videoId == video.id).firstOrNull,
      ),
    );
    final isInWatchLater = ref.watch(
      watchLaterStoreProvider.select((list) => list.any((v) => v.id == video.id)),
    );

    final clickableTags = <String>[
      video.author,
      video.company,
      video.series,
      ...video.tags,
    ].where((t) => t.trim().isNotEmpty).toSet().toList();
    final qualitySummary = [
      if (video.resolution.trim().isNotEmpty) video.resolution.trim(),
      if (video.sizeLabel.trim().isNotEmpty) video.sizeLabel.trim(),
      if (video.resolution.trim().isEmpty && video.sizeLabel.trim().isEmpty)
        '在线流媒体',
    ].join(' · ');

    return Padding(
      padding: EdgeInsets.all(tokens.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (video.isVip) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.vipBadgeBg,
                borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.sm,
                  vertical: tokens.xxs,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icons.vip, size: tokens.iconXs, color: tokens.vipBadgeFg),
                    SizedBox(width: tokens.xs),
                    Text(
                      'VIP抢先看',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: tokens.vipBadgeFg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(height: tokens.sm),
          ],
          SelectableText(
            video.title,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: tokens.sm),
          Wrap(
            spacing: tokens.md,
            runSpacing: tokens.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (video.viewsLabel.trim().isNotEmpty)
                Text(
                  '播放 ${video.viewsLabel}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              if (video.publishDate.trim().isNotEmpty)
                Text(
                  '发布 ${video.publishDate}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              if (video.barcode.trim().isNotEmpty)
                ZakoChip(
                  avatarIcon: icons.copy,
                  label: '番号 ${video.barcode}',
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: video.barcode));
                    if (context.mounted) {
                      ZakoToast.show(context, '已复制番号 ${video.barcode}');
                    }
                  },
                ),
              ZakoChip(
                avatarIcon: icons.externalApp,
                label: '外部播放',
                onTap: () => _launchExternalPlayer(context, ref),
              ),
            ],
          ),
          SizedBox(height: tokens.md),
          // 4-column core action row (4-char labels)
          Row(
            children: [
              Expanded(
                child: _CoreActionButton(
                  icon: isFavorited ? icons.favoritesSelected : icons.addToFavorite,
                  label: '加入收藏',
                  active: isFavorited,
                  onTap: () async {
                    final folderId = await showFolderTreeDialog(
                      context: context,
                      folders: ref.read(favoritesStoreProvider).folders,
                      onCreateFolder: (name, parentId) async {
                        return ref
                            .read(favoritesStoreProvider.notifier)
                            .createFolder(name, parentId: parentId);
                      },
                    );
                    if (folderId != null && context.mounted) {
                      ref
                          .read(favoritesStoreProvider.notifier)
                          .addVideoToFolder(video.id, folderId);
                      ZakoToast.show(context, '已加入收藏夹');
                    }
                  },
                ),
              ),
              SizedBox(width: tokens.sm),
              Expanded(
                child: _CoreActionButton(
                  icon: icons.download,
                  label: '离线下载',
                  active: downloadTask != null,
                  onTap: () {
                    if (downloadTask != null) {
                      ZakoToast.show(
                        context,
                        downloadTask.isCompleted ? '该视频已下载完成' : '视频正在下载队列中',
                      );
                    } else {
                      ref.read(downloadsStoreProvider.notifier).addDownload(video);
                      ZakoToast.show(context, '已加入下载队列');
                    }
                  },
                ),
              ),
              SizedBox(width: tokens.sm),
              Expanded(
                child: _CoreActionButton(
                  icon: icons.watchLater,
                  label: '稍后再看',
                  active: isInWatchLater,
                  onTap: () {
                    if (isInWatchLater) {
                      ref
                          .read(watchLaterStoreProvider.notifier)
                          .removeBatch({video.id});
                      ZakoToast.show(context, '已移出稍后再看');
                    } else {
                      ref.read(watchLaterStoreProvider.notifier).add(video);
                      ZakoToast.show(context, '已加入稍后再看');
                    }
                  },
                ),
              ),
              SizedBox(width: tokens.sm),
              Expanded(
                child: _CoreActionButton(
                  icon: icons.share,
                  label: '暗号分享',
                  active: false,
                  onTap: () => _showShareCipherDialog(context, ref),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.lg),
          SizedBox(
            width: double.infinity,
            child: ZakoGlassSurface(
              padding: EdgeInsets.all(tokens.md),
              borderRadius: BorderRadius.circular(tokens.cardRadius),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '画质与体积: $qualitySummary',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(height: tokens.sm),
                  Wrap(
                    spacing: tokens.sm,
                    runSpacing: tokens.xs,
                    children: [
                      for (final tag in clickableTags)
                        ZakoChip(
                          label: tag,
                          onTap: () => _searchTag(context, tag),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CoreActionButton extends StatelessWidget {
  const _CoreActionButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      selected: active,
      backgroundColor:
          active ? colorScheme.primaryContainer : tokens.controlFillColor,
      borderColor: active ? colorScheme.primary : tokens.borderColor,
      borderWidth: tokens.borderWidth,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.xs,
        vertical: tokens.intermediate,
      ),
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: tokens.iconMd,
            color: active
                ? colorScheme.onPrimaryContainer
                : colorScheme.onSurfaceVariant,
          ),
          SizedBox(height: tokens.xs),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: active
                  ? colorScheme.onPrimaryContainer
                  : colorScheme.onSurface,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
