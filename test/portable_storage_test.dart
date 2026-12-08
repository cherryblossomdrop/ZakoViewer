import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/config/app_preferences_store.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/config/app_version.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/data/models/library_models.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/catalog_repository.dart';
import 'package:zako_viewer/data/repositories/library_notifiers.dart';
import 'package:zako_viewer/features/home/application/home_feed_notifier.dart';

void main() {
  test(
    'WindowsPortableStorageBridge confines all directories under ./data/',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'zako_portable_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final fakeExePath = path.join(tempDir.path, 'ZakoViewer.exe');
      final bridge = WindowsPortableStorageBridge(
        executablePathOverride: fakeExePath,
      );

      expect(bridge.isPortableMode, isTrue);

      final paths = await bridge.initialize();
      final expectedRoot = path.join(tempDir.path, 'data');

      expect(paths.rootDir, expectedRoot);
      expect(paths.dbDir, path.join(expectedRoot, 'db'));
      expect(paths.cacheDir, path.join(expectedRoot, 'cache'));
      expect(paths.logsDir, path.join(expectedRoot, 'logs'));
      expect(paths.configDir, path.join(expectedRoot, 'config'));

      expect(await Directory(paths.rootDir).exists(), isTrue);
      expect(await Directory(paths.dbDir).exists(), isTrue);
      expect(await Directory(paths.cacheDir).exists(), isTrue);
      expect(await Directory(paths.logsDir).exists(), isTrue);
      expect(await Directory(paths.configDir).exists(), isTrue);
    },
  );

  test(
    'FileAppPreferencesStore persists style, theme mode, and settings inside ./data/config/preferences.json across restarts',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'zako_prefs_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final fakeExePath = path.join(tempDir.path, 'ZakoViewer.exe');
      final paths = await WindowsPortableStorageBridge(
        executablePathOverride: fakeExePath,
      ).initialize();

      final firstStore = FileAppPreferencesStore(configDir: paths.configDir);
      await firstStore.load();

      final firstContainer = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(firstStore),
          storagePathsProvider.overrideWithValue(paths),
        ],
      );
      addTearDown(firstContainer.dispose);

      firstContainer
          .read(visualStyleProvider.notifier)
          .setStyle(AppVisualStyle.material3);
      firstContainer
          .read(themeModeProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      firstContainer
          .read(settingsProvider.notifier)
          .setCustomSeedColor(0xFFEC407A);
      firstContainer
          .read(settingsProvider.notifier)
          .setCoverBlurEnabled(true);
      firstContainer.read(settingsProvider.notifier).unlockCosAv();

      await firstStore.saveSettings(firstContainer.read(settingsProvider));

      final prefsFile = File(path.join(paths.configDir, 'preferences.json'));
      expect(await prefsFile.exists(), isTrue);

      final restartedStore = FileAppPreferencesStore(
        configDir: paths.configDir,
      );
      await restartedStore.load();

      final restartedContainer = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(restartedStore),
          storagePathsProvider.overrideWithValue(paths),
        ],
      );
      addTearDown(restartedContainer.dispose);

      expect(restartedContainer.read(visualStyleProvider), AppVisualStyle.material3);
      expect(restartedContainer.read(themeModeProvider), ThemeMode.dark);
      final restoredSettings = restartedContainer.read(settingsProvider);
      expect(restoredSettings.customSeedColor, 0xFFEC407A);
      expect(restoredSettings.dynamicColor, isFalse);
      expect(restoredSettings.coverBlurEnabled, isTrue);
      expect(restoredSettings.cosAvUnlocked, isTrue);
      expect(restoredSettings.msnModeEnabled, isFalse);
      expect(restoredSettings.cosAvEnabled, isTrue);

      restartedContainer.read(settingsProvider.notifier).setMsnModeEnabled(true);
      await restartedStore.saveSettings(restartedContainer.read(settingsProvider));
      final msnReloadedStore = FileAppPreferencesStore(configDir: paths.configDir);
      await msnReloadedStore.load();
      expect(msnReloadedStore.current.settings.cosAvUnlocked, isTrue);
      expect(msnReloadedStore.current.settings.msnModeEnabled, isTrue);
    },
  );

  test(
    'isVersionUnlockCipher strictly accepts 2.0.14 (Mi4wLjE0) cipher only',
    () {
      expect(kAppVersionName, '2.0.14');
      expect(kAppBuildNumber, 94);
      expect(kAppVersionUnlockCipher, 'Mi4wLjE0');
      expect(isVersionUnlockCipher('Mi4wLjE0'), isTrue);
      expect(isVersionUnlockCipher('Mi4wLjEz'), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjEy'), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjEx'), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjEw'), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjk='), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjg='), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjc='), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjY='), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjU='), isFalse);
      expect(isVersionUnlockCipher('Mi4wLjQ='), isFalse);
      expect(isVersionUnlockCipher('unlock'), isFalse);
      expect(isVersionUnlockCipher('invalid_cipher'), isFalse);
    },
  );

  test(
    'completedDownloadsProvider suppresses active task updates and emits on completion/deletion',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      var notifications = 0;
      container.listen<CompletedDownloadsIndex>(
        completedDownloadsProvider,
        (_, _) => notifications++,
        fireImmediately: false,
      );

      final initial = container.read(completedDownloadsProvider);
      expect(initial.contains('v05'), isTrue);
      expect(initial.contains('v04'), isFalse);

      // Incomplete download pause toggle & progress update must NOT notify.
      final downloadsNotifier = container.read(downloadsStoreProvider.notifier);
      downloadsNotifier.togglePause('v04');
      downloadsNotifier.updateProgress('v04', 0.85);
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 0);

      // Completing a download MUST notify and update the index.
      downloadsNotifier.completeTask('v04');
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);
      expect(container.read(completedDownloadsProvider).contains('v04'), isTrue);

      // Deleting a completed download MUST notify and remove it from index.
      downloadsNotifier.deleteTasks({'v04'});
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 2);
      expect(
        container.read(completedDownloadsProvider).contains('v04'),
        isFalse,
      );
    },
  );

  test(
    'homeFilteredVideosProvider, videosByIdProvider, and relatedVideosProvider cache and resolve accurately',
    () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      const queryA = HomeFeedQuery(
        searchQuery: '',
        selectedCategory: '推荐',
        includeVip: true,
        timeRange: HomeTimeRange.all,
        sortDimension: HomeSortDimension.views,
        sortDirection: HomeSortDirection.desc,
      );
      const queryB = HomeFeedQuery(
        searchQuery: '',
        selectedCategory: '推荐',
        includeVip: true,
        timeRange: HomeTimeRange.all,
        sortDimension: HomeSortDimension.views,
        sortDirection: HomeSortDirection.desc,
      );

      final resultA = container.read(homeFilteredVideosProvider(queryA));
      final resultB = container.read(homeFilteredVideosProvider(queryB));
      expect(identical(resultA, resultB), isTrue);
      expect(resultA, isNotEmpty);

      final byId = container.read(videosByIdProvider);
      final target = byId['v01'];
      expect(target, isNotNull);

      final related = container.read(relatedVideosProvider('v01'));
      expect(related.length, 6);
      expect(related.any((v) => v.id == 'v01'), isFalse);
      final firstNonMatching =
          related.indexWhere((v) => v.category != target!.category);
      if (firstNonMatching != -1) {
        for (var i = firstNonMatching; i < related.length; i++) {
          expect(related[i].category, isNot(target!.category));
        }
      }
    },
  );
}
