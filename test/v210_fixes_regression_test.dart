import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/cdn/source_line_loader.dart';
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/duration/video_duration_manager.dart';
import 'package:zako_viewer/core/logger/log_exporter.dart';
import 'package:zako_viewer/core/logger/zako_logger.dart';
import 'package:zako_viewer/core/platform/platform_capabilities_bridge.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_tokens.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/core/webview/web_challenge_dialog.dart';
import 'package:zako_viewer/core/webview/web_challenge_models.dart';
import 'package:zako_viewer/data/local/zako_database.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/source/video_data_source.dart';
import 'package:zako_viewer/features/settings/application/backup_restore_notifier.dart';
import 'package:zako_viewer/features/settings/presentation/datasource_settings_page.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_dropdown.dart';
import 'package:zako_viewer/shared/widgets/zako_file_browser_dialog.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';

class _StubVideoDataSource implements VideoDataSource {
  _StubVideoDataSource({
    required this.id,
    required this.displayName,
    required this.sampleItems,
  });

  @override
  final String id;
  @override
  final String displayName;
  final List<VideoItem> sampleItems;
  int recommendCalls = 0;

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async {
    recommendCalls++;
    return sampleItems;
  }

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async => VideoPageResult(items: sampleItems, totalCount: sampleItems.length, page: page);

  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async =>
      sampleItems.where((v) => v.id == id).firstOrNull;

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => VideoPageResult(items: sampleItems, totalCount: sampleItems.length, page: page);
}

Widget _wrapApp(Widget child, {ProviderContainer? container}) {
  final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.light);
  final app = MaterialApp(
    theme: AppThemeBuilder.buildMaterialTheme(
      colorScheme: scheme,
      visualStyle: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
    ),
    home: child,
  );
  return container != null ? UncontrolledProviderScope(container: container, child: app) : app;
}

void main() {
  test('FileSourceLineCacheStore persists per-source lines and SourceLineLoader avoids redundant fetch on cache hit', () async {
    final tempDir = await Directory.systemTemp.createTemp('zako_lines_test_');
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      try {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    final store = FileSourceLineCacheStore(cacheDir: tempDir.path);
    await store.save({'cosav': const ['默认线路 1', '备用线路 2']});
    expect(await File(path.join(tempDir.path, 'source_lines.json')).exists(), isTrue);

    final reloaded = FileSourceLineCacheStore(cacheDir: tempDir.path);
    await reloaded.load();

    final cosStub = _StubVideoDataSource(id: 'cosav', displayName: 'CosAV', sampleItems: const []);
    final jgStub = _StubVideoDataSource(
      id: 'javguru',
      displayName: 'JavGuru',
      sampleItems: const [
        VideoItem(
          id: 'jg_101', sourceId: 'javguru', title: 'JG Sample', barcode: 'JG-101',
          author: 'Author', viewsCount: 100, viewsLabel: '100', publishDate: '2026-12-01',
          timestampDaysAgo: 1, duration: '12:00', sizeLabel: '500 MB', resolution: '1080P',
          category: '推荐', tags: ['Tag'], company: 'Studio', series: 'Series', isVip: false,
          posterSeed: 1,
          namedLines: [
            VideoStreamLine(name: 'STREAM LU', url: 'https://jg.test/1', isEmbed: true),
            VideoStreamLine(name: 'VIDARA', url: 'https://jg.test/2', isEmbed: true),
          ],
        ),
      ],
    );

    final container = ProviderContainer(
      overrides: [
        sourceLineCacheStoreProvider.overrideWithValue(reloaded),
        dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([cosStub, jgStub])),
        liveNetworkModeProvider.overrideWithValue(true),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(
                cosAvUnlocked: true,
                activeSourceId: 'cosav',
                autoCdnRoute: false,
                preferredCdnNode: '备用线路 2',
                preferredCdnNodeBySource: {'cosav': '备用线路 2', 'javguru': 'VIDARA'},
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final cosLines = await container.read(sourceLineLoaderProvider).ensureLinesLoaded('cosav');
    expect(cosLines, ['默认线路 1', '备用线路 2']);
    expect(cosStub.recommendCalls, 0);
    expect(container.read(dynamicCdnLineOptionsProvider), ['默认线路 1', '备用线路 2']);

    final jgLines = await container.read(sourceLineLoaderProvider).ensureLinesLoaded('javguru');
    expect(jgLines, ['STREAM LU', 'VIDARA']);
    expect(jgStub.recommendCalls, 1);
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('javguru');
    expect(jgStub.recommendCalls, 1);

    container.read(settingsProvider.notifier).setActiveSourceId('javguru');
    expect(container.read(dynamicCdnLineOptionsProvider), ['STREAM LU', 'VIDARA']);
    expect(container.read(settingsProvider).preferredNodeForSource('javguru'), 'VIDARA');
    expect(container.read(settingsProvider).preferredNodeForSource('cosav'), '备用线路 2');
  });

  testWidgets('DataSourceSettingsPage isolates default preferred node dropdown per source and unifies button/dropdown radius', (tester) async {
    final container = ProviderContainer(
      overrides: [
        sourceLineCacheStoreProvider.overrideWithValue(
          InMemorySourceLineCacheStore({
            'cosav': const ['Cos 线路 A', 'Cos 线路 B'],
            'javguru': const ['STREAM LU', 'VIDARA'],
          }),
        ),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(
                cosAvUnlocked: true,
                activeSourceId: 'cosav',
                autoCdnRoute: false,
                preferredCdnNodeBySource: {'cosav': 'Cos 线路 A', 'javguru': 'STREAM LU'},
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrapApp(const DataSourceSettingsPage(), container: container));
    await tester.pumpAndSettle();
    expect(find.text('Cos 线路 A'), findsOneWidget);
    expect(find.text('STREAM LU'), findsNothing);

    final ctx = tester.element(find.byType(DataSourceSettingsPage));
    final tokens = AppTokens.of(ctx);
    final btnBox = tester
        .widget<AnimatedContainer>(
          find.descendant(
            of: find.widgetWithText(ZakoButton, '手动验证'),
            matching: find.byType(AnimatedContainer),
          ).first,
        )
        .decoration! as BoxDecoration;
    final ddBox = tester
        .widget<AnimatedContainer>(
          find.descendant(
            of: find.byType(ZakoDropdown<String>).last,
            matching: find.byType(AnimatedContainer),
          ).first,
        )
        .decoration! as BoxDecoration;
    expect(btnBox.borderRadius, ddBox.borderRadius);
    expect(btnBox.borderRadius, BorderRadius.circular(tokens.controlRadius));

    container.read(settingsProvider.notifier).setActiveSourceId('javguru');
    await tester.pumpAndSettle();
    expect(find.text('STREAM LU'), findsOneWidget);
    expect(find.text('Cos 线路 A'), findsNothing);
  });

  test('DurationFormatter normalizes raw floating-point seconds from Room v4 / CosAV / downloads', () {
    expect(DurationFormatter.format('6515.63'), '01:48:35');
    expect(DurationFormatter.format('1802.87'), '30:02');
    expect(DurationFormatter.format('4025.23'), '01:07:05');
    expect(DurationFormatter.format('1255.74'), '20:55');
    expect(DurationFormatter.format('120 min'), '02:00:00');
    expect(DurationFormatter.format('1:2:3'), '01:02:03');
  });

  testWidgets('ZakoVideoCard formats raw float duration badges cleanly', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(_wrapApp(
      Scaffold(
        body: SizedBox(
          width: 320,
          child: ZakoVideoCard(
            variant: ZakoVideoCardVariant.list,
            onTap: () {},
            data: const ZakoVideoCardData(
              id: 'v_float', title: 'Duration Normalize Check', author: 'Tester',
              viewsLabel: '100', dateLabel: '2026-12-01', duration: '6515.63',
              sizeLabel: '1.2 GB', category: '推荐', isLocalCached: true,
            ),
          ),
        ),
      ),
      container: container,
    ));
    await tester.pumpAndSettle();
    expect(find.text('01:48:35'), findsOneWidget);
    expect(find.text('6515.63'), findsNothing);
  });

  testWidgets('showZakoFolderBrowserDialog and showZakoFileBrowserDialog browse, create folder, and filter files', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('zako_browser_test_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final subDir = Directory(path.join(tempDir.path, 'ExistingFolder'));
    subDir.createSync(recursive: true);
    final zipFile = File(path.join(tempDir.path, 'ZakoViewer_Backup_20261202.zip'));
    zipFile.writeAsBytesSync([0x50, 0x4B, 0x03, 0x04]);
    File(path.join(tempDir.path, 'ignore_me.txt')).writeAsStringSync('ignored');

    final container = ProviderContainer(
      overrides: [
        storagePathsProvider.overrideWithValue(
          AppStoragePaths(
            rootDir: tempDir.path,
            dbDir: tempDir.path,
            cacheDir: tempDir.path,
            logsDir: tempDir.path,
            configDir: tempDir.path,
            defaultDownloadsDir: tempDir.path,
            publicBackupsDisplayDir: tempDir.path,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    String? pickedFolder;
    String? pickedFile;

    await tester.pumpWidget(_wrapApp(
      Consumer(
        builder: (context, ref, _) => Scaffold(
          body: Column(
            children: [
              ElevatedButton(
                onPressed: () async => pickedFolder = await showZakoFolderBrowserDialog(
                  context: context, ref: ref, initialPath: tempDir.path,
                ),
                child: const Text('OpenFolder'),
              ),
              ElevatedButton(
                onPressed: () async => pickedFile = await showZakoFileBrowserDialog(
                  context: context, ref: ref, initialPath: tempDir.path,
                ),
                child: const Text('OpenFile'),
              ),
            ],
          ),
        ),
      ),
      container: container,
    ));
    await tester.pumpAndSettle();

    addTearDown(ZakoToast.dismiss);
    Future<void> flushDiskAndPump() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      }
      await tester.pump();
    }

    await tester.tap(find.text('OpenFolder'));
    await flushDiskAndPump();
    expect(find.text('ExistingFolder'), findsOneWidget);
    await tester.tap(find.byTooltip('新建文件夹'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'CustomSub');
    await tester.tap(find.text('确认创建'));
    await flushDiskAndPump();
    ZakoToast.dismiss();
    await tester.pumpAndSettle();
    expect(find.text('CustomSub'), findsOneWidget);
    await tester.tap(find.text('CustomSub'));
    await flushDiskAndPump();
    await tester.tap(find.text('选定目录'));
    await tester.pumpAndSettle();
    expect(path.basename(pickedFolder!), 'CustomSub');

    await tester.tap(find.text('OpenFile'));
    await flushDiskAndPump();
    expect(find.text('ZakoViewer_Backup_20261202.zip'), findsOneWidget);
    expect(find.text('ignore_me.txt'), findsNothing);
    await tester.tap(find.text('ZakoViewer_Backup_20261202.zip'));
    await tester.pump();
    await tester.tap(find.text('选定文件'));
    await tester.pumpAndSettle();
    expect(pickedFile, zipFile.path);
  });

  test('Streaming BackupRestoreManager handles Room v4 ZIP restore, logs events, and resets busy state on error', () async {
    final tempDir = await Directory.systemTemp.createTemp('zako_stream_backup_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final cacheDir = path.join(tempDir.path, 'cache');
    await Directory(path.join(cacheDir, 'covers')).create(recursive: true);
    await Directory(path.join(cacheDir, 'downloads')).create(recursive: true);

    final db = ZakoDatabase.inMemory();
    addTearDown(db.close);

    final fixtureBundle = {
      'version': 1,
      'exportedAt': 1732600000000,
      'folders': [
        {'id': 1, 'parentId': null, 'name': '根目录', 'createdAt': 10, 'updatedAt': 10},
      ],
      'favoriteItems': [
        {'id': 1, 'folderId': 1, 'videoId': 'v_stream', 'title': 'FloatDuration', 'coverUrl': '', 'duration': '1802.87', 'isVip': false, 'addedAt': 40},
      ],
      'watchHistory': <Map<String, dynamic>>[],
      'watchLater': <Map<String, dynamic>>[],
      'downloads': <Map<String, dynamic>>[],
    };
    final archive = Archive()
      ..addFile(ArchiveFile.string('backup.json', jsonEncode(fixtureBundle)))
      ..addFile(ArchiveFile.bytes('videos/StreamVideo-v_stream.mp4', [1, 2, 3, 4]));
    final validZip = File(path.join(tempDir.path, 'stream_valid.zip'));
    await validZip.writeAsBytes(ZipEncoder().encodeBytes(archive));

    final corruptZip = File(path.join(tempDir.path, 'corrupt.zip'));
    await corruptZip.writeAsBytes([0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF]);

    final container = ProviderContainer(
      overrides: [
        zakoDatabaseProvider.overrideWithValue(db),
        storagePathsProvider.overrideWithValue(
          AppStoragePaths(
            rootDir: tempDir.path,
            dbDir: tempDir.path,
            cacheDir: cacheDir,
            logsDir: tempDir.path,
            configDir: tempDir.path,
            defaultDownloadsDir: path.join(cacheDir, 'downloads'),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(backupRestoreProvider.notifier);
    final ok = await notifier.restoreBackup('merge', filePath: validZip.path);
    expect(ok, isTrue);
    expect(container.read(backupRestoreProvider).isBusy, isFalse);
    expect((await db.favoriteDao.getAllItems()).single.duration, '30:02');
    expect(
      container.read(logsProvider).any((r) => r.tag == 'BackupManager' && r.level == 'INFO'),
      isTrue,
    );

    final badOk = await notifier.restoreBackup('merge', filePath: corruptZip.path);
    expect(badOk, isFalse);
    expect(container.read(backupRestoreProvider).isBusy, isFalse);
    expect(
      container.read(logsProvider).any((r) => r.tag == 'BackupManager' && r.level == 'ERROR'),
      isTrue,
    );
  });

  testWidgets('showLogExportResultDialog displays human-readable path and mobile WebChallengeDialog renders without overflow', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 780);

    final container = ProviderContainer(
      overrides: [
        liveNetworkModeProvider.overrideWithValue(false),
        webChallengeOverrideProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      _wrapApp(
        Consumer(
          builder: (context, ref, _) => Scaffold(
            body: Column(
              children: [
                ElevatedButton(
                  onPressed: () => showLogExportResultDialog(
                    context: context,
                    result: const PublicExportResult(
                      displayPath: '/storage/emulated/0/Download/ZakoViewer/Logs/zako.txt',
                      shareTarget: 'content://media/external/downloads/123',
                      fileName: 'zako.txt',
                    ),
                    bridge: NoopCapabilitiesBridge(),
                  ),
                  child: const Text('ShowLogDialog'),
                ),
                ElevatedButton(
                  onPressed: () => showWebChallengeDialog(
                    context: context,
                    ref: ref,
                    sourceId: 'javguru',
                    initialUrl: 'https://jav.guru/',
                  ),
                  child: const Text('OpenChallenge'),
                ),
              ],
            ),
          ),
        ),
        container: container,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('ShowLogDialog'));
    await tester.pumpAndSettle();
    expect(find.text('/storage/emulated/0/Download/ZakoViewer/Logs/zako.txt'), findsOneWidget);
    expect(find.textContaining('content://'), findsNothing);
    await tester.tap(find.text('确认关闭'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('OpenChallenge'));
    await tester.pumpAndSettle();
    expect(find.text('取消验证'), findsOneWidget);
    expect(find.text('完成验证'), findsOneWidget);
    final cancelBox = tester.getRect(find.text('取消验证'));
    final doneBox = tester.getRect(find.text('完成验证'));
    expect((cancelBox.center.dy - doneBox.center.dy).abs(), lessThan(8.0));
  });
}
