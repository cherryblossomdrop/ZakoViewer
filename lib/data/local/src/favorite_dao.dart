import 'package:drift/drift.dart';

import 'zako_database.dart';
import 'zako_db_models.dart';

/// Reactive Drift DAO for `favorite_folders` and `favorite_items`.
class FavoriteDao {
  FavoriteDao(this._db);

  final ZakoDatabase _db;

  Stream<List<FavoriteFolderEntity>> watchFolders() {
    return _db
        .customSelect(
          'SELECT * FROM favorite_folders ORDER BY parentId ASC, name ASC',
          readsFrom: {_db.favoriteFoldersTable},
        )
        .watch()
        .map((rows) => rows.map(FavoriteFolderEntity.fromRow).toList());
  }

  Stream<List<FavoriteItemEntity>> watchItems() {
    return _db
        .customSelect(
          'SELECT * FROM favorite_items ORDER BY addedAt DESC, id DESC',
          readsFrom: {_db.favoriteItemsTable},
        )
        .watch()
        .map((rows) => rows.map(FavoriteItemEntity.fromRow).toList());
  }

  Future<List<FavoriteFolderEntity>> getAllFolders() async {
    final rows = await _db
        .customSelect(
          'SELECT * FROM favorite_folders ORDER BY parentId ASC, name ASC',
        )
        .get();
    return rows.map(FavoriteFolderEntity.fromRow).toList();
  }

  Future<FavoriteFolderEntity?> getRootFolder() async {
    final rows = await _db
        .customSelect(
          'SELECT * FROM favorite_folders WHERE parentId IS NULL '
          'ORDER BY id ASC LIMIT 1',
        )
        .get();
    if (rows.isEmpty) return null;
    return FavoriteFolderEntity.fromRow(rows.first);
  }

  Future<FavoriteFolderEntity> ensureRootFolder({String name = '根目录'}) async {
    final existing = await getRootFolder();
    if (existing != null) return existing;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = await _db.customInsert(
      'INSERT INTO favorite_folders (parentId, name, createdAt, updatedAt) '
      'VALUES (NULL, ?, ?, ?)',
      variables: [
        Variable.withString(name),
        Variable.withInt(now),
        Variable.withInt(now),
      ],
    );
    _db.markTablesUpdated({_db.favoriteFoldersTable});
    return FavoriteFolderEntity(
      id: id,
      parentId: null,
      name: name,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<int> insertFolder({
    int? parentId,
    required String name,
    bool isNsfw = false,
    int? createdAt,
    int? updatedAt,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final effectiveNsfw = parentId != null && isNsfw;
    final id = await _db.customInsert(
      'INSERT INTO favorite_folders (parentId, name, is_nsfw, createdAt, updatedAt) '
      'VALUES (?, ?, ?, ?, ?)',
      variables: [
        parentId == null ? const Variable<int>(null) : Variable.withInt(parentId),
        Variable.withString(name),
        Variable.withInt(effectiveNsfw ? 1 : 0),
        Variable.withInt(createdAt ?? now),
        Variable.withInt(updatedAt ?? now),
      ],
    );
    _db.markTablesUpdated({_db.favoriteFoldersTable});
    return id;
  }

  Future<void> setFolderNsfw(int folderId, bool isNsfw) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customUpdate(
      'UPDATE favorite_folders SET is_nsfw = ?, updatedAt = ? '
      'WHERE id = ? AND parentId IS NOT NULL',
      variables: [
        Variable.withInt(isNsfw ? 1 : 0),
        Variable.withInt(now),
        Variable.withInt(folderId),
      ],
    );
    _db.markTablesUpdated({_db.favoriteFoldersTable});
  }

  Future<void> renameFolder(int folderId, String newName) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.customUpdate(
      'UPDATE favorite_folders SET name = ?, updatedAt = ? WHERE id = ?',
      variables: [
        Variable.withString(newName),
        Variable.withInt(now),
        Variable.withInt(folderId),
      ],
    );
    _db.markTablesUpdated({_db.favoriteFoldersTable});
  }

  /// Deletes subfolders by [folderIds] (never deleting the root folder).
  ///
  /// Recursively removes descendants as well as CASCADE-linked `favorite_items`.
  Future<void> deleteFolders(List<int> folderIds) async {
    if (folderIds.isEmpty) return;
    final allFolders = await getAllFolders();
    final toDelete = <int>{};
    void collect(int id) {
      final folder = allFolders.where((f) => f.id == id).firstOrNull;
      if (folder == null || folder.parentId == null) return;
      if (!toDelete.add(id)) return;
      for (final child in allFolders.where((f) => f.parentId == id)) {
        collect(child.id);
      }
    }

    for (final id in folderIds) {
      collect(id);
    }
    if (toDelete.isEmpty) return;

    final placeholders = List.filled(toDelete.length, '?').join(', ');
    await _db.customUpdate(
      'DELETE FROM favorite_folders WHERE id IN ($placeholders)',
      variables: [for (final id in toDelete) Variable.withInt(id)],
    );
    _db.markTablesUpdated({_db.favoriteFoldersTable, _db.favoriteItemsTable});
  }

  Future<List<FavoriteItemEntity>> getAllItems() async {
    final rows = await _db
        .customSelect(
          'SELECT * FROM favorite_items ORDER BY addedAt DESC, id DESC',
        )
        .get();
    return rows.map(FavoriteItemEntity.fromRow).toList();
  }

  Future<int> insertItem(FavoriteItemEntity item) async {
    final id = await _db.customInsert(
      'INSERT OR REPLACE INTO favorite_items '
      '(folderId, videoId, title, coverUrl, duration, author, viewsLabel, isVip, is_nsfw, addedAt) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withInt(item.folderId),
        Variable.withString(item.videoId),
        Variable.withString(item.title),
        Variable.withString(item.coverUrl),
        Variable.withString(item.duration),
        Variable.withString(item.author),
        Variable.withString(item.viewsLabel),
        Variable.withInt(item.isVip ? 1 : 0),
        Variable.withInt(item.isNsfw ? 1 : 0),
        Variable.withInt(item.addedAt),
      ],
    );
    _db.markTablesUpdated({_db.favoriteItemsTable});
    return id;
  }

  Future<void> insertItems(List<FavoriteItemEntity> items) async {
    if (items.isEmpty) return;
    await _db.transaction(() async {
      for (final item in items) {
        await _db.customInsert(
          'INSERT OR REPLACE INTO favorite_items '
          '(folderId, videoId, title, coverUrl, duration, author, viewsLabel, isVip, is_nsfw, addedAt) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          variables: [
            Variable.withInt(item.folderId),
            Variable.withString(item.videoId),
            Variable.withString(item.title),
            Variable.withString(item.coverUrl),
            Variable.withString(item.duration),
            Variable.withString(item.author),
            Variable.withString(item.viewsLabel),
            Variable.withInt(item.isVip ? 1 : 0),
            Variable.withInt(item.isNsfw ? 1 : 0),
            Variable.withInt(item.addedAt),
          ],
        );
      }
    });
    _db.markTablesUpdated({_db.favoriteItemsTable});
  }

  Future<void> renameItem(int itemId, String newTitle) async {
    await _db.customUpdate(
      'UPDATE favorite_items SET title = ? WHERE id = ?',
      variables: [Variable.withString(newTitle), Variable.withInt(itemId)],
    );
    _db.markTablesUpdated({_db.favoriteItemsTable});
  }

  Future<void> updateDuration(String videoId, String duration) async {
    await _db.customUpdate(
      'UPDATE favorite_items SET duration = ? WHERE videoId = ?',
      variables: [Variable.withString(duration), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.favoriteItemsTable});
  }

  Future<void> updateCoverUrl(String videoId, String coverUrl) async {
    await _db.customUpdate(
      'UPDATE favorite_items SET coverUrl = ? WHERE videoId = ?',
      variables: [Variable.withString(coverUrl), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.favoriteItemsTable});
  }

  Future<void> clearAll() async {
    await _db.customUpdate('DELETE FROM favorite_items');
    await _db.customUpdate('DELETE FROM favorite_folders');
    _db.markTablesUpdated({_db.favoriteItemsTable, _db.favoriteFoldersTable});
  }
}
