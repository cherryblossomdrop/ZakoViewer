import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/core/share/share_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';

import 'support/seed_fixtures.dart';

void main() {
  group('ZakoLogger & FileLogSink', () {
    test('LogsNotifier records levels, enforces ring buffer cap, exports, and clears', () {
      final sink = InMemoryLogSink(initial: const []);
      final container = ProviderContainer(
        overrides: [zakoLogSinkProvider.overrideWithValue(sink)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(logsProvider.notifier);
      notifier.debug('Boot', 'debug message');
      notifier.info('Boot', 'info message');
      notifier.warn('Boot', 'warn message');
      notifier.error('Boot', 'error message');
      notifier.fatal('Boot', 'fatal message');

      final records = container.read(logsProvider);
      expect(records.map((r) => r.severity).toList(), [
        ZakoLogLevel.debug,
        ZakoLogLevel.info,
        ZakoLogLevel.warn,
        ZakoLogLevel.error,
        ZakoLogLevel.fatal,
      ]);
      expect(ZakoLogLevel.fromLabel('warning'), ZakoLogLevel.warn);
      expect(ZakoLogLevel.fromLabel('unknown'), ZakoLogLevel.info);

      final exported = notifier.exportFormatted();
      expect(exported.split('\n').length, 5);
      expect(exported, contains('[FATAL] Boot: fatal message'));

      for (var i = 0; i < kMaxLogRecords + 25; i++) {
        notifier.info('CapTest', 'entry_$i');
      }
      final capped = container.read(logsProvider);
      expect(capped.length, kMaxLogRecords);
      expect(capped.first.message, 'entry_25');
      expect(capped.last.message, 'entry_${kMaxLogRecords + 24}');

      notifier.clearLogs();
      expect(container.read(logsProvider), isEmpty);
      expect(sink.initialRecords(), isEmpty);
    });

    test('FileLogSink writes version header, flushes records, and clears disk file', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_logs_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final sink = FileLogSink(
        logsDir: tempDir.path,
        appVersion: kAppVersionName,
        buildNumber: kAppBuildNumber,
        buildMode: 'debug',
      );
      expect(
        sink.filePath,
        path.join(
          tempDir.path,
          'zako_v$kAppVersionName+${kAppBuildNumber}_debug.log',
        ),
      );

      await sink.append(
        const LogRecord(
          timestamp: '10:00:00.001',
          level: 'INFO',
          tag: 'TestTag',
          message: 'first line',
        ),
      );
      await sink.append(
        const LogRecord(
          timestamp: '10:00:00.002',
          level: 'ERROR',
          tag: 'TestTag',
          message: 'second line',
        ),
      );
      await sink.flush();

      expect(sink.lastWriteError, isNull);
      final logFile = File(sink.filePath);
      expect(await logFile.exists(), isTrue);
      final content = await logFile.readAsString();
      expect(content, contains('# ZakoViewer v$kAppVersionName+$kAppBuildNumber (debug)'));
      expect(content, contains('[10:00:00.001] [INFO] TestTag: first line'));
      expect(content, contains('[10:00:00.002] [ERROR] TestTag: second line'));

      await sink.clear();
      await sink.flush();
      expect(sink.initialRecords(), isEmpty);
      expect(await logFile.readAsString(), isEmpty);
    });
  });

  group('SearchQueryParser', () {
    test('parses +AND, -NOT, bare OR terms, isCompound, mainKeyword, and matchesFields', () {
      final empty = SearchQueryParser.parse('   +  -  ');
      expect(empty.rawQuery, '+  -');
      expect(empty.isCompound, isFalse);
      expect(empty.mainKeyword, '');
      expect(empty.matchesFields(['anything']), isTrue);

      final compound = SearchQueryParser.parse('  +WinUI +Mica -Android 桌面端 莫奈  ');
      expect(compound.andTerms, ['winui', 'mica']);
      expect(compound.notTerms, ['android']);
      expect(compound.orTerms, ['桌面端', '莫奈']);
      expect(compound.isCompound, isTrue);
      expect(compound.mainKeyword, '桌面端');

      expect(
        compound.matchesFields(['WinUI 3 原生 Mica 演示', '桌面端']),
        isTrue,
      );
      expect(
        compound.matchesFields(['WinUI 3 原生 Mica 演示', 'Android', '桌面端']),
        isFalse,
      );
      expect(
        compound.matchesFields(['WinUI 3 原生演示', '桌面端']),
        isFalse,
      );
      expect(
        compound.matchesFields(['WinUI 3 原生 Mica 演示', '其他标签']),
        isFalse,
      );

      final single = SearchQueryParser.parse('libmpv');
      expect(single.isCompound, isFalse);
      expect(single.mainKeyword, 'libmpv');

      final inlineAnd = SearchQueryParser.parse('科技+开源');
      expect(inlineAnd.isCompound, isTrue);
      expect(inlineAnd.andTerms, ['科技', '开源']);
      expect(inlineAnd.matchesText('科技与开源生态'), isTrue);
      expect(inlineAnd.matchesText('科技前沿'), isFalse);

      final inlineNot = SearchQueryParser.parse('科技-开源');
      expect(inlineNot.isCompound, isTrue);
      expect(inlineNot.andTerms, ['科技']);
      expect(inlineNot.notTerms, ['开源']);
      expect(inlineNot.matchesText('科技前沿'), isTrue);
      expect(inlineNot.matchesText('科技开源'), isFalse);

      final barcodeQuery = SearchQueryParser.parse('DEMO-456');
      expect(barcodeQuery.isCompound, isFalse);
      expect(barcodeQuery.orTerms, ['demo-456']);
      expect(barcodeQuery.notTerms, isEmpty);
    });
  });

  group('ShareCipherCodec', () {
    test('roundtrips 【】, [], bare marker text, rejects malformed payloads, and formats share text', () {
      final encoded = ShareCipherCodec.encode('v08');
      expect(ShareCipherCodec.containsCipherMarker(encoded), isTrue);
      expect(ShareCipherCodec.decode(encoded), 'v08');

      final asciiBracketed = encoded.replaceAll('【', '[').replaceAll('】', ']');
      expect(ShareCipherCodec.decode(asciiBracketed), 'v08');

      final rawBody = encoded.substring(
        encoded.indexOf('【') + 1,
        encoded.indexOf('】'),
      );
      final bareText = '${ShareCipherCodec.cipherMarker}$rawBody';
      expect(ShareCipherCodec.decode(bareText), 'v08');

      final failureReasons = <String>[];
      expect(
        ShareCipherCodec.decode('no marker here', onDecodeFailure: failureReasons.add),
        isNull,
      );
      expect(
        ShareCipherCodec.decode(
          '${ShareCipherCodec.cipherMarker}【松】',
          onDecodeFailure: failureReasons.add,
        ),
        isNull,
      );
      // 0xFF 0xFE produces invalid UTF-8 and triggers FormatException path.
      expect(
        ShareCipherCodec.decode(
          '${ShareCipherCodec.cipherMarker}【雨雨雨溪】',
          onDecodeFailure: failureReasons.add,
        ),
        isNull,
      );
      expect(failureReasons.length, 3);
      expect(failureReasons.last, contains('Invalid UTF-8'));

      final encodedShare = ShareCipherCodec.encode('55519');
      expect(encodedShare, startsWith('春水碧于天，画船听雨眠。'));
      expect(encodedShare, endsWith('明月松间照，清泉石上流。'));
      expect(encodedShare.contains('\n'), isFalse);
      expect(ShareCipherCodec.decode(encodedShare), '55519');
      expect(ShareCipherCodec.decode('前置杂文\n$encodedShare'), '55519');

      const extId = 'ext_plugin_video_001';
      expect(ShareCipherCodec.decode(ShareCipherCodec.encode(extId)), extId);
    });
  });

  group('InMemory Repositories & Library Notifiers', () {
    test('InMemoryFavoritesRepository persists folder and item mutations', () {
      final repo = InMemoryFavoritesRepository(
        seedFolders: kSeedFavoriteFolders,
        seedItems: kSeedFavoriteItems,
      );
      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(seed: kSeedVideos),
          ),
          favoritesRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(favoritesStoreProvider.notifier);
      final newFolderId = notifier.createFolder('新收藏夹');
      expect(repo.loadFolders().any((f) => f.id == newFolderId), isTrue);

      notifier.renameFolder(newFolderId, '已重命名收藏夹');
      expect(
        repo.loadFolders().firstWhere((f) => f.id == newFolderId).name,
        '已重命名收藏夹',
      );

      notifier.addVideoToFolder('v01', newFolderId, customTitle: '自定义标题');
      final addedItem = repo.loadItems().firstWhere((i) => i.folderId == newFolderId);
      expect(addedItem.customTitle, '自定义标题');

      notifier.renameItem(addedItem.id, '更新标题');
      expect(
        repo.loadItems().firstWhere((i) => i.id == addedItem.id).customTitle,
        '更新标题',
      );

      notifier.moveItemsAndFolders(
        itemIds: {addedItem.id},
        targetFolderId: 'root',
      );
      expect(
        repo.loadItems().firstWhere((i) => i.id == addedItem.id).folderId,
        'root',
      );

      notifier.deleteFolders({newFolderId});
      expect(repo.loadFolders().any((f) => f.id == newFolderId), isFalse);

      notifier.removeItems({addedItem.id});
      expect(repo.loadItems().any((i) => i.id == addedItem.id), isFalse);
    });

    test('InMemoryDownloadsRepository persists task creation, progress, completion, and deletion', () {
      final repo = InMemoryDownloadsRepository(seedTasks: kSeedDownloadTasks);
      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(seed: kSeedVideos),
          ),
          downloadsRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);

      final video = container.read(videosByIdProvider)['v12']!;
      final notifier = container.read(downloadsStoreProvider.notifier);
      notifier.addDownload(video);
      expect(repo.loadTasks().any((t) => t.videoId == 'v12'), isTrue);

      notifier.togglePause('v12');
      expect(
        repo.loadTasks().firstWhere((t) => t.videoId == 'v12').isPaused,
        isTrue,
      );

      notifier.updateProgress('v12', 0.6);
      expect(
        repo.loadTasks().firstWhere((t) => t.videoId == 'v12').progress,
        0.6,
      );

      notifier.completeTask('v12');
      expect(
        repo.loadTasks().firstWhere((t) => t.videoId == 'v12').isCompleted,
        isTrue,
      );

      notifier.deleteTasks({'v12'});
      expect(repo.loadTasks().any((t) => t.videoId == 'v12'), isFalse);
    });

    test('InMemoryHistoryRepository persists WatchLater, SearchHistory, and respects incognitoMode', () {
      final repo = InMemoryHistoryRepository(
        seedEntries: kSeedHistoryEntries,
        seedWatchLaterIds: kSeedWatchLaterIds,
        seedSearchHistory: kSeedSearchHistory,
      );
      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(seed: kSeedVideos),
          ),
          historyRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);

      // WatchLater persistence
      final watchLater = container.read(watchLaterStoreProvider);
      expect(watchLater.map((v) => v.id).toList(), ['v02', 'v06', 'v10']);

      final watchLaterNotifier = container.read(watchLaterStoreProvider.notifier);
      final v01 = container.read(videosByIdProvider)['v01']!;
      watchLaterNotifier.add(v01);
      watchLaterNotifier.addAllByIds(['v03', 'v01', 'missing_id']);
      expect(repo.loadWatchLaterIds(), ['v03', 'v01', 'v02', 'v06', 'v10']);

      watchLaterNotifier.removeBatch({'v02', 'v06'});
      expect(repo.loadWatchLaterIds(), ['v03', 'v01', 'v10']);

      // SearchHistory persistence
      expect(
        container.read(searchHistoryProvider),
        ['WinUI 3', 'Zygote', '莫奈取色', 'libmpv'],
      );
      final searchHistoryNotifier = container.read(searchHistoryProvider.notifier);
      searchHistoryNotifier.add('Zygote');
      searchHistoryNotifier.add('Range代理');
      expect(repo.loadSearchHistory().first, 'Range代理');
      expect(repo.loadSearchHistory()[1], 'Zygote');

      searchHistoryNotifier.remove('WinUI 3');
      expect(repo.loadSearchHistory().contains('WinUI 3'), isFalse);

      searchHistoryNotifier.clear();
      expect(repo.loadSearchHistory(), isEmpty);

      // WatchHistoryStoreNotifier + incognitoMode guard
      final historyNotifier = container.read(watchHistoryStoreProvider.notifier);
      final initialCount = repo.loadEntries().length;

      container.read(settingsProvider.notifier).setIncognitoMode(true);
      const v99 = VideoItem(
        id: 'v99',
        title: '无痕测试视频',
        barcode: 'ZK-999',
        author: 'Tester',
        viewsCount: 10,
        viewsLabel: '10',
        publishDate: '2026-11-27',
        timestampDaysAgo: 0,
        duration: '01:00',
        sizeLabel: '10 MB',
        resolution: '1080P',
        category: '推荐',
        tags: ['test'],
        company: 'Zako',
        series: 'Test',
        isVip: false,
        posterSeed: 0,
      );
      historyNotifier.recordWatch(v99, progressLabel: '00:45');
      expect(repo.loadEntries().length, initialCount);
      expect(repo.loadEntries().any((e) => e.videoId == 'v99'), isFalse);

      container.read(settingsProvider.notifier).setIncognitoMode(false);
      historyNotifier.recordWatch(v99, progressLabel: '00:45');
      expect(repo.loadEntries().first.videoId, 'v99');
      expect(repo.loadEntries().first.progressLabel, '00:45');

      historyNotifier.deleteEntries({'v99'});
      expect(repo.loadEntries().any((e) => e.videoId == 'v99'), isFalse);

      historyNotifier.clearAll();
      expect(repo.loadEntries(), isEmpty);
    });
  });
}
