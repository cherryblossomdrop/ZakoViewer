import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';

DownloadTask _task(String videoId, String savePath) => DownloadTask(
  videoId: videoId,
  title: videoId,
  duration: '01:00',
  sizeLabel: '1 MB',
  savePath: savePath,
  resolution: '720P',
  progress: 1,
  speedLabel: '',
  isCompleted: true,
  isPaused: false,
  posterSeed: 1,
);

void main() {
  group('migration physical-path equivalence', () {
    test('folds Android storage aliases and Windows casing', () {
      expect(
        migrationPathsAreSamePhysicalLocation(
          '/sdcard/Download/a.mp4',
          '/storage/emulated/0/Download/a.mp4',
        ),
        isTrue,
      );
      expect(
        migrationPathsAreSamePhysicalLocation(
          '/storage/self/primary/Download',
          '/storage/emulated/0/Download/',
        ),
        isTrue,
      );
      expect(
        migrationPathsAreSamePhysicalLocation(
          r'C:\Downloads\A.mp4',
          r'c:\downloads\a.mp4',
        ),
        isTrue,
      );
      expect(
        migrationPathsAreSamePhysicalLocation(
          '/sdcard/Download/a.mp4',
          '/storage/emulated/0/Download/b.mp4',
        ),
        isFalse,
      );
    });
  });

  group('DownloadMigrationHelper alias self-delete guard', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('zako_migration_alias_');
    });
    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('same physical directory via symlink never deletes the file', () async {
      final real = Directory(path.join(root.path, 'real'));
      await real.create();
      final file = File(path.join(real.path, 'a.mp4'));
      await file.writeAsString('payload');
      final link = Link(path.join(root.path, 'alias'));
      try {
        await link.create(real.path);
      } on FileSystemException {
        markTestSkipped('symlink creation unavailable on this host');
        return;
      }
      final synced = <String, String>{};
      final result = await DownloadMigrationHelper().migrateDirectory(
        oldPath: real.path,
        newPath: link.path,
        tasks: [_task('v1', file.path)],
        onUpdateSavePath: (id, p) async => synced[id] = p,
        onUpdateDownloadDir: (_) async {},
      );
      expect(result.totalCount, 0);
      expect(await file.exists(), isTrue);
      expect(await file.readAsString(), 'payload');
      expect(synced['v1'], path.join(link.path, 'a.mp4'));
    });

    test('alias-parent files are filtered while others still migrate', () async {
      final oldDir = Directory(path.join(root.path, 'old'));
      final newDir = Directory(path.join(root.path, 'new'));
      await oldDir.create();
      await newDir.create();
      final kept = File(path.join(newDir.path, 'kept.mp4'));
      await kept.writeAsString('kept');
      final moving = File(path.join(oldDir.path, 'moving.mp4'));
      await moving.writeAsString('moving');
      final link = Link(path.join(root.path, 'new_alias'));
      try {
        await link.create(newDir.path);
      } on FileSystemException {
        markTestSkipped('symlink creation unavailable on this host');
        return;
      }
      final synced = <String, String>{};
      final result = await DownloadMigrationHelper().migrateDirectory(
        oldPath: oldDir.path,
        newPath: newDir.path,
        tasks: [
          _task('kept', path.join(link.path, 'kept.mp4')),
          _task('moving', moving.path),
        ],
        onUpdateSavePath: (id, p) async => synced[id] = p,
        onUpdateDownloadDir: (_) async {},
      );
      expect(result.successCount, 1);
      expect(await kept.readAsString(), 'kept');
      expect(
        await File(path.join(newDir.path, 'moving.mp4')).readAsString(),
        'moving',
      );
      expect(synced['kept'], kept.path);
    });

    test('source symlink to destination file is skipped, not deleted', () async {
      final oldDir = Directory(path.join(root.path, 'old'));
      final newDir = Directory(path.join(root.path, 'new'));
      await oldDir.create();
      await newDir.create();
      final dest = File(path.join(newDir.path, 'a.mp4'));
      await dest.writeAsString('payload');
      final srcLink = Link(path.join(oldDir.path, 'a.mp4'));
      try {
        await srcLink.create(dest.path);
      } on FileSystemException {
        markTestSkipped('symlink creation unavailable on this host');
        return;
      }
      final synced = <String, String>{};
      final result = await DownloadMigrationHelper().migrateDirectory(
        oldPath: oldDir.path,
        newPath: newDir.path,
        tasks: [_task('v1', srcLink.path)],
        onUpdateSavePath: (id, p) async => synced[id] = p,
        onUpdateDownloadDir: (_) async {},
      );
      expect(result.successCount, 1);
      expect(await dest.readAsString(), 'payload');
      expect(await File(srcLink.path).exists(), isTrue);
      expect(synced['v1'], dest.path);
    });
  });

  group('local offline file missing diagnostics', () {
    PlaybackSourceCoordinator coordinator(List<String> logs) =>
        PlaybackSourceCoordinator(
          readCompletedDownloads: () => CompletedDownloadsIndex(const {}),
          readSettings: () => throw StateError('settings must not be read'),
          readCdnRouter: () => throw StateError('router must not be read'),
          readStreamProxy: () => throw StateError('proxy must not be read'),
          onLog: (level, tag, message) =>
              logs.add('${level.name} $tag $message'),
        );

    test('resolve logs WARN local_file_missing with videoId, no path', () async {
      final logs = <String>[];
      final missing = path.join(
        Directory.systemTemp.path,
        'zako_missing_offline_file.mp4',
      );
      final resolved = await coordinator(
        logs,
      ).resolve(videoId: 'v_missing', localPath: missing);
      expect(resolved, isNull);
      expect(
        logs.any(
          (l) =>
              l.contains('warn') &&
              l.contains('v_missing') &&
              l.contains('local_file_missing'),
        ),
        isTrue,
        reason: logs.join('\n'),
      );
      expect(logs.join(), isNot(contains('zako_missing_offline_file')));
    });

    test('resolve logs WARN unsafe_local_path for unsafe candidate', () async {
      final logs = <String>[];
      final resolved = await coordinator(
        logs,
      ).resolve(videoId: 'v_unsafe', localPath: 'file:///tmp/secret.mp4');
      expect(resolved, isNull);
      expect(
        logs.any(
          (l) => l.contains('warn') && l.contains('unsafe_local_path'),
        ),
        isTrue,
        reason: logs.join('\n'),
      );
    });

    test('notifier error text is honest when local file is missing', () {
      expect(
        resolveNoSourcePlaybackError(
          explicitLocalMissing: true,
          hasOnlineLines: false,
        ),
        kLocalOfflineFileMissingMessage,
      );
      expect(kLocalOfflineFileMissingMessage, contains('本地离线文件不存在'));
      expect(
        resolveNoSourcePlaybackError(
          explicitLocalMissing: true,
          hasOnlineLines: true,
        ),
        contains('当前线路解析失败'),
      );
      expect(
        isExplicitLocalFileMissing(
          localPath: path.join(Directory.systemTemp.path, 'nope_zako.mp4'),
          forceOnline: false,
        ),
        isTrue,
      );
      expect(
        isExplicitLocalFileMissing(
          localPath: path.join(Directory.systemTemp.path, 'nope_zako.mp4'),
          forceOnline: true,
        ),
        isFalse,
      );
    });
  });
}
