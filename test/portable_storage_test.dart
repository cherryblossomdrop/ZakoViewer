import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';

import 'support/seed_fixtures.dart';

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
      firstContainer.read(settingsProvider.notifier).unlockExternalPlugins();
      firstContainer.read(settingsProvider.notifier).setActiveSourceId('mock_video');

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
      expect(restoredSettings.externalPluginsUnlocked, isTrue);
      expect(restoredSettings.activeSourceId, 'mock_video');
    },
  );

  test(
    'AppPreferencesSnapshot.fromJson gracefully ignores deprecated legacy keys and exposes version metadata',
    () {
      expect(kAppVersionName, '3.2.0');
      expect(kAppBuildNumber, 104);
      expect(kAppDisplayVersion, '版本 3.2.0 (104)');

      final legacy = AppPreferencesSnapshot.fromJson({
        'visualStyle': 'fluentMica',
        'themeMode': 'dark',
        'settings': {
          'legacyUnknownKey': true,
          'msnModeEnabled': true,
          'longPressShareUnlocked': true,
          'coverBlurEnabled': true,
          'activeSourceId': 'msn_news',
        },
      });
      expect(legacy.settings.externalPluginsUnlocked, isFalse);
      expect(legacy.settings.coverBlurEnabled, isTrue);
      expect(legacy.settings.activeSourceId, 'msn_news');
      expect(legacy.settings.networkProxyConfig.mode, NetworkProxyMode.direct);
      expect(legacy.settings.sourceClientHints, isEmpty);

      const proxy = NetworkProxyConfig.custom(
        host: '127.0.0.1',
        port: 7890,
        username: 'u',
        password: 'p',
      );
      final encoded = const AppPreferencesSnapshot(
        settings: AppSettingsState(
          networkProxyConfig: proxy,
          sourceClientHints: {
            'demo.plugin': {'Sec-CH-UA-Platform': '"Windows"'},
          },
        ),
      ).toJson();
      final decoded = AppPreferencesSnapshot.fromJson(encoded);
      expect(decoded.settings.networkProxyConfig, proxy);
      expect(
        decoded.settings.sourceClientHints['demo.plugin']?['Sec-CH-UA-Platform'],
        '"Windows"',
      );
    },
  );

  test(
    'completedDownloadsProvider suppresses active task updates and emits on completion/deletion',
    () async {
      final container = ProviderContainer(overrides: seedRepositoryOverrides());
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
      final container = ProviderContainer(overrides: seedRepositoryOverrides());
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
