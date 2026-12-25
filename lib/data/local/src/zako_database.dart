import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'favorite_dao.dart';
import 'library_daos.dart';
import 'sqlite_loader.dart';
import 'zako_db_models.dart';

/// Lightweight [TableInfo] handle used by [ZakoDatabase] for Drift stream tracking.
class ZakoTableRef extends Table with TableInfo<ZakoTableRef, QueryRow> {
  ZakoTableRef(this.actualTableName, this.attachedDatabase, [String? alias])
    : _alias = alias;

  @override
  final String actualTableName;

  @override
  final GeneratedDatabase attachedDatabase;

  final String? _alias;

  @override
  String get aliasedName => _alias ?? actualTableName;

  @override
  List<GeneratedColumn> get $columns => const [];

  @override
  ZakoTableRef createAlias(String alias) =>
      ZakoTableRef(actualTableName, attachedDatabase, alias);

  @override
  Future<QueryRow> map(Map<String, Object?> data, {String? tablePrefix}) async =>
      QueryRow(data, attachedDatabase);
}

/// Room v4 schema-compatible Drift SQLite database (`zakoviewer.db`).
class ZakoDatabase extends GeneratedDatabase {
  ZakoDatabase._(super.executor, {this.onLog}) {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  }

  /// Optional structured logger for schema creation, migration, and legacy rename.
  final void Function(ZakoLogLevel level, String tag, String message)? onLog;

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, 'ZakoDatabase', message);
  }

  /// Lazily opens `<dbDir>/zakoviewer.db` in a background isolate.
  ///
  /// Constructing this instance performs zero synchronous disk I/O; file
  /// creation, legacy `neoviewer.db` migration, and schema setup occur on first
  /// query or stream subscription.
  factory ZakoDatabase.lazyFile(
    String dbDir, {
    void Function(ZakoLogLevel level, String tag, String message)? onLog,
  }) {
    return ZakoDatabase._(
      LazyDatabase(() async {
        ensureSqliteInitialized();
        final dir = Directory(dbDir);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        await _migrateLegacyDatabaseFile(dbDir, onLog: onLog);
        final dbFile = File(path.join(dbDir, 'zakoviewer.db'));
        return NativeDatabase.createInBackground(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA foreign_keys = ON;');
          },
        );
      }),
      onLog: onLog,
    );
  }

  /// Opens an isolated in-memory SQLite database for unit tests.
  factory ZakoDatabase.inMemory({
    void Function(ZakoLogLevel level, String tag, String message)? onLog,
  }) {
    ensureSqliteInitialized();
    return ZakoDatabase._(
      NativeDatabase.memory(
        setup: (rawDb) {
          rawDb.execute('PRAGMA foreign_keys = ON;');
        },
      ),
      onLog: onLog,
    );
  }

  /// Wraps a custom [QueryExecutor] (useful for schema upgrade tests).
  factory ZakoDatabase.fromExecutor(
    QueryExecutor executor, {
    void Function(ZakoLogLevel level, String tag, String message)? onLog,
  }) {
    ensureSqliteInitialized();
    return ZakoDatabase._(executor, onLog: onLog);
  }

  late final ZakoTableRef favoriteFoldersTable = ZakoTableRef(
    'favorite_folders',
    this,
  );
  late final ZakoTableRef favoriteItemsTable = ZakoTableRef(
    'favorite_items',
    this,
  );
  late final ZakoTableRef watchHistoryTable = ZakoTableRef(
    'watch_history',
    this,
  );
  late final ZakoTableRef watchLaterTable = ZakoTableRef('watch_later', this);
  late final ZakoTableRef downloadsTable = ZakoTableRef('downloads', this);
  late final ZakoTableRef searchHistoryTable = ZakoTableRef(
    'search_history',
    this,
  );

  late final FavoriteDao favoriteDao = FavoriteDao(this);
  late final WatchHistoryDao watchHistoryDao = WatchHistoryDao(this);
  late final WatchLaterDao watchLaterDao = WatchLaterDao(this);
  late final DownloadDao downloadDao = DownloadDao(this);
  late final SearchHistoryDao searchHistoryDao = SearchHistoryDao(this);

  @override
  int get schemaVersion => 11;

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => [
    favoriteFoldersTable,
    favoriteItemsTable,
    watchHistoryTable,
    watchLaterTable,
    downloadsTable,
    searchHistoryTable,
  ];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      _log(ZakoLogLevel.info, 'Creating schema v$schemaVersion');
      await _createAllTables();
      await _ensureDefaultRootFolder();
    },
    onUpgrade: (m, from, to) async {
      _log(ZakoLogLevel.info, 'Migrating schema v$from -> v$to');
      try {
        if (from < 2) {
          await customStatement(
            "ALTER TABLE downloads ADD COLUMN cdnUrlsJson TEXT NOT NULL DEFAULT ''",
          );
        }
        if (from < 3) {
          await customStatement(
            'CREATE TABLE IF NOT EXISTS search_history ('
            'query TEXT PRIMARY KEY NOT NULL, '
            'searchedAt INTEGER NOT NULL)',
          );
        }
        if (from < 4) {
          await customStatement(
            "ALTER TABLE downloads ADD COLUMN duration TEXT NOT NULL DEFAULT ''",
          );
        }
        if (from < 5) {
          for (final table in const [
            'favorite_items',
            'watch_history',
            'watch_later',
            'downloads',
          ]) {
            await customStatement(
              "ALTER TABLE $table ADD COLUMN author TEXT NOT NULL DEFAULT ''",
            );
            await customStatement(
              "ALTER TABLE $table ADD COLUMN viewsLabel TEXT NOT NULL DEFAULT ''",
            );
          }
        }
        if (from < 6) {
          await customStatement(
            "ALTER TABLE downloads ADD COLUMN sourceId TEXT NOT NULL DEFAULT ''",
          );
        }
        if (from < 7) {
          await customStatement(
            "ALTER TABLE downloads ADD COLUMN quality TEXT NOT NULL DEFAULT ''",
          );
        }
        if (from < 8) {
          await customStatement(
            'ALTER TABLE downloads ADD COLUMN lastLineName TEXT',
          );
        }
        if (from < 9) {
          for (final table in const [
            'favorite_items',
            'watch_history',
            'watch_later',
            'downloads',
            'search_history',
          ]) {
            await customStatement(
              'ALTER TABLE $table ADD COLUMN is_nsfw INTEGER NOT NULL DEFAULT 1',
            );
          }
          await customStatement(
            "UPDATE downloads SET is_nsfw = 0 WHERE LOWER(TRIM(sourceId)) = 'msn_news'",
          );
        }
        if (from < 10) {
          await customStatement(
            'ALTER TABLE favorite_folders ADD COLUMN is_nsfw INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (from < 11) {
          // Persisted missing-file repair marker; existing rows default
          // to not-repairing, pause/failure keep the flag until the
          // repair completes or the record is deleted.
          await customStatement(
            'ALTER TABLE downloads ADD COLUMN is_repairing INTEGER NOT NULL DEFAULT 0',
          );
        }
        _log(ZakoLogLevel.info, 'Schema migration v$from -> v$to completed');
      } catch (e, st) {
        _log(
          ZakoLogLevel.error,
          'Schema migration v$from -> v$to failed: ${formatLogFields({'errorType': e.runtimeType, 'error': e, 'stack': summarizeErrorStack(st)})}',
        );
        rethrow;
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await _ensureDefaultRootFolder();
    },
  );

  Stream<List<FavoriteFolderEntity>> watchFolders() =>
      favoriteDao.watchFolders();

  Stream<List<FavoriteItemEntity>> watchItems() => favoriteDao.watchItems();

  Stream<List<WatchHistoryEntity>> watchWatchHistory() =>
      watchHistoryDao.watchAll();

  Stream<List<WatchLaterEntity>> watchWatchLater() => watchLaterDao.watchAll();

  Stream<List<DownloadEntity>> watchDownloads() => downloadDao.watchAll();

  Stream<List<SearchHistoryEntity>> watchSearchHistory({int limit = 50}) =>
      searchHistoryDao.watchAll(limit: limit);

  Future<void> _createAllTables() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS favorite_folders ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'parentId INTEGER, '
      'name TEXT NOT NULL, '
      'is_nsfw INTEGER NOT NULL DEFAULT 0, '
      'createdAt INTEGER NOT NULL, '
      'updatedAt INTEGER NOT NULL)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS index_favorite_folders_parentId '
      'ON favorite_folders(parentId)',
    );

    await customStatement(
      'CREATE TABLE IF NOT EXISTS favorite_items ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'folderId INTEGER NOT NULL REFERENCES favorite_folders(id) ON DELETE CASCADE, '
      'videoId TEXT NOT NULL, '
      'title TEXT NOT NULL, '
      "coverUrl TEXT NOT NULL DEFAULT '', "
      "duration TEXT NOT NULL DEFAULT '', "
      "author TEXT NOT NULL DEFAULT '', "
      "viewsLabel TEXT NOT NULL DEFAULT '', "
      'isVip INTEGER NOT NULL DEFAULT 0, '
      'is_nsfw INTEGER NOT NULL DEFAULT 1, '
      'addedAt INTEGER NOT NULL)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS index_favorite_items_folderId '
      'ON favorite_items(folderId)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS index_favorite_items_videoId '
      'ON favorite_items(videoId)',
    );
    await customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS index_favorite_items_folderId_videoId '
      'ON favorite_items(folderId, videoId)',
    );

    await customStatement(
      'CREATE TABLE IF NOT EXISTS watch_history ('
      'videoId TEXT PRIMARY KEY NOT NULL, '
      'title TEXT NOT NULL, '
      "coverUrl TEXT NOT NULL DEFAULT '', "
      "duration TEXT NOT NULL DEFAULT '', "
      "author TEXT NOT NULL DEFAULT '', "
      "viewsLabel TEXT NOT NULL DEFAULT '', "
      'isVip INTEGER NOT NULL DEFAULT 0, '
      'is_nsfw INTEGER NOT NULL DEFAULT 1, '
      'watchedAt INTEGER NOT NULL, '
      'playbackPositionMs INTEGER NOT NULL DEFAULT 0, '
      'totalDurationMs INTEGER NOT NULL DEFAULT 0)',
    );

    await customStatement(
      'CREATE TABLE IF NOT EXISTS watch_later ('
      'videoId TEXT PRIMARY KEY NOT NULL, '
      'title TEXT NOT NULL, '
      "coverUrl TEXT NOT NULL DEFAULT '', "
      "duration TEXT NOT NULL DEFAULT '', "
      "author TEXT NOT NULL DEFAULT '', "
      "viewsLabel TEXT NOT NULL DEFAULT '', "
      'isVip INTEGER NOT NULL DEFAULT 0, '
      'is_nsfw INTEGER NOT NULL DEFAULT 1, '
      'addedAt INTEGER NOT NULL)',
    );

    await customStatement(
      'CREATE TABLE IF NOT EXISTS downloads ('
      'videoId TEXT PRIMARY KEY NOT NULL, '
      'title TEXT NOT NULL, '
      "coverUrl TEXT NOT NULL DEFAULT '', "
      'savePath TEXT NOT NULL, '
      'totalBytes INTEGER NOT NULL DEFAULT 0, '
      'downloadedBytes INTEGER NOT NULL DEFAULT 0, '
      "status TEXT NOT NULL DEFAULT 'PENDING', "
      'errorMessage TEXT, '
      'speedBps INTEGER NOT NULL DEFAULT 0, '
      'activeNodesCount INTEGER NOT NULL DEFAULT 0, '
      'createdAt INTEGER NOT NULL, '
      'completedAt INTEGER, '
      "cdnUrlsJson TEXT NOT NULL DEFAULT '', "
      "duration TEXT NOT NULL DEFAULT '', "
      "author TEXT NOT NULL DEFAULT '', "
      "viewsLabel TEXT NOT NULL DEFAULT '', "
      "sourceId TEXT NOT NULL DEFAULT '', "
      "quality TEXT NOT NULL DEFAULT '', "
      'lastLineName TEXT, '
      'is_nsfw INTEGER NOT NULL DEFAULT 1, '
      'is_repairing INTEGER NOT NULL DEFAULT 0)',
    );

    await customStatement(
      'CREATE TABLE IF NOT EXISTS search_history ('
      'query TEXT PRIMARY KEY NOT NULL, '
      'searchedAt INTEGER NOT NULL, '
      'is_nsfw INTEGER NOT NULL DEFAULT 1)',
    );
  }

  /// Backfills missing/placeholder metadata (`author`, `viewsLabel`, `coverUrl`)
  /// for [videoId] across all 4 library tables when detail metadata is refreshed.
  Future<void> backfillVideoMetadata({
    required String videoId,
    String author = '',
    String viewsLabel = '',
    String coverUrl = '',
  }) async {
    final trimmedId = videoId.trim();
    if (trimmedId.isEmpty) return;
    final cleanAuthor = _sanitizeAuthorForBackfill(author);
    final cleanViews = _sanitizeViewsForBackfill(viewsLabel);
    final cleanCover = coverUrl.trim();
    if (cleanAuthor.isEmpty && cleanViews.isEmpty && cleanCover.isEmpty) return;

    await transaction(() async {
      const tables = [
        'favorite_items',
        'watch_history',
        'watch_later',
        'downloads',
      ];
      for (final table in tables) {
        if (cleanAuthor.isNotEmpty) {
          await customUpdate(
            "UPDATE $table SET author = ? WHERE videoId = ? AND "
            "(TRIM(author) = '' OR LOWER(TRIM(author)) = 'zakoviewer' "
            "OR TRIM(author) IN ('未知', '未知人物', '--'))",
            variables: [
              Variable.withString(cleanAuthor),
              Variable.withString(trimmedId),
            ],
          );
        }
        if (cleanViews.isNotEmpty) {
          await customUpdate(
            "UPDATE $table SET viewsLabel = ? WHERE videoId = ? AND "
            "(TRIM(viewsLabel) = '' OR TRIM(viewsLabel) IN ('0', '0次', '0次播放', '播放 0', '播放: 0', '--'))",
            variables: [
              Variable.withString(cleanViews),
              Variable.withString(trimmedId),
            ],
          );
        }
        if (cleanCover.isNotEmpty) {
          await customUpdate(
            "UPDATE $table SET coverUrl = ? WHERE videoId = ? AND TRIM(coverUrl) = ''",
            variables: [
              Variable.withString(cleanCover),
              Variable.withString(trimmedId),
            ],
          );
        }
      }
    });
    markTablesUpdated({
      favoriteItemsTable,
      watchHistoryTable,
      watchLaterTable,
      downloadsTable,
    });
  }

  static String _sanitizeAuthorForBackfill(String raw) {
    final trimmed = raw.trim();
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

  static String _sanitizeViewsForBackfill(String raw) {
    final trimmed = raw.trim();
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

  Future<void> _ensureDefaultRootFolder() async {
    final row = await customSelect(
      'SELECT COUNT(*) AS cnt FROM favorite_folders WHERE parentId IS NULL',
    ).getSingle();
    if (row.read<int>('cnt') == 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      await customInsert(
        'INSERT INTO favorite_folders (parentId, name, createdAt, updatedAt) '
        'VALUES (NULL, ?, ?, ?)',
        variables: [
          Variable.withString('根目录'),
          Variable.withInt(now),
          Variable.withInt(now),
        ],
      );
      markTablesUpdated({favoriteFoldersTable});
    }
  }

  static Future<void> _migrateLegacyDatabaseFile(
    String dbDir, {
    void Function(ZakoLogLevel level, String tag, String message)? onLog,
  }) async {
    final oldDb = File(path.join(dbDir, 'neoviewer.db'));
    final newDb = File(path.join(dbDir, 'zakoviewer.db'));
    if (!await oldDb.exists() || await newDb.exists()) return;
    try {
      await oldDb.rename(newDb.path);
      for (final suffix in const ['-wal', '-shm']) {
        final oldAux = File('${oldDb.path}$suffix');
        if (await oldAux.exists()) {
          await oldAux.rename('${newDb.path}$suffix');
        }
      }
      onLog?.call(
        ZakoLogLevel.info,
        'ZakoDatabase',
        'Migrated legacy neoviewer.db -> zakoviewer.db',
      );
    } on FileSystemException catch (e) {
      onLog?.call(
        ZakoLogLevel.warn,
        'ZakoDatabase',
        'Legacy DB rename skipped: ${formatLogFields({'errorType': e.runtimeType, 'error': e.message})}',
      );
    }
  }
}

/// Optional lazy database handle; `null` in pure in-memory widget tests.
final zakoDatabaseProvider = Provider<ZakoDatabase?>((ref) => null);
