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
}
