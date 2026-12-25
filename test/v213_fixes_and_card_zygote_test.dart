import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/backup/backup_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/downloads/downloads_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/log_export_result_dialog.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';
import 'package:zako_viewer/shared/widgets/zako_search_bar.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';
import 'package:zako_viewer/shared/widgets/zako_video_cover.dart';

const _kTestPaths = AppStoragePaths(
  rootDir: '',
  dbDir: '',
  cacheDir: '',
  logsDir: '',
  configDir: '',
);

const _kSampleVideo1 = VideoItem(
  id: 'vid_meta_1',
  title: '测试视频标题一',
  subtitle: '演示作者A',
  publishDate: '2026-12-01',
  duration: '12:34',
  posterSeed: 1,
  coverUrl: 'https://cdn.example/cover1.jpg',);

const _kSampleVideos = [_kSampleVideo1];

class _FakeVideoSource extends VideoDataSource {
  _FakeVideoSource({
    required this.id,
    required this.displayName,
    this.ownedPrefix = '',
  });

  @override
  final String id;

  @override
  final String displayName;

  final String ownedPrefix;

  @override
  bool ownsVideoId(String videoId) =>
      ownedPrefix.isNotEmpty && videoId.startsWith(ownedPrefix);

  @override
  Future<VideoPageResult> getFeed({
    int page = 1,
    String category = '',
    String sort = '',
    String keyword = '',
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => throw UnimplementedError();

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async =>
      throw UnimplementedError();
}

Widget _wrapThemed({
  required Widget home,
  AppVisualStyle style = AppVisualStyle.material3,
  List<dynamic> extraOverrides = const [],
  String activeSourceId = 'mock_video',
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
    visualStyle: style,
  );
  return ProviderScope(
    overrides: [
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kTestPaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(
        NoopCapabilitiesBridge(),
      ),
      liveNetworkModeProvider.overrideWithValue(false),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(
            visualStyle: style,
            settings: AppSettingsState(activeSourceId: activeSourceId),
          ),
        ),
      ),
      activeContentSourceProvider.overrideWithValue(
        const ActiveContentSource(
          kind: ActiveContentSourceKind.video,
          sourceId: 'mock_video',
          displayName: 'Mock Video',
          isJsPlugin: true,
        ),
      ),
      ...extraOverrides,
    ],
    child: MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: const [
        ...GlobalMaterialLocalizations.delegates,
        fluent.FluentLocalizations.delegate,
      ],
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: scheme,
        visualStyle: style,
        supportsNativeWindowEffects: false,
      ),
      home: home,
    ),
  );
}

void main() {
  group('1. zh_CN Localization & Toolbar Focus Preservation', () {
    testWidgets('ZakoViewerApp configures zh_CN locale and delegates', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
            storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
            storagePathsProvider.overrideWithValue(_kTestPaths),
            platformCapabilitiesBridgeProvider.overrideWithValue(
              NoopCapabilitiesBridge(),
            ),
            liveNetworkModeProvider.overrideWithValue(false),
            playerKernelFactoryProvider.overrideWithValue(null),
            appPreferencesStoreProvider.overrideWithValue(
              InMemoryAppPreferencesStore(
                const AppPreferencesSnapshot(
                  settings: AppSettingsState(activeSourceId: 'msn_news'),
                ),
              ),
            ),
          ],
          child: const ZakoViewerApp(),
        ),
      );
      await tester.pumpAndSettle();

      final appWidget = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(appWidget.locale, const Locale('zh', 'CN'));
      expect(appWidget.supportedLocales, contains(const Locale('zh', 'CN')));
    });

    testWidgets(
      'ZakoSearchBar keeps focus when tapping zh_CN toolbar actions and unfocuses on blank tap or scroll',
      (tester) async {
        var query = '测试文本选择';
        await tester.pumpWidget(
          _wrapThemed(
            home: Scaffold(
              body: ZakoScrollUnfocusScope(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: ZakoSearchBar(
                        value: query,
                        onChanged: (v) => query = v,
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        children: const [
                          Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('空白滚动区'),
                          ),
                          SizedBox(height: 1200),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TextFieldTapRegion), findsWidgets);
        final editableFinder = find.byType(EditableText);
        await tester.tap(editableFinder);
        await tester.pumpAndSettle();

        final editableState = tester.state<EditableTextState>(editableFinder);
        expect(editableState.widget.focusNode.hasFocus, isTrue);

        // Long press / secondary tap to open selection toolbar in zh_CN.
        await tester.longPress(editableFinder);
        await tester.pumpAndSettle();

        // Toolbar should show Simplified Chinese labels rather than English.
        expect(find.text('全选'), findsWidgets);
        await tester.tap(find.text('全选').first);
        await tester.pumpAndSettle();

        // Focus must remain active after interacting with selection toolbar.
        expect(editableState.widget.focusNode.hasFocus, isTrue);

        // Tapping outside on blank space (tap up) should unfocus cleanly.
        await tester.tap(find.text('空白滚动区'));
        await tester.pumpAndSettle();
        expect(editableState.widget.focusNode.hasFocus, isFalse);

        // Re-focus and verify real list drag unfocuses.
        await tester.tap(editableFinder);
        await tester.pumpAndSettle();
        expect(editableState.widget.focusNode.hasFocus, isTrue);
        await tester.drag(find.byType(ListView), const Offset(0, -120));
        await tester.pumpAndSettle();
        expect(editableState.widget.focusNode.hasFocus, isFalse);
      },
    );
  });

  group('2. Unified Video Card Zygote, Inline 已下载 & Placeholder Filter', () {
    testWidgets(
      'places 已下载 inline before author, strips placeholder junk, and hides prefix when configured',
      (tester) async {
        await tester.pumpWidget(
          _wrapThemed(
            home: Scaffold(
              body: Column(
                children: [
                  ZakoVideoCard(
                    data: const ZakoVideoCardData(
                      id: 'v1',
                      title: '已下载视频卡片',
                      author: '演示作者A',
                      viewsLabel: '1.1万',
                      dateLabel: '2026-12-01',
                      duration: '12:34',
                      sizeLabel: '430.0 MB',
                      category: '精选',
                      isLocalCached: true,
                    ),
                    variant: ZakoVideoCardVariant.list,
                    onTap: () {},
                  ),
                  ZakoVideoCard(
                    data: const ZakoVideoCardData(
                      id: 'v2',
                      title: '占位清理测试卡片',
                      author: 'ZakoViewer',
                      viewsLabel: '0',
                      dateLabel: '',
                      duration: '',
                      sizeLabel: '未知大小',
                      category: '',
                      isLocalCached: false,
                    ),
                    variant: ZakoVideoCardVariant.list,
                    onTap: () {},
                  ),
                  ZakoVideoCard(
                    data: const ZakoVideoCardData(
                      id: 'v3',
                      title: '离线页裁剪卡片',
                      author: '演示作者B',
                      viewsLabel: '5.0万',
                      dateLabel: '',
                      duration: '08:00',
                      sizeLabel: '320.0 MB',
                      category: '离线',
                      isLocalCached: true,
                      extraMetaSegments: ['1080P'],
                    ),
                    variant: ZakoVideoCardVariant.list,
                    listConfig: const ZakoVideoCardListConfig(
                      showDownloadedTag: false,
                      showViews: false,
                    ),
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('本地已缓存'), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is RichText &&
                w.text.toPlainText() == '已下载 · 演示作者A · 1.1万 · 430.0 MB',
          ),
          findsOneWidget,
        );

        expect(find.textContaining('ZakoViewer'), findsNothing);
        expect(find.textContaining('未知大小'), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('· 0'),
          ),
          findsNothing,
        );

        expect(
          find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText() == '演示作者B · 320.0 MB · 1080P',
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('3. Downloads Cover Fallback Chain & Backup Backfill', () {
    testWidgets(
      'DownloadsPage resolves missing or dead download coverUrl from CatalogRepository fallback',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('zako_v213_dl_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final videoFile = File(path.join(tempDir.path, 'vid_meta_1.mp4'))
          ..writeAsBytesSync([0]);
        await tester.pumpWidget(
          _wrapThemed(
            extraOverrides: [
              catalogRepositoryProvider.overrideWithValue(
                InMemoryCatalogRepository(seed: _kSampleVideos),
              ),
              downloadsRepositoryProvider.overrideWithValue(
                InMemoryDownloadsRepository(
                  seedTasks: [
                    DownloadTask(
                      videoId: 'vid_meta_1',
                      title: '测试视频标题一',
                      duration: '12:34',
                      sizeLabel: '--',
                      savePath: videoFile.path,
                      resolution: '1080P',
                      progress: 1.0,
                      speedLabel: '已完成',
                      isCompleted: true,
                      isPaused: false,
                      posterSeed: 1,
                      coverUrl: '/data/user/0/moe.zako.viewer/cache/covers/dead.jpg',
                      totalBytes: 450887680,
                    ),
                  ],
                ),
              ),
            ],
            home: const DownloadsPage(),
          ),
        );
        await tester.pumpAndSettle();

        final cover = tester.widget<ZakoVideoCover>(find.byType(ZakoVideoCover));
        expect(cover.coverUrl, 'https://cdn.example/cover1.jpg');
        expect(cover.localCoverPath, isEmpty);
        expect(
          find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText() == '演示作者A · 430.0 MB · 1080P',
          ),
          findsOneWidget,
        );
      },
    );

    test('BackupRestoreManager backfills empty DownloadEntity.coverUrl from favorites', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_v213_bak_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);

      final bundleJson = {
        'version': 1,
        'exportedAt': 1732600000000,
        'folders': [
          {'id': 1, 'parentId': null, 'name': '根目录', 'createdAt': 10, 'updatedAt': 10},
        ],
        'favoriteItems': [
          {
            'id': 1,
            'folderId': 1,
            'videoId': 'v_dl_missing',
            'title': 'FavTitle',
            'coverUrl': 'https://cdn.example/from_fav.jpg',
            'duration': '09:10',
            'author': '演示作者C',
            'viewsLabel': '9.9万',
            'isVip': false,
            'addedAt': 20,
          },
        ],
        'watchHistory': <Map<String, dynamic>>[],
        'watchLater': <Map<String, dynamic>>[],
        'downloads': [
          {
            'videoId': 'v_dl_missing',
            'title': 'DlTitle',
            'coverUrl': '',
            'savePath': '/tmp/v_dl_missing.mp4',
            'totalBytes': 1048576,
            'downloadedBytes': 1048576,
            'status': 'COMPLETED',
            'createdAt': 30,
            'completedAt': 40,
            'duration': '09:10',
          },
        ],
      };

      final zipPath = path.join(tempDir.path, 'dl_fallback.zip');
      final archive = Archive()
        ..addFile(ArchiveFile.string('backup.json', jsonEncode(bundleJson)));
      await File(zipPath).writeAsBytes(ZipEncoder().encodeBytes(archive));

      final manager = BackupRestoreManager(
        database: db,
        cacheDir: path.join(tempDir.path, 'cache'),
      );
      final res = await manager.restoreBackup(filePath: zipPath);
      expect(res.success, isTrue);

      final restored = await db.downloadDao.getByVideoId('v_dl_missing');
      expect(restored?.coverUrl, 'https://cdn.example/from_fav.jpg');
    });
  });

  group('4. Export Dialogs Top-Right Close & Two Bottom Actions', () {
    testWidgets(
      'showLogExportResultDialog and showBackupExportResultDialog render top-right close and 2 bottom buttons at 360px',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = const Size(360, 780);

        final bridge = NoopCapabilitiesBridge();
        for (final style in [
          AppVisualStyle.material3,
          AppVisualStyle.fluentAcrylic,
        ]) {
          await tester.pumpWidget(
            _wrapThemed(
              style: style,
              home: Scaffold(
                body: Builder(
                  builder: (context) => Column(
                    children: [
                      ElevatedButton(
                        onPressed: () => showLogExportResultDialog(
                          context: context,
                          result: const PublicExportResult(
                            displayPath: '/tmp/Logs/zako.txt',
                            shareTarget: '/tmp/Logs/zako.txt',
                            fileName: 'zako.txt',
                          ),
                          bridge: bridge,
                        ),
                        child: const Text('Log'),
                      ),
                      ElevatedButton(
                        onPressed: () => showBackupExportResultDialog(
                          context: context,
                          result: const BackupExportResult(
                            success: true,
                            filePath: '/tmp/Backups/zako.zip',
                            folderCount: 1,
                            favoriteItemCount: 2,
                            coverCount: 2,
                            videoCount: 0,
                          ),
                          bridge: bridge,
                        ),
                        child: const Text('Backup'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (final trigger in ['Log', 'Backup']) {
            await tester.tap(find.text(trigger));
            await tester.pumpAndSettle();
            expect(find.text('确认关闭'), findsNothing);
            expect(find.byTooltip('关闭弹窗'), findsOneWidget);
            expect(find.byType(ZakoButton), findsNWidgets(2));
            await tester.tap(find.byTooltip('关闭弹窗'));
            await tester.pumpAndSettle();
            expect(find.byTooltip('关闭弹窗'), findsNothing);
            expect(tester.takeException(), isNull);
          }
        }
      },
    );
  });

  group('5. Detail Offline Download Outlined/Filled Icon Pair', () {
    testWidgets(
      'toggles outlined -> active -> filled download icon without coloring button container',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('zako_v213_icon_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final videoFile = File(path.join(tempDir.path, 'v1.mp4'))
          ..writeAsBytesSync([0]);
        for (final style in [
          AppVisualStyle.material3,
          AppVisualStyle.fluentMica,
        ]) {
          final icons = AppIcons.forStyle(style);
          expect(icons.downloadOffline, isNot(icons.downloadDone));
          expect(icons.downloadDone, isNot(Icons.check_circle_rounded));
          expect(icons.downloadDone, isNot(fluent.FluentIcons.completed_solid));

          for (final tasks in <List<DownloadTask>>[
            const [],
            [
              DownloadTask(
                videoId: 'vid_meta_1',
                title: '测试视频标题一',
                duration: '12:34',
                sizeLabel: '430.0 MB',
                savePath: videoFile.path,
                resolution: '1080P',
                progress: 1.0,
                speedLabel: '已完成',
                isCompleted: true,
                isPaused: false,
                posterSeed: 1,
                totalBytes: 450887680,
              ),
            ],
          ]) {
            await tester.pumpWidget(
              _wrapThemed(
                style: style,
                extraOverrides: [
                  catalogRepositoryProvider.overrideWithValue(
                    InMemoryCatalogRepository(seed: _kSampleVideos),
                  ),
                  downloadsRepositoryProvider.overrideWithValue(
                    InMemoryDownloadsRepository(seedTasks: tasks),
                  ),
                ],
                home: const Scaffold(
                  body: SingleChildScrollView(
                    child: DetailInfoAndActionsSection(video: _kSampleVideo1),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            final expectedIcon =
                tasks.isEmpty ? icons.downloadOffline : icons.downloadDone;
            final expectedLabel = tasks.isEmpty ? '离线下载' : '已经下载';
            expect(find.byIcon(expectedIcon), findsOneWidget);
            expect(find.text(expectedLabel), findsOneWidget);
            final tokens = AppTokens.of(tester.element(find.text(expectedLabel)));
            final card = tester.widget<ZakoCard>(
              find
                  .ancestor(
                    of: find.text(expectedLabel),
                    matching: find.byType(ZakoCard),
                  )
                  .first,
            );
            expect(card.selected, isFalse);
            expect(card.backgroundColor, tokens.controlFillColor);
          }
        }
      },
    );
  });

  group('6. Cross-Source Cover Referer Isolation', () {
    const coverUrl = 'https://cdn.example/cover.jpg';
    const sourceAHeaders = {
      'Referer': 'https://a.example/',
      'Origin': 'https://a.example',
    };
    const sourceBHeaders = {
      'Referer': 'https://b.example/',
      'Origin': 'https://b.example',
    };

    Future<Map<String, String>> pumpCoverAndReadHeaders(
      WidgetTester tester,
      Widget cover,
    ) async {
      await tester.pumpWidget(
        _wrapThemed(
          // The globally active source is source-b in every case below;
          // covers belonging to source-a (or to no known source) must
          // never receive source-b's declarative headers.
          activeSourceId: 'source-b',
          home: Scaffold(
            body: SizedBox(width: 320, height: 200, child: cover),
          ),
        ),
      );
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ZakoVideoCover)),
        listen: false,
      );
      final notifier = container.read(sourceCoverHeadersProvider.notifier);
      notifier.setSourceHeaders('source-a', sourceAHeaders);
      notifier.setSourceHeaders('source-b', sourceBHeaders);
      await tester.pump();
      final image = tester.widget<Image>(find.byType(Image));
      final provider = image.image as NetworkImage;
      expect(tester.takeException(), isNull);
      return provider.headers ?? const {};
    }

    testWidgets(
      'empty sourceId does not inject active source Referer/Origin',
      (tester) async {
        final headers = await pumpCoverAndReadHeaders(
          tester,
          const ZakoVideoCover(videoId: 'v_unknown', coverUrl: coverUrl),
        );
        expect(headers['Referer'], isNot(sourceBHeaders['Referer']));
        expect(headers['Origin'], isNot(sourceBHeaders['Origin']));
        expect(headers.containsKey('Origin'), isFalse);
        // Only the generic cover-host fallback Referer remains.
        expect(headers['Referer'], 'https://cdn.example/');
      },
    );

    testWidgets(
      'explicit sourceId injects that source headers via card pass-through',
      (tester) async {
        final headers = await pumpCoverAndReadHeaders(
          tester,
          ZakoVideoCard(
            data: const ZakoVideoCardData(
              id: 'v_a',
              title: '跨源卡片',
              coverUrl: coverUrl,
              sourceId: 'source-a',
            ),
            variant: ZakoVideoCardVariant.list,
            onTap: () {},
          ),
        );
        final cover = tester.widget<ZakoVideoCover>(
          find.byType(ZakoVideoCover),
        );
        expect(cover.sourceId, 'source-a');
        expect(headers['Referer'], sourceAHeaders['Referer']);
        expect(headers['Origin'], sourceAHeaders['Origin']);
      },
    );

    testWidgets(
      'item cover headers still apply and outrank source defaults',
      (tester) async {
        final headers = await pumpCoverAndReadHeaders(
          tester,
          const ZakoVideoCover(
            videoId: 'v_item',
            sourceId: 'source-a',
            coverUrl: coverUrl,
            coverHeaders: {'Referer': 'https://item.example/'},
          ),
        );
        expect(headers['Referer'], 'https://item.example/');
        expect(headers['Origin'], sourceAHeaders['Origin']);
      },
    );

    testWidgets(
      'item cover headers apply without a known sourceId',
      (tester) async {
        final headers = await pumpCoverAndReadHeaders(
          tester,
          const ZakoVideoCover(
            videoId: 'v_item_only',
            coverUrl: coverUrl,
            coverHeaders: {
              'Referer': 'https://item.example/',
              'Origin': 'https://item.example',
            },
          ),
        );
        expect(headers['Referer'], 'https://item.example/');
        expect(headers['Origin'], 'https://item.example');
      },
    );

    test('cross-source pages pass the real owning sourceId to cards', () {
      final history = File(
        'lib/features/history/src/presentation/watch_history_page.dart',
      ).readAsStringSync();
      final favorites = File(
        'lib/features/favorites/src/presentation/favorites_page.dart',
      ).readAsStringSync();
      final watchLater = File(
        'lib/features/watchlater/src/presentation/watch_later_page.dart',
      ).readAsStringSync();
      for (final page in [history, favorites, watchLater]) {
        expect(page, contains('sourceId: resolvedSourceId'));
        expect(page, contains('resolveSourceForVideoId'));
      }
      expect(history, contains('video?.sourceId'));
      expect(favorites, contains('video?.sourceId'));
      expect(watchLater, contains('catalogVideo?.sourceId'));
      expect(watchLater, contains('video.sourceId'));
    });
  });

  group('7. Card Data Source Name In Meta Line', () {
    test(
      'registry resolves display name by sourceId, then ownership, else empty',
      () {
        final registry = DataSourceRegistry([
          _FakeVideoSource(
            id: 'demo_a',
            displayName: '演示数据源',
            ownedPrefix: 'a_',
          ),
          _FakeVideoSource(
            id: 'demo_b',
            displayName: '另一演示源',
            ownedPrefix: 'b_',
          ),
        ]);
        // An explicit sourceId wins over videoId ownership inference.
        expect(
          registry.displayNameForVideo(sourceId: 'demo_a', videoId: 'b_1'),
          '演示数据源',
        );
        expect(registry.displayNameForVideo(videoId: 'b_1'), '另一演示源');
        // An explicit but unregistered sourceId must not borrow a name.
        expect(
          registry.displayNameForVideo(sourceId: 'removed', videoId: 'a_1'),
          '',
        );
        expect(registry.displayNameForVideo(videoId: 'zzz'), '');
        expect(registry.displayNameForVideo(), '');
      },
    );

    test('every video card list passes a resolved sourceName', () {
      const pages = [
        'lib/features/home/src/presentation/home_feed_body.dart',
        'lib/features/home/src/presentation/home_section_renderer.dart',
        'lib/features/detail/src/presentation/detail_section_renderer.dart',
        'lib/features/favorites/src/presentation/favorites_page.dart',
        'lib/features/history/src/presentation/watch_history_page.dart',
        'lib/features/watchlater/src/presentation/watch_later_page.dart',
        'lib/features/downloads/src/presentation/downloads_page.dart',
        'lib/features/downloads/src/presentation/download_task_items.dart',
      ];
      for (final page in pages) {
        expect(
          File(page).readAsStringSync(),
          contains('sourceName'),
          reason: page,
        );
      }
    });

    testWidgets(
      'list and grid cards show the plain source name first in meta, '
      'unresolved shows no placeholder',
      (tester) async {
        await tester.pumpWidget(
          _wrapThemed(
            home: Scaffold(
              body: Column(
                children: [
                  ZakoVideoCard(
                    data: const ZakoVideoCardData(
                      id: 's1',
                      title: '列表源名卡片',
                      author: '演示作者A',
                      viewsLabel: '1.1万',
                      duration: '12:34',
                      sourceId: 'demo_a',
                      sourceName: '演示数据源',
                    ),
                    variant: ZakoVideoCardVariant.list,
                    onTap: () {},
                  ),
                  ZakoVideoCard(
                    data: const ZakoVideoCardData(
                      id: 's2',
                      title: '无源名卡片',
                      author: '演示作者C',
                      duration: '08:00',
                    ),
                    variant: ZakoVideoCardVariant.list,
                    onTap: () {},
                  ),
                  SizedBox(
                    width: 180,
                    height: 250,
                    child: ZakoVideoCard(
                      data: const ZakoVideoCardData(
                        id: 's3',
                        title: '网格源名卡片',
                        subtitle: '演示作者B',
                        dateLabel: '12-01',
                        duration: '12:34',
                        sourceId: 'demo_a',
                        sourceName: '演示数据源',
                      ),
                      variant: ZakoVideoCardVariant.grid,
                      onTap: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byWidgetPredicate(
            (w) =>
                w is RichText &&
                w.text.toPlainText() == '演示数据源 · 演示作者A · 1.1万',
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText() == '演示作者C',
          ),
          findsOneWidget,
        );
        expect(find.text('演示数据源 · 演示作者B'), findsOneWidget);
        expect(find.textContaining('来自'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '360px narrow cards with long source names render with zero overflow',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = const Size(360, 640);

        await tester.pumpWidget(
          _wrapThemed(
            home: Scaffold(
              body: Column(
                children: [
                  ZakoVideoCard(
                    data: const ZakoVideoCardData(
                      id: 'n1',
                      title: '窄屏长标题视频卡片示例文本继续延伸',
                      author: '演示作者名称较长示例',
                      viewsLabel: '123.4万',
                      duration: '12:34',
                      sizeLabel: '1.2 GB',
                      isLocalCached: true,
                      sourceName: '演示数据源名称较长示例',
                      extraMetaSegments: ['1080P', '已看至 12:34'],
                    ),
                    variant: ZakoVideoCardVariant.list,
                    onTap: () {},
                  ),
                  SizedBox(
                    height: 230,
                    child: Row(
                      children: [
                        Expanded(
                          child: ZakoVideoCard(
                            data: const ZakoVideoCardData(
                              id: 'n2',
                              title: '窄屏网格卡片一',
                              subtitle: '演示作者名称较长示例',
                              dateLabel: '12-01',
                              duration: '12:34',
                              sourceName: '演示数据源名称较长示例',
                            ),
                            variant: ZakoVideoCardVariant.grid,
                            onTap: () {},
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ZakoVideoCard(
                            data: const ZakoVideoCardData(
                              id: 'n3',
                              title: '窄屏网格卡片二',
                              subtitle: '演示作者B',
                              dateLabel: '12-01',
                              duration: '08:00',
                              sourceName: '另一演示源名称较长',
                            ),
                            variant: ZakoVideoCardVariant.grid,
                            onTap: () {},
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.textContaining('演示数据源名称较长示例'), findsWidgets);
        expect(find.textContaining('来自'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
