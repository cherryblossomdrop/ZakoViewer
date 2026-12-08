import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/platform/platform_providers.dart';
import 'package:zako_viewer/core/platform/platform_storage_bridge.dart';
import 'package:zako_viewer/core/platform/platform_window_bridge.dart';
import 'package:zako_viewer/core/theme/app_theme.dart';
import 'package:zako_viewer/core/theme/app_visual_style.dart';
import 'package:zako_viewer/data/local/zako_database.dart';
import 'package:zako_viewer/data/models/library_models.dart';
import 'package:zako_viewer/data/repositories/drift_library_repositories.dart';
import 'package:zako_viewer/data/repositories/library_notifiers.dart';
import 'package:zako_viewer/data/repositories/library_repositories.dart';
import 'package:zako_viewer/features/downloads/downloads_api.dart';

class _DirectHttpOverrides extends HttpOverrides {}

Dio _createLocalhostDio({
  Duration receiveTimeout = const Duration(milliseconds: 250),
}) {
  return Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: receiveTimeout,
      sendTimeout: const Duration(seconds: 5),
      validateStatus: (status) => status != null && status < 500,
    ),
  )..httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => HttpOverrides.runWithHttpOverrides(
      () => HttpClient(),
      _DirectHttpOverrides(),
    ),
  );
}

(int, int)? _parseRange(String? header, int totalLength) {
  if (header == null || !header.startsWith('bytes=')) return null;
  final parts = header.substring(6).split('-');
  if (parts.length != 2) return null;
  final start = int.tryParse(parts[0]) ?? 0;
  final end = parts[1].isEmpty
      ? totalLength - 1
      : (int.tryParse(parts[1]) ?? (totalLength - 1));
  return (start.clamp(0, totalLength - 1), end.clamp(0, totalLength - 1));
}

const _kTestPaths = AppStoragePaths(
  rootDir: '/tmp/zako_dl_test/data',
  dbDir: '/tmp/zako_dl_test/data/db',
  cacheDir: '/tmp/zako_dl_test/data/cache',
  logsDir: '/tmp/zako_dl_test/data/logs',
  configDir: '/tmp/zako_dl_test/data/config',
);

void main() {
  group('MultiNodeDownloader timeout isolation & resilience', () {
    test(
      'isolates single-chunk receiveTimeout, steps down concurrency, retries, and completes byte-exact',
      () async {
        final payload = Uint8List.fromList(
          List.generate(512 * 1024, (i) => (i * 13) % 251),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_iso_to_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        var stalledChunk0Once = false;
        var healthyRequests = 0;

        server.listen((req) async {
          if (req.method == 'HEAD') {
            req.response
              ..statusCode = 200
              ..headers.set('Accept-Ranges', 'bytes')
              ..headers.set('Content-Length', payload.length);
            await req.response.close();
            return;
          }
          final range =
              _parseRange(req.headers.value('Range'), payload.length) ??
              (0, payload.length - 1);
          final slice = payload.sublist(range.$1, range.$2 + 1);

          // Stall the very first chunk's headers past Dio receiveTimeout (220ms).
          if (range.$1 == 0 && !stalledChunk0Once) {
            stalledChunk0Once = true;
            await Future<void>.delayed(const Duration(milliseconds: 450));
            try {
              req.response.statusCode = 206;
              await req.response.close();
            } catch (_) {}
            return;
          }

          healthyRequests++;
          req.response
            ..statusCode = 206
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.set(
              'Content-Range',
              'bytes ${range.$1}-${range.$2}/${payload.length}',
            )
            ..headers.set('Content-Length', slice.length)
            ..add(slice);
          await req.response.close();
        });

        final dio = _createLocalhostDio(
          receiveTimeout: const Duration(milliseconds: 220),
        );
        addTearDown(() => dio.close(force: true));

        final outputFile = File(path.join(tempDir.path, 'isolated_to.mp4'));
        final logs = <String>[];
        final done = Completer<File>();
        int? optimalThreads;
        final downloader = MultiNodeDownloader(
          downloadDio: dio,
          retryBaseDelay: const Duration(milliseconds: 25),
          maxChunkRetries: 3,
          onLog: (_, _, msg) => logs.add(msg),
        );
        addTearDown(downloader.cancelAll);

        await downloader.startDownload(
          videoId: 'iso_to',
          title: 'TimeoutIsolation',
          cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
          outputFile: outputFile,
          threadCount: 8,
          minSplitBytes: 64 * 1024,
          onOptimalThreadsDetected: (n) => optimalThreads = n,
          onProgress: (_, _, _, _) {},
          onComplete: (file) {
            if (!done.isCompleted) done.complete(file);
          },
          onError: (e) {
            if (!done.isCompleted) done.completeError(e);
          },
        );

        final result = await done.future.timeout(const Duration(seconds: 15));
        expect(await result.readAsBytes(), equals(payload));
        expect(stalledChunk0Once, isTrue);
        expect(healthyRequests, greaterThanOrEqualTo(7));
        expect(optimalThreads, lessThanOrEqualTo(4));
        expect(logs.any((m) => m.contains('stepping down to 4')), isTrue);
      },
    );

    test(
      'cuts silent mid-stream zombie connection via streamIdleTimeout and preserves flushed bytes',
      () async {
        final payload = Uint8List.fromList(
          List.generate(256 * 1024, (i) => (i * 5) % 241),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_idle_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        var frozeOnce = false;
        var resumedFromMidChunk = false;

        server.listen((req) async {
          if (req.method == 'HEAD') {
            req.response
              ..statusCode = 200
              ..headers.set('Accept-Ranges', 'bytes')
              ..headers.set('Content-Length', payload.length);
            await req.response.close();
            return;
          }
          final range =
              _parseRange(req.headers.value('Range'), payload.length) ??
              (0, payload.length - 1);
          final slice = payload.sublist(range.$1, range.$2 + 1);
          req.response
            ..statusCode = 206
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.set(
              'Content-Range',
              'bytes ${range.$1}-${range.$2}/${payload.length}',
            )
            ..headers.set('Content-Length', slice.length);

          if (range.$1 == 0 && !frozeOnce) {
            frozeOnce = true;
            req.response.add(slice.sublist(0, 16 * 1024));
            await req.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 500));
            try {
              await req.response.close();
            } catch (_) {}
            return;
          }
          if (range.$1 == 16 * 1024) {
            resumedFromMidChunk = true;
          }
          req.response.add(slice);
          await req.response.close();
        });

        final dio = _createLocalhostDio(
          receiveTimeout: const Duration(seconds: 2),
        );
        addTearDown(() => dio.close(force: true));

        final outputFile = File(path.join(tempDir.path, 'idle_stream.mp4'));
        final done = Completer<File>();
        final downloader = MultiNodeDownloader(
          downloadDio: dio,
          streamIdleTimeout: const Duration(milliseconds: 160),
          retryBaseDelay: const Duration(milliseconds: 20),
          maxChunkRetries: 3,
        );
        addTearDown(downloader.cancelAll);

        await downloader.startDownload(
          videoId: 'idle_test',
          title: 'IdleStream',
          cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
          outputFile: outputFile,
          threadCount: 4,
          minSplitBytes: 32 * 1024,
          onProgress: (_, _, _, _) {},
          onComplete: (file) {
            if (!done.isCompleted) done.complete(file);
          },
          onError: (e) {
            if (!done.isCompleted) done.completeError(e);
          },
        );

        final result = await done.future.timeout(const Duration(seconds: 15));
        expect(frozeOnce, isTrue);
        expect(resumedFromMidChunk, isTrue);
        expect(await result.readAsBytes(), equals(payload));
      },
    );

    test(
      'compacts bloated 31-chunk .meta on resume and caps concurrent in-flight HTTP requests',
      () async {
        final payload = Uint8List.fromList(
          List.generate(1280 * 1024, (i) => (i * 11) % 256),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_cap_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final outputFile = File(path.join(tempDir.path, 'bloated_resume.mp4'));
        final partFile = File('${outputFile.path}.part');
        final metaFile = File('${outputFile.path}.meta');

        // Pre-seed .part with the first 256KB completed and a bloated 31-chunk .meta
        // containing 15 completed spans, 4 zero-byte ghosts, and 12 unstarted slices.
        const completedPrefix = 256 * 1024;
        final raf = await partFile.open(mode: FileMode.write);
        await raf.truncate(payload.length);
        await raf.setPosition(0);
        await raf.writeFrom(payload.sublist(0, completedPrefix));
        await raf.close();

        final metaBuf = StringBuffer()..writeln('TOTAL:${payload.length}:31');
        var idx = 0;
        // 15 completed chunks covering [0 .. completedPrefix - 1]
        const doneStep = completedPrefix ~/ 15;
        var cursor = 0;
        for (var i = 0; i < 15; i++) {
          final end = i == 14 ? completedPrefix - 1 : cursor + doneStep - 1;
          final len = end - cursor + 1;
          metaBuf.writeln('$idx:$cursor:$end:$len:');
          cursor = end + 1;
          idx++;
        }
        // 4 zero-byte ghosts
        for (var i = 0; i < 4; i++) {
          metaBuf.writeln('$idx:100:99:0:');
          idx++;
        }
        // 12 adjacent unstarted chunks covering [completedPrefix .. payload.length - 1]
        const remStep = 40960;
        for (var i = 0; i < 12; i++) {
          final end = i == 11 ? payload.length - 1 : cursor + remStep - 1;
          metaBuf.writeln('$idx:$cursor:$end:0:');
          cursor = end + 1;
          idx++;
        }
        await metaFile.writeAsString(metaBuf.toString());

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        var inFlight = 0;
        var maxInFlight = 0;
        server.listen((req) async {
          if (req.method == 'HEAD') {
            req.response
              ..statusCode = 200
              ..headers.set('Accept-Ranges', 'bytes')
              ..headers.set('Content-Length', payload.length);
            await req.response.close();
            return;
          }
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          try {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            final range =
                _parseRange(req.headers.value('Range'), payload.length) ??
                (0, payload.length - 1);
            final slice = payload.sublist(range.$1, range.$2 + 1);
            req.response
              ..statusCode = 206
              ..headers.set('Accept-Ranges', 'bytes')
              ..headers.set(
                'Content-Range',
                'bytes ${range.$1}-${range.$2}/${payload.length}',
              )
              ..headers.set('Content-Length', slice.length)
              ..add(slice);
            await req.response.close();
          } finally {
            inFlight--;
          }
        });

        final dio = _createLocalhostDio(
          receiveTimeout: const Duration(seconds: 5),
        );
        addTearDown(() => dio.close(force: true));

        final logs = <String>[];
        final done = Completer<File>();
        final downloader = MultiNodeDownloader(
          downloadDio: dio,
          onLog: (_, _, msg) => logs.add(msg),
        );
        addTearDown(downloader.cancelAll);

        await downloader.startDownload(
          videoId: 'cap_test',
          title: 'CapAndCompact',
          cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
          outputFile: outputFile,
          threadCount: 4,
          minSplitBytes: 32 * 1024,
          onProgress: (_, _, _, _) {},
          onComplete: (file) {
            if (!done.isCompleted) done.complete(file);
          },
          onError: (e) {
            if (!done.isCompleted) done.completeError(e);
          },
        );

        final result = await done.future.timeout(const Duration(seconds: 15));
        expect(await result.readAsBytes(), equals(payload));
        expect(maxInFlight, lessThanOrEqualTo(4));
        expect(logs.any((m) => m.contains('compacted from 31')), isTrue);
        expect(
          logs.any((m) => m.contains('Resuming 4 chunks (1 completed spans')),
          isTrue,
        );
      },
    );

    test(
      'fails cleanly after exhausting single-thread retries and propagates error',
      () async {
        final payload = Uint8List.fromList(List.generate(64 * 1024, (i) => i % 256));
        final tempDir = await Directory.systemTemp.createTemp('zako_exhaust_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.method == 'HEAD') {
            req.response
              ..statusCode = 200
              ..headers.set('Accept-Ranges', 'bytes')
              ..headers.set('Content-Length', payload.length);
            await req.response.close();
            return;
          }
          // Stall every Range request past Dio receiveTimeout.
          await Future<void>.delayed(const Duration(milliseconds: 300));
          try {
            req.response.statusCode = 206;
            await req.response.close();
          } catch (_) {}
        });

        final dio = _createLocalhostDio(
          receiveTimeout: const Duration(milliseconds: 100),
        );
        addTearDown(() => dio.close(force: true));

        final done = Completer<Object>();
        final downloader = MultiNodeDownloader(
          downloadDio: dio,
          retryBaseDelay: const Duration(milliseconds: 10),
          maxChunkRetries: 2,
        );
        addTearDown(downloader.cancelAll);

        await downloader.startDownload(
          videoId: 'exhaust_test',
          title: 'ExhaustTest',
          cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
          outputFile: File(path.join(tempDir.path, 'exhaust.mp4')),
          threadCount: 4,
          onProgress: (_, _, _, _) {},
          onComplete: (_) => done.complete('unexpected_complete'),
          onError: (e) {
            if (!done.isCompleted) done.complete(e);
          },
        );

        final error = await done.future.timeout(const Duration(seconds: 15));
        expect(error, isA<DioException>());
        expect((error as DioException).type, DioExceptionType.receiveTimeout);
        expect(formatDownloadErrorReason(error), '连接超时');
      },
    );
  });

  group('Download error state persistence & UI rendering', () {
    test(
      'formatDownloadErrorReason maps exceptions and DriftDownloadsRepository preserves FAILED status',
      () async {
        final req = RequestOptions(path: 'https://cdn.example.com/v.mp4');
        expect(
          formatDownloadErrorReason(
            DioException.receiveTimeout(
              timeout: const Duration(seconds: 30),
              requestOptions: req,
            ),
          ),
          '连接超时',
        );
        expect(
          formatDownloadErrorReason(
            DioException.connectionError(
              requestOptions: req,
              reason: 'Socket closed',
            ),
          ),
          '网络中断',
        );
        expect(
          formatDownloadErrorReason(
            DioException.badResponse(
              statusCode: 410,
              requestOptions: req,
              response: Response(requestOptions: req, statusCode: 410),
            ),
          ),
          '链接已失效',
        );
        expect(
          formatDownloadErrorReason(
            DioException.badResponse(
              statusCode: 429,
              requestOptions: req,
              response: Response(requestOptions: req, statusCode: 429),
            ),
          ),
          '服务器限流',
        );

        final db = ZakoDatabase.inMemory();
        addTearDown(db.close);
        final repo = DriftDownloadsRepository(db);

        await repo.saveTasks([
          const DownloadTask(
            videoId: 'v_err_1',
            title: 'IPZZ-133 断流测试',
            duration: '02:04:13',
            sizeLabel: '1.34 GB / 2.61 GB',
            savePath: '/tmp/ipzz-133.mp4.part',
            resolution: '1080P',
            progress: 0.51,
            speedLabel: '连接超时',
            isCompleted: false,
            isPaused: false,
            posterSeed: 1,
            status: 'FAILED',
            errorMessage: '连接超时',
          ),
        ]);

        final reloaded = await repo.watchTasks().first;
        expect(reloaded, hasLength(1));
        final t = reloaded.single;
        expect(t.status, 'FAILED');
        expect(t.isPaused, isFalse);
        expect(t.isError, isTrue);
        expect(t.errorMessage, '连接超时');
        expect(t.speedLabel, '连接超时');
      },
    );

    testWidgets(
      'DownloadsPage shows error reason instead of 已暂停 and supports one-tap retry',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = const Size(420, 860);

        final repo = InMemoryDownloadsRepository(
          seedTasks: const [
            DownloadTask(
              videoId: 'v_err_ui',
              title: 'IPZZ-133 万圣节之夜',
              duration: '02:04:13',
              sizeLabel: '1.34 GB / 2.61 GB',
              savePath: '/tmp/ipzz-133.mp4.part',
              resolution: '1080P',
              progress: 0.51,
              speedLabel: '连接超时',
              isCompleted: false,
              isPaused: false,
              posterSeed: 2,
              status: 'FAILED',
              errorMessage: '连接超时',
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
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppThemeBuilder.buildMaterialTheme(
                colorScheme: AppThemeBuilder.resolveColorScheme(
                  brightness: Brightness.light,
                ),
                visualStyle: AppVisualStyle.material3,
                supportsNativeWindowEffects: false,
              ),
              home: const DownloadsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to "下载中 (1)" tab.
        await tester.tap(find.text('下载中 (1)'));
        await tester.pumpAndSettle();

        expect(find.textContaining('连接超时 · 点击右侧重试'), findsOneWidget);
        expect(find.textContaining('已暂停 · 点击右侧继续'), findsNothing);
        expect(find.byTooltip('重试下载'), findsOneWidget);

        await tester.tap(find.byTooltip('重试下载'));
        await tester.pumpAndSettle();

        final updated = container.read(downloadsStoreProvider).tasks.single;
        expect(updated.isError, isFalse);
        expect(updated.isPaused, isFalse);
        expect(updated.status, 'DOWNLOADING');
      },
    );
  });
}
