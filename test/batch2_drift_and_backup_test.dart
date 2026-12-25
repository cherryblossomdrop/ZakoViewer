import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart' as sq;
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/backup/backup_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart'
    show FavoriteFolder, FavoriteVideo;
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';

Future<Directory> _makeTempDir(String prefix) async {
  final dir = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });
  return dir;
}

void main() {
  group('ZakoDatabase lifecycle & migrations', () {
    test('lazyFile performs zero sync I/O on construction and migrates neoviewer.db', () async {
      final dir = await _makeTempDir('zako_db_lazy_');
      final dbDir = path.join(dir.path, 'db');
      await Directory(dbDir).create(recursive: true);

      // Seed legacy neoviewer.db + aux files at schema v1.
      final oldPath = path.join(dbDir, 'neoviewer.db');
      final raw = sq.sqlite3.open(oldPath);
      raw.execute('PRAGMA user_version = 1;');
      raw.execute('CREATE TABLE favorite_folders (id INTEGER PRIMARY KEY AUTOINCREMENT, parentId INTEGER, name TEXT NOT NULL, createdAt INTEGER NOT NULL, updatedAt INTEGER NOT NULL);');
      raw.execute("INSERT INTO favorite_folders (parentId, name, createdAt, updatedAt) VALUES (NULL, '根目录', 1000, 1000);");
      raw.execute('CREATE TABLE favorite_items (id INTEGER PRIMARY KEY AUTOINCREMENT, folderId INTEGER NOT NULL, videoId TEXT NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT \'\', duration TEXT NOT NULL DEFAULT \'\', isVip INTEGER NOT NULL DEFAULT 0, addedAt INTEGER NOT NULL);');
      raw.execute('CREATE TABLE watch_history (videoId TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT \'\', duration TEXT NOT NULL DEFAULT \'\', isVip INTEGER NOT NULL DEFAULT 0, watchedAt INTEGER NOT NULL, playbackPositionMs INTEGER NOT NULL DEFAULT 0, totalDurationMs INTEGER NOT NULL DEFAULT 0);');
      raw.execute('CREATE TABLE watch_later (videoId TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT \'\', duration TEXT NOT NULL DEFAULT \'\', isVip INTEGER NOT NULL DEFAULT 0, addedAt INTEGER NOT NULL);');
      raw.execute('CREATE TABLE downloads (videoId TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT \'\', savePath TEXT NOT NULL, totalBytes INTEGER NOT NULL DEFAULT 0, downloadedBytes INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT \'PENDING\', errorMessage TEXT, speedBps INTEGER NOT NULL DEFAULT 0, activeNodesCount INTEGER NOT NULL DEFAULT 0, createdAt INTEGER NOT NULL, completedAt INTEGER);');
      raw.close();
      await File('$oldPath-wal').writeAsString('wal');
      await File('$oldPath-shm').writeAsString('shm');

      final newPath = path.join(dbDir, 'zakoviewer.db');
      final db = ZakoDatabase.lazyFile(dbDir);
      addTearDown(db.close);

      // Before first query: zero I/O has happened, so neoviewer.db is untouched.
      expect(await File(oldPath).exists(), isTrue);
      expect(await File(newPath).exists(), isFalse);

      // First query triggers migration + schema upgrade v1 -> v5.
      final folders = await db.favoriteDao.getAllFolders();
      expect(folders.single.name, '根目录');
      expect(await File(newPath).exists(), isTrue);
      expect(await File(oldPath).exists(), isFalse);
      expect(await File('$newPath-wal').exists(), isTrue);
      expect(await File('$newPath-shm').exists(), isTrue);

      await db.downloadDao.insertOrUpdate(
        const DownloadEntity(
          videoId: 'v_mig',
          title: 'Migrated',
          savePath: '/tmp/v_mig.mp4',
          createdAt: 1000,
          cdnUrlsJson: '["https://cdn.example/1.mp4"]',
          duration: '04:20',
          author: '创作者A',
          viewsLabel: '2.3万',
        ),
      );
      await db.searchHistoryDao.insertOrUpdate('v5 upgraded');
      final migDl = await db.downloadDao.getByVideoId('v_mig');
      expect(migDl?.duration, '04:20');
      expect(migDl?.author, '创作者A');
      expect(migDl?.viewsLabel, '2.3万');
      expect((await db.searchHistoryDao.getAll()).single.query, 'v5 upgraded');
    });
  });

  group('Reactive Drift DAOs & Repositories', () {
    test('streams emit updates, cascade folder deletion, and cap search_history at 50', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);

      final folderEvents = <List<FavoriteFolderEntity>>[];
      final itemEvents = <List<FavoriteItemEntity>>[];
      final histEvents = <List<WatchHistoryEntity>>[];
      final laterEvents = <List<WatchLaterEntity>>[];
      final dlEvents = <List<DownloadEntity>>[];
      final searchEvents = <List<SearchHistoryEntity>>[];

      final subs = [
        db.watchFolders().listen(folderEvents.add),
        db.watchItems().listen(itemEvents.add),
        db.watchWatchHistory().listen(histEvents.add),
        db.watchWatchLater().listen(laterEvents.add),
        db.watchDownloads().listen(dlEvents.add),
        db.watchSearchHistory().listen(searchEvents.add),
      ];
      addTearDown(() async {
        for (final s in subs) {
          await s.cancel();
        }
      });

      final root = await db.favoriteDao.ensureRootFolder();
      final subA = await db.favoriteDao.insertFolder(parentId: root.id, name: 'ParentA');
      final subB = await db.favoriteDao.insertFolder(parentId: subA, name: 'ChildB');
      await db.favoriteDao.insertItem(
        const FavoriteItemEntity(id: 0, folderId: 1, videoId: 'v_root', title: 'RootVideo', addedAt: 10),
      );
      await db.favoriteDao.insertItem(
        FavoriteItemEntity(id: 0, folderId: subB, videoId: 'v_child', title: 'ChildVideo', addedAt: 20),
      );

      await db.watchHistoryDao.insertOrUpdate(
        const WatchHistoryEntity(videoId: 'h1', title: 'Hist1', watchedAt: 100, playbackPositionMs: 15000, totalDurationMs: 60000),
      );
      await db.watchLaterDao.insert(
        const WatchLaterEntity(videoId: 'w1', title: 'Later1', addedAt: 200),
      );
      await db.downloadDao.insertOrUpdate(
        const DownloadEntity(videoId: 'd1', title: 'DL1', savePath: '/tmp/d1.mp4', createdAt: 300),
      );

      for (var i = 0; i < 60; i++) {
        await db.searchHistoryDao.insertOrUpdate('query_$i', searchedAt: 1000 + i);
      }

      await pumpEventQueue();
      expect(folderEvents.last.length, 3);
      expect(itemEvents.last.length, 2);
      expect(histEvents.last.single.videoId, 'h1');
      expect(laterEvents.last.single.videoId, 'w1');
      expect(dlEvents.last.single.videoId, 'd1');
      expect(searchEvents.last.length, 50);
      expect(searchEvents.last.first.query, 'query_59');

      // Cascade delete ParentA removes ChildB + v_child, preserving root + v_root.
      await db.favoriteDao.deleteFolders([subA]);
      await pumpEventQueue();
      expect(folderEvents.last.map((f) => f.id).toList(), [root.id]);
      expect(itemEvents.last.map((i) => i.videoId).toList(), ['v_root']);
    });

    test('Drift repositories integrate with Riverpod library notifiers', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);

      final container = ProviderContainer(
        overrides: [
          zakoDatabaseProvider.overrideWithValue(db),
          favoritesRepositoryProvider.overrideWithValue(DriftFavoritesRepository(db)),
          downloadsRepositoryProvider.overrideWithValue(DriftDownloadsRepository(db)),
          historyRepositoryProvider.overrideWithValue(DriftHistoryRepository(db)),
        ],
      );
      addTearDown(container.dispose);

      final favNotifier = container.read(favoritesStoreProvider.notifier);
      final folderId = favNotifier.createFolder('纪录片精选');
      favNotifier.addVideoToFolder('v01', folderId, customTitle: '测试短片');
      container.read(searchHistoryProvider.notifier).add('Drift Reactive');

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(container.read(favoritesStoreProvider).folders.any((f) => f.name == '纪录片精选'), isTrue);
      expect(container.read(favoritesStoreProvider).items.any((i) => i.videoId == 'v01'), isTrue);
      expect(container.read(searchHistoryProvider), contains('Drift Reactive'));
    });
  });

  group('VideoDurationManager', () {
    test('heals missing durations across all 4 tables via cross-table, local probe, and throttled remote fetch', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);

      final root = await db.favoriteDao.ensureRootFolder();
      // v_cross: missing in favorite_items & watch_later, valid float sec in downloads, totalDurationMs in history.
      await db.favoriteDao.insertItem(
        FavoriteItemEntity(id: 0, folderId: root.id, videoId: 'v_cross', title: 'Cross', duration: '00:00', addedAt: 1),
      );
      await db.watchLaterDao.insert(
        const WatchLaterEntity(videoId: 'v_cross', title: 'Cross', duration: '', addedAt: 1),
      );
      await db.watchHistoryDao.insertOrUpdate(
        const WatchHistoryEntity(videoId: 'v_cross', title: 'Cross', duration: '', watchedAt: 1, totalDurationMs: 125000),
      );
      await db.downloadDao.insertOrUpdate(
        const DownloadEntity(videoId: 'v_cross', title: 'Cross', savePath: '/tmp/cross.mp4', duration: '6515.63', createdAt: 1),
      );

      // v_local: missing in favorite_items & downloads, healed by local probe.
      await db.favoriteDao.insertItem(
        FavoriteItemEntity(id: 0, folderId: root.id, videoId: 'v_local', title: 'Local', duration: '--:--', addedAt: 2),
      );
      await db.downloadDao.insertOrUpdate(
        const DownloadEntity(videoId: 'v_local', title: 'Local', savePath: '/tmp/local.mp4', status: DownloadEntity.statusCompleted, duration: '', createdAt: 2),
      );

      // v_remote_1..3: healed by throttled remote fetcher (max concurrency <= 2).
      for (final id in ['v_remote_1', 'v_remote_2', 'v_remote_3']) {
        await db.favoriteDao.insertItem(
          FavoriteItemEntity(id: 0, folderId: root.id, videoId: id, title: id, duration: '', addedAt: 3),
        );
      }

      var activeRemote = 0;
      var peakConcurrentRemote = 0;
      final logs = <String>[];
      final manager = VideoDurationManager(
        db,
        onLog: (level, tag, msg) => logs.add('${level.label}:$tag:$msg'),
      );

      final healed = await manager.syncMissingDurations(
        localMetadataProbe: (localPath) async =>
            localPath == '/tmp/local.mp4' ? '330' : null,
        remoteDurationFetcher: (videoId) async {
          activeRemote++;
          if (activeRemote > peakConcurrentRemote) peakConcurrentRemote = activeRemote;
          await Future<void>.delayed(const Duration(milliseconds: 25));
          activeRemote--;
          return '95';
        },
      );

      expect(healed, 5);
      expect(peakConcurrentRemote, lessThanOrEqualTo(2));
      expect(logs.any((l) => l.contains('VideoDurationManager')), isTrue);

      final favs = await db.favoriteDao.getAllItems();
      expect(favs.firstWhere((f) => f.videoId == 'v_cross').duration, '01:48:35');
      expect(favs.firstWhere((f) => f.videoId == 'v_local').duration, '05:30');
      expect(favs.firstWhere((f) => f.videoId == 'v_remote_1').duration, '01:35');
      expect((await db.watchLaterDao.getAll()).single.duration, '01:48:35');
      expect((await db.watchHistoryDao.getAll()).single.duration, '01:48:35');
      expect((await db.downloadDao.getByVideoId('v_local'))?.duration, '05:30');
    });
  });

  group('BackupRestoreManager Isolate ZIP & Room v4 compatibility', () {
    test('exports ZIP with backup.json, covers/, and videos/, and imports Room v4 fixture in merge & overwrite modes', () async {
      final tempDir = await _makeTempDir('zako_backup_test_');
      final cacheDir = path.join(tempDir.path, 'cache');
      await Directory(path.join(cacheDir, 'covers')).create(recursive: true);
      await Directory(path.join(cacheDir, 'downloads')).create(recursive: true);

      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);

      final root = await db.favoriteDao.ensureRootFolder();
      final subId = await db.favoriteDao.insertFolder(parentId: root.id, name: '本地目录');
      await db.favoriteDao.insertItem(
        FavoriteItemEntity(id: 0, folderId: subId, videoId: 'v_exp', title: 'Exported', coverUrl: 'https://img.example/v_exp.jpg', duration: '03:12', addedAt: 100),
      );
      await File(path.join(cacheDir, 'covers', 'v_exp.jpg')).writeAsBytes([1, 2, 3, 4]);
      final videoFile = File(path.join(cacheDir, 'downloads', 'Exported-v_exp.mp4'));
      await videoFile.writeAsBytes([9, 8, 7, 6, 5]);
      await db.downloadDao.insertOrUpdate(
        DownloadEntity(videoId: 'v_exp', title: 'Exported', savePath: videoFile.path, totalBytes: 5, downloadedBytes: 5, status: DownloadEntity.statusCompleted, createdAt: 100, completedAt: 100, duration: '03:12'),
      );

      final manager = BackupRestoreManager(database: db, cacheDir: cacheDir);
      final exportResult = await manager.exportBackup(includeOfflineVideos: true);
      expect(exportResult.success, isTrue);
      expect(exportResult.coverCount, 1);
      expect(exportResult.videoCount, 1);

      final zipBytes = await File(exportResult.filePath!).readAsBytes();
      final archive = ZipDecoder().decodeBytes(zipBytes);
      final names = archive.files.map((f) => f.name).toSet();
      expect(names, containsAll(['backup.json', 'covers/v_exp.jpg', 'videos/Exported-v_exp.mp4']));

      // Build genuine Room v4 ZIP fixture with nested tree, dead Android coverUrl, and embedded mp4.
      final roomV4Bundle = {
        'version': 1,
        'exportedAt': 1732600000000,
        'folders': [
          {'id': 1, 'parentId': null, 'name': '根目录', 'createdAt': 10, 'updatedAt': 10},
          {'id': 10, 'parentId': 1, 'name': '本地目录', 'createdAt': 20, 'updatedAt': 20},
          {'id': 20, 'parentId': 10, 'name': '深层子目录', 'createdAt': 30, 'updatedAt': 30},
        ],
        'favoriteItems': [
          {'id': 1, 'folderId': 10, 'videoId': 'v_exp', 'title': 'DuplicateInSub', 'coverUrl': '', 'duration': '03:12', 'isVip': false, 'addedAt': 40},
          {'id': 2, 'folderId': 20, 'videoId': 'v_room', 'title': 'RoomVideo', 'coverUrl': '/data/user/0/moe.zako.viewer/cache/covers/v_room.jpg', 'duration': '12:34', 'isVip': true, 'addedAt': 50},
        ],
        'watchHistory': [
          {'videoId': 'v_room', 'title': 'RoomVideo', 'coverUrl': 'https://cdn.example/ok.jpg', 'duration': '12:34', 'isVip': true, 'watchedAt': 60, 'playbackPositionMs': 5000, 'totalDurationMs': 754000},
        ],
        'watchLater': [
          {'videoId': 'v_room', 'title': 'RoomVideo', 'coverUrl': '/data/data/moe.zako.viewer/files/x.jpg', 'duration': '12:34', 'isVip': false, 'addedAt': 70},
        ],
        'downloads': <Map<String, dynamic>>[],
      };

      final fixtureArchive = Archive()
        ..addFile(ArchiveFile.string('backup.json', jsonEncode(roomV4Bundle)))
        ..addFile(ArchiveFile.bytes('covers/v_room.jpg', [5, 5, 5]))
        ..addFile(ArchiveFile.bytes('videos/RoomVideo-v_room.mp4', [1, 2, 3, 4, 5, 6]));
      final fixturePath = path.join(tempDir.path, 'room_v4_fixture.zip');
      await File(fixturePath).writeAsBytes(ZipEncoder().encodeBytes(fixtureArchive));

      // Merge mode: remaps id=10 onto existing '本地目录', creates '深层子目录', deduplicates v_exp.
      final mergeRes = await manager.restoreBackup(filePath: fixturePath, strategy: RestoreStrategy.merge);
      expect(mergeRes.success, isTrue);

      final mergedFolders = await db.favoriteDao.getAllFolders();
      expect(mergedFolders.length, 3);
      final mergedSub = mergedFolders.firstWhere((f) => f.name == '本地目录');
      final mergedDeep = mergedFolders.firstWhere((f) => f.name == '深层子目录');
      expect(mergedDeep.parentId, mergedSub.id);

      final mergedItems = await db.favoriteDao.getAllItems();
      expect(mergedItems.length, 2);
      final roomItem = mergedItems.firstWhere((i) => i.videoId == 'v_room');
      expect(roomItem.folderId, mergedDeep.id);
      expect(roomItem.coverUrl, ''); // Dead /data/user/0/... path cleansed
      expect(roomItem.duration, '12:34');

      expect((await db.watchHistoryDao.getAll()).single.coverUrl, 'https://cdn.example/ok.jpg');
      expect((await db.watchLaterDao.getAll()).single.coverUrl, '');
      final reconciledDl = await db.downloadDao.getByVideoId('v_room');
      expect(reconciledDl?.status, DownloadEntity.statusCompleted);
      expect(reconciledDl?.duration, '12:34');
      expect(reconciledDl?.coverUrl, 'https://cdn.example/ok.jpg');

      // Overwrite mode: clears prior v_exp and keeps single root + fixture tree.
      final overwriteRes = await manager.restoreBackup(filePath: fixturePath, strategy: RestoreStrategy.overwrite);
      expect(overwriteRes.success, isTrue);
      final overwrittenFolders = await db.favoriteDao.getAllFolders();
      expect(overwrittenFolders.where((f) => f.parentId == null).length, 1);
      expect((await db.favoriteDao.getAllItems()).any((i) => i.title == 'Exported'), isFalse);
      expect((await db.favoriteDao.getAllItems()).any((i) => i.videoId == 'v_room'), isTrue);

      // Verify BackupRestoreNotifier integrates cleanly with real BackupRestoreManager.
      final container = ProviderContainer(
        overrides: [
          zakoDatabaseProvider.overrideWithValue(db),
          storagePathsProvider.overrideWithValue(
            AppStoragePaths(rootDir: tempDir.path, dbDir: tempDir.path, cacheDir: cacheDir, logsDir: tempDir.path, configDir: tempDir.path),
          ),
        ],
      );
      addTearDown(container.dispose);
      expect(await container.read(backupRestoreProvider.notifier).exportBackup(), isTrue);
      expect(container.read(backupRestoreProvider).availableBackups, isNotEmpty);
    });

    test('v8 -> v9 migration adds Fail-Closed is_nsfw=1 and backfills msn_news downloads to 0', () async {
      final dir = await _makeTempDir('zako_db_v8_to_v9_');
      final dbDir = path.join(dir.path, 'db');
      await Directory(dbDir).create(recursive: true);
      final dbFile = File(path.join(dbDir, 'zakoviewer.db'));
      final raw = sq.sqlite3.open(dbFile.path);
      try {
        raw.execute('PRAGMA user_version = 8;');
        raw.execute('''
          CREATE TABLE favorite_folders (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            parentId INTEGER,
            name TEXT NOT NULL,
            createdAt INTEGER NOT NULL,
            updatedAt INTEGER NOT NULL
          );
          INSERT INTO favorite_folders (parentId, name, createdAt, updatedAt) VALUES (NULL, '根目录', 1000, 1000);
          CREATE TABLE favorite_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            folderId INTEGER NOT NULL,
            videoId TEXT NOT NULL,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            isVip INTEGER NOT NULL DEFAULT 0,
            addedAt INTEGER NOT NULL
          );
          CREATE TABLE watch_history (
            videoId TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            isVip INTEGER NOT NULL DEFAULT 0,
            watchedAt INTEGER NOT NULL,
            playbackPositionMs INTEGER NOT NULL DEFAULT 0,
            totalDurationMs INTEGER NOT NULL DEFAULT 0
          );
          CREATE TABLE watch_later (
            videoId TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            isVip INTEGER NOT NULL DEFAULT 0,
            addedAt INTEGER NOT NULL
          );
          CREATE TABLE downloads (
            videoId TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            savePath TEXT NOT NULL,
            totalBytes INTEGER NOT NULL DEFAULT 0,
            downloadedBytes INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'PENDING',
            errorMessage TEXT,
            speedBps INTEGER NOT NULL DEFAULT 0,
            activeNodesCount INTEGER NOT NULL DEFAULT 0,
            createdAt INTEGER NOT NULL,
            completedAt INTEGER,
            cdnUrlsJson TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            sourceId TEXT NOT NULL DEFAULT '',
            quality TEXT NOT NULL DEFAULT '',
            lastLineName TEXT
          );
          CREATE TABLE search_history (
            query TEXT NOT NULL PRIMARY KEY,
            searchedAt INTEGER NOT NULL
          );
        ''');
        raw.execute("INSERT INTO favorite_items (folderId, videoId, title, addedAt) VALUES (1, 'v1', 'T1', 1000);");
        raw.execute("INSERT INTO watch_history (videoId, title, watchedAt) VALUES ('v1', 'T1', 1000);");
        raw.execute("INSERT INTO watch_later (videoId, title, addedAt) VALUES ('v1', 'T1', 1000);");
        raw.execute("INSERT INTO downloads (videoId, title, savePath, status, createdAt, sourceId) VALUES ('d_msn', 'News', '/tmp/a', 'COMPLETED', 1000, 'msn_news');");
        raw.execute("INSERT INTO downloads (videoId, title, savePath, status, createdAt, sourceId) VALUES ('d_ext', 'Ext', '/tmp/b', 'COMPLETED', 1000, 'ext_vid');");
        raw.execute("INSERT INTO search_history VALUES ('legacy_q', 1000);");
      } finally {
        raw.close();
      }

      final db = ZakoDatabase.lazyFile(dbDir);
      addTearDown(db.close);

      expect((await db.favoriteDao.getAllItems()).single.isNsfw, isTrue);
      expect((await db.watchHistoryDao.getAll()).single.isNsfw, isTrue);
      expect((await db.watchLaterDao.getAll()).single.isNsfw, isTrue);
      expect((await db.searchHistoryDao.getAll()).single.isNsfw, isTrue);
      expect((await db.downloadDao.getByVideoId('d_msn'))?.isNsfw, isFalse);
      expect((await db.downloadDao.getByVideoId('d_ext'))?.isNsfw, isTrue);

      // Backup JSON Fail-Closed defaults & explicit SFW preservation.
      expect(
        FavoriteItemEntity.fromJson({'id': 'x', 'videoId': 'v', 'folderId': 'r', 'title': 'T'}).isNsfw,
        isTrue,
      );
      expect(
        FavoriteItemEntity.fromJson({'id': 'x', 'videoId': 'v', 'folderId': 'r', 'title': 'T', 'isNsfw': false}).isNsfw,
        isFalse,
      );
      expect(
        DownloadEntity.fromJson({'videoId': 'm1', 'title': 'M', 'sourceId': 'msn_news'}).isNsfw,
        isFalse,
      );
      expect(
        DownloadEntity.fromJson({'videoId': 'e1', 'title': 'E', 'sourceId': 'ext_vid'}).isNsfw,
        isTrue,
      );
    });

    test('migrates v9 -> v10 favorite_folders.is_nsfw and round-trips folder NSFW via Drift & backup merge', () async {
      final dir = await Directory.systemTemp.createTemp('zako_v10_folder_nsfw_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final dbDir = path.join(dir.path, 'db');
      await Directory(dbDir).create(recursive: true);
      final raw = sq.sqlite3.open(path.join(dbDir, 'zakoviewer.db'));
      try {
        raw.execute('PRAGMA user_version = 9;');
        raw.execute('''
          CREATE TABLE favorite_folders (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            parentId INTEGER,
            name TEXT NOT NULL,
            createdAt INTEGER NOT NULL,
            updatedAt INTEGER NOT NULL
          );
          INSERT INTO favorite_folders (id, parentId, name, createdAt, updatedAt) VALUES (1, NULL, '根目录', 1000, 1000);
          INSERT INTO favorite_folders (id, parentId, name, createdAt, updatedAt) VALUES (2, 1, 'VR', 1000, 1000);
          CREATE TABLE favorite_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            folderId INTEGER NOT NULL,
            videoId TEXT NOT NULL,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            isVip INTEGER NOT NULL DEFAULT 0,
            is_nsfw INTEGER NOT NULL DEFAULT 1,
            addedAt INTEGER NOT NULL
          );
          CREATE TABLE watch_history (
            videoId TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            isVip INTEGER NOT NULL DEFAULT 0,
            is_nsfw INTEGER NOT NULL DEFAULT 1,
            watchedAt INTEGER NOT NULL,
            playbackPositionMs INTEGER NOT NULL DEFAULT 0,
            totalDurationMs INTEGER NOT NULL DEFAULT 0
          );
          CREATE TABLE watch_later (
            videoId TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            isVip INTEGER NOT NULL DEFAULT 0,
            is_nsfw INTEGER NOT NULL DEFAULT 1,
            addedAt INTEGER NOT NULL
          );
          CREATE TABLE downloads (
            videoId TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            savePath TEXT NOT NULL,
            totalBytes INTEGER NOT NULL DEFAULT 0,
            downloadedBytes INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'PENDING',
            errorMessage TEXT,
            speedBps INTEGER NOT NULL DEFAULT 0,
            activeNodesCount INTEGER NOT NULL DEFAULT 0,
            createdAt INTEGER NOT NULL,
            completedAt INTEGER,
            cdnUrlsJson TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            sourceId TEXT NOT NULL DEFAULT '',
            quality TEXT NOT NULL DEFAULT '',
            lastLineName TEXT,
            is_nsfw INTEGER NOT NULL DEFAULT 1
          );
          CREATE TABLE search_history (
            query TEXT NOT NULL PRIMARY KEY,
            searchedAt INTEGER NOT NULL,
            is_nsfw INTEGER NOT NULL DEFAULT 1
          );
        ''');
      } finally {
        raw.close();
      }

      final db = ZakoDatabase.lazyFile(dbDir);
      addTearDown(db.close);
      expect(db.schemaVersion, 11);

      final migratedFolders = await db.favoriteDao.getAllFolders();
      expect(migratedFolders.map((f) => (f.name, f.isNsfw)), [
        ('根目录', false),
        ('VR', false),
      ]);

      final repo = DriftFavoritesRepository(db);
      final initial = await repo.watchFolders().first;
      final vr = initial.singleWhere((f) => f.name == 'VR');
      await repo.saveFolders([
        for (final f in initial)
          if (f.id == vr.id) f.copyWith(isNsfw: true) else f,
      ]);
      final updated = await db.favoriteDao.getAllFolders();
      expect(updated.singleWhere((f) => f.name == 'VR').isNsfw, isTrue);
      // Root folder can never be marked NSFW even via DAO.
      await db.favoriteDao.setFolderNsfw(1, true);
      expect((await db.favoriteDao.getRootFolder())?.isNsfw, isFalse);

      // Export & restore into a fresh DB preserves folder isNsfw.
      final manager = BackupRestoreManager(
        database: db,
        cacheDir: path.join(dir.path, 'cache'),
        defaultDownloadsDir: path.join(dir.path, 'dl'),
      );
      final exported = await manager.exportBackup();
      expect(exported.success, isTrue);

      final db2 = ZakoDatabase.inMemory();
      addTearDown(db2.close);
      final manager2 = BackupRestoreManager(
        database: db2,
        cacheDir: path.join(dir.path, 'cache2'),
        defaultDownloadsDir: path.join(dir.path, 'dl2'),
      );
      final restored = await manager2.restoreBackup(
        filePath: exported.filePath!,
        strategy: RestoreStrategy.overwrite,
      );
      expect(restored.success, isTrue);
      final restoredFolders = await db2.favoriteDao.getAllFolders();
      expect(restoredFolders.singleWhere((f) => f.name == 'VR').isNsfw, isTrue);
      expect(restoredFolders.singleWhere((f) => f.parentId == null).isNsfw, isFalse);
    });
    test('migrates v10 -> v11 downloads.is_repairing and round-trips paused repair marker', () async {
      final dir = await Directory.systemTemp.createTemp('zako_v11_repairing_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final dbDir = path.join(dir.path, 'db');
      await Directory(dbDir).create(recursive: true);
      final raw = sq.sqlite3.open(path.join(dbDir, 'zakoviewer.db'));
      try {
        raw.execute('PRAGMA user_version = 10;');
        raw.execute('''
          CREATE TABLE favorite_folders (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            parentId INTEGER,
            name TEXT NOT NULL,
            createdAt INTEGER NOT NULL,
            updatedAt INTEGER NOT NULL,
            is_nsfw INTEGER NOT NULL DEFAULT 0
          );
          INSERT INTO favorite_folders (id, parentId, name, createdAt, updatedAt) VALUES (1, NULL, '根目录', 1000, 1000);
          CREATE TABLE downloads (
            videoId TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            coverUrl TEXT NOT NULL DEFAULT '',
            savePath TEXT NOT NULL,
            totalBytes INTEGER NOT NULL DEFAULT 0,
            downloadedBytes INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'PENDING',
            errorMessage TEXT,
            speedBps INTEGER NOT NULL DEFAULT 0,
            activeNodesCount INTEGER NOT NULL DEFAULT 0,
            createdAt INTEGER NOT NULL,
            completedAt INTEGER,
            cdnUrlsJson TEXT NOT NULL DEFAULT '',
            duration TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '',
            viewsLabel TEXT NOT NULL DEFAULT '',
            sourceId TEXT NOT NULL DEFAULT '',
            quality TEXT NOT NULL DEFAULT '',
            lastLineName TEXT,
            is_nsfw INTEGER NOT NULL DEFAULT 1
          );
          INSERT INTO downloads (videoId, title, savePath, totalBytes, downloadedBytes, status, createdAt)
            VALUES ('paused1', 'Paused Repair', '/dl/Title.mp4.part', 1000, 180, 'PAUSED', 1000);
        ''');
      } finally {
        raw.close();
      }

      final db = ZakoDatabase.lazyFile(dbDir);
      addTearDown(db.close);
      expect(db.schemaVersion, 11);

      // Pre-v11 rows migrate with the marker off, data intact.
      var rows = await db.downloadDao.getAll();
      expect(rows.single.videoId, 'paused1');
      expect(rows.single.status, DownloadEntity.statusPaused);
      expect(rows.single.downloadedBytes, 180);
      expect(rows.single.isRepairing, isFalse);

      // A paused repair marker round-trips through the DAO.
      await db.downloadDao.insertOrUpdate(
        rows.single.copyWith(isRepairing: true),
      );
      rows = await db.downloadDao.getAll();
      expect(rows.single.isRepairing, isTrue);
      expect(rows.single.status, DownloadEntity.statusPaused);

      // Completion clears the marker at the DB layer.
      await db.downloadDao.insertOrUpdate(
        rows.single.copyWith(
          status: DownloadEntity.statusCompleted,
          isRepairing: true,
        ),
      );
      rows = await db.downloadDao.getAll();
      expect(rows.single.status, DownloadEntity.statusCompleted);
      expect(rows.single.isRepairing, isFalse);

      // Old backups without the field read as not repairing.
      final legacy = DownloadEntity.fromJson({
        'videoId': 'old1',
        'title': 'Old',
        'savePath': '/dl/old.mp4',
        'status': 'PAUSED',
        'createdAt': 1000,
      });
      expect(legacy.isRepairing, isFalse);
    });
  });

  group('Merge restore anti-rollback & favorites cold-start barrier', () {
    Future<File> writeBundleZip(
      Directory dir,
      String name,
      Map<String, dynamic> bundle, {
      Map<String, List<int>> videos = const {},
    }) async {
      final archive = Archive()
        ..addFile(ArchiveFile.string('backup.json', jsonEncode(bundle)));
      videos.forEach((n, bytes) => archive.addFile(ArchiveFile.bytes('videos/$n', bytes)));
      final file = File(path.join(dir.path, name));
      await file.writeAsBytes(ZipEncoder().encodeBytes(archive));
      return file;
    }

    Map<String, dynamic> bundleOf({
      List<dynamic> downloads = const [],
      List<dynamic> history = const [],
    }) => {
      'version': 1,
      'exportedAt': 1732600000000,
      'folders': [
        {'id': 1, 'parentId': null, 'name': '根目录', 'createdAt': 10, 'updatedAt': 10},
      ],
      'favoriteItems': <dynamic>[],
      'watchHistory': history,
      'watchLater': <dynamic>[],
      'downloads': downloads,
    };

    test('merge downloads keep local completed/progress, skip ghost, rebind by exact file name', () async {
      final dir = await _makeTempDir('zako_merge_dl_');
      final cacheDir = path.join(dir.path, 'cache');
      final dlDir = path.join(dir.path, 'downloads');
      await Directory(dlDir).create(recursive: true);
      final doneFile = File(path.join(dlDir, 'Done-v_done.mp4'));
      await doneFile.writeAsBytes([1, 2, 3, 4, 5]);
      final rebindFile = File(path.join(dlDir, 'Rebind-v_rebind.mp4'));
      await rebindFile.writeAsBytes([1, 2, 3, 4, 5, 6, 7]);

      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      await db.favoriteDao.ensureRootFolder();
      await db.downloadDao.insertOrUpdate(DownloadEntity(
        videoId: 'v_done', title: 'Done', savePath: doneFile.path,
        totalBytes: 5, downloadedBytes: 5,
        status: DownloadEntity.statusCompleted, createdAt: 100, completedAt: 111,
      ));
      await db.downloadDao.insertOrUpdate(const DownloadEntity(
        videoId: 'v_prog', title: 'Prog', savePath: '/local/Prog-v_prog.mp4',
        totalBytes: 1000, downloadedBytes: 900,
        status: DownloadEntity.statusPaused, createdAt: 100,
      ));

      final zip = await writeBundleZip(dir, 'merge_dl.zip', bundleOf(downloads: [
        {'videoId': 'v_done', 'title': 'DoneOld', 'coverUrl': 'https://img.example/done.jpg', 'savePath': '/other/Done-v_done.mp4', 'totalBytes': 999, 'downloadedBytes': 10, 'status': 'DOWNLOADING', 'createdAt': 50, 'duration': '03:00', 'author': '作者D', 'viewsLabel': '1万', 'sourceId': 'src1'},
        {'videoId': 'v_prog', 'title': 'Prog', 'savePath': '/other/Prog-v_prog.mp4', 'totalBytes': 1000, 'downloadedBytes': 100, 'status': 'DOWNLOADING', 'createdAt': 50},
        {'videoId': 'v_ghost', 'title': 'Ghost', 'savePath': '/other/Ghost-v_ghost.mp4', 'totalBytes': 500, 'downloadedBytes': 500, 'status': 'COMPLETED', 'createdAt': 50, 'completedAt': 60},
        {'videoId': 'v_rebind', 'title': 'Rebind', 'savePath': '/other/Rebind-v_rebind.mp4', 'totalBytes': 999, 'downloadedBytes': 999, 'status': 'COMPLETED', 'createdAt': 50, 'completedAt': 60},
        {'videoId': 'v_pending', 'title': 'Pending', 'savePath': '/other/Pending-v_pending.mp4', 'totalBytes': 100, 'downloadedBytes': 0, 'status': 'PENDING', 'createdAt': 50},
      ]));
      final logs = <String>[];
      final manager = BackupRestoreManager(
        database: db, cacheDir: cacheDir, defaultDownloadsDir: dlDir,
        onLog: (level, tag, msg) => logs.add(msg),
      );
      final res = await manager.restoreBackup(filePath: zip.path, strategy: RestoreStrategy.merge);
      expect(res.success, isTrue);

      final done = await db.downloadDao.getByVideoId('v_done');
      expect(done?.status, DownloadEntity.statusCompleted);
      expect(done?.savePath, doneFile.path);
      expect(done?.totalBytes, 5);
      expect(done?.completedAt, 111);
      expect(done?.coverUrl, 'https://img.example/done.jpg');
      expect(done?.author, '作者D');
      expect(done?.sourceId, 'src1');
      final prog = await db.downloadDao.getByVideoId('v_prog');
      expect(prog?.downloadedBytes, 900);
      expect(prog?.status, DownloadEntity.statusPaused);
      expect(await db.downloadDao.getByVideoId('v_ghost'), isNull);
      expect(logs.any((l) => l.contains('skippedGhostDownloads=1')), isTrue);
      final rebound = await db.downloadDao.getByVideoId('v_rebind');
      expect(rebound?.status, DownloadEntity.statusCompleted);
      expect(rebound?.savePath, rebindFile.absolute.path);
      expect(rebound?.totalBytes, 7);
      expect(await db.downloadDao.getByVideoId('v_pending'), isNotNull);
    });

    test('merge watch_history keeps newer side and fills missing metadata', () async {
      final dir = await _makeTempDir('zako_merge_hist_');
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      await db.favoriteDao.ensureRootFolder();
      await db.watchHistoryDao.insertOrUpdate(const WatchHistoryEntity(
        videoId: 'h_local_newer', title: 'Local', author: '本地作者',
        watchedAt: 2000, playbackPositionMs: 50000, totalDurationMs: 600000,
      ));
      await db.watchHistoryDao.insertOrUpdate(const WatchHistoryEntity(
        videoId: 'h_backup_newer', title: 'Old', watchedAt: 1000,
        playbackPositionMs: 1000, totalDurationMs: 600000,
      ));
      await db.watchHistoryDao.insertOrUpdate(const WatchHistoryEntity(
        videoId: 'h_tie', title: 'Tie', watchedAt: 3000,
        playbackPositionMs: 8000, totalDurationMs: 600000,
      ));
      final zip = await writeBundleZip(dir, 'merge_hist.zip', bundleOf(history: [
        {'videoId': 'h_local_newer', 'title': 'Backup', 'coverUrl': 'https://img.example/h.jpg', 'duration': '10:00', 'author': '备份作者', 'viewsLabel': '2万', 'watchedAt': 1000, 'playbackPositionMs': 100, 'totalDurationMs': 600000},
        {'videoId': 'h_backup_newer', 'title': 'New', 'watchedAt': 2000, 'playbackPositionMs': 60000, 'totalDurationMs': 600000},
        {'videoId': 'h_tie', 'title': 'TieOld', 'watchedAt': 3000, 'playbackPositionMs': 2000, 'totalDurationMs': 600000},
      ]));
      final manager = BackupRestoreManager(database: db, cacheDir: path.join(dir.path, 'cache'));
      expect((await manager.restoreBackup(filePath: zip.path)).success, isTrue);
      final byId = {for (final h in await db.watchHistoryDao.getAll()) h.videoId: h};
      expect(byId['h_local_newer']?.watchedAt, 2000);
      expect(byId['h_local_newer']?.playbackPositionMs, 50000);
      expect(byId['h_local_newer']?.author, '本地作者');
      expect(byId['h_local_newer']?.coverUrl, 'https://img.example/h.jpg');
      expect(byId['h_local_newer']?.viewsLabel, '2万');
      expect(byId['h_backup_newer']?.playbackPositionMs, 60000);
      expect(byId['h_tie']?.playbackPositionMs, 8000);
    });

    test('reconcile matches hyphenated and hashed long video IDs exactly', () async {
      final dir = await _makeTempDir('zako_reconcile_ids_');
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final root = await db.favoriteDao.ensureRootFolder();
      final longId = 'longvideo_${'x' * 120}';
      await db.favoriteDao.insertItem(FavoriteItemEntity(
        id: 0, folderId: root.id, videoId: 'abc-def-123', title: 'Hyphen', addedAt: 1,
      ));
      await db.favoriteDao.insertItem(FavoriteItemEntity(
        id: 0, folderId: root.id, videoId: longId, title: 'Long', addedAt: 2,
      ));
      final safeLong = CoverCacheManager.sanitizeVideoId(longId);
      final zip = await writeBundleZip(dir, 'reconcile.zip', bundleOf(), videos: {
        'Hyphen-abc-def-123.mp4': [1, 2, 3],
        'Long-$safeLong.mp4': [4, 5, 6, 7],
      });
      final manager = BackupRestoreManager(
        database: db, cacheDir: path.join(dir.path, 'cache'),
        defaultDownloadsDir: path.join(dir.path, 'dl'),
      );
      expect((await manager.restoreBackup(filePath: zip.path)).success, isTrue);
      final hyphen = await db.downloadDao.getByVideoId('abc-def-123');
      expect(hyphen?.status, DownloadEntity.statusCompleted);
      expect(hyphen?.title, 'Hyphen');
      expect(await db.downloadDao.getByVideoId('123'), isNull);
      final long = await db.downloadDao.getByVideoId(longId);
      expect(long?.status, DownloadEntity.statusCompleted);
      expect(long?.title, 'Long');
      expect(long?.totalBytes, 4);
    });

    test('favorites cold-start save before first frame never diff-deletes unseen folders/items', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final root = await db.favoriteDao.ensureRootFolder();
      final subId = await db.favoriteDao.insertFolder(parentId: root.id, name: '既有子目录');
      await db.favoriteDao.insertItem(FavoriteItemEntity(
        id: 0, folderId: subId, videoId: 'v_child', title: 'Child', addedAt: 1,
      ));
      await db.favoriteDao.insertItem(FavoriteItemEntity(
        id: 0, folderId: root.id, videoId: 'v_root', title: 'Root', addedAt: 2,
      ));

      // watchItems before watchFolders: root items still map to 'root'.
      final repo = DriftFavoritesRepository(db);
      final firstItems = await repo.watchItems().first;
      expect(firstItems.singleWhere((i) => i.videoId == 'v_root').folderId, 'root');

      // Fresh repo, no stream subscribed yet: partial saves upsert only.
      final coldRepo = DriftFavoritesRepository(db);
      await coldRepo.saveFolders(const [
        FavoriteFolder(id: 'root', parentId: null, name: '根目录', createdAt: ''),
        FavoriteFolder(id: 'folder_999', parentId: 'root', name: '冷启新建', createdAt: ''),
      ]);
      await coldRepo.saveItems(const [
        FavoriteVideo(id: 'fav_999', folderId: 'root', videoId: 'v_new', customTitle: 'New', addedAt: ''),
      ]);
      final foldersAfterCold = await db.favoriteDao.getAllFolders();
      expect(foldersAfterCold.map((f) => f.name), containsAll(['既有子目录', '冷启新建']));
      final itemsAfterCold = await db.favoriteDao.getAllItems();
      expect(itemsAfterCold.map((i) => i.videoId), containsAll(['v_child', 'v_root', 'v_new']));

      // After the first frame, full diff deletes work again.
      final readyFolders = await coldRepo.watchFolders().first;
      await coldRepo.saveFolders([
        for (final f in readyFolders)
          if (f.name != '既有子目录') f,
      ]);
      final foldersAfterDelete = await db.favoriteDao.getAllFolders();
      expect(foldersAfterDelete.any((f) => f.name == '既有子目录'), isFalse);
      expect(foldersAfterDelete.any((f) => f.name == '冷启新建'), isTrue);
    });

    test('FavoritesStoreNotifier cold-start create/add preserves seeded subfolder', () async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final root = await db.favoriteDao.ensureRootFolder();
      final subId = await db.favoriteDao.insertFolder(parentId: root.id, name: '种子子目录');
      await db.favoriteDao.insertItem(FavoriteItemEntity(
        id: 0, folderId: subId, videoId: 'v_seed', title: 'Seed', addedAt: 1,
      ));
      final container = ProviderContainer(overrides: [
        zakoDatabaseProvider.overrideWithValue(db),
        favoritesRepositoryProvider.overrideWithValue(DriftFavoritesRepository(db)),
        downloadsRepositoryProvider.overrideWithValue(DriftDownloadsRepository(db)),
        historyRepositoryProvider.overrideWithValue(DriftHistoryRepository(db)),
      ]);
      addTearDown(container.dispose);
      final notifier = container.read(favoritesStoreProvider.notifier);
      // Act before the first stream frame can have loaded the seeded tree.
      notifier.createFolder('冷启目录');
      notifier.addVideoToFolder('v_cold', 'root', customTitle: 'Cold');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final dbFolders = await db.favoriteDao.getAllFolders();
      expect(dbFolders.map((f) => f.name), containsAll(['种子子目录', '冷启目录']));
      final dbItems = await db.favoriteDao.getAllItems();
      expect(dbItems.map((i) => i.videoId), containsAll(['v_seed', 'v_cold']));
      final state = container.read(favoritesStoreProvider);
      expect(state.folders.map((f) => f.name), containsAll(['种子子目录', '冷启目录']));
      expect(state.items.map((i) => i.videoId), containsAll(['v_seed', 'v_cold']));
    });
  });
}
