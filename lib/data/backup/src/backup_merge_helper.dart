part of 'backup_restore_manager.dart';

Future<Map<int, int>> _mergeBackupFolderTree(
  ZakoDatabase db,
  List<FavoriteFolderEntity> incoming,
) async {
  final oldToNew = <int, int>{};
  final existing = List<FavoriteFolderEntity>.of(
    await db.favoriteDao.getAllFolders(),
  );
  final root =
      existing.where((f) => f.parentId == null).firstOrNull ??
      await db.favoriteDao.ensureRootFolder();
  if (!existing.any((f) => f.id == root.id)) existing.add(root);

  final remaining = List<FavoriteFolderEntity>.of(incoming);
  var progressed = true;
  while (remaining.isNotEmpty && progressed) {
    progressed = false;
    for (var i = 0; i < remaining.length;) {
      final folder = remaining[i];
      if (folder.parentId == null) {
        oldToNew[folder.id] = root.id;
        remaining.removeAt(i);
        progressed = true;
        continue;
      }
      final mappedParentId = oldToNew[folder.parentId!];
      if (mappedParentId == null) {
        i++;
        continue;
      }
      final matched = existing
          .where((f) => f.parentId == mappedParentId && f.name == folder.name)
          .firstOrNull;
      if (matched != null) {
        if (folder.isNsfw && !matched.isNsfw) {
          await db.favoriteDao.setFolderNsfw(matched.id, true);
          final idx = existing.indexWhere((f) => f.id == matched.id);
          if (idx >= 0) existing[idx] = matched.copyWith(isNsfw: true);
        }
        oldToNew[folder.id] = matched.id;
      } else {
        final now = DateTime.now().millisecondsSinceEpoch;
        final newId = await db.favoriteDao.insertFolder(
          parentId: mappedParentId,
          name: folder.name,
          isNsfw: folder.isNsfw,
          createdAt: folder.createdAt,
          updatedAt: now,
        );
        existing.add(
          folder.copyWith(id: newId, parentId: mappedParentId, updatedAt: now),
        );
        oldToNew[folder.id] = newId;
      }
      remaining.removeAt(i);
      progressed = true;
    }
  }
  return oldToNew;
}

Future<void> _mergeBackupFavoriteItems(
  ZakoDatabase db,
  List<FavoriteItemEntity> incoming,
  Map<int, int> folderMap,
) async {
  final existing = await db.favoriteDao.getAllItems();
  final existingKeys = {
    for (final item in existing) '${item.videoId}_${item.folderId}',
  };
  final toInsert = <FavoriteItemEntity>[];
  for (final item in incoming) {
    final targetFolderId = folderMap[item.folderId];
    if (targetFolderId == null) continue;
    if (!existingKeys.add('${item.videoId}_$targetFolderId')) continue;
    toInsert.add(
      item.copyWith(
        id: 0,
        folderId: targetFolderId,
        coverUrl: BackupRestoreManager.cleanseCoverUrl(item.coverUrl),
        duration: BackupRestoreManager._normalizeDuration(item.duration),
      ),
    );
  }
  if (toInsert.isNotEmpty) {
    await db.favoriteDao.insertItems(toInsert);
  }
}

String _firstNonEmpty(Iterable<String?> candidates) {
  for (final candidate in candidates) {
    if (candidate != null && candidate.trim().isNotEmpty) {
      return candidate.trim();
    }
  }
  return '';
}

Future<void> _reconcileRestoredVideoFiles(
  ZakoDatabase db,
  BackupBundle bundle,
  List<String> videoPaths,
) async {
  if (videoPaths.isEmpty) return;
  final allFavorites = await db.favoriteDao.getAllItems();
  final allHistory = await db.watchHistoryDao.getAll();
  final allWatchLater = await db.watchLaterDao.getAll();
  final now = DateTime.now().millisecondsSinceEpoch;

  for (final videoPath in videoPaths) {
    final outFile = File(videoPath);
    if (!await outFile.exists()) continue;
    final fileName = path.basename(videoPath);
    final base = fileName.replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '');
    final idCandidate = base.contains('-')
        ? base.split('-').last.trim()
        : base.trim();

    final currentDownloads = await db.downloadDao.getAll();
    final matched = currentDownloads
        .where(
          (d) =>
              path.basename(d.savePath) == fileName ||
              (idCandidate.isNotEmpty && d.videoId == idCandidate),
        )
        .firstOrNull;
    final fileLen = await outFile.length();

    final bundleDl = bundle.downloads
        .where((d) => d.videoId == idCandidate || path.basename(d.savePath) == fileName)
        .firstOrNull;
    final fav = allFavorites.where((f) => f.videoId == idCandidate).firstOrNull;
    final hist = allHistory.where((h) => h.videoId == idCandidate).firstOrNull;
    final later = allWatchLater.where((w) => w.videoId == idCandidate).firstOrNull;

    final resolvedCover = _firstNonEmpty([
      BackupRestoreManager.cleanseCoverUrl(matched?.coverUrl ?? ''),
      BackupRestoreManager.cleanseCoverUrl(bundleDl?.coverUrl ?? ''),
      BackupRestoreManager.cleanseCoverUrl(fav?.coverUrl ?? ''),
      BackupRestoreManager.cleanseCoverUrl(hist?.coverUrl ?? ''),
      BackupRestoreManager.cleanseCoverUrl(later?.coverUrl ?? ''),
    ]);
    final resolvedAuthor = _firstNonEmpty([
      matched?.author,
      bundleDl?.author,
      fav?.author,
      hist?.author,
      later?.author,
    ]);
    final resolvedViews = _firstNonEmpty([
      matched?.viewsLabel,
      bundleDl?.viewsLabel,
      fav?.viewsLabel,
      hist?.viewsLabel,
      later?.viewsLabel,
    ]);
    final resolvedDuration = BackupRestoreManager._normalizeDuration(
      _firstNonEmpty([
        matched?.duration,
        bundleDl?.duration,
        fav?.duration,
        hist?.duration,
        later?.duration,
      ]),
    );

    final resolvedIsNsfw =
        matched?.isNsfw ??
        bundleDl?.isNsfw ??
        fav?.isNsfw ??
        hist?.isNsfw ??
        later?.isNsfw ??
        true;

    if (matched != null) {
      await db.downloadDao.insertOrUpdate(
        matched.copyWith(
          savePath: outFile.absolute.path,
          status: DownloadEntity.statusCompleted,
          totalBytes: fileLen,
          downloadedBytes: fileLen,
          completedAt: matched.completedAt ?? now,
          coverUrl: resolvedCover,
          duration: resolvedDuration,
          author: resolvedAuthor,
          viewsLabel: resolvedViews,
          isNsfw: resolvedIsNsfw,
        ),
      );
      continue;
    }

    final title = _firstNonEmpty([
      bundleDl?.title,
      fav?.title,
      hist?.title,
      later?.title,
      base.contains('-') ? base.substring(0, base.lastIndexOf('-')).trim() : base,
    ]);

    await db.downloadDao.insertOrUpdate(
      DownloadEntity(
        videoId: idCandidate.isNotEmpty ? idCandidate : base,
        title: title.isNotEmpty ? title : '视频 $idCandidate',
        coverUrl: resolvedCover,
        savePath: outFile.absolute.path,
        totalBytes: fileLen,
        downloadedBytes: fileLen,
        status: DownloadEntity.statusCompleted,
        createdAt: now,
        completedAt: now,
        duration: resolvedDuration,
        author: resolvedAuthor,
        viewsLabel: resolvedViews,
        isNsfw: resolvedIsNsfw,
      ),
    );
  }
}
