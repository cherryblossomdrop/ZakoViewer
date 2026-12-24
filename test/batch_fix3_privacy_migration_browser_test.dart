import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_path_input_dialog.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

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
  return container != null
      ? UncontrolledProviderScope(container: container, child: app)
      : app;
}

AppStoragePaths _tempPaths(String rootPath, {String defaultDownloads = ''}) =>
    AppStoragePaths(
      rootDir: rootPath,
      dbDir: rootPath,
      cacheDir: path.join(rootPath, 'cache'),
      logsDir: rootPath,
      configDir: rootPath,
      defaultDownloadsDir: defaultDownloads,
      publicBackupsDisplayDir: rootPath,
    );

void main() {
  group('1. .nomedia privacy guard & persistence', () {
    test('defaults to disabled, persists round-trip, creates on enable and dir switch, and logs failures', () async {
      final tempRoot = await Directory.systemTemp.createTemp('zako_nomedia_test_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });

      final dirA = path.join(tempRoot.path, 'downloads_a');
      final dirB = path.join(tempRoot.path, 'downloads_b');
      await Directory(dirA).create(recursive: true);
      await Directory(dirB).create(recursive: true);

      final store = FileAppPreferencesStore(configDir: tempRoot.path);
      final container = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(store),
          storagePathsProvider.overrideWithValue(
            _tempPaths(tempRoot.path, defaultDownloads: dirA),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(settingsProvider).autoCreateNomedia, isFalse);
      expect(await File(path.join(dirA, '.nomedia')).exists(), isFalse);

      final notifier = container.read(settingsProvider.notifier);
      // Disabled state does not create .nomedia when changing download directory.
      await notifier.setCustomDownloadDir(dirA);
      expect(await File(path.join(dirA, '.nomedia')).exists(), isFalse);

      // Enabling immediately creates .nomedia in the active directory.
      final enabledOk = await notifier.setAutoCreateNomedia(true);
      expect(enabledOk, isTrue);
      expect(container.read(settingsProvider).autoCreateNomedia, isTrue);
      expect(await File(path.join(dirA, '.nomedia')).exists(), isTrue);

      // Idempotent re-enable keeps existing file intact.
      final repeatOk = await notifier.setAutoCreateNomedia(true);
      expect(repeatOk, isTrue);
      expect(await File(path.join(dirA, '.nomedia')).exists(), isTrue);

      // Switching download directory while enabled creates .nomedia in the new folder.
      final switchOk = await notifier.setCustomDownloadDir(dirB);
      expect(switchOk, isTrue);
      expect(await File(path.join(dirB, '.nomedia')).exists(), isTrue);

      // Allow unawaited FileAppPreferencesStore write chain to flush to disk.
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // Reloading from FileAppPreferencesStore preserves the flag.
      final reloadedStore = FileAppPreferencesStore(configDir: tempRoot.path);
      final loaded = await reloadedStore.load();
      expect(loaded.settings.autoCreateNomedia, isTrue);

      // Error path: blocking directory path with a regular file logs error without throwing.
      final blockingFile = File(path.join(tempRoot.path, 'not_a_dir'));
      await blockingFile.writeAsString('file');
      final recordedErrors = <String>[];
      final failOk = await ensureNomediaFile(
        blockingFile.path,
        onLog: (level, tag, message) {
          if (level == ZakoLogLevel.error) recordedErrors.add('$tag:$message');
        },
      );
      expect(failOk, isFalse);
      expect(recordedErrors, isNotEmpty);
    });

    testWidgets('PrivacySettingsPage renders and toggles .nomedia switch', (tester) async {
      final tempRoot = Directory.systemTemp.createTempSync('zako_privacy_ui_');
      addTearDown(() {
        try {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      });
      final dlDir = path.join(tempRoot.path, 'dl');
      Directory(dlDir).createSync(recursive: true);

      final store = InMemoryAppPreferencesStore(
        const AppPreferencesSnapshot(
          settings: AppSettingsState(activeSourceId: 'mock_video'),
        ),
      );
      final container = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(store),
          storagePathsProvider.overrideWithValue(
            _tempPaths(tempRoot.path, defaultDownloads: dlDir),
          ),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(ZakoToast.dismiss);

      await tester.pumpWidget(_wrapApp(const PrivacySettingsPage(), container: container));
      await tester.pumpAndSettle();

      expect(find.text('下载目录自动创建 .nomedia'), findsOneWidget);
      expect(container.read(settingsProvider).autoCreateNomedia, isFalse);

      await tester.tap(find.text('下载目录自动创建 .nomedia'));
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 25));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        if (File(path.join(dlDir, '.nomedia')).existsSync()) break;
      }
      await tester.pump();
      ZakoToast.dismiss();
      await tester.pumpAndSettle();

      expect(container.read(settingsProvider).autoCreateNomedia, isTrue);
      expect(File(path.join(dlDir, '.nomedia')).existsSync(), isTrue);
    });
  });

  group('2. DownloadMigrationHelper fast rename & background Isolate copy', () {
    test('uses fast atomic rename on same volume and skips .nomedia', () async {
      final tempRoot = await Directory.systemTemp.createTemp('zako_fast_mig_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final dirA = path.join(tempRoot.path, 'a');
      final dirB = path.join(tempRoot.path, 'b');
      await Directory(dirA).create(recursive: true);
      await File(path.join(dirA, '.nomedia')).create();
      final videoFile = File(path.join(dirA, 'vid_fast.mp4'));
      final payload = Uint8List.fromList(List<int>.generate(128 * 1024, (i) => i % 251));
      await videoFile.writeAsBytes(payload);

      final progressEvents = <MigrationProgress>[];
      final helper = DownloadMigrationHelper();
      final task = DownloadTask(
        videoId: 'vid_fast',
        title: 'Fast Video',
        duration: '01:00',
        sizeLabel: '128 KB',
        savePath: videoFile.path,
        resolution: '1080P',
        progress: 1.0,
        speedLabel: '已完成',
        isCompleted: true,
        isPaused: false,
        posterSeed: 0,
      );

      var updatedTaskPath = '';
      var updatedDir = '';
      final result = await helper.migrateDirectory(
        oldPath: dirA,
        newPath: dirB,
        tasks: [task],
        onUpdateSavePath: (_, newPath) async => updatedTaskPath = newPath,
        onUpdateDownloadDir: (d) async => updatedDir = d,
        onProgress: progressEvents.add,
      );

      expect(result.totalCount, 1);
      expect(result.successCount, 1);
      expect(result.fastMovedCount, 1);
      expect(result.copiedCount, 0);
      expect(await videoFile.exists(), isFalse);
      final movedFile = File(path.join(dirB, 'vid_fast.mp4'));
      expect(await movedFile.exists(), isTrue);
      expect(await movedFile.readAsBytes(), payload);
      expect(await File(path.join(dirB, '.nomedia')).exists(), isFalse);
      expect(updatedTaskPath, movedFile.path);
      expect(updatedDir, path.normalize(dirB));
      expect(progressEvents.last.fraction, 1.0);
    });

    test('falls back to background Isolate large-buffer copy, reports monotonic byte progress, and updates Drift DB', () async {
      final tempRoot = await Directory.systemTemp.createTemp('zako_iso_mig_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final dirA = path.join(tempRoot.path, 'src');
      final dirB = path.join(tempRoot.path, 'dst');
      await Directory(dirA).create(recursive: true);

      // 3.5 MiB payload so 2 MiB buffer reads multiple chunks inside Isolate.
      const totalSize = 3 * 1024 * 1024 + 512 * 1024;
      final payload = Uint8List.fromList(List<int>.generate(totalSize, (i) => (i * 7) & 0xFF));
      final srcFile = File(path.join(dirA, 'vid_iso.mp4'));
      await srcFile.writeAsBytes(payload);

      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final repo = DriftDownloadsRepository(db);
      final task = DownloadTask(
        videoId: 'vid_iso',
        title: 'Isolate Video',
        duration: '05:00',
        sizeLabel: '3.5 MB',
        savePath: srcFile.path,
        resolution: '1080P',
        progress: 1.0,
        speedLabel: '已完成',
        isCompleted: true,
        isPaused: false,
        posterSeed: 1,
      );
      await repo.saveTasks([task]);

      final progressEvents = <MigrationProgress>[];
      final helper = DownloadMigrationHelper(
        database: db,
        ioBufferSize: 1024 * 1024,
        forceCrossVolumeCopy: true,
      );

      final result = await helper.migrateDirectory(
        oldPath: dirA,
        newPath: dirB,
        tasks: [task],
        onUpdateSavePath: (_, _) async {},
        onUpdateDownloadDir: (_) async {},
        onProgress: progressEvents.add,
      );

      expect(result.totalCount, 1);
      expect(result.successCount, 1);
      expect(result.fastMovedCount, 0);
      expect(result.copiedCount, 1);
      expect(await srcFile.exists(), isFalse);
      final copiedFile = File(path.join(dirB, 'vid_iso.mp4'));
      expect(await copiedFile.exists(), isTrue);
      expect(await copiedFile.length(), totalSize);
      expect(await copiedFile.readAsBytes(), payload);

      // Verify monotonic progress and DB path synchronization.
      expect(progressEvents.length, greaterThanOrEqualTo(3));
      for (var i = 1; i < progressEvents.length; i++) {
        expect(
          progressEvents[i].transferredBytes,
          greaterThanOrEqualTo(progressEvents[i - 1].transferredBytes),
        );
      }
      expect(progressEvents.last.transferredBytes, totalSize);
      expect(progressEvents.last.fraction, 1.0);
      final dbTasks = await db.downloadDao.getAll();
      expect(dbTasks.single.savePath, copiedFile.path);
    });
  });

  group('3. Platform quick paths & editable file browser', () {
    test('WindowsPortableStorageBridge and AndroidStorageBridge resolve only existing deduplicated quick paths', () async {
      final tempRoot = await Directory.systemTemp.createTemp('zako_quick_paths_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });

      final winHome = path.join(tempRoot.path, 'win_user');
      final winDesktop = path.join(winHome, 'Desktop');
      final winDownloads = path.join(winHome, 'Downloads');
      final winPortableDl = path.join(tempRoot.path, 'portable_dl');
      await Directory(winDesktop).create(recursive: true);
      await Directory(winDownloads).create(recursive: true);
      await Directory(winPortableDl).create(recursive: true);

      final winBridge = WindowsPortableStorageBridge(
        environmentOverride: {'USERPROFILE': winHome},
      );
      final winPaths = await winBridge.resolveQuickPaths(
        _tempPaths(tempRoot.path, defaultDownloads: winPortableDl),
      );
      expect(winPaths.map((e) => e.label), ['便携下载', '桌面', '下载']);

      final androidRoot = path.join(tempRoot.path, 'android_ext');
      await Directory(path.join(androidRoot, 'Download')).create(recursive: true);
      await Directory(path.join(androidRoot, 'Movies')).create(recursive: true);

      final androidBridge = AndroidStorageBridge(externalRootOverride: androidRoot);
      final androidPaths = await androidBridge.resolveQuickPaths(
        _tempPaths(tempRoot.path, defaultDownloads: path.join(androidRoot, 'Download')),
      );
      // Duplicate path between defaultDownloadsDir and Download is deduplicated.
      expect(androidPaths.map((e) => e.label), ['应用下载', 'Movies', '存储根目录']);
    });

    test('resolveAndroidSafDirectoryUri and normalizePickerExtensions handle Windows file URIs and Android SAF trees', () {
      expect(normalizePickerExtensions(const ['.zip', 'JSON', ' .js ', 'js']), [
        'zip',
        'json',
        'js',
      ]);
      expect(
        resolveAndroidSafDirectoryUri(
          Uri.parse('content://com.android.externalstorage.documents/tree/primary%3ADownload%2FZakoViewer'),
        ),
        '/storage/emulated/0/Download/ZakoViewer',
      );
      expect(
        resolveAndroidSafDirectoryUri(
          Uri.parse('content://com.android.externalstorage.documents/tree/1A2B-3C4D%3AMovies'),
        ),
        '/storage/1A2B-3C4D/Movies',
      );
      expect(
        resolveAndroidSafDirectoryUri(
          Uri.parse('content://com.android.providers.downloads.documents/tree/downloads'),
        ),
        isNull,
      );
    });

    testWidgets('pickPlatformDirectoryOrFallback uses native bridge override and falls back to manual path input dialog', (tester) async {
      final tempRoot = Directory.systemTemp.createTempSync('zako_picker_fallback_');
      addTearDown(() {
        try {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      });

      final quickDir = Directory(path.join(tempRoot.path, 'quick_target'))
        ..createSync(recursive: true);
      final nativeDir = path.join(tempRoot.path, 'native_picked');

      // 1. Native picker override succeeds directly without opening fallback dialog.
      final nativeContainer = ProviderContainer(
        overrides: [
          storageBridgeProvider.overrideWithValue(
            NoopStorageBridge(
              pickDirectoryOverride: ({initialDirectory, dialogTitle}) async =>
                  nativeDir,
            ),
          ),
        ],
      );
      addTearDown(nativeContainer.dispose);

      String? pickedNative;
      await tester.pumpWidget(
        _wrapApp(
          Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ElevatedButton(
                onPressed: () async => pickedNative =
                    await pickPlatformDirectoryOrFallback(
                      context: context,
                      ref: ref,
                      title: '选择下载目录',
                      initialPath: tempRoot.path,
                    ),
                child: const Text('PickNative'),
              ),
            ),
          ),
          container: nativeContainer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('PickNative'));
      await tester.pumpAndSettle();
      expect(pickedNative, nativeDir);
      expect(find.text('确认路径'), findsNothing);

      // 2. When native picker is unavailable, falls back to showPathInputFallbackDialog
      // with quick-path chips, validation, and 4-char aligned buttons.
      final fallbackContainer = ProviderContainer(
        overrides: [
          storageBridgeProvider.overrideWithValue(
            NoopStorageBridge(
              quickPathsOverride: [
                StorageQuickPath(
                  label: '快捷测试目录',
                  path: quickDir.path,
                  kind: StorageQuickPathKind.downloads,
                ),
              ],
            ),
          ),
          storagePathsProvider.overrideWithValue(
            _tempPaths(tempRoot.path, defaultDownloads: quickDir.path),
          ),
        ],
      );
      addTearDown(fallbackContainer.dispose);

      String? pickedFallback;
      await tester.pumpWidget(
        _wrapApp(
          Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ElevatedButton(
                onPressed: () async => pickedFallback =
                    await pickPlatformDirectoryOrFallback(
                      context: context,
                      ref: ref,
                      title: '选择下载目录',
                      initialPath: '',
                    ),
                child: const Text('PickFallback'),
              ),
            ),
          ),
          container: fallbackContainer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('PickFallback'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 25));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        if (find.text('确认路径').evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();

      // Empty path is rejected with inline validation error.
      await tester.tap(find.text('确认路径'));
      await tester.pumpAndSettle();
      expect(find.text('请输入目录路径'), findsOneWidget);

      // Tapping quick path chip fills the field and submits cleanly.
      expect(find.text('快捷测试目录'), findsOneWidget);
      await tester.tap(find.text('快捷测试目录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认路径'));
      await tester.pumpAndSettle();
      expect(path.normalize(pickedFallback!), path.normalize(quickDir.path));
    });

    testWidgets('PrivacySettingsPage & ProfilePage toggle global SFW Only mode', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrapApp(const PrivacySettingsPage(), container: container),
      );
      await tester.pump();
      expect(find.text('仅显示 SFW 内容（安全模式）'), findsOneWidget);
      expect(container.read(sfwOnlyEnabledProvider), isFalse);

      await tester.tap(find.text('仅显示 SFW 内容（安全模式）'));
      await tester.pump();
      expect(container.read(sfwOnlyEnabledProvider), isTrue);

      await tester.pumpWidget(
        _wrapApp(const ProfilePage(), container: container),
      );
      await tester.pump();
      expect(find.byTooltip('关闭仅 SFW 模式'), findsOneWidget);

      await tester.tap(find.byTooltip('关闭仅 SFW 模式'));
      await tester.pump();
      expect(container.read(sfwOnlyEnabledProvider), isFalse);
      expect(find.byTooltip('开启仅 SFW 模式'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });
  });
}
