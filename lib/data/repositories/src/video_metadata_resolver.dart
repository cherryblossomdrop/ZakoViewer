import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cover/cover_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'catalog_repository.dart';
import 'library_notifiers.dart';

/// Resolved cover source separating remote URL and verified local file path.
typedef ResolvedCoverSource = ({String coverUrl, String localCoverPath});

/// Resolved card display metadata assembled across catalog, entry, and completed download sources.
typedef ResolvedCardMetadata = ({
  String author,
  String viewsLabel,
  String sizeLabel,
  String coverUrl,
  String localCoverPath,
});

/// Pure metadata sanitizer & fallback resolver shared across video list pages.
abstract final class VideoMetadataResolver {
  static String firstValid(
    Iterable<String?> candidates, {
    String Function(String?)? sanitizer,
  }) {
    for (final raw in candidates) {
      final cleaned = sanitizer != null ? sanitizer(raw) : (raw?.trim() ?? '');
      if (cleaned.isNotEmpty) return cleaned;
    }
    return '';
  }

  /// Strips blank or synthetic placeholder subtitle values (`ZakoViewer`, `--`, etc.).
  static String sanitizeSubtitle(String? raw) => sanitizeAuthor(raw);

  /// Strips blank or synthetic placeholder author values (`ZakoViewer`, `--`, etc.).
  static String sanitizeAuthor(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'zakoviewer' ||
        trimmed == '未知' ||
        trimmed == '未知人物' ||
        trimmed == '--') {
      return '';
    }
    return trimmed;
  }

  /// Strips blank or zero placeholder view counts (`0`, `0次播放`, `播放 0`, `--`).
  static String sanitizeViews(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return '';
    if (trimmed == '0' ||
        trimmed == '0次' ||
        trimmed == '0次播放' ||
        trimmed == '播放 0' ||
        trimmed == '播放: 0' ||
        trimmed == '--') {
      return '';
    }
    return trimmed;
  }

  /// Strips placeholder size labels (`未知大小`, `在线流媒体`, `--`, `0 B`).
  static String sanitizeSize(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return '';
    if (trimmed == '未知大小' ||
        trimmed == '在线流媒体' ||
        trimmed == '未知' ||
        trimmed == '--' ||
        trimmed == '0 B' ||
        trimmed == '0 MB') {
      return '';
    }
    return trimmed;
  }

  /// Formats the real local byte size of a completed download task.
  static String resolveCompletedDownloadSize(DownloadTask? task) {
    if (task == null || !task.isCompleted) return '';
    if (task.totalBytes > 0) {
      return StorageByteFormatter.formatBytes(task.totalBytes);
    }
    if (task.downloadedBytes > 0) {
      return StorageByteFormatter.formatBytes(task.downloadedBytes);
    }
    if (task.savePath.trim().isNotEmpty) {
      try {
        final file = File(task.savePath.trim());
        if (file.existsSync()) {
          final bytes = file.lengthSync();
          if (bytes > 0) return StorageByteFormatter.formatBytes(bytes);
        }
      } catch (_) {}
    }
    return sanitizeSize(task.sizeLabel);
  }

  /// Resolves display size prioritizing real completed download size over catalog size.
  static String resolveVideoSizeLabel({
    DownloadTask? completedTask,
    String? catalogSizeLabel,
  }) {
    final localSize = resolveCompletedDownloadSize(completedTask);
    if (localSize.isNotEmpty) return localSize;
    return sanitizeSize(catalogSizeLabel);
  }

  /// Resolves cover URL or verified local file path using a multi-source fallback chain.
  static ResolvedCoverSource resolveCoverSource({
    required String videoId,
    String? primaryCoverUrl,
    String? catalogCoverUrl,
    Map<String, String>? fallbackCovers,
  }) {
    final candidates = <String?>[
      primaryCoverUrl,
      catalogCoverUrl,
      fallbackCovers?[videoId],
    ];
    for (final raw in candidates) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) continue;
      if (isHttpUrl(trimmed)) {
        return (coverUrl: trimmed, localCoverPath: '');
      }
      if (!trimmed.startsWith('/data/user/') &&
          !trimmed.startsWith('/data/data/')) {
        try {
          if (File(trimmed).existsSync()) {
            return (coverUrl: '', localCoverPath: trimmed);
          }
        } catch (_) {}
      }
    }
    return (coverUrl: '', localCoverPath: '');
  }

  /// Resolves cleaned author, views, size label, and fallback cover source in one call.
  static ResolvedCardMetadata resolveCardMetadata({
    required String videoId,
    String? primaryAuthor,
    String? primaryViewsLabel,
    String? primarySizeLabel,
    String? primaryCoverUrl,
    VideoItem? catalogVideo,
    DownloadTask? completedTask,
    Map<String, String>? fallbackCovers,
    bool fallbackToCatalogSize = true,
  }) {
    final author = firstValid(
      [catalogVideo?.subtitle, primaryAuthor, completedTask?.author],
      sanitizer: sanitizeAuthor,
    );
    final viewsLabel = firstValid(
      [
        if (catalogVideo != null && catalogVideo.badges.isNotEmpty)
          catalogVideo.badges.join(' · '),
        primaryViewsLabel,
        completedTask?.viewsLabel,
      ],
      sanitizer: sanitizeViews,
    );
    final sizeLabel = fallbackToCatalogSize
        ? resolveVideoSizeLabel(
            completedTask: completedTask,
            catalogSizeLabel: primarySizeLabel,
          )
        : resolveCompletedDownloadSize(completedTask);
    final cover = resolveCoverSource(
      videoId: videoId,
      primaryCoverUrl: primaryCoverUrl,
      catalogCoverUrl: catalogVideo?.coverUrl,
      fallbackCovers: fallbackCovers,
    );
    return (
      author: author,
      viewsLabel: viewsLabel,
      sizeLabel: sizeLabel,
      coverUrl: cover.coverUrl,
      localCoverPath: cover.localCoverPath,
    );
  }
}

/// Lazily aggregated O(1) cover lookup (`videoId -> coverUrl`) across catalog,
/// favorites, watch history, watch-later, and downloads.
final videoCoverFallbackMapProvider = Provider<Map<String, String>>((ref) {
  final catalog = ref.watch(videosByIdProvider);
  final favItems = ref.watch(favoritesStoreProvider.select((s) => s.items));
  final history = ref.watch(watchHistoryStoreProvider);
  final watchLater = ref.watch(watchLaterStoreProvider);
  final downloads = ref.watch(downloadsStoreProvider.select((s) => s.tasks));

  final map = <String, String>{};
  void record(String videoId, String url) {
    final id = videoId.trim();
    final trimmed = url.trim();
    if (id.isEmpty || trimmed.isEmpty || map.containsKey(id)) return;
    if (!isHttpUrl(trimmed)) {
      if (trimmed.startsWith('/data/user/') ||
          trimmed.startsWith('/data/data/')) {
        return;
      }
      try {
        if (!File(trimmed).existsSync()) return;
      } catch (_) {
        return;
      }
    }
    map[id] = trimmed;
  }

  for (final entry in catalog.entries) {
    record(entry.key, entry.value.coverUrl);
  }
  for (final item in favItems) {
    record(item.videoId, item.coverUrl);
  }
  for (final entry in history) {
    record(entry.videoId, entry.coverUrl);
  }
  for (final video in watchLater) {
    record(video.id, video.coverUrl);
  }
  for (final task in downloads) {
    record(task.videoId, task.coverUrl);
  }
  return Map.unmodifiable(map);
});
