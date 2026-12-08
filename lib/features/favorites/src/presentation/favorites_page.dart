import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/player/playback_queue_provider.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../data/models/library_models.dart';
import '../../../../data/models/video_models.dart';
import '../../../../data/repositories/catalog_repository.dart';
import '../../../../data/repositories/library_notifiers.dart';
import '../../../../data/repositories/video_metadata_resolver.dart';
import '../../../../shared/widgets/multi_select_top_bar.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import '../../../news/presentation/msn_bookmarks_and_history.dart';
import '../application/favorites_view_notifier.dart';
import 'favorite_tree_items.dart';
import 'favorites_actions.dart';

/// Thin-shell hierarchical Favorites page backed by [favoritesViewProvider].
class FavoritesPage extends ConsumerWidget {
  const FavoritesPage({super.key});

  Future<void> _createFolder(BuildContext context, WidgetRef ref) async {
    final name = await showFavoriteTextInputDialog(
      context: context,
      title: '新建目录',
      labelText: '收藏夹名称',
      hintText: '输入收藏夹名称',
      confirmLabel: '确认创建',
    );
    if (name == null || !context.mounted) return;
    ref.read(favoritesStoreProvider.notifier).createFolder(name);
    ZakoToast.show(context, '已创建目录「$name」');
  }

  Future<void> _renameFolder(
    BuildContext context,
    WidgetRef ref,
    FavoriteFolder folder,
  ) async {
    final newName = await showFavoriteTextInputDialog(
      context: context,
      title: '重命名目录',
      labelText: '目录名称',
      initialValue: folder.name,
      confirmLabel: '确认保存',
    );
    if (newName == null || !context.mounted) return;
    ref.read(favoritesStoreProvider.notifier).renameFolder(folder.id, newName);
    ZakoToast.show(context, '已重命名目录');
  }

  Future<void> _renameItem(
    BuildContext context,
    WidgetRef ref,
    FavoriteVideo item,
  ) async {
    final newTitle = await showFavoriteTextInputDialog(
      context: context,
      title: '重命名项',
      labelText: '视频标题',
      initialValue: item.customTitle,
      confirmLabel: '确认保存',
    );
    if (newTitle == null || !context.mounted) return;
    ref.read(favoritesStoreProvider.notifier).renameItem(item.id, newTitle);
    ZakoToast.show(context, '已修改收藏名称');
  }

  void _openFavoriteVideo(
    BuildContext context,
    WidgetRef ref,
    FavoriteVideo favItem,
    VideoItem? catalogVideo,
    DownloadTask? completedTask,
  ) {
    final visibleItems = ref.read(favoritesVisibleSliceProvider).items;
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).setVideoIds(
      'favorites',
      visibleItems.map((e) => e.videoId),
      completedDownloads: completed,
    );
    if (catalogVideo != null) {
      ref.read(watchHistoryStoreProvider.notifier).recordWatch(catalogVideo);
    }
    if (completedTask != null) {
      context.push(
        '/player/${favItem.videoId}?localPath=${Uri.encodeComponent(completedTask.savePath)}&forceOnline=false',
      );
    } else {
      context.push('/video/${favItem.videoId}');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(isAppUnlockedProvider)) {
      return const MsnBookmarksView();
    }
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final favState = ref.watch(favoritesStoreProvider);
    final viewState = ref.watch(favoritesViewProvider);
    final viewNotifier = ref.read(favoritesViewProvider.notifier);
    final visibleSlice = ref.watch(favoritesVisibleSliceProvider);
    final directChildCounts = ref.watch(favoritesDirectChildCountsProvider);
    final catalogMap = ref.watch(videosByIdProvider);
    final completedDownloads = ref.watch(completedDownloadsProvider);
    final coverFallbacks = ref.watch(videoCoverFallbackMapProvider);

    final folderMap = {for (final f in favState.folders) f.id: f};
    final subFolders = visibleSlice.folders;
    final visibleItems = visibleSlice.items;
    final isSearching = viewState.searchQuery.trim().isNotEmpty;

    final selectableCount =
        subFolders.where((f) => f.parentId != null).length + visibleItems.length;
    final allSelected = selectableCount > 0 &&
        subFolders
            .where((f) => f.parentId != null)
            .every((f) => viewState.selectedFolderIds.contains(f.id)) &&
        visibleItems.every((i) => viewState.selectedItemIds.contains(i.id));

    void toggleAll() => viewNotifier.toggleSelectAll(
      visibleFolders: subFolders,
      visibleItems: visibleItems,
    );

    final currentFolder = folderMap[favState.currentFolderId];
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return ZakoSelectionEscapeScope(
      selectionMode: viewState.isSelectionMode,
      onExitSelection: viewNotifier.exitSelection,
      child: Column(
        children: [
          if (viewState.isSelectionMode)
            MultiSelectTopBar(
              selectedCount: viewState.selectedCount,
              onExitSelection: viewNotifier.exitSelection,
              allSelected: allSelected,
              onToggleSelectAll: toggleAll,
              onOpenBatchMenu: (anchor) => FavoritesActions.openBatchMenu(
                context: context,
                ref: ref,
                anchor: anchor,
                allSelected: allSelected,
                onToggleSelectAll: toggleAll,
              ),
            )
          else
            ZakoChromeBarSurface(
              showBottomBorder: true,
              colorOverride: tokens.transparent,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    tokens.lg,
                    tokens.sm,
                    tokens.sm,
                    tokens.sm,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              currentFolder?.parentId == null
                                  ? '收藏夹'
                                  : (currentFolder?.name ?? '收藏夹'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          ZakoIconButton(
                            tooltip: '批量多选',
                            onPressed: selectableCount > 0
                                ? viewNotifier.enterSelectionMode
                                : null,
                            icon: icons.batchSelect,
                            iconSize: tokens.iconMd,
                          ),
                          ZakoIconButton(
                            tooltip: '新建目录',
                            onPressed: () => _createFolder(context, ref),
                            icon: icons.createFolder,
                            iconSize: tokens.iconMd,
                          ),
                        ],
                      ),
                      SizedBox(height: tokens.xs),
                      Padding(
                        padding: EdgeInsets.only(right: tokens.sm),
                        child: ZakoSearchBar(
                          value: viewState.searchQuery,
                          placeholder: '搜索当前收藏夹...',
                          onChanged: viewNotifier.setSearchQuery,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: ZakoScrollUnfocusScope(
              child: CustomScrollView(
                scrollCacheExtent: ScrollCacheExtent.pixels(
                  tokens.scrollCacheExtent,
                ),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.only(top: tokens.sm),
                    sliver: SliverToBoxAdapter(
                      child: BreadcrumbBar(
                        breadcrumbs: favState.breadcrumbs,
                        onFolderTap: (folder) =>
                            viewNotifier.navigateToBreadcrumb(folder.id),
                      ),
                    ),
                  ),
                  if (subFolders.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          tokens.lg,
                          tokens.md,
                          tokens.lg,
                          tokens.xs,
                        ),
                        child: Text(
                          '子目录 (${subFolders.length})',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    SliverList.separated(
                      itemCount: subFolders.length,
                      separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
                      itemBuilder: (context, index) {
                        final folder = subFolders[index];
                        return FavoriteFolderTile(
                          folder: folder,
                          childCount: directChildCounts[folder.id] ?? 0,
                          isSelectionMode: viewState.isSelectionMode,
                          isSelected:
                              viewState.selectedFolderIds.contains(folder.id),
                          onTap: () {
                            if (viewState.isSelectionMode) {
                              viewNotifier.toggleFolderSelection(folder.id);
                            } else {
                              viewNotifier.enterFolder(folder.id);
                            }
                          },
                          onContextMenu: (pos) =>
                              FavoritesActions.openFolderMenu(
                            context: context,
                            ref: ref,
                            folder: folder,
                            onEnterSelection: () =>
                                viewNotifier.enterSelectionWithFolder(folder.id),
                            onRename: () => _renameFolder(context, ref, folder),
                            globalPosition: pos,
                          ),
                        );
                      },
                    ),
                  ],
                  if (subFolders.isNotEmpty && visibleItems.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          tokens.lg,
                          tokens.sm + tokens.xs,
                          tokens.lg,
                          tokens.xs,
                        ),
                        child: Divider(color: tokens.borderColor),
                      ),
                    ),
                  if (subFolders.isEmpty && visibleItems.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: tokens.xl * 2),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              icons.folderOpen,
                              size: tokens.iconEmptyState,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            SizedBox(height: tokens.sm),
                            Text(
                              isSearching ? '未匹配到相关收藏视频' : '当前收藏夹为空',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (visibleItems.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          tokens.lg,
                          tokens.sm,
                          tokens.lg,
                          tokens.xs,
                        ),
                        child: Text(
                          isSearching
                              ? '检索结果 (${visibleItems.length})'
                              : '视频列表 (${visibleItems.length})',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    SliverList.separated(
                      itemCount: visibleItems.length,
                      separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
                      itemBuilder: (context, index) {
                        final favItem = visibleItems[index];
                        final video = catalogMap[favItem.videoId];
                        final completedTask =
                            completedDownloads[favItem.videoId];
                        final originFolder = isSearching &&
                                favItem.folderId != favState.currentFolderId
                            ? folderMap[favItem.folderId]?.name
                            : null;
                        final author = VideoMetadataResolver.firstValid(
                          [video?.author, favItem.author, completedTask?.author],
                          sanitizer: VideoMetadataResolver.sanitizeAuthor,
                        );
                        final views = VideoMetadataResolver.firstValid(
                          [
                            video?.viewsLabel,
                            favItem.viewsLabel,
                            completedTask?.viewsLabel,
                          ],
                          sanitizer: VideoMetadataResolver.sanitizeViews,
                        );
                        final sizeLabel =
                            VideoMetadataResolver.resolveVideoSizeLabel(
                          completedTask: completedTask,
                          catalogSizeLabel: video?.sizeLabel,
                        );
                        final cover = VideoMetadataResolver.resolveCoverSource(
                          videoId: favItem.videoId,
                          primaryCoverUrl: favItem.coverUrl,
                          catalogCoverUrl: video?.coverUrl,
                          fallbackCovers: coverFallbacks,
                        );
                        return FavoriteVideoTile(
                          cardData: ZakoVideoCardData(
                            id: favItem.videoId,
                            title: favItem.customTitle,
                            author: author,
                            viewsLabel: views,
                            dateLabel: favItem.addedAt,
                            duration: favItem.duration.isNotEmpty
                                ? favItem.duration
                                : (video?.duration ?? ''),
                            sizeLabel: sizeLabel,
                            category: video?.category ?? '收藏',
                            isLocalCached: completedTask != null,
                            isVipEarlyAccess: video?.isVip ?? favItem.isVip,
                            posterSeed: video?.posterSeed ?? 0,
                            coverUrl: cover.coverUrl,
                            localCoverPath: cover.localCoverPath,
                          ),
                          isSelectionMode: viewState.isSelectionMode,
                          isSelected:
                              viewState.selectedItemIds.contains(favItem.id),
                          folderOriginLabel: originFolder,
                          onTap: () => viewState.isSelectionMode
                              ? viewNotifier.toggleItemSelection(favItem.id)
                              : _openFavoriteVideo(
                                  context,
                                  ref,
                                  favItem,
                                  video,
                                  completedTask,
                                ),
                          onContextMenu: (pos) => FavoritesActions.openItemMenu(
                            context: context,
                            ref: ref,
                            favItem: favItem,
                            video: video,
                            completedTask: completedTask,
                            onEnterSelection: () =>
                                viewNotifier.enterSelectionWithItem(favItem.id),
                            onRename: () => _renameItem(context, ref, favItem),
                            globalPosition: pos,
                          ),
                        );
                      },
                    ),
                  ],
                  SliverPadding(
                    padding: EdgeInsets.only(bottom: bottomInset + tokens.xl),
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
