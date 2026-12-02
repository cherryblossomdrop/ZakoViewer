import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../local/zako_db_models.dart';

/// Strategy applied when restoring a Room v4 / Drift backup archive.
enum RestoreStrategy { merge, overwrite }

/// Progress snapshot emitted during backup export or restore.
@immutable
class BackupProgress {
  const BackupProgress({
    required this.stage,
    this.detail = '',
    this.current = 0,
    this.total = 0,
    this.percent,
  });

  final String stage;
  final String detail;
  final int current;
  final int total;
  final double? percent;
}

/// Summary returned after exporting a backup ZIP archive.
@immutable
class BackupExportResult {
  const BackupExportResult({
    required this.success,
    this.filePath,
    this.folderCount = 0,
    this.favoriteItemCount = 0,
    this.historyCount = 0,
    this.watchLaterCount = 0,
    this.downloadCount = 0,
    this.coverCount = 0,
    this.videoCount = 0,
    this.errorMessage,
  });

  final bool success;
  final String? filePath;
  final int folderCount;
  final int favoriteItemCount;
  final int historyCount;
  final int watchLaterCount;
  final int downloadCount;
  final int coverCount;
  final int videoCount;
  final String? errorMessage;
}

/// Summary returned after restoring a backup ZIP or JSON file.
@immutable
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.success,
    this.folderCount = 0,
    this.favoriteItemCount = 0,
    this.historyCount = 0,
    this.watchLaterCount = 0,
    this.downloadCount = 0,
    this.videoCount = 0,
    this.coverCount = 0,
    this.errorMessage,
  });

  final bool success;
  final int folderCount;
  final int favoriteItemCount;
  final int historyCount;
  final int watchLaterCount;
  final int downloadCount;
  final int videoCount;
  final int coverCount;
  final String? errorMessage;
}

/// Canonical Room v4 compatible `backup.json` payload.
@immutable
class BackupBundle {
  const BackupBundle({
    this.version = 1,
    required this.exportedAt,
    this.folders = const [],
    this.favoriteItems = const [],
    this.watchHistory = const [],
    this.watchLater = const [],
    this.downloads = const [],
    this.searchHistory = const [],
  });

  factory BackupBundle.fromJson(Map<String, dynamic> json) => BackupBundle(
    version: (json['version'] as num?)?.toInt() ?? 1,
    exportedAt:
        (json['exportedAt'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch,
    folders: _decodeList(json['folders'], FavoriteFolderEntity.fromJson),
    favoriteItems: _decodeList(json['favoriteItems'], FavoriteItemEntity.fromJson),
    watchHistory: _decodeList(json['watchHistory'], WatchHistoryEntity.fromJson),
    watchLater: _decodeList(json['watchLater'], WatchLaterEntity.fromJson),
    downloads: _decodeList(json['downloads'], DownloadEntity.fromJson),
    searchHistory: _decodeList(json['searchHistory'], SearchHistoryEntity.fromJson),
  );

  final int version;
  final int exportedAt;
  final List<FavoriteFolderEntity> folders;
  final List<FavoriteItemEntity> favoriteItems;
  final List<WatchHistoryEntity> watchHistory;
  final List<WatchLaterEntity> watchLater;
  final List<DownloadEntity> downloads;
  final List<SearchHistoryEntity> searchHistory;

  Map<String, dynamic> toJson() => {
    'version': version,
    'exportedAt': exportedAt,
    'folders': [for (final f in folders) f.toJson()],
    'favoriteItems': [for (final i in favoriteItems) i.toJson()],
    'watchHistory': [for (final h in watchHistory) h.toJson()],
    'watchLater': [for (final w in watchLater) w.toJson()],
    'downloads': [for (final d in downloads) d.toJson()],
    if (searchHistory.isNotEmpty)
      'searchHistory': [for (final s in searchHistory) s.toJson()],
  };

  static List<T> _decodeList<T>(
    Object? raw,
    T Function(Map<String, dynamic>) mapper,
  ) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map<String, dynamic>)
          mapper(item)
        else if (item is Map)
          mapper(Map<String, dynamic>.from(item)),
    ];
  }
}

/// Isolate payload returned after unpacking a backup ZIP or raw JSON file.
class UnpackedBackupPayload {
  const UnpackedBackupPayload({
    required this.jsonMap,
    required this.restoredCoverCount,
    required this.restoredVideoPaths,
  });

  final Map<String, dynamic> jsonMap;
  final int restoredCoverCount;
  final List<String> restoredVideoPaths;
}

/// Background-isolate ZIP writer for [BackupRestoreManager.exportBackup].
void packBackupZipIsolate({
  required String outputPath,
  required String jsonString,
  required List<(String, String)> covers,
  required List<(String, String)> videos,
}) {
  final archive = Archive();
  archive.addFile(ArchiveFile.string('backup.json', jsonString));

  for (final (entryName, filePath) in [...covers, ...videos]) {
    final file = File(filePath);
    if (file.existsSync()) {
      archive.addFile(ArchiveFile.bytes(entryName, file.readAsBytesSync()));
    }
  }

  final zipBytes = ZipEncoder().encodeBytes(archive);
  final outFile = File(outputPath);
  outFile.parent.createSync(recursive: true);
  outFile.writeAsBytesSync(zipBytes, flush: true);
}

/// Background-isolate ZIP/JSON unpacker for [BackupRestoreManager.restoreBackup].
UnpackedBackupPayload unpackBackupArchiveIsolate({
  required String filePath,
  required bool isZip,
  required String coversDir,
  required String downloadsDir,
}) {
  if (!isZip) {
    final raw = File(filePath).readAsStringSync(encoding: utf8);
    final parsed = jsonDecode(raw);
    if (parsed is! Map<String, dynamic>) {
      throw const FormatException('备份 JSON 根结构无效');
    }
    return UnpackedBackupPayload(
      jsonMap: parsed,
      restoredCoverCount: 0,
      restoredVideoPaths: const [],
    );
  }

  final bytes = File(filePath).readAsBytesSync();
  final archive = ZipDecoder().decodeBytes(bytes);

  ArchiveFile? jsonEntry;
  final coverEntries = <ArchiveFile>[];
  final videoEntries = <ArchiveFile>[];

  for (final entry in archive.files) {
    if (!entry.isFile) continue;
    final lower = entry.name.toLowerCase();
    if (lower == 'backup.json' || (jsonEntry == null && lower.endsWith('.json'))) {
      jsonEntry = entry;
    } else if ((lower.startsWith('covers/') || lower.contains('/covers/')) &&
        (lower.endsWith('.jpg') || lower.endsWith('.png'))) {
      coverEntries.add(entry);
    } else if (lower.endsWith('.mp4')) {
      videoEntries.add(entry);
    }
  }

  if (jsonEntry == null) {
    throw const FormatException('归档内未找到 backup.json 元数据');
  }

  final jsonString = utf8.decode(jsonEntry.content as List<int>);
  final parsed = jsonDecode(jsonString);
  if (parsed is! Map<String, dynamic>) {
    throw const FormatException('backup.json 格式无效');
  }

  var coverCount = 0;
  if (coverEntries.isNotEmpty) {
    Directory(coversDir).createSync(recursive: true);
    for (final entry in coverEntries) {
      final fileName = path.basename(entry.name);
      if (fileName.isEmpty) continue;
      File(path.join(coversDir, fileName))
          .writeAsBytesSync(entry.content as List<int>, flush: true);
      coverCount++;
    }
  }

  final videoPaths = <String>[];
  if (videoEntries.isNotEmpty) {
    Directory(downloadsDir).createSync(recursive: true);
    for (final entry in videoEntries) {
      final fileName = path.basename(entry.name);
      if (fileName.isEmpty) continue;
      final outPath = path.join(downloadsDir, fileName);
      File(outPath).writeAsBytesSync(entry.content as List<int>, flush: true);
      videoPaths.add(outPath);
    }
  }

  return UnpackedBackupPayload(
    jsonMap: parsed,
    restoredCoverCount: coverCount,
    restoredVideoPaths: videoPaths,
  );
}
