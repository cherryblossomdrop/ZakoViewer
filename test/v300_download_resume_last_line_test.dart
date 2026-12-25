import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart' as sq;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/repositories/src/download_line_backoff.dart';
import 'package:zako_viewer/data/source/source_api.dart';

const _twoLines = [
  'https://example.com/embed/1',
  'https://example.com/embed/2',
];

Directory _tempDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

AppStoragePaths _testPaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'),
  logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  defaultDownloadsDir: path.join(dir.path, 'downloads'),
  pluginsDir: path.join(dir.path, 'plugins'),
);

VideoItem _makeVideo(String id, List<String> lines) => VideoItem(
  id: id,
  title: 'Resume $id',
  subtitle: 'Tester',
  publishDate: '2026-12-21',
  duration: '01:00',
  posterSeed: 1,
  lines: [
    for (var i = 0; i < lines.length; i++)
      VideoStreamLine(name: 'STREAM ${i + 1}', url: lines[i], isDirect: false),
  ],
  sourceId: 'video.resume',
);

DownloadTask _makePausedTask({
  required String videoId,
  required String savePath,
  required List<String> cdnUrls,
  int downloadedBytes = 0,
  int totalBytes = 100 * 1024 * 1024,
  String? lastLineName,
}) => DownloadTask(
  videoId: videoId,
  title: 'Resume $videoId',
  duration: '01:00',
  sizeLabel: '0 B',
  savePath: savePath,
  resolution: '1080P',
  progress: totalBytes > 0 ? downloadedBytes / totalBytes : 0.0,
  speedLabel: '已暂停',
  isCompleted: false,
  isPaused: true,
  posterSeed: 1,
  totalBytes: totalBytes,
  downloadedBytes: downloadedBytes,
  status: 'PAUSED',
  cdnUrls: cdnUrls,
  sourceId: 'video.resume',
  quality: '1080P',
  lastLineName: lastLineName,
  phase: DownloadTaskPhase.paused,
);

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  throw TimeoutException('Condition not met within $timeout');
}

class _MapResolver implements StreamLineResolver {
  _MapResolver(this._onResolve);
  final Future<ResolvedStreamResult?> Function(
    VideoStreamLine line,
    bool forceRefresh,
  )
  _onResolve;
  final List<String> calledNames = [];

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) {
    calledNames.add(line.name);
    return _onResolve(line, forceRefresh);
  }
}

class _ResumeSource extends VideoDataSource {
  _ResumeSource({required this._resolver});
  final StreamLineResolver _resolver;

  @override
  String get id => 'video.resume';
  @override
  String get displayName => 'Resume Source';
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('rs_');
  @override
  StreamLineResolver? get streamResolver => _resolver;
  @override
  Future<VideoPageResult> getFeed({
    int page = 1,
    int limit = 20,
    String category = '',
    String sort = '',
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    String keyword = '',
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async =>
      null;
}

class _ScriptedDownloader extends MultiNodeDownloader {
  _ScriptedDownloader(this._onStart) : super(downloadDio: Dio());
  final Future<void> Function(
    String videoId,
    String url,
    File outputFile,
    void Function(int downloaded, int total, int speedBps, int activeNodes)
    onProgress,
    void Function(File file) onComplete,
    void Function(Object error) onError,
  )
  _onStart;
  final List<String> startedUrls = [];

  @override
  Future<void> startDownload({
    required String videoId,
    required String title,
    required List<String> cdnUrls,
    required File outputFile,
    int threadCount = 16,
    String sourceId = '',
    Map<String, String> headers = const {},
    int minSplitBytes = 2 * 1024 * 1024,
    String targetQuality = '',
    int? durationSeconds,
    int initialEstimatedBytes = 0,
    void Function(int optimalThreads)? onOptimalThreadsDetected,
    required void Function(int, int, int, int) onProgress,
    required void Function(File) onComplete,
    required void Function(Object) onError,
  }) async {
    final first = cdnUrls.first;
    startedUrls.add(first);
    await _onStart(videoId, first, outputFile, onProgress, onComplete, onError);
  }

  @override
  void pauseDownload(String videoId) {}
}

DioException _httpError(int status, String url) {
  final req = RequestOptions(path: url);
  return DioException.badResponse(
    statusCode: status,
    requestOptions: req,
    response: Response(requestOptions: req, statusCode: status),
  );
}

ProviderContainer _makeContainer({
  required Directory dir,
  required _ResumeSource source,
  required MultiNodeDownloader downloader,
  required InMemoryDownloadsRepository repo,
}) => ProviderContainer(
  overrides: [
    downloadsRepositoryProvider.overrideWithValue(repo),
    liveNetworkModeProvider.overrideWithValue(true),
    storagePathsProvider.overrideWithValue(_testPaths(dir)),
    dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
    multiNodeDownloaderProvider.overrideWithValue(downloader),
    appPreferencesStoreProvider.overrideWithValue(
      InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
    ),
  ],
);

void _finishFile(File file, void Function(File) onComplete) {
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(const [1, 2, 3, 4]);
  onComplete(file);
}

Future<ResolvedStreamResult?> _fast1Slow2(VideoStreamLine line, bool _) async {
  await Future<void>.delayed(
    Duration(milliseconds: line.name == 'STREAM 1' ? 5 : 30),
  );
  return ResolvedStreamResult(
    url: 'https://cdn.example.com/hls/${line.url.split('/').last}.m3u8',
  );
}

void main() {
  group('lastLineName persistence & backward compatibility', () {
    test('serializes/deserializes lastLineName and treats legacy missing/blank as null', () {
      const entity = DownloadEntity(
        videoId: 'rs_json',
        title: 'JSON',
        savePath: '/tmp/rs_json.mp4.part',
        createdAt: 1000,
        lastLineName: 'STREAM 2',
      );
      final encoded = entity.toJson();
      expect(encoded['lastLineName'], 'STREAM 2');
      expect(DownloadEntity.fromJson(encoded).lastLineName, 'STREAM 2');

      final legacy = Map<String, dynamic>.of(encoded)..remove('lastLineName');
      for (final val in [null, '', '   ']) {
        final input = val == null && !legacy.containsKey('lastLineName')
            ? legacy
            : {...legacy, 'lastLineName': val};
        expect(DownloadEntity.fromJson(input).lastLineName, isNull);
      }
      expect(DownloadEntity.fromJson(legacy).lastLineName, isNull);
    });

    test('migrates ZakoDatabase v7 -> v8 and round-trips lastLineName via DriftDownloadsRepository', () async {
      final dir = _tempDir('zako_dl_v8_');
      final dbDir = path.join(dir.path, 'db');
      Directory(dbDir).createSync(recursive: true);
      final raw = sq.sqlite3.open(path.join(dbDir, 'zakoviewer.db'));
      raw.execute('PRAGMA user_version = 7;');
      raw.execute(
        'CREATE TABLE favorite_folders (id INTEGER PRIMARY KEY AUTOINCREMENT, parentId INTEGER, name TEXT NOT NULL, createdAt INTEGER NOT NULL, updatedAt INTEGER NOT NULL);',
      );
      raw.execute(
        "INSERT INTO favorite_folders (parentId, name, createdAt, updatedAt) VALUES (NULL, '根目录', 1000, 1000);",
      );
      raw.execute(
        "CREATE TABLE favorite_items (id INTEGER PRIMARY KEY AUTOINCREMENT, folderId INTEGER NOT NULL, videoId TEXT NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT '', duration TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '', viewsLabel TEXT NOT NULL DEFAULT '', isVip INTEGER NOT NULL DEFAULT 0, addedAt INTEGER NOT NULL);",
      );
      raw.execute(
        "CREATE TABLE watch_history (videoId TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT '', duration TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '', viewsLabel TEXT NOT NULL DEFAULT '', isVip INTEGER NOT NULL DEFAULT 0, watchedAt INTEGER NOT NULL, playbackPositionMs INTEGER NOT NULL DEFAULT 0, totalDurationMs INTEGER NOT NULL DEFAULT 0);",
      );
      raw.execute(
        "CREATE TABLE watch_later (videoId TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT '', duration TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '', viewsLabel TEXT NOT NULL DEFAULT '', isVip INTEGER NOT NULL DEFAULT 0, addedAt INTEGER NOT NULL);",
      );
      raw.execute(
        "CREATE TABLE downloads (videoId TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, coverUrl TEXT NOT NULL DEFAULT '', savePath TEXT NOT NULL, totalBytes INTEGER NOT NULL DEFAULT 0, downloadedBytes INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT 'PENDING', errorMessage TEXT, speedBps INTEGER NOT NULL DEFAULT 0, activeNodesCount INTEGER NOT NULL DEFAULT 0, createdAt INTEGER NOT NULL, completedAt INTEGER, cdnUrlsJson TEXT NOT NULL DEFAULT '', duration TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '', viewsLabel TEXT NOT NULL DEFAULT '', sourceId TEXT NOT NULL DEFAULT '', quality TEXT NOT NULL DEFAULT '');",
      );
      raw.execute(
        "INSERT INTO downloads (videoId, title, savePath, createdAt, status) VALUES ('legacy_v7', 'Legacy', '/tmp/legacy.mp4.part', 1000, 'PAUSED');",
      );
      raw.execute(
        'CREATE TABLE search_history (query TEXT PRIMARY KEY NOT NULL, searchedAt INTEGER NOT NULL);',
      );
      raw.close();

      final db = ZakoDatabase.lazyFile(dbDir);
      addTearDown(db.close);
      expect(db.schemaVersion, 11);
      final legacyRow = await db.downloadDao.getByVideoId('legacy_v7');
      expect(legacyRow, isNotNull);
      expect(legacyRow!.lastLineName, isNull);

      final repo = DriftDownloadsRepository(db);
      await repo.saveTasks([
        _makePausedTask(
          videoId: 'rs_db_line',
          savePath: '/tmp/rs_db_line.mp4.part',
          cdnUrls: _twoLines,
          downloadedBytes: 12 * 1024 * 1024,
          lastLineName: 'STREAM 2',
        ),
      ]);
      expect((await repo.watchTasks().first).single.lastLineName, 'STREAM 2');
    });
  });

  group('Resume prefers lastLineName & preserves progress', () {
    test(
      'prefers slower STREAM 2 over faster STREAM 1 when downloadedBytes > 0',
      () async {
        final dir = _tempDir('zako_rs_pref_');
        final outPath = path.join(dir.path, 'downloads', 'rs_pref.mp4');
        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            _makePausedTask(
              videoId: 'rs_pref',
              savePath: '$outPath.part',
              cdnUrls: _twoLines,
              downloadedBytes: 120 * 1024 * 1024,
              lastLineName: 'STREAM 2',
            ),
          ],
        );
        final resolver = _MapResolver(_fast1Slow2);
        final downloader = _ScriptedDownloader(
          (_, _, file, _, done, _) async => _finishFile(file, done),
        );
        final container = _makeContainer(
          dir: dir,
          source: _ResumeSource(resolver: resolver),
          downloader: downloader,
          repo: repo,
        );
        addTearDown(container.dispose);

        container.read(downloadsStoreProvider.notifier).togglePause('rs_pref');
        await _waitUntil(
          () => container.read(downloadsStoreProvider).tasks.single.isCompleted,
        );

        expect(resolver.calledNames, ['STREAM 2']);
        expect(downloader.startedUrls, ['https://cdn.example.com/hls/2.m3u8']);
        expect(
          container.read(downloadsStoreProvider).tasks.single.lastLineName,
          'STREAM 2',
        );
        expect(
          container.read(logsProvider).map((r) => r.message).join('\n'),
          contains('preferring lastLine=STREAM 2 for resume'),
        );
      },
    );

    test(
      'detects existing HLS temp segments even when downloadedBytes is 0',
      () async {
        final dir = _tempDir('zako_rs_seg_');
        final outFile = File(path.join(dir.path, 'downloads', 'rs_seg.mp4'));
        final tmpDir = resolveHlsTempDirectory(outFile, videoId: 'rs_seg')
          ..createSync(recursive: true);
        File(path.join(tmpDir.path, 'seg_000000.bin'))
            .writeAsBytesSync(const [10, 20, 30]);

        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            _makePausedTask(
              videoId: 'rs_seg',
              savePath: '${outFile.path}.part',
              cdnUrls: _twoLines,
              lastLineName: 'STREAM 2',
            ),
          ],
        );
        final resolver = _MapResolver(_fast1Slow2);
        final downloader = _ScriptedDownloader(
          (_, _, file, _, done, _) async => _finishFile(file, done),
        );
        final container = _makeContainer(
          dir: dir,
          source: _ResumeSource(resolver: resolver),
          downloader: downloader,
          repo: repo,
        );
        addTearDown(container.dispose);

        container.read(downloadsStoreProvider.notifier).togglePause('rs_seg');
        await _waitUntil(
          () => container.read(downloadsStoreProvider).tasks.single.isCompleted,
        );

        expect(resolver.calledNames, ['STREAM 2']);
        expect(downloader.startedUrls, ['https://cdn.example.com/hls/2.m3u8']);
      },
    );

    test('fresh task races all candidates and records winning lineName on first progress', () async {
      final dir = _tempDir('zako_rs_fresh_');
      final progressGate = Completer<void>();
      final repo = InMemoryDownloadsRepository();
      final resolver = _MapResolver((line, _) async {
        await Future<void>.delayed(
          Duration(milliseconds: line.name == 'STREAM 1' ? 30 : 5),
        );
        return line.name == 'STREAM 1'
            ? null
            : const ResolvedStreamResult(
                url: 'https://cdn.example.com/hls/2.m3u8',
              );
      });
      final downloader = _ScriptedDownloader((_, _, _, onProgress, _, _) async {
        onProgress(1024, 10240, 2048, 1);
        await progressGate.future;
      });
      final container = _makeContainer(
        dir: dir,
        source: _ResumeSource(resolver: resolver),
        downloader: downloader,
        repo: repo,
      );
      addTearDown(() {
        if (!progressGate.isCompleted) progressGate.complete();
        container.dispose();
      });

      container
          .read(downloadsStoreProvider.notifier)
          .addDownload(_makeVideo('rs_fresh', _twoLines));
      await _waitUntil(
        () => repo.loadTasks().any((t) => t.lastLineName == 'STREAM 2'),
      );

      expect(resolver.calledNames.toSet(), {'STREAM 1', 'STREAM 2'});
      container.read(downloadsStoreProvider.notifier).togglePause('rs_fresh');
      if (!progressGate.isCompleted) progressGate.complete();
      expect(
        repo
            .loadTasks()
            .firstWhere((t) => t.videoId == 'rs_fresh')
            .lastLineName,
        'STREAM 2',
      );
    });
  });

  group('Preferred resume line failure falls back cleanly', () {
    test('falls back to STREAM 1 when STREAM 2 resolves empty', () async {
      final dir = _tempDir('zako_rs_empty_');
      final repo = InMemoryDownloadsRepository(
        seedTasks: [
          _makePausedTask(
            videoId: 'rs_empty',
            savePath: path.join(dir.path, 'downloads', 'rs_empty.mp4.part'),
            cdnUrls: _twoLines,
            downloadedBytes: 50 * 1024 * 1024,
            lastLineName: 'STREAM 2',
          ),
        ],
      );
      final resolver = _MapResolver(
        (line, _) async => line.name == 'STREAM 2'
            ? null
            : const ResolvedStreamResult(
                url: 'https://cdn.example.com/hls/1.m3u8',
              ),
      );
      final downloader = _ScriptedDownloader(
        (_, _, file, _, done, _) async => _finishFile(file, done),
      );
      final container = _makeContainer(
        dir: dir,
        source: _ResumeSource(resolver: resolver),
        downloader: downloader,
        repo: repo,
      );
      addTearDown(container.dispose);

      container.read(downloadsStoreProvider.notifier).togglePause('rs_empty');
      await _waitUntil(
        () => container.read(downloadsStoreProvider).tasks.single.isCompleted,
      );

      expect(resolver.calledNames, ['STREAM 2', 'STREAM 1']);
      expect(downloader.startedUrls, ['https://cdn.example.com/hls/1.m3u8']);
      expect(
        container.read(downloadsStoreProvider).tasks.single.lastLineName,
        'STREAM 1',
      );
    });

    test(
      'falls back to STREAM 1 when STREAM 2 probe returns HTTP 403',
      () async {
        final dir = _tempDir('zako_rs_403_');
        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            _makePausedTask(
              videoId: 'rs_403',
              savePath: path.join(dir.path, 'downloads', 'rs_403.mp4.part'),
              cdnUrls: _twoLines,
              downloadedBytes: 50 * 1024 * 1024,
              lastLineName: 'STREAM 2',
            ),
          ],
        );
        final resolver = _MapResolver(
          (line, _) async => ResolvedStreamResult(
            url: 'https://cdn.example.com/hls/${line.url.split('/').last}.m3u8',
          ),
        );
        final downloader = _ScriptedDownloader((
          _,
          url,
          file,
          _,
          done,
          onError,
        ) async {
          if (url.endsWith('/2.m3u8')) return onError(_httpError(403, url));
          _finishFile(file, done);
        });
        final container = _makeContainer(
          dir: dir,
          source: _ResumeSource(resolver: resolver),
          downloader: downloader,
          repo: repo,
        );
        addTearDown(container.dispose);

        container.read(downloadsStoreProvider.notifier).togglePause('rs_403');
        await _waitUntil(
          () => container.read(downloadsStoreProvider).tasks.single.isCompleted,
        );

        expect(resolver.calledNames, ['STREAM 2', 'STREAM 1']);
        expect(downloader.startedUrls, [
          'https://cdn.example.com/hls/2.m3u8',
          'https://cdn.example.com/hls/1.m3u8',
        ]);
        expect(
          container.read(downloadsStoreProvider).tasks.single.lastLineName,
          'STREAM 1',
        );
      },
    );

    test(
      'treats timeout errors as failover-eligible and falls back to STREAM 1',
      () async {
        final req = RequestOptions(path: 'https://cdn.example.com/hls/2.m3u8');
        for (final err in <Object>[
          DioException.connectionTimeout(
            timeout: const Duration(seconds: 5),
            requestOptions: req,
          ),
          DioException.sendTimeout(
            timeout: const Duration(seconds: 5),
            requestOptions: req,
          ),
          DioException.receiveTimeout(
            timeout: const Duration(seconds: 5),
            requestOptions: req,
          ),
          TimeoutException('timeout'),
        ]) {
          expect(isFailoverEligibleDownloadError(err), isTrue);
        }

        final dir = _tempDir('zako_rs_to_');
        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            _makePausedTask(
              videoId: 'rs_to',
              savePath: path.join(dir.path, 'downloads', 'rs_to.mp4.part'),
              cdnUrls: _twoLines,
              downloadedBytes: 50 * 1024 * 1024,
              lastLineName: 'STREAM 2',
            ),
          ],
        );
        final resolver = _MapResolver(
          (line, _) async => ResolvedStreamResult(
            url: 'https://cdn.example.com/hls/${line.url.split('/').last}.m3u8',
          ),
        );
        final downloader = _ScriptedDownloader((
          _,
          url,
          file,
          _,
          done,
          onError,
        ) async {
          if (url.endsWith('/2.m3u8')) {
            return onError(
              DioException.receiveTimeout(
                timeout: const Duration(seconds: 5),
                requestOptions: RequestOptions(path: url),
              ),
            );
          }
          _finishFile(file, done);
        });
        final container = _makeContainer(
          dir: dir,
          source: _ResumeSource(resolver: resolver),
          downloader: downloader,
          repo: repo,
        );
        addTearDown(container.dispose);

        container.read(downloadsStoreProvider.notifier).togglePause('rs_to');
        await _waitUntil(
          () => container.read(downloadsStoreProvider).tasks.single.isCompleted,
        );

        expect(resolver.calledNames, ['STREAM 2', 'STREAM 1']);
        expect(downloader.startedUrls, [
          'https://cdn.example.com/hls/2.m3u8',
          'https://cdn.example.com/hls/1.m3u8',
        ]);
        expect(
          container.read(downloadsStoreProvider).tasks.single.lastLineName,
          'STREAM 1',
        );
      },
    );

    test('short-circuits challenge and quarantine errors without falling back to STREAM 1', () async {
      final scenarios = <({String id, Object err, String expectedMsg})>[
        (
          id: 'rs_cf',
          expectedMsg: '需人机验证',
          err: const CloudflareChallengeException(
            sourceId: 'video.resume',
            targetUrl: 'https://example.com/cf',
            allowedDomains: ['example.com'],
          ),
        ),
        (
          id: 'rs_pq',
          expectedMsg: '插件已熔断',
          err: const JsSandboxException(
            code: 'PLUGIN_QUARANTINED',
            message: 'plugin halted',
          ),
        ),
      ];
      for (final sc in scenarios) {
        final dir = _tempDir('zako_rs_sec_');
        final repo = InMemoryDownloadsRepository(
          seedTasks: [
            _makePausedTask(
              videoId: sc.id,
              savePath: path.join(dir.path, 'downloads', '${sc.id}.mp4.part'),
              cdnUrls: _twoLines,
              downloadedBytes: 10 * 1024 * 1024,
              lastLineName: 'STREAM 2',
            ),
          ],
        );
        final resolver = _MapResolver(
          (line, _) async => line.name == 'STREAM 2'
              ? throw sc.err
              : const ResolvedStreamResult(
                  url: 'https://cdn.example.com/hls/1.m3u8',
                ),
        );
        final downloader = _ScriptedDownloader((_, _, _, _, _, _) async {});
        final container = _makeContainer(
          dir: dir,
          source: _ResumeSource(resolver: resolver),
          downloader: downloader,
          repo: repo,
        );
        try {
          container.read(downloadsStoreProvider.notifier).togglePause(sc.id);
          await _waitUntil(
            () => container.read(downloadsStoreProvider).tasks.single.isError,
          );
          expect(resolver.calledNames, ['STREAM 2']);
          expect(downloader.startedUrls, isEmpty);
          expect(
            container.read(downloadsStoreProvider).tasks.single.errorMessage,
            sc.expectedMsg,
          );
        } finally {
          container.dispose();
        }
      }
    });
  });
}
