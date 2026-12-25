import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/downloads/downloads_api.dart';

const AppStoragePaths _kTestPaths = AppStoragePaths(
  rootDir: './tmp_test',
  dbDir: './tmp_test/db',
  cacheDir: './tmp_test/cache',
  logsDir: './tmp_test/logs',
  configDir: './tmp_test/config',
  defaultDownloadsDir: './tmp_test/downloads',
);

class _StreamingDownloadsRepo extends InMemoryDownloadsRepository {
  _StreamingDownloadsRepo({super.seedTasks});
  final _ctrl = StreamController<List<DownloadTask>>.broadcast();

  @override
  Stream<List<DownloadTask>>? watchTasks() => _ctrl.stream;

  void emitTasks(List<DownloadTask> tasks) {
    saveTasks(tasks);
    _ctrl.add(tasks);
  }
}

DownloadTask _completedTask(String id, String savePath) => DownloadTask(
  videoId: id,
  title: 'Title $id',
  duration: '05:00',
  sizeLabel: '100.0 MB',
  savePath: savePath,
  resolution: '720P',
  quality: '720P',
  progress: 1,
  speedLabel: '已完成',
  isCompleted: true,
  isPaused: false,
  posterSeed: 3,
  coverUrl: 'https://example.invalid/cover.jpg',
  author: '作者甲',
  totalBytes: 1000,
  downloadedBytes: 1000,
  status: 'COMPLETED',
  cdnUrls: const ['https://example.invalid/video.mp4'],
  sourceId: 'source-a',
);

ProviderContainer _scanContainer(
  _StreamingDownloadsRepo repo,
  bool Function(String path) fileExists,
) {
  return ProviderContainer(
    overrides: [
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kTestPaths),
      downloadsRepositoryProvider.overrideWithValue(repo),
      liveNetworkModeProvider.overrideWithValue(false),
      downloadFileExistsProvider.overrideWithValue(fileExists),
    ],
  );
}

Future<void> _pumpDownloadsPage(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppThemeBuilder.buildMaterialTheme(
          colorScheme: AppThemeBuilder.resolveColorScheme(
            brightness: Brightness.dark,
          ),
          visualStyle: AppVisualStyle.material3,
          supportsNativeWindowEffects: false,
        ),
        home: const DownloadsPage(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await _settleScan(tester, container);
}

/// Waits for the chunked async scan to converge: real I/O (orphan sweep)
/// progresses under runAsync while fake-zone timers advance via pump.
/// Bounded; fails loudly instead of asserting against a half-run scan.
Future<void> _settleScan(
  WidgetTester tester,
  ProviderContainer container,
) async {
  for (var i = 0; i < 100; i++) {
    final state = container.read(missingDownloadScanProvider);
    if (state.hasScanned && !state.isScanning) {
      await tester.pump();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  fail('missing-file scan did not settle');
}

/// Pure-test counterpart: poll the scan completion signal, never a fixed
/// number of event-loop turns.
Future<void> _awaitScanSettled(ProviderContainer container) async {
  for (var i = 0; i < 500; i++) {
    final state = container.read(missingDownloadScanProvider);
    if (state.hasScanned && !state.isScanning) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('missing-file scan did not settle');
}

Future<void> _awaitCondition(bool Function() condition, String label) async {
  for (var i = 0; i < 500; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('condition not met: $label');
}

void main() {
  testWidgets(
    'DownloadsPage renders distinct phase labels, never 等待中 in downloading, and uses tabularFigures',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 860);

      final repo = _StreamingDownloadsRepo(
        seedTasks: const [
          DownloadTask(
            videoId: 'v_phase',
            title: 'Phase Label Test',
            duration: '05:00',
            sizeLabel: '12.0 MB / 100.0 MB',
            savePath: './tmp/v_phase.mp4.part',
            resolution: '720P',
            progress: 0.12,
            speedLabel: '排队等待',
            isCompleted: false,
            isPaused: false,
            posterSeed: 1,
            status: 'DOWNLOADING',
            phase: DownloadTaskPhase.queued,
          ),
        ],
      );

      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_kTestPaths),
          downloadsRepositoryProvider.overrideWithValue(repo),
          liveNetworkModeProvider.overrideWithValue(false),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppThemeBuilder.buildMaterialTheme(
              colorScheme: AppThemeBuilder.resolveColorScheme(
                brightness: Brightness.dark,
              ),
              visualStyle: AppVisualStyle.material3,
              supportsNativeWindowEffects: false,
            ),
            home: const DownloadsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载中 (1)'));
      await tester.pumpAndSettle();

      expect(find.textContaining('排队等待'), findsWidgets);

      Future<void> pushPhase(
        DownloadTaskPhase phase, {
        String speedLabel = '',
        int speedBps = 0,
      }) async {
        final current = container.read(downloadsStoreProvider).tasks.first;
        repo.emitTasks([
          current.copyWith(
            phase: phase,
            speedLabel: speedLabel,
            speedBytesPerSec: speedBps,
          ),
        ]);
        await tester.pump();
        await tester.pump();
      }

      await pushPhase(DownloadTaskPhase.resolving, speedLabel: '正在解析下载地址…');
      expect(find.textContaining('正在解析下载地址…'), findsWidgets);

      await pushPhase(DownloadTaskPhase.connecting, speedLabel: '正在连接…');
      expect(find.textContaining('正在连接…'), findsWidgets);

      await pushPhase(
        DownloadTaskPhase.downloading,
        speedLabel: '0 KB/s',
        speedBps: 0,
      );
      expect(find.textContaining('等待中'), findsNothing);
      expect(find.text('12.0 MB / 100.0 MB · 0 KB/s'), findsOneWidget);

      final speedText = tester.widget<Text>(
        find.text('12.0 MB / 100.0 MB · 0 KB/s'),
      );
      final percentText = tester.widget<Text>(find.text('12%'));
      expect(
        speedText.style?.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );
      expect(
        percentText.style?.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );
    },
  );

  testWidgets(
    'DownloadsPage tapping completed card with missing file shows honest dialog',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 860);
      final repo = _StreamingDownloadsRepo(
        seedTasks: const [
          DownloadTask(
            videoId: 'v_missing_file',
            title: 'Missing File Test',
            duration: '05:00',
            sizeLabel: '100.0 MB',
            savePath: './tmp_test/zako_missing_completed.mp4',
            resolution: '720P',
            progress: 1,
            speedLabel: '',
            isCompleted: true,
            isPaused: false,
            posterSeed: 2,
            status: 'COMPLETED',
          ),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_kTestPaths),
          downloadsRepositoryProvider.overrideWithValue(repo),
          liveNetworkModeProvider.overrideWithValue(false),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppThemeBuilder.buildMaterialTheme(
              colorScheme: AppThemeBuilder.resolveColorScheme(
                brightness: Brightness.dark,
              ),
              visualStyle: AppVisualStyle.material3,
              supportsNativeWindowEffects: false,
            ),
            home: const DownloadsPage(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Missing File Test'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('本地文件缺失'), findsOneWidget);
      expect(find.textContaining('本地离线文件不存在或已被移除'), findsOneWidget);
      expect(find.text('查看详情'), findsOneWidget);
      await tester.tap(find.text('取消操作'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('本地文件缺失'), findsNothing);
    },
  );

  test('missing scan judges only completed tasks with a gone file', () {
    final tasks = [
      _completedTask('keep', '/dl/keep.mp4'),
      _completedTask('lost', '/dl/lost.mp4'),
      _completedTask('empty_path', ''),
      _completedTask('active', '/dl/active.mp4').copyWith(
        isCompleted: false,
        status: 'DOWNLOADING',
        phase: DownloadTaskPhase.downloading,
      ),
      _completedTask('failed', '/dl/failed.mp4').copyWith(
        isCompleted: false,
        status: 'FAILED',
        errorMessage: '下载失败',
        phase: DownloadTaskPhase.failed,
      ),
    ];
    final missing = scanMissingCompletedDownloadIds(
      tasks,
      fileExists: (path) => path == '/dl/keep.mp4',
    );
    expect(missing, {'lost', 'empty_path'});

    // Pruning drops restored and no-longer-completed ids, keeps still-lost.
    final pruned = pruneMissingDownloadIds(
      {'lost', 'restored', 'repairing'},
      [
        _completedTask('lost', '/dl/lost.mp4'),
        _completedTask('restored', '/dl/restored.mp4'),
        _completedTask('repairing', '/dl/repairing.mp4').copyWith(
          isCompleted: false,
          status: 'DOWNLOADING',
          phase: DownloadTaskPhase.downloading,
        ),
      ],
      fileExists: (path) => path == '/dl/restored.mp4',
    );
    expect(pruned, {'lost'});
  });

  test('missing scan is re-entrancy safe and rescan overwrites', () async {
    var existing = <String>{'/dl/b.mp4'};
    var existsCalls = 0;
    final repo = _StreamingDownloadsRepo(
      seedTasks: [
        _completedTask('a', '/dl/a.mp4'),
        _completedTask('b', '/dl/b.mp4'),
      ],
    );
    final container = _scanContainer(repo, (path) {
      existsCalls++;
      return existing.contains(path);
    });
    addTearDown(() async {
      container.dispose();
      await repo._ctrl.close();
    });

    await _awaitScanSettled(container);
    final initial = container.read(missingDownloadScanProvider);
    expect(initial.hasScanned, isTrue);
    expect(initial.missingVideoIds, {'a'});
    expect(existsCalls, 2);

    existing = {'/dl/a.mp4'};
    final notifier = container.read(missingDownloadScanProvider.notifier);
    final firstScan = notifier.scan();
    expect(container.read(missingDownloadScanProvider).isScanning, isTrue);
    final reentrant = await notifier.scan();
    expect(reentrant, {'a'});
    final rescanned = await firstScan;
    expect(rescanned, {'b'});
    final settled = container.read(missingDownloadScanProvider);
    expect(settled.isScanning, isFalse);
    expect(settled.missingVideoIds, {'b'});
    // Initial scan + one rescan; the re-entrant call never scanned.
    expect(existsCalls, 4);
  });

  test(
    'repair re-enqueues missing task preserving metadata and badge clears live',
    () async {
      final existing = <String>{'/dl/keep.mp4'};
      final repo = _StreamingDownloadsRepo(
        seedTasks: [
          _completedTask('lost', '/dl/lost.mp4'),
          _completedTask('keep', '/dl/keep.mp4'),
        ],
      );
      final container = _scanContainer(repo, existing.contains);
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });
      final scanNotifier = container.read(missingDownloadScanProvider.notifier);
      await _awaitScanSettled(container);
      expect(container.read(missingDownloadScanProvider).missingVideoIds, {
        'lost',
      });

      // File restored externally + a task-stream emission clears the badge.
      existing.add('/dl/lost.mp4');
      await container
          .read(downloadsStoreProvider.notifier)
          .updateTaskSavePath('lost', '/dl/lost.mp4');
      await _awaitCondition(
        () =>
            container.read(missingDownloadScanProvider).missingVideoIds.isEmpty,
        'badge clears after restore',
      );

      // Lost again: rescan marks it, repair flips it to downloading.
      existing.remove('/dl/lost.mp4');
      expect(await scanNotifier.scan(), {'lost'});
      expect(scanNotifier.repairMissingDownloads(), 1);
      expect(
        container.read(missingDownloadScanProvider).missingVideoIds,
        isEmpty,
      );
      final repairing = container
          .read(downloadsStoreProvider)
          .tasks
          .firstWhere((t) => t.videoId == 'lost');
      expect(repairing.isCompleted, isFalse);
      expect(repairing.status, 'PENDING');
      expect(repairing.phase, DownloadTaskPhase.queued);
      expect(repairing.progress, 0);
      expect(repairing.downloadedBytes, 0);
      expect(repairing.title, 'Title lost');
      expect(repairing.author, '作者甲');
      expect(repairing.coverUrl, 'https://example.invalid/cover.jpg');
      expect(repairing.sourceId, 'source-a');
      expect(repairing.quality, '720P');
      expect(repairing.cdnUrls, ['https://example.invalid/video.mp4']);
      expect(repairing.savePath, endsWith('lost.mp4.part'));
      // Persisted repair marker is stamped at enqueue time.
      expect(repairing.isRepairing, isTrue);

      // Repair completes with the file present: badge must not return.
      existing.add('/dl/lost.mp4');
      container.read(downloadsStoreProvider.notifier).completeTask('lost');
      await _awaitCondition(
        () => container
            .read(missingDownloadScanProvider)
            .repairingVideoIds
            .isEmpty,
        'repairing clears after completion',
      );
      final completed = container
          .read(downloadsStoreProvider)
          .tasks
          .firstWhere((t) => t.videoId == 'lost');
      expect(completed.isCompleted, isTrue);
      expect(completed.isRepairing, isFalse);
      expect(
        container.read(missingDownloadScanProvider).missingVideoIds,
        isEmpty,
      );
      expect(scanNotifier.repairMissingDownloads(), 0);
    },
  );

  testWidgets(
    'DownloadsPage badges lost file, scan dialog cancels then repairs',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(360, 640);
      final repo = _StreamingDownloadsRepo(
        seedTasks: [_completedTask('lost', '/dl/lost.mp4')],
      );
      final container = _scanContainer(repo, (_) => false);
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });
      await _pumpDownloadsPage(tester, container);

      expect(find.text('已丢失'), findsOneWidget);
      expect(find.text('Title lost'), findsOneWidget);
      expect(find.text('扫描修复'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('扫描修复'));
      await tester.pump();
      await _settleScan(tester, container);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('发现丢失文件'), findsOneWidget);
      expect(find.textContaining('共 1 个'), findsOneWidget);
      expect(find.text('取消操作'), findsOneWidget);
      expect(find.text('立即修复'), findsOneWidget);

      await tester.tap(find.text('取消操作'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('发现丢失文件'), findsNothing);
      expect(find.text('已丢失'), findsOneWidget);
      expect(
        container.read(downloadsStoreProvider).tasks.single.isCompleted,
        isTrue,
      );

      await tester.tap(find.text('扫描修复'));
      await tester.pump();
      await _settleScan(tester, container);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('立即修复'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('已丢失'), findsNothing);
      expect(find.text('下载中 (1)'), findsOneWidget);
      expect(find.textContaining('已开始修复'), findsOneWidget);
      expect(
        container.read(downloadsStoreProvider).tasks.single.isCompleted,
        isFalse,
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 2200));
      await tester.pump(const Duration(milliseconds: 400));
    },
  );

  testWidgets('DownloadsPage scan with no missing files reports all intact', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    tester.view
      ..devicePixelRatio = 1.0
      ..physicalSize = const Size(360, 640);
    final repo = _StreamingDownloadsRepo(
      seedTasks: [_completedTask('keep', '/dl/Title keep.mp4')],
    );
    final container = _scanContainer(repo, (_) => true);
    addTearDown(() async {
      container.dispose();
      await repo._ctrl.close();
    });
    await _pumpDownloadsPage(tester, container);

    expect(find.text('已丢失'), findsNothing);
    await tester.tap(find.text('扫描修复'));
    await tester.pump();
    await _settleScan(tester, container);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.textContaining('全部文件完好'), findsOneWidget);
    expect(find.text('立即修复'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 2200));
    await tester.pump(const Duration(milliseconds: 400));
  });

  test('repairing scan state is distinct from missing and intact', () {
    DownloadTask active(String id, DownloadTaskPhase phase) => _completedTask(
      id,
      '/dl/$id.mp4',
    ).copyWith(isCompleted: false, status: 'DOWNLOADING', phase: phase);
    final tasks = [
      active('repairing', DownloadTaskPhase.downloading),
      active('fresh', DownloadTaskPhase.downloading),
      active(
        'paused_repair',
        DownloadTaskPhase.paused,
      ).copyWith(isPaused: true, status: 'PAUSED'),
      active(
        'failed_repair',
        DownloadTaskPhase.failed,
      ).copyWith(status: 'FAILED', errorMessage: '下载失败'),
      _completedTask('done_repair', '/dl/done_repair.mp4'),
    ];
    final repairing = scanRepairingDownloadIds(
      tasks,
      repairingVideoIds: {
        'repairing',
        'paused_repair',
        'failed_repair',
        'done_repair',
      },
    );
    // Paused/failed repairs are unfinished, not intact; only the
    // completed repair drops out. A persisted per-task marker counts
    // even with an empty in-memory set (restart case).
    expect(repairing, {'repairing', 'paused_repair', 'failed_repair'});
    expect(
      scanRepairingDownloadIds([
        tasks[2].copyWith(isRepairing: true),
      ], repairingVideoIds: const {}),
      {'paused_repair'},
    );
    expect(
      scanPausedRepairingDownloadIds(tasks, repairingVideoIds: repairing),
      {'paused_repair'},
    );

    // Newly missing still needs the dialog; repairing outranks intact.
    expect(missingScanToastMessage(missingCount: 1, repairingCount: 1), isNull);
    final repairingToast = missingScanToastMessage(
      missingCount: 0,
      repairingCount: 2,
    );
    expect(repairingToast, contains('2 个文件正在修复中'));
    expect(repairingToast, isNot(contains('全部文件完好')));
    expect(
      missingScanToastMessage(missingCount: 0, repairingCount: 0),
      contains('全部文件完好'),
    );
    // All-paused repairs get paused wording, never all-intact.
    final pausedToast = missingScanToastMessage(
      missingCount: 0,
      repairingCount: 1,
      pausedRepairingCount: 1,
    );
    expect(pausedToast, contains('1 个文件修复已暂停'));
    expect(pausedToast, isNot(contains('全部文件完好')));
    // Priority: missing dialog > repairing count > rename > intact.
    expect(
      resolveMissingScanOutcome(
        missingCount: 1,
        repairingCount: 1,
        legacyRenameCount: 1,
      ),
      MissingScanOutcome.missingDialog,
    );
    expect(
      resolveMissingScanOutcome(
        missingCount: 0,
        repairingCount: 1,
        legacyRenameCount: 1,
      ),
      MissingScanOutcome.repairing,
    );
    expect(
      resolveMissingScanOutcome(
        missingCount: 0,
        repairingCount: 0,
        legacyRenameCount: 1,
      ),
      MissingScanOutcome.legacyRename,
    );
    expect(
      resolveMissingScanOutcome(
        missingCount: 0,
        repairingCount: 0,
        legacyRenameCount: 0,
      ),
      MissingScanOutcome.allIntact,
    );
  });

  test('unmarked paused task blocks all-intact, rename still offered', () {
    // Pre-marker paused repair: no isRepairing flag, still unfinished.
    final tasks = [
      _completedTask('legacy_paused', '/dl/legacy_paused.mp4').copyWith(
        isCompleted: false,
        isPaused: true,
        status: 'PAUSED',
        phase: DownloadTaskPhase.paused,
        progress: 0.41,
      ),
      _completedTask('queued', '/dl/queued.mp4').copyWith(
        isCompleted: false,
        status: 'PENDING',
        phase: DownloadTaskPhase.queued,
        progress: 0,
      ),
      _completedTask('keep', '/dl/Title keep.mp4'),
    ];
    final repairing =
        scanRepairingDownloadIds(tasks, repairingVideoIds: const {});
    expect(repairing, isEmpty);
    final unfinished =
        scanUnfinishedDownloadIds(tasks, repairingVideoIds: repairing);
    expect(unfinished, {'legacy_paused', 'queued'});
    expect(
      scanPausedUnfinishedDownloadIds(tasks, unfinishedVideoIds: unfinished),
      {'legacy_paused'},
    );
    final toast = missingScanToastMessage(
      missingCount: 0,
      repairingCount: 0,
      unfinishedCount: unfinished.length,
      pausedUnfinishedCount: 1,
    );
    expect(toast, contains('2 个任务未完成（已暂停 1 个）'));
    expect(toast, isNot(contains('全部文件完好')));
    // Unfinished outranks all-intact, rename offer still follows.
    expect(
      resolveMissingScanOutcome(
        missingCount: 0,
        repairingCount: 0,
        legacyRenameCount: 1,
        unfinishedCount: unfinished.length,
      ),
      MissingScanOutcome.unfinished,
    );
    expect(
      resolveMissingScanOutcome(
        missingCount: 0,
        repairingCount: 0,
        legacyRenameCount: 1,
      ),
      MissingScanOutcome.legacyRename,
    );
  });

  test(
    'rescan during repair reports repairing, new loss still missing',
    () async {
      final existing = <String>{'/dl/keep.mp4'};
      final repo = _StreamingDownloadsRepo(
        seedTasks: [
          _completedTask('lost', '/dl/lost.mp4'),
          _completedTask('keep', '/dl/keep.mp4'),
        ],
      );
      final container = _scanContainer(repo, existing.contains);
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });
      final scanNotifier = container.read(missingDownloadScanProvider.notifier);
      await _awaitScanSettled(container);
      expect(scanNotifier.repairMissingDownloads(), 1);
      expect(container.read(missingDownloadScanProvider).repairingVideoIds, {
        'lost',
      });

      // Repair still downloading: rescan must not claim all intact.
      expect(await scanNotifier.scan(), isEmpty);
      final repairingState = container.read(missingDownloadScanProvider);
      expect(repairingState.missingVideoIds, isEmpty);
      expect(repairingState.repairingVideoIds, {'lost'});
      expect(
        missingScanToastMessage(
          missingCount: repairingState.missingVideoIds.length,
          repairingCount: repairingState.repairingVideoIds.length,
        ),
        contains('1 个文件正在修复中'),
      );

      // A newly lost file is still reported missing alongside the repair.
      final repairingTask = container
          .read(downloadsStoreProvider)
          .tasks
          .firstWhere((t) => t.videoId == 'lost');
      repo.emitTasks([
        repairingTask,
        _completedTask('lost2', '/dl/lost2.mp4'),
        _completedTask('keep', '/dl/keep.mp4'),
      ]);
      await _awaitCondition(
        () => container.read(downloadsStoreProvider).tasks.length == 3,
        'emitted tasks reach store',
      );
      expect(await scanNotifier.scan(), {'lost2'});
      expect(container.read(missingDownloadScanProvider).repairingVideoIds, {
        'lost',
      });
    },
  );

  testWidgets(
    'DownloadsPage scan during repair reports repairing not all intact',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(360, 640);
      final repo = _StreamingDownloadsRepo(
        seedTasks: [_completedTask('lost', '/dl/lost.mp4')],
      );
      final container = _scanContainer(repo, (_) => false);
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });
      await _pumpDownloadsPage(tester, container);
      expect(find.text('已丢失'), findsOneWidget);

      container
          .read(missingDownloadScanProvider.notifier)
          .repairMissingDownloads();
      await tester.pump();
      await tester.tap(find.text('扫描修复'));
      await tester.pump();
      await _settleScan(tester, container);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('1 个文件正在修复中'), findsOneWidget);
      expect(find.textContaining('全部文件完好'), findsNothing);
      expect(find.text('发现丢失文件'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 2200));
      await tester.pump(const Duration(milliseconds: 400));
    },
  );

  testWidgets(
    'DownloadsPage scan offers legacy numeric rename, cancel keeps name',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(360, 640);
      final repo = _StreamingDownloadsRepo(
        seedTasks: [_completedTask('111', '/dl/111.mp4')],
      );
      final container = _scanContainer(repo, (path) => path == '/dl/111.mp4');
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });
      await _pumpDownloadsPage(tester, container);

      await tester.tap(find.text('扫描修复'));
      await tester.pump();
      await _settleScan(tester, container);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('文件改名'), findsOneWidget);
      expect(find.textContaining('共 1 个'), findsNothing);
      expect(find.textContaining('发现 1 个'), findsOneWidget);
      expect(find.textContaining('111.mp4 → Title 111.mp4'), findsOneWidget);
      expect(find.text('取消操作'), findsOneWidget);
      expect(find.text('立即改名'), findsOneWidget);
      expect(find.textContaining('全部文件完好'), findsNothing);

      await tester.tap(find.text('取消操作'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('文件改名'), findsNothing);
      expect(
        container.read(downloadsStoreProvider).tasks.single.savePath,
        '/dl/111.mp4',
      );
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'restart with paused repair scans as repairing, never all intact',
    () async {
      DownloadTask pausedRepair(String id) =>
          _completedTask(id, '/dl/Title $id.mp4.part').copyWith(
            isCompleted: false,
            isPaused: true,
            status: 'PAUSED',
            phase: DownloadTaskPhase.paused,
            progress: 0.18,
            downloadedBytes: 180,
            isRepairing: true,
          );
      // Fresh container over persisted tasks only: no in-memory
      // repairing set survives, the per-task marker must carry it.
      final repo = _StreamingDownloadsRepo(
        seedTasks: [
          pausedRepair('lost'),
          pausedRepair('gone'),
          _completedTask('keep', '/dl/Title keep.mp4'),
        ],
      );
      final container = _scanContainer(
        repo,
        (path) => path == '/dl/Title keep.mp4',
      );
      addTearDown(() async {
        container.dispose();
        await repo._ctrl.close();
      });
      final scanNotifier = container.read(missingDownloadScanProvider.notifier);
      await _awaitScanSettled(container);
      expect(container.read(downloadsStoreProvider).repairingVideoIds, {
        'lost',
        'gone',
      });

      expect(await scanNotifier.scan(), isEmpty);
      final state = container.read(missingDownloadScanProvider);
      expect(state.missingVideoIds, isEmpty);
      expect(state.repairingVideoIds, {'lost', 'gone'});
      final paused = scanPausedRepairingDownloadIds(
        container.read(downloadsStoreProvider).tasks,
        repairingVideoIds: state.repairingVideoIds,
      );
      expect(paused, {'lost', 'gone'});
      final toast = missingScanToastMessage(
        missingCount: state.missingVideoIds.length,
        repairingCount: state.repairingVideoIds.length,
        pausedRepairingCount: paused.length,
      );
      expect(toast, contains('2 个文件修复已暂停'));
      expect(toast, isNot(contains('全部文件完好')));

      // Resume then pause again: the marker is retained throughout.
      final store = container.read(downloadsStoreProvider.notifier);
      store.togglePause('lost');
      var lost = container
          .read(downloadsStoreProvider)
          .tasks
          .firstWhere((t) => t.videoId == 'lost');
      expect(lost.isPaused, isFalse);
      expect(lost.isRepairing, isTrue);
      store.togglePause('lost');
      lost = container
          .read(downloadsStoreProvider)
          .tasks
          .firstWhere((t) => t.videoId == 'lost');
      expect(lost.isPaused, isTrue);
      expect(lost.isRepairing, isTrue);

      // Deletion clears one marker, completion clears the other.
      store.deleteTasks({'gone'});
      expect(container.read(downloadsStoreProvider).repairingVideoIds, {
        'lost',
      });
      store.completeTask('lost');
      lost = container
          .read(downloadsStoreProvider)
          .tasks
          .firstWhere((t) => t.videoId == 'lost');
      expect(lost.isCompleted, isTrue);
      expect(lost.isRepairing, isFalse);
      await _awaitCondition(
        () => container
            .read(missingDownloadScanProvider)
            .repairingVideoIds
            .isEmpty,
        'repairing clears after delete and completion',
      );
    },
  );

  testWidgets('paused repair scan offers legacy rename before all intact', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    tester.view
      ..devicePixelRatio = 1.0
      ..physicalSize = const Size(360, 640);
    final repo = _StreamingDownloadsRepo(
      seedTasks: [
        _completedTask('lost', '/dl/Title lost.mp4.part').copyWith(
          isCompleted: false,
          isPaused: true,
          status: 'PAUSED',
          phase: DownloadTaskPhase.paused,
          progress: 0.18,
          isRepairing: true,
        ),
        _completedTask('111', '/dl/111.mp4'),
      ],
    );
    final container = _scanContainer(repo, (path) => path == '/dl/111.mp4');
    addTearDown(() async {
      container.dispose();
      await repo._ctrl.close();
    });
    await _pumpDownloadsPage(tester, container);

    await tester.tap(find.text('扫描修复'));
    await tester.pump();
    await _settleScan(tester, container);
    await tester.pump(const Duration(milliseconds: 350));
    // Rename confirmation wins over all-intact, with the paused
    // repair count noted inside the dialog.
    expect(find.text('文件改名'), findsOneWidget);
    expect(find.textContaining('111.mp4 → Title 111.mp4'), findsOneWidget);
    expect(find.textContaining('1 个文件修复已暂停'), findsOneWidget);
    expect(find.text('立即改名'), findsOneWidget);
    expect(find.textContaining('全部文件完好'), findsNothing);

    await tester.tap(find.text('取消操作'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('文件改名'), findsNothing);
    // After cancelling, the paused-repair count is the summary.
    expect(find.textContaining('1 个文件修复已暂停'), findsOneWidget);
    expect(find.textContaining('全部文件完好'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 2200));
    await tester.pump(const Duration(milliseconds: 400));
  });
}
