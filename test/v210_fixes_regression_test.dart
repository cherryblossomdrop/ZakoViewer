import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/log_export_result_dialog.dart';
import 'package:zako_viewer/shared/widgets/web_challenge_dialog.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_dropdown.dart';
import 'package:zako_viewer/shared/widgets/zako_path_input_dialog.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';

class _StubVideoDataSource extends VideoDataSource {
  _StubVideoDataSource({
    required this.id,
    required this.displayName,
    required this.sampleItems,
    this.challengeUrl,
  });

  @override
  final String id;
  @override
  final String displayName;
  final List<VideoItem> sampleItems;
  final String? challengeUrl;
  int recommendCalls = 0;

  @override
  String? get webChallengeEntryUrl => challengeUrl;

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
    await store.save({'mock_alpha': const ['默认线路 1', '备用线路 2']});
    expect(await File(path.join(tempDir.path, 'source_lines.json')).exists(), isTrue);

    final reloaded = FileSourceLineCacheStore(cacheDir: tempDir.path);
    await reloaded.load();

    final alphaStub = _StubVideoDataSource(id: 'mock_alpha', displayName: 'Mock Alpha', sampleItems: const []);
    final betaStub = _StubVideoDataSource(
      id: 'mock_beta',
      displayName: 'Mock Beta',
      sampleItems: const [
        VideoItem(
          id: 'mb_101', sourceId: 'mock_beta', title: 'Beta Sample', barcode: 'DEMO-101',
          author: 'Author', viewsCount: 100, viewsLabel: '100', publishDate: '2026-12-01',
          timestampDaysAgo: 1, duration: '12:00', sizeLabel: '500 MB', resolution: '1080P',
          category: '推荐', tags: ['Tag'], company: 'Studio', series: 'Series', isVip: false,
          posterSeed: 1,
          namedLines: [
            VideoStreamLine(name: 'STREAM A', url: 'https://beta.example.com/1', isEmbed: true),
            VideoStreamLine(name: 'STREAM B', url: 'https://beta.example.com/2', isEmbed: true),
          ],
        ),
      ],
    );

    final container = ProviderContainer(
      overrides: [
        sourceLineCacheStoreProvider.overrideWithValue(reloaded),
        dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([alphaStub, betaStub])),
        liveNetworkModeProvider.overrideWithValue(true),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(
                activeSourceId: 'mock_alpha',
                autoCdnRoute: false,
                preferredCdnNode: '备用线路 2',
                preferredCdnNodeBySource: {'mock_alpha': '备用线路 2', 'mock_beta': 'STREAM B'},
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final alphaLines = await container.read(sourceLineLoaderProvider).ensureLinesLoaded('mock_alpha');
    expect(alphaLines, ['默认线路 1', '备用线路 2']);
    expect(alphaStub.recommendCalls, 0);
    expect(container.read(dynamicCdnLineOptionsProvider), ['默认线路 1', '备用线路 2']);

    final betaLines = await container.read(sourceLineLoaderProvider).ensureLinesLoaded('mock_beta');
    expect(betaLines, ['STREAM A', 'STREAM B']);
    expect(betaStub.recommendCalls, 1);
    await container.read(sourceLineLoaderProvider).ensureLinesLoaded('mock_beta');
    expect(betaStub.recommendCalls, 1);

    container.read(settingsProvider.notifier).setActiveSourceId(
          'mock_beta',
          cachedLines: container.read(sourceLineCacheProvider)['mock_beta'] ?? const [],
        );
    expect(container.read(dynamicCdnLineOptionsProvider), ['STREAM A', 'STREAM B']);
    expect(container.read(settingsProvider).preferredNodeForSource('mock_beta'), 'STREAM B');
    expect(container.read(settingsProvider).preferredNodeForSource('mock_alpha'), '备用线路 2');
  });

  testWidgets('DataSourceSettingsPage isolates default preferred node dropdown per source and unifies button/dropdown radius', (tester) async {
    final container = ProviderContainer(
      overrides: [
        sourceLineCacheStoreProvider.overrideWithValue(
          InMemorySourceLineCacheStore({
            'mock_alpha': const ['Alpha 线路 A', 'Alpha 线路 B'],
            'mock_beta': const ['STREAM A', 'STREAM B'],
          }),
        ),
        dataSourceRegistryProvider.overrideWithValue(
          DataSourceRegistry([
            _StubVideoDataSource(
              id: 'mock_beta',
              displayName: 'Mock Beta',
              sampleItems: const [],
              challengeUrl: 'https://beta.example.com/',
            ),
          ]),
        ),
        activeContentSourceProvider.overrideWith((ref) {
          final activeId = ref.watch(settingsProvider.select((s) => s.activeSourceId));
          return ActiveContentSource(
            kind: ActiveContentSourceKind.video,
            sourceId: activeId,
            displayName: activeId,
            isJsPlugin: true,
          );
        }),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(
            const AppPreferencesSnapshot(
              settings: AppSettingsState(
                activeSourceId: 'mock_alpha',
                autoCdnRoute: false,
                preferredCdnNodeBySource: {'mock_alpha': 'Alpha 线路 A', 'mock_beta': 'STREAM A'},
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrapApp(const DataSourceSettingsPage(), container: container));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Alpha 线路 A'), 200);
    await tester.pumpAndSettle();
    expect(find.text('Alpha 线路 A'), findsOneWidget);
    expect(find.text('STREAM A'), findsNothing);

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

    container.read(settingsProvider.notifier).setActiveSourceId(
          'mock_beta',
          cachedLines: container.read(sourceLineCacheProvider)['mock_beta'] ?? const [],
        );
    await tester.pumpAndSettle();
    expect(find.text('STREAM A'), findsOneWidget);
    expect(find.text('Alpha 线路 A'), findsNothing);
  });

  test('DurationFormatter normalizes raw floating-point seconds from Room v4 / remote / downloads', () {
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

  testWidgets('pickPlatformFileOrFallback validates allowedExtensions in fallback dialog and returns bridge file', (tester) async {
    final container = ProviderContainer(
      overrides: [
        storageBridgeProvider.overrideWithValue(const NoopStorageBridge()),
      ],
    );
    addTearDown(container.dispose);

    String? pickedFile;
    await tester.pumpWidget(
      _wrapApp(
        Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ElevatedButton(
              onPressed: () async => pickedFile =
                  await pickPlatformFileOrFallback(
                    context: context,
                    ref: ref,
                    title: '选择备份文件',
                    allowedExtensions: const ['.zip', '.json'],
                  ),
              child: const Text('OpenFile'),
            ),
          ),
        ),
        container: container,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('OpenFile'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'D:\\ignore_me.txt');
    await tester.tap(find.text('确认路径'));
    await tester.pumpAndSettle();
    expect(find.text('仅支持 .zip / .json 文件'), findsOneWidget);

    await tester.enterText(
      find.byType(TextField),
      'D:\\ZakoViewer_Backup_20261202.zip',
    );
    await tester.tap(find.text('确认路径'));
    await tester.pumpAndSettle();
    expect(pickedFile, 'D:\\ZakoViewer_Backup_20261202.zip');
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
                    sourceId: 'mock_video',
                    initialUrl: 'https://video.example.com/',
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
    expect(find.text('确认关闭'), findsNothing);
    await tester.tap(find.byTooltip('关闭弹窗'));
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
