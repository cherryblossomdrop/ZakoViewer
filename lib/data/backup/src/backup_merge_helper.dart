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

bool _physicalFileExists(String filePath) {
  if (filePath.trim().isEmpty) return false;
  try {
    return File(filePath.trim()).existsSync();
  } catch (_) {
    return false;
  }
}

/// Merge-mode watch-history resolution: the newer [WatchHistoryEntity.watchedAt]
/// wins (ties go to the larger playback position); missing metadata is filled
/// from the losing side so an old backup never rolls back local progress.
WatchHistoryEntity _mergeWatchHistoryEntity(
  WatchHistoryEntity existing,
  WatchHistoryEntity incoming,
) {
  final incomingWins = incoming.watchedAt != existing.watchedAt
      ? incoming.watchedAt > existing.watchedAt
      : incoming.playbackPositionMs > existing.playbackPositionMs;
  final primary = incomingWins ? incoming : existing;
  final secondary = incomingWins ? existing : incoming;
  String fill(String a, String b) => a.trim().isNotEmpty ? a : b;
  return WatchHistoryEntity(
    videoId: existing.videoId,
    title: fill(primary.title, secondary.title),
    coverUrl: fill(primary.coverUrl, secondary.coverUrl),
    duration: fill(primary.duration, secondary.duration),
    author: fill(primary.author, secondary.author),
    viewsLabel: fill(primary.viewsLabel, secondary.viewsLabel),
    isVip: primary.isVip || secondary.isVip,
    isNsfw: primary.isNsfw || secondary.isNsfw,
    watchedAt: primary.watchedAt,
    playbackPositionMs: primary.playbackPositionMs > 0
        ? primary.playbackPositionMs
        : secondary.playbackPositionMs,
    totalDurationMs: primary.totalDurationMs > 0
        ? primary.totalDurationMs
        : secondary.totalDurationMs,
  );
}

DownloadEntity _fillDownloadMeta(DownloadEntity base, DownloadEntity donor) {
  String fill(String a, String b) => a.trim().isNotEmpty ? a : b;
  return base.copyWith(
    coverUrl: fill(base.coverUrl, donor.coverUrl),
    duration: fill(base.duration, donor.duration),
    author: fill(base.author, donor.author),
    viewsLabel: fill(base.viewsLabel, donor.viewsLabel),
    sourceId: fill(base.sourceId, donor.sourceId),
    quality: fill(base.quality, donor.quality),
  );
}

bool _extractedMatchesDownload(DownloadEntity d, List<String> restoredPaths) {
  final saveBase = path.basename(d.savePath.trim());
  final safeId = CoverCacheManager.sanitizeVideoId(d.videoId);
  for (final restored in restoredPaths) {
    final name = path.basename(restored);
    if (saveBase.isNotEmpty && name == saveBase) return true;
    final base = name.replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '');
    if (base == safeId || base.endsWith('-$safeId')) return true;
  }
  return false;
}

/// Finds an existing physical `.mp4` with the exact [fileName] inside the
/// local download directories, for rebinding a cross-device savePath.
File? _rebindByExactFileName(String fileName, List<String> candidateDirs) {
  if (fileName.trim().isEmpty || !fileName.toLowerCase().endsWith('.mp4')) {
    return null;
  }
  for (final dir in candidateDirs) {
    if (dir.trim().isEmpty) continue;
    final candidate = File(path.join(dir.trim(), fileName));
    if (_physicalFileExists(candidate.path)) return candidate;
  }
  return null;
}

/// Smart merge for bundle downloads. Never lets a backup roll back a locally
/// completed download or higher local progress, and never writes a ghost
/// COMPLETED row whose physical file exists nowhere locally. Returns the
/// number of skipped ghost COMPLETED rows.
Future<int> _mergeBackupDownloads(
  ZakoDatabase db,
  List<DownloadEntity> incoming,
  {
  required Map<String, String> fallbackCoversByVideoId,
  required List<String> restoredVideoPaths,
  required List<String> candidateDirs,
}) async {
  final existingById = {
    for (final d in await db.downloadDao.getAll()) d.videoId: d,
  };
  var skippedGhosts = 0;
  for (final raw in incoming) {
    final cleanedCover = BackupRestoreManager.cleanseCoverUrl(raw.coverUrl);
    final d = raw.copyWith(
      coverUrl: cleanedCover.isNotEmpty
          ? cleanedCover
          : (fallbackCoversByVideoId[raw.videoId.trim()] ?? ''),
      duration: BackupRestoreManager._normalizeDuration(raw.duration),
    );
    final existing = existingById[d.videoId] ?? existingById[d.videoId.trim()];
    final incomingCompleted = d.status == DownloadEntity.statusCompleted;

    // Local completed download with a real file is authoritative: keep its
    // status/savePath/bytes/completedAt, only fill missing metadata.
    if (existing != null &&
        existing.status == DownloadEntity.statusCompleted &&
        _physicalFileExists(existing.savePath)) {
      final merged = _fillDownloadMeta(existing, d);
      await db.downloadDao.insertOrUpdate(merged);
      existingById[d.videoId] = merged;
      continue;
    }

    if (incomingCompleted) {
      final extracted = _extractedMatchesDownload(d, restoredVideoPaths);
      final savePathValid = _physicalFileExists(d.savePath);
      final rebound = (extracted || savePathValid)
          ? null
          : _rebindByExactFileName(path.basename(d.savePath.trim()), candidateDirs);
      if (!extracted && !savePathValid && rebound == null) {
        // Ghost COMPLETED: no extracted file, no valid savePath, no local
        // file to rebind. Never write it back as COMPLETED. A row that the
        // bundle's favorites/history/watch-later tables reference (proven
        // by a fallback cover, already backfilled into [d] above) is kept
        // as a paused re-download task so its metadata and cover survive;
        // an unreferenced ghost is skipped entirely. A local row keeps its
        // status/progress and only gains missing metadata.
        final fallbackCover =
            fallbackCoversByVideoId[d.videoId.trim()] ?? '';
        if (existing == null && fallbackCover.isNotEmpty) {
          final retained = DownloadEntity(
            videoId: d.videoId,
            title: d.title,
            coverUrl: d.coverUrl,
            savePath: d.savePath,
            totalBytes: d.totalBytes,
            status: DownloadEntity.statusPaused,
            errorMessage: d.errorMessage,
            createdAt: d.createdAt,
            cdnUrlsJson: d.cdnUrlsJson,
            duration: d.duration,
            author: d.author,
            viewsLabel: d.viewsLabel,
            sourceId: d.sourceId,
            quality: d.quality,
            lastLineName: d.lastLineName,
            isNsfw: d.isNsfw,
          );
          await db.downloadDao.insertOrUpdate(retained);
          existingById[d.videoId] = retained;
        } else if (existing != null &&
            existing.coverUrl.trim().isEmpty &&
            d.coverUrl.trim().isNotEmpty) {
          final merged = _fillDownloadMeta(existing, d);
          await db.downloadDao.insertOrUpdate(merged);
          existingById[d.videoId] = merged;
        }
        skippedGhosts++;
        continue;
      }
      var next = existing == null ? d : _fillDownloadMeta(d, existing);
      if (rebound != null) {
        final len = rebound.lengthSync();
        next = next.copyWith(
          savePath: rebound.absolute.path,
          totalBytes: len > 0 ? len : next.totalBytes,
          downloadedBytes: len > 0 ? len : next.downloadedBytes,
          completedAt: next.completedAt ?? DateTime.now().millisecondsSinceEpoch,
        );
      }
      await db.downloadDao.insertOrUpdate(next);
      existingById[d.videoId] = next;
      continue;
    }

    // Incoming unfinished: never regress higher local progress.
    if (existing != null &&
        existing.downloadedBytes >= d.downloadedBytes &&
        existing.downloadedBytes > 0) {
      final merged = _fillDownloadMeta(existing, d);
      await db.downloadDao.insertOrUpdate(merged);
      existingById[d.videoId] = merged;
      continue;
    }
    var next = existing == null ? d : _fillDownloadMeta(d, existing);
    if (existing != null &&
        _physicalFileExists(existing.savePath) &&
        !_physicalFileExists(d.savePath)) {
      next = next.copyWith(savePath: existing.savePath);
    }
    await db.downloadDao.insertOrUpdate(next);
    existingById[d.videoId] = next;
  }
  return skippedGhosts;
}

String _titleFromFileBase(String base, String idCandidate) {
  final safe = CoverCacheManager.sanitizeVideoId(idCandidate);
  for (final key in [safe, idCandidate]) {
    if (key.isNotEmpty && base.endsWith('-$key')) {
      return base.substring(0, base.length - key.length - 1).trim();
    }
  }
  return base.contains('-')
      ? base.substring(0, base.lastIndexOf('-')).trim()
      : base;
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
    final currentDownloads = await db.downloadDao.getAll();

    // Resolve the owning videoId without naively splitting on '-': hyphenated
    // IDs and hashed long IDs (sanitizeVideoId) must match exactly. Priority:
    // exact savePath basename, exact sanitized ID, longest '-<sanitized|raw>'
    // suffix, then the legacy last-segment fallback.
    final candidateIds = <String>{
      for (final d in bundle.downloads) d.videoId,
      for (final d in currentDownloads) d.videoId,
      for (final f in allFavorites) f.videoId,
      for (final h in allHistory) h.videoId,
      for (final w in allWatchLater) w.videoId,
    }.where((id) => id.trim().isNotEmpty).toList();
    String? resolvedId =
        bundle.downloads
            .where((d) => path.basename(d.savePath.trim()) == fileName)
            .firstOrNull
            ?.videoId ??
        currentDownloads
            .where((d) => path.basename(d.savePath.trim()) == fileName)
            .firstOrNull
            ?.videoId;
    resolvedId ??= candidateIds
        .where((id) => CoverCacheManager.sanitizeVideoId(id) == base)
        .firstOrNull;
    if (resolvedId == null) {
      var bestSuffixLen = -1;
      for (final id in candidateIds) {
        for (final key in {CoverCacheManager.sanitizeVideoId(id), id.trim()}) {
          if (key.isNotEmpty &&
              base.endsWith('-$key') &&
              key.length > bestSuffixLen) {
            bestSuffixLen = key.length;
            resolvedId = id;
          }
        }
      }
    }
    final idCandidate = (resolvedId ??
            (base.contains('-') ? base.split('-').last.trim() : base.trim()))
        .trim();

    final matched =
        currentDownloads
            .where((d) => path.basename(d.savePath.trim()) == fileName)
            .firstOrNull ??
        currentDownloads.where((d) => d.videoId == idCandidate).firstOrNull;
    final fileLen = await outFile.length();

    final bundleDl =
        bundle.downloads
            .where((d) => path.basename(d.savePath.trim()) == fileName)
            .firstOrNull ??
        bundle.downloads.where((d) => d.videoId == idCandidate).firstOrNull;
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
      _titleFromFileBase(base, idCandidate),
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
