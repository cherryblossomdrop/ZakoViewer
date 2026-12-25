import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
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

    test(
      'same physical directory via symlink never deletes the file',
      () async {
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
      },
    );

    test(
      'alias-parent files are filtered while others still migrate',
      () async {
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
      },
    );

    test(
      'source symlink to destination file is skipped, not deleted',
      () async {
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
      },
    );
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

    test(
      'resolve logs WARN local_file_missing with videoId, no path',
      () async {
        final logs = <String>[];
        final missing = path.join(
          Directory.systemTemp.path,
          'zako_missing_offline_file.mp4',
        );
        final resolved = await coordinator(logs)
            .resolve(videoId: 'v_missing', localPath: missing);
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
      },
    );

    test('resolve logs WARN unsafe_local_path for unsafe candidate', () async {
      final logs = <String>[];
      final resolved = await coordinator(logs)
          .resolve(videoId: 'v_unsafe', localPath: 'file:///tmp/secret.mp4');
      expect(resolved, isNull);
      expect(
        logs.any((l) => l.contains('warn') && l.contains('unsafe_local_path')),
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

  group('completed artifact cleanup and orphan sweep', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('zako_artifact_cleanup_');
    });
    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    Future<File> write(String name, String content) async {
      final file = File(path.join(root.path, name));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      return file;
    }

    test(
      'completion cleanup removes hls_tmp, meta and part residuals',
      () async {
        final finalFile = await write('movie.mp4', 'final-bytes');
        await write('movie.mp4.hls_tmp/seg_0.bin', 'segment');
        await write('movie.mp4.hls_tmp/seg_1.bin', 'segment');
        await write('movie.mp4.meta', 'meta');
        await write('movie.mp4.meta.tmp', 'meta-tmp');
        await write('movie.mp4.part', 'partial');

        final DownloadArtifactCleanupResult result =
            cleanupCompletedDownloadArtifacts(finalFile, videoId: 'v1');

        expect(result.removedCount, 4);
        expect(result.failedCount, 0);
        expect(result.skipped, isFalse);
        expect(await finalFile.readAsString(), 'final-bytes');
        expect(await Directory('${finalFile.path}.hls_tmp').exists(), isFalse);
        expect(await File('${finalFile.path}.meta').exists(), isFalse);
        expect(await File('${finalFile.path}.meta.tmp').exists(), isFalse);
        expect(await File('${finalFile.path}.part').exists(), isFalse);
      },
    );

    test(
      'cleanup keeps resume assets without final and never throws',
      () async {
        final missingFinal = File(path.join(root.path, 'gone.mp4'));
        await write('gone.mp4.hls_tmp/seg_0.bin', 'segment');
        await write('gone.mp4.meta', 'meta');
        await write('gone.mp4.part', 'partial');
        final warnings = <String>[];
        final skipped = cleanupCompletedDownloadArtifacts(
          missingFinal,
          videoId: 'v2',
          onWarn: warnings.add,
        );
        expect(skipped.skipped, isTrue);
        expect(skipped.removedCount, 0);
        expect(warnings, isNotEmpty);
        expect(await File('${missingFinal.path}.part').exists(), isTrue);
        expect(await File('${missingFinal.path}.meta').exists(), isTrue);
        expect(
          await Directory('${missingFinal.path}.hls_tmp').exists(),
          isTrue,
        );

        // A directory where the .part file belongs fails with a warning
        // instead of blocking completion; sibling residuals still clear.
        final landed = await write('landed.mp4', 'final');
        await write('landed.mp4.part/inner.bin', 'unexpected');
        await write('landed.mp4.meta', 'meta');
        final partial = cleanupCompletedDownloadArtifacts(
          landed,
          videoId: 'v3',
          onWarn: warnings.add,
        );
        expect(partial.removedCount, 1);
        expect(partial.failedCount, 1);
        expect(await File('${landed.path}.meta').exists(), isFalse);
        expect(await Directory('${landed.path}.part').exists(), isTrue);
        expect(await landed.exists(), isTrue);
      },
    );

    test(
      'orphan sweep removes garbage but protects unfinished tasks',
      () async {
        await write('orphan.mp4.hls_tmp/seg_0.bin', '0123456789');
        await write('orphan.mp4.meta', 'meta');
        await write('orphan.mp4.part', 'partdata');
        await write('unknown.mp4.meta', 'x');
        await write('done.mp4', 'done-final');
        await write('done.mp4.meta', 'done-meta');
        await write('done.mp4.hls_tmp/seg_0.bin', 'seg');
        await write('active.mp4.part', 'active-part');
        await write('active.mp4.meta', 'active-meta');
        await write('active.mp4.hls_tmp/seg_0.bin', 'active-seg');
        await write('paused.mp4.part', 'paused-part');
        await write('lostdone.mp4.meta', 'lost-meta');
        await write('lostdone.mp4.part', 'lost-part');
        await write('movie.mp4', 'unrelated-final');
        await write('keep.txt', 'keep');

        final OrphanArtifactSweepResult result = sweepOrphanDownloadArtifacts(
          directories: [root],
          protectedBasePaths: {
            path.join(root.path, 'active.mp4'),
            path.join(root.path, 'paused.mp4'),
          },
          completedBasePaths: {
            path.join(root.path, 'done.mp4'),
            path.join(root.path, 'lostdone.mp4'),
          },
        );

        expect(result.removedCount, 6);
        expect(result.removedBytes, 35);
        expect(result.failedCount, 0);
        expect(result.skippedProtectedCount, 6);
        expect(result.truncated, isFalse);
        for (final gone in [
          'orphan.mp4.hls_tmp',
          'orphan.mp4.meta',
          'orphan.mp4.part',
          'unknown.mp4.meta',
          'done.mp4.meta',
          'done.mp4.hls_tmp',
        ]) {
          expect(
            await FileSystemEntity.type(path.join(root.path, gone)),
            FileSystemEntityType.notFound,
            reason: gone,
          );
        }
        for (final kept in [
          'done.mp4',
          'active.mp4.part',
          'active.mp4.meta',
          'active.mp4.hls_tmp/seg_0.bin',
          'paused.mp4.part',
          'lostdone.mp4.meta',
          'lostdone.mp4.part',
          'movie.mp4',
          'keep.txt',
        ]) {
          expect(
            await File(path.join(root.path, kept)).exists(),
            isTrue,
            reason: kept,
          );
        }
      },
    );

    test('title file naming sanitizes, caps, dedupes, falls back to id', () {
      expect(
        resolveDownloadFileName(fileKey: '55506', title: 'My Video'),
        'My Video.mp4',
      );
      expect(
        resolveDownloadFileName(fileKey: '55506', title: 'a/b:c*d?e"f<g>h|i'),
        'a b c d e f g h i.mp4',
      );
      expect(sanitizeDownloadTitleBase('  name...  '), 'name');
      expect(sanitizeDownloadTitleBase('CON'), '_CON');
      expect(sanitizeDownloadTitleBase('///'), '');
      expect(
        resolveDownloadFileName(fileKey: '55506', title: '///'),
        '55506.mp4',
      );
      expect(resolveDownloadFileName(fileKey: '55506'), '55506.mp4');
      // Collision (case-insensitive) appends the id, then a counter.
      expect(
        resolveDownloadFileName(
          fileKey: '55506',
          title: 'Same',
          takenFileNames: {'same.mp4'},
        ),
        'Same-55506.mp4',
      );
      expect(
        resolveDownloadFileName(
          fileKey: '55506',
          title: 'Same',
          takenFileNames: {'Same.mp4', 'Same-55506.mp4'},
        ),
        'Same-55506-2.mp4',
      );
      // Long CJK titles are byte-capped, never swapped back to the id.
      final longName = resolveDownloadFileName(
        fileKey: '55506',
        title: 'あ' * 200,
      );
      expect(longName, isNot('55506.mp4'));
      expect(longName.length, lessThan(70));
      final safe = resolveSafeDownloadFile(
        File('/tmp/dl/${'あ' * 200}.mp4'),
        videoId: '55506',
      );
      expect(path.basename(safe.path), isNot('55506.mp4'));
      expect(path.basename(safe.path).length, lessThan(70));
    });

    test('target path is title-named and avoids on-disk collisions', () async {
      final dir = await Directory.systemTemp.createTemp('zako_title_name_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final first = resolveDownloadTargetPath(
        customDownloadDir: dir.path,
        cacheDir: '',
        fileKey: '111',
        title: 'Episode One',
      );
      expect(path.basename(first), 'Episode One.mp4');
      await File(first).writeAsString('x');
      final second = resolveDownloadTargetPath(
        customDownloadDir: dir.path,
        cacheDir: '',
        fileKey: '222',
        title: 'Episode One',
      );
      expect(path.basename(second), 'Episode One-222.mp4');
      final fallback = resolveDownloadTargetPath(
        customDownloadDir: dir.path,
        cacheDir: '',
        fileKey: '333',
        title: '',
      );
      expect(path.basename(fallback), '333.mp4');
    });

    test('repair adopts title name and migrates resume assets', () async {
      final dir = await Directory.systemTemp.createTemp('zako_repair_name_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final current = File(path.join(dir.path, '55506.mp4'));
      await File('${current.path}.part').writeAsString('p');
      await File('${current.path}.meta').writeAsString('m');
      await Directory('${current.path}.hls_tmp').create();
      await File(path.join('${current.path}.hls_tmp', 'seg.bin'))
          .writeAsString('s');
      var renamed = false;
      final target = resolveRepairTitleTarget(
        current: current,
        videoId: '55506',
        title: 'Real Title',
        onRenamed: () => renamed = true,
      );
      expect(path.basename(target.path), 'Real Title.mp4');
      expect(renamed, isTrue);
      expect(await File('${target.path}.part').readAsString(), 'p');
      expect(await File('${target.path}.meta').readAsString(), 'm');
      expect(
        await File(path.join('${target.path}.hls_tmp', 'seg.bin'))
            .readAsString(),
        's',
      );
      expect(await File('${current.path}.part').exists(), isFalse);
      // Already title-named or title empty: unchanged.
      expect(
        resolveRepairTitleTarget(
          current: target,
          videoId: '55506',
          title: 'Real Title',
        ).path,
        target.path,
      );
      expect(
        resolveRepairTitleTarget(
          current: current,
          videoId: '55506',
          title: '',
        ).path,
        current.path,
      );
    });

    test('orphan sweep is bounded by deletion budget', () async {
      await write('a.mp4.meta', 'a');
      await write('b.mp4.meta', 'b');
      await write('c.mp4.meta', 'c');
      final result = sweepOrphanDownloadArtifacts(
        directories: [root],
        protectedBasePaths: const {},
        maxDeletions: 1,
      );
      expect(result.removedCount, 1);
      expect(result.truncated, isTrue);
      var remaining = 0;
      for (final name in ['a.mp4.meta', 'b.mp4.meta', 'c.mp4.meta']) {
        if (await File(path.join(root.path, name)).exists()) remaining++;
      }
      expect(remaining, 2);
    });
  });

  group('async chunked orphan sweep and scan (206 freeze regression)', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('zako_async_sweep_');
    });
    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    Future<File> write(String name, String content) async {
      final file = File(path.join(root.path, name));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      return file;
    }

    test('async sweep deletes orphans in batches with progress', () async {
      for (var i = 0; i < 40; i++) {
        await write('orphan$i.mp4.meta', 'm$i');
        await write('orphan$i.mp4.hls_tmp/seg.bin', 'segment$i');
      }
      await write('active.mp4.part', 'resume');
      await write('active.mp4.meta', 'resume-meta');
      await write('keep.mp4', 'final');
      final progress = <(int, int)>[];
      void onProgress(int scanned, int removed) =>
          progress.add((scanned, removed));
      final result = await sweepOrphanDownloadArtifactsAsync(
        directories: [root],
        protectedBasePaths: {path.join(root.path, 'active.mp4')},
        batchSize: 8,
        onProgress: onProgress,
      );
      expect(result.removedCount, 80);
      expect(result.failedCount, 0);
      expect(result.truncated, isFalse);
      expect(result.skippedProtectedCount, 2);
      // Progress arrives per batch, not as one terminal callback.
      expect(progress.length, greaterThan(3));
      expect(progress.last.$1, greaterThanOrEqualTo(82));
      expect(
        await File(path.join(root.path, 'active.mp4.part')).exists(),
        isTrue,
      );
      expect(await File(path.join(root.path, 'keep.mp4')).exists(), isTrue);
      expect(
        await Directory(path.join(root.path, 'orphan0.mp4.hls_tmp')).exists(),
        isFalse,
      );
    });

    test('async sweep respects deletion and time budgets', () async {
      for (var i = 0; i < 6; i++) {
        await write('b$i.mp4.meta', 'x');
      }
      final bounded = await sweepOrphanDownloadArtifactsAsync(
        directories: [root],
        protectedBasePaths: const {},
        maxDeletions: 2,
        batchSize: 2,
      );
      expect(bounded.removedCount, 2);
      expect(bounded.truncated, isTrue);
      final timedOut = await sweepOrphanDownloadArtifactsAsync(
        directories: [root],
        protectedBasePaths: const {},
        timeBudget: Duration.zero,
      );
      expect(timedOut.truncated, isTrue);
      expect(timedOut.removedCount, 0);
    });

    test('async completion cleanup removes a large hls_tmp tree', () async {
      final finalFile = await write('movie.mp4', 'final');
      for (var i = 0; i < 50; i++) {
        await write('movie.mp4.hls_tmp/seg_$i.bin', 's$i');
      }
      await write('movie.mp4.meta', 'meta');
      final result = await cleanupCompletedDownloadArtifactsAsync(
        finalFile,
        videoId: 'v_async',
        batchSize: 4,
      );
      expect(result.removedCount, 2);
      expect(result.failedCount, 0);
      expect(await Directory('${finalFile.path}.hls_tmp').exists(), isFalse);
      expect(await finalFile.readAsString(), 'final');
    });

    test('chunked missing scan yields progress and finds missing', () async {
      final tasks = [
        for (var i = 0; i < 30; i++)
          _task('v$i', path.join(root.path, 'f$i.mp4')),
      ];
      await write('f0.mp4', 'here');
      final progress = <(int, int)>[];
      final missing = await scanMissingCompletedDownloadIdsAsync(
        tasks,
        fileExists: (p) => p.endsWith('f0.mp4'),
        batchSize: 10,
        onProgress: (checked, total) => progress.add((checked, total)),
      );
      expect(missing.length, 29);
      expect(missing, isNot(contains('v0')));
      expect(progress, [(10, 30), (20, 30), (30, 30), (30, 30)]);
      const state = MissingDownloadScanState(
        isScanning: true,
        scanCheckedCount: 10,
        scanTotalCount: 30,
      );
      expect(state.copyWith(scanCheckedCount: 20).scanCheckedCount, 20);
      expect(state, isNot(state.copyWith(scanCheckedCount: 20)));
    });
  });
  group('legacy numeric-name batch rename (207)', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('zako_legacy_rename_');
    });
    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    DownloadTask titled(String id, String fileName, String title) =>
        _task(id, path.join(root.path, fileName)).copyWith(title: title);

    Future<File> write(String name, String content) async {
      final file = File(path.join(root.path, name));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      return file;
    }

    test('plan picks legacy names, skips empty title and titled', () async {
      final existing = <String>{
        path.join(root.path, '111.mp4'),
        path.join(root.path, 'abc.mp4'),
        path.join(root.path, 'Gamma.mp4'),
        path.join(root.path, '222.mp4'),
        path.join(root.path, '444.mp4'),
        path.join(root.path, '555.mp4'),
      };
      final plan = await planLegacyDownloadRenamesAsync(
        [
          titled('111', '111.mp4', 'Alpha'),
          titled('abc', 'abc.mp4', 'Beta'),
          titled('g1', 'Gamma.mp4', 'Gamma'),
          titled('222', '222.mp4', ''),
          titled('333', '333.mp4', 'Delta'),
          titled(
            '444',
            '444.mp4',
            'Epsilon',
          ).copyWith(isCompleted: false, status: 'DOWNLOADING'),
          titled('555', '555.mp4', '555'),
        ],
        fileExists: existing.contains,
      );
      expect(plan.items.map((item) => item.toName), ['Alpha.mp4', 'Beta.mp4']);
      expect(plan.collisionCount, 0);
      expect(plan.skippedEmptyTitleCount, 1);
      expect(plan.skippedAlreadyTitledCount, 2);
      expect(plan.skippedMissingCount, 1);
    });

    test('rename syncs savePath and migrates all resume assets', () async {
      final source = await write('111.mp4', 'video');
      await write('111.mp4.part', 'part');
      await write('111.mp4.meta', 'meta');
      await write('111.mp4.meta.tmp', 'meta-tmp');
      await write('111.mp4.hls_tmp/seg.bin', 'segment');
      final plan = await planLegacyDownloadRenamesAsync(
        [titled('111', '111.mp4', 'Alpha')],
        fileExists: (p) => File(p).existsSync(),
      );
      final synced = <String, String>{};
      final result = await LegacyDownloadRenamer().renameAll(
        plan,
        syncSavePaths: synced.addAll,
      );
      final target = path.join(root.path, 'Alpha.mp4');
      expect(result, isNotNull);
      expect(result!.renamedCount, 1);
      expect(result.failedCount, 0);
      expect(synced, {'111': target});
      expect(await File(target).readAsString(), 'video');
      expect(await source.exists(), isFalse);
      expect(await File('$target.part').readAsString(), 'part');
      expect(await File('$target.meta').readAsString(), 'meta');
      expect(await File('$target.meta.tmp').readAsString(), 'meta-tmp');
      expect(
        await File(path.join('$target.hls_tmp', 'seg.bin')).readAsString(),
        'segment',
      );
      expect(await File('${source.path}.part').exists(), isFalse);
      expect(await Directory('${source.path}.hls_tmp').exists(), isFalse);
    });

    test('duplicate titles get the -id suffix and are counted', () async {
      await write('Alpha.mp4', 'taken');
      await write('111.mp4', 'one');
      await write('222.mp4', 'two');
      final plan = await planLegacyDownloadRenamesAsync(
        [
          titled('a0', 'Alpha.mp4', 'Alpha'),
          titled('111', '111.mp4', 'Alpha'),
          titled('222', '222.mp4', 'Alpha'),
        ],
        fileExists: (p) => File(p).existsSync(),
      );
      expect(plan.items.map((item) => item.toName), [
        'Alpha-111.mp4',
        'Alpha-222.mp4',
      ]);
      expect(plan.collisionCount, 2);
      final result = await LegacyDownloadRenamer().renameAll(
        plan,
        syncSavePaths: (_) {},
      );
      expect(result!.renamedCount, 2);
      expect(result.collisionCount, 2);
      expect(
        await File(path.join(root.path, 'Alpha.mp4')).readAsString(),
        'taken',
      );
      expect(
        await File(path.join(root.path, 'Alpha-111.mp4')).readAsString(),
        'one',
      );
      expect(
        await File(path.join(root.path, 'Alpha-222.mp4')).readAsString(),
        'two',
      );
    });

    test('one failure is reported and does not stop the batch', () async {
      await write('111.mp4', 'one');
      final doomed = await write('222.mp4', 'two');
      await write('222.mp4.part', 'resume');
      await write('333.mp4', 'three');
      final plan = await planLegacyDownloadRenamesAsync(
        [
          titled('111', '111.mp4', 'Alpha'),
          titled('222', '222.mp4', 'Beta'),
          titled('333', '333.mp4', 'Gamma'),
        ],
        fileExists: (p) => File(p).existsSync(),
      );
      await doomed.delete();
      final synced = <String, String>{};
      final result = await LegacyDownloadRenamer().renameAll(
        plan,
        syncSavePaths: synced.addAll,
      );
      expect(result!.renamedCount, 2);
      expect(result.failedCount, 1);
      expect(result.failures.single.videoId, '222');
      expect(synced.keys, containsAll(<String>['111', '333']));
      expect(synced.containsKey('222'), isFalse);
      expect(await File(path.join(root.path, 'Alpha.mp4')).exists(), isTrue);
      expect(await File(path.join(root.path, 'Gamma.mp4')).exists(), isTrue);
      // Assets roll back next to the un-renamed record.
      expect(await File('${doomed.path}.part').readAsString(), 'resume');
      expect(
        await File(path.join(root.path, 'Beta.mp4.part')).exists(),
        isFalse,
      );
    });

    test('empty title and already titled files stay untouched', () async {
      await write('222.mp4', 'numeric');
      await write('Gamma.mp4', 'titled');
      final plan = await planLegacyDownloadRenamesAsync(
        [
          titled('222', '222.mp4', '///'),
          titled('g1', 'Gamma.mp4', 'Gamma'),
        ],
        fileExists: (p) => File(p).existsSync(),
      );
      expect(plan.isEmpty, isTrue);
      final result = await LegacyDownloadRenamer().renameAll(
        plan,
        syncSavePaths: (_) => fail('nothing to sync'),
      );
      expect(result!.renamedCount, 0);
      expect(result.skippedEmptyTitleCount, 1);
      expect(
        await File(path.join(root.path, '222.mp4')).readAsString(),
        'numeric',
      );
      expect(
        await File(path.join(root.path, 'Gamma.mp4')).readAsString(),
        'titled',
      );
    });

    test('re-entrant rename batch is rejected while running', () async {
      for (var i = 0; i < 4; i++) {
        await write('10$i.mp4', 'video$i');
      }
      final plan = await planLegacyDownloadRenamesAsync(
        [
          for (var i = 0; i < 4; i++) titled('10$i', '10$i.mp4', 'Title $i'),
        ],
        fileExists: (p) => File(p).existsSync(),
      );
      final renamer = LegacyDownloadRenamer();
      final running = renamer.renameAll(
        plan,
        syncSavePaths: (_) {},
        batchSize: 1,
      );
      expect(renamer.isRunning, isTrue);
      expect(await renamer.renameAll(plan, syncSavePaths: (_) {}), isNull);
      final result = await running;
      expect(result!.renamedCount, 4);
      expect(renamer.isRunning, isFalse);
    });

    test('plan covers real legacy name forms, keeps titled names', () async {
      final existing = <String>{
        for (final name in [
          '111-2.mp4',
          '222_720P.mp4',
          '333 (1).mp4',
          '_444.mp4',
          'abc-2.mp4',
          'xyz-xyz.mp4',
          '777.mp4',
          'Alpha-2.mp4',
          '2024 Report.mp4',
        ])
          path.join(root.path, name),
      };
      final plan = await planLegacyDownloadRenamesAsync(
        [
          titled('111', '111-2.mp4', 'Alpha'),
          titled('222', '222_720P.mp4', 'Beta'),
          titled('333', '333 (1).mp4', 'Gamma'),
          titled('444', '_444.mp4', 'Delta'),
          titled('abc', 'abc-2.mp4', 'Epsilon'),
          titled('xyz', 'xyz-xyz.mp4', 'Zeta'),
          // Completed record still carrying the staging suffix while
          // the final numeric file sits next to it.
          titled('777', '777.mp4.part', 'Eta'),
          titled('a9', 'Alpha-2.mp4', 'Alpha'),
          titled('r1', '2024 Report.mp4', 'Report'),
        ],
        fileExists: existing.contains,
      );
      expect(plan.items.map((item) => item.toName), [
        'Alpha.mp4',
        'Beta.mp4',
        'Gamma.mp4',
        'Delta.mp4',
        'Epsilon.mp4',
        'Zeta.mp4',
        'Eta.mp4',
      ]);
      expect(
        plan.items.singleWhere((item) => item.videoId == '777').fromName,
        '777.mp4',
      );
      expect(plan.skippedAlreadyTitledCount, 2);
      expect(plan.skippedMissingCount, 0);
      expect(plan.skippedEmptyTitleCount, 0);
    });
  });
}
