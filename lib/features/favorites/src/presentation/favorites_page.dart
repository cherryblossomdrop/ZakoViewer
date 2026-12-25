import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/multi_select_top_bar.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_empty_state.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import 'package:zako_viewer/features/news/news_api.dart';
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
    final historyTarget = catalogVideo ??
        VideoItem(
          id: favItem.videoId,
          title: favItem.customTitle.isNotEmpty
              ? favItem.customTitle
              : favItem.videoId,
          subtitle: favItem.author,
          badges: favItem.viewsLabel.isNotEmpty
              ? [favItem.viewsLabel]
              : const [],
          publishDate: favItem.addedAt,
          duration: favItem.duration,
          accessLock: favItem.isVip
              ? const MediaAccessLock(
                  badge: '受限',
                  title: '当前内容受限，暂不可播放',
                )
              : null,
          posterSeed: favItem.videoId.hashCode.abs() % 5,
          coverUrl: favItem.coverUrl,
          sourceId:
              ref
                  .read(dataSourceRegistryProvider)
                  .resolveSourceForVideoId(favItem.videoId)
                  ?.id ??
              '',
        );
    ref.read(watchHistoryStoreProvider.notifier).recordWatch(historyTarget);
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
    if (ref.watch(activeContentSourceKindProvider) ==
        ActiveContentSourceKind.article) {
      return const MsnBookmarksView();
    }
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final favState = ref.watch(favoritesStoreProvider);
    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
    final viewState = ref.watch(favoritesViewProvider);
    final viewNotifier = ref.read(favoritesViewProvider.notifier);
    final visibleSlice = ref.watch(favoritesVisibleSliceProvider);
    final directChildCounts = ref.watch(favoritesDirectChildCountsProvider);
    final catalogMap = ref.watch(videosByIdProvider);
    final completedDownloads = ref.watch(completedDownloadsProvider);
    final coverFallbacks = ref.watch(videoCoverFallbackMapProvider);
    final dataSourceRegistry = ref.watch(dataSourceRegistryProvider);

    final folderMap = {for (final f in favState.folders) f.id: f};
    final effectiveFolderId = resolveVisibleFavoriteFolderId(
      currentFolderId: favState.currentFolderId,
      folders: favState.folders,
      sfwOnly: sfwOnly,
    );
    final visibleBreadcrumbs = <FavoriteFolder>[];
    {
      String? cursor = effectiveFolderId;
      var guard = 0;
      while (cursor != null && folderMap.containsKey(cursor) && guard < 32) {
        final folder = folderMap[cursor]!;
        visibleBreadcrumbs.insert(0, folder);
        cursor = folder.parentId;
        guard++;
      }
    }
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

    final currentFolder = folderMap[effectiveFolderId];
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
              enableBlur: false,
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
                        breadcrumbs: visibleBreadcrumbs,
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
                          showNsfwBadge: !sfwOnly && folder.isNsfw,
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
                      child: ZakoEmptyState(
                        icon: icons.folderOpen,
                        iconColor: colorScheme.onSurfaceVariant,
                        message: isSearching ? '未匹配到相关收藏视频' : '当前收藏夹为空',
                        padding: EdgeInsets.symmetric(vertical: tokens.xl * 2),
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
                                favItem.folderId != effectiveFolderId
                            ? folderMap[favItem.folderId]?.name
                            : null;
                        final meta = VideoMetadataResolver.resolveCardMetadata(
                          videoId: favItem.videoId,
                          primaryAuthor: favItem.author,
                          primaryViewsLabel: favItem.viewsLabel,
                          primaryCoverUrl: favItem.coverUrl,
                          catalogVideo: video,
                          completedTask: completedTask,
                          fallbackCovers: coverFallbacks,
                        );
                        // Cross-source list: pass the item's real owning
                        // source so cover headers never borrow the active
                        // source's Referer/Origin.
                        final catalogSourceId = video?.sourceId.trim() ?? '';
                        final resolvedSourceId = catalogSourceId.isNotEmpty
                            ? catalogSourceId
                            : dataSourceRegistry
                                      .resolveSourceForVideoId(favItem.videoId)
                                      ?.id ??
                                  '';
                        return FavoriteVideoTile(
                          cardData: ZakoVideoCardData(
                            id: favItem.videoId,
                            title: favItem.customTitle,
                            author: meta.author,
                            viewsLabel: meta.viewsLabel,
                            dateLabel: favItem.addedAt,
                            duration: favItem.duration.isNotEmpty
                                ? favItem.duration
                                : (video?.duration ?? ''),
                            sizeLabel: meta.sizeLabel,
                            category: '收藏',
                            isLocalCached: completedTask != null,
                            accessLockBadge:
                                video?.accessLock?.effectiveBadge ??
                                (favItem.isVip ? '受限' : null),
                            posterSeed: video?.posterSeed ?? 0,
                            coverUrl: meta.coverUrl,
                            sourceId: resolvedSourceId,
                            sourceName: dataSourceRegistry
                                .displayNameForVideo(
                                  sourceId: resolvedSourceId,
                                  videoId: favItem.videoId,
                                ),
                            coverHeaders: video?.coverHeaders ?? const {},
                            localCoverPath: meta.localCoverPath,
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
