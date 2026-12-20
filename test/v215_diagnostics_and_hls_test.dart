import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pointycastle/export.dart';

import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

class _StubHlsResolver implements StreamLineResolver {
  _StubHlsResolver(this.resolvedUrl);
  final String resolvedUrl;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) async =>
      ResolvedStreamResult(
        url: resolvedUrl,
        headers: const {'Referer': 'https://media.example.com/'},
      );
}

class _StubHlsDataSource extends VideoDataSource {
  _StubHlsDataSource(this.resolver);
  final StreamLineResolver resolver;

  @override
  String get id => 'mock_hls';
  @override
  String get displayName => 'Mock HLS';
  @override
  StreamLineResolver? get streamResolver => resolver;
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('mhls_');
  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async =>
      const [];
  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async =>
      null;
  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

Uint8List _encryptAes128Cbc(Uint8List plain, Uint8List key, Uint8List iv) {
  final cipher = PaddedBlockCipherImpl(
    PKCS7Padding(),
    CBCBlockCipher(AESEngine()),
  )..init(
      true,
      PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
        ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
        null,
      ),
    );
  return cipher.process(plain);
}

void main() {
  group('1. Logger sanitization, throttling, sessionId & export context', () {
    test('redacts Cookie, Authorization, token=, key=, sign= & formats fields', () {
      const raw =
          'GET https://cdn.example.com/v.m3u8?token=abc123&key=secretK&sign=sig99 '
          'Cookie: cf_clearance=supersecret; sid=42 | Authorization: Bearer xyz789';
      final masked = redactLogMessage(raw);
      expect(masked, isNot(contains('abc123')));
      expect(masked, isNot(contains('secretK')));
      expect(masked, isNot(contains('sig99')));
      expect(masked, isNot(contains('supersecret')));
      expect(masked, isNot(contains('xyz789')));
      expect(masked, contains('token=[REDACTED]'));
      expect(masked, contains('key=[REDACTED]'));
      expect(masked, contains('sign=[REDACTED]'));
      expect(masked, contains('Cookie: [REDACTED]'));
      expect(masked, contains('Authorization: [REDACTED]'));
      expect(
        formatLogFields({'videoId': 'mv_1', 'empty': '', 'skip': null, 'n': 2}),
        'videoId=mv_1, n=2',
      );
    });

    test('throttles identical bursts within 2s and includes contextSummary in export', () {
      var now = DateTime(2026, 12, 14, 12, 0, 0);
      final throttler = LogRepeatThrottler(
        window: const Duration(seconds: 2),
        clock: () => now,
      );
      expect(throttler.accept(level: 'WARN', tag: 'Net', message: 'HTTP 403').length, 1);
      expect(throttler.accept(level: 'WARN', tag: 'Net', message: 'HTTP 403'), isEmpty);
      expect(throttler.accept(level: 'WARN', tag: 'Net', message: 'HTTP 403'), isEmpty);
      now = now.add(const Duration(seconds: 3));
      final flushed = throttler.accept(level: 'INFO', tag: 'Net', message: 'OK');
      expect(flushed.length, 2);
      expect(flushed.first.message, contains('repeated 2 more time(s)'));

      final sink = InMemoryLogSink(initial: const [], sessionId: 'a1b2c3');
      final container = ProviderContainer(
        overrides: [zakoLogSinkProvider.overrideWithValue(sink)],
      );
      addTearDown(container.dispose);
      final notifier = container.read(logsProvider.notifier);
      notifier.info('Auth', 'Cookie: secret_val=123');
      notifier.warn('Player', 'second chronological event');
      final exported = buildDiagnosticExportText(
        container.read(logsProvider),
        appVersion: '3.0.0',
        buildNumber: 100,
        sessionId: sink.sessionId,
        contextSummary: const {'ActiveSource': 'mock_alpha', 'HistoryCount': '5'},
      );
      expect(exported, contains('# Session: a1b2c3'));
      expect(exported, contains('# ActiveSource: mock_alpha'));
      expect(exported, contains('# HistoryCount: 5'));
      expect(exported, contains('Cookie: [REDACTED]'));
      expect(exported, isNot(contains('secret_val=123')));
      expect(exported, contains('Player: second chronological event'));
      expect(exported.indexOf('Auth:'), lessThan(exported.indexOf('Player:')));
    });

    test('FileLogSink writes 6-char hex sessionId', () async {
      final dir = await Directory.systemTemp.createTemp('zako_log_sess_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final sink = FileLogSink(
        logsDir: dir.path,
        appVersion: '2.1.0',
        buildNumber: 96,
        buildMode: 'debug',
      );
      expect(RegExp(r'^[0-9a-f]{6}$').hasMatch(sink.sessionId), isTrue);
      await sink.initialize(platformLabel: 'windows');
      await sink.flush();
      final text = await File(sink.filePath).readAsString();
      expect(text, contains('session=${sink.sessionId}'));
    });
  });

  group('2. HLS download & invalid content guard', () {
    test('rejects HTML, #EXTM3U direct text, and undersized payloads with dirty cleanup', () async {
      final dir = await Directory.systemTemp.createTemp('zako_dl_guard_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/html.mp4') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'text/html; charset=utf-8')
            ..write('<!DOCTYPE html><html><body>Cloudflare</body></html>');
        } else if (req.uri.path == '/tiny.mp4') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'video/mp4')
            ..add(List<int>.filled(1024, 0x41));
        } else if (req.uri.path == '/fake_m3u8.mp4') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/octet-stream')
            ..write('#EXTM3U\n#EXT-X-VERSION:3\n');
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final dio = Dio(BaseOptions(validateStatus: (s) => s != null && s < 500));
      addTearDown(() => dio.close(force: true));
      final downloader = MultiNodeDownloader(
        downloadDio: dio,
        allowLoopbackForTest: true,
      );
      final base = 'http://127.0.0.1:${server.port}';

      for (final p in ['/html.mp4', '/tiny.mp4', '/fake_m3u8.mp4']) {
        final outFile = File(path.join(dir.path, p.substring(1)));
        Object? capturedError;
        await downloader.startDownload(
          videoId: 'mhls_bad_$p',
          title: 'Bad',
          cdnUrls: ['$base$p'],
          outputFile: outFile,
          onProgress: (_, _, _, _) {},
          onComplete: (_) => fail('Must not complete invalid media $p'),
          onError: (e) => capturedError = e,
        );
        expect(capturedError, isA<InvalidDownloadContentException>());
        expect(await outFile.exists(), isFalse);
        expect(await File('${outFile.path}.part').exists(), isFalse);
      }
      expect(kDefaultMinValidMediaBytes, 32 * 1024);
    });

    test('DownloadsStoreNotifier downloads AES-128 HLS Master->Media playlist via Isolate', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hls_dl_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final seg1Plain = Uint8List.fromList(List.generate(20 * 1024, (i) => (i + 1) % 251));
      final seg2Plain = Uint8List.fromList(List.generate(20 * 1024, (i) => (i * 3 + 7) % 251));
      final aesKey = Uint8List.fromList(List.generate(16, (i) => i + 10));
      final iv1 = Uint8List(16)..[15] = 1;
      final iv2 = Uint8List(16)..[15] = 2;
      final seg1Enc = _encryptAes128Cbc(seg1Plain, aesKey, iv1);
      final seg2Enc = _encryptAes128Cbc(seg2Plain, aesKey, iv2);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        switch (req.uri.path) {
          case '/master.m3u8':
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'application/vnd.apple.mpegurl')
              ..write('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000\n/media.m3u8\n');
          case '/media.m3u8':
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'application/vnd.apple.mpegurl')
              ..write(
                '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:1\n'
                '#EXT-X-KEY:METHOD=AES-128,URI="/enc.key"\n'
                '#EXTINF:5.0,\n/seg1.ts\n#EXTINF:5.0,\n/seg2.ts\n#EXT-X-ENDLIST\n',
              );
          case '/enc.key':
            req.response
              ..statusCode = 200
              ..add(aesKey);
          case '/seg1.ts':
            req.response
              ..statusCode = 200
              ..add(seg1Enc);
          case '/seg2.ts':
            req.response
              ..statusCode = 200
              ..add(seg2Enc);
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final paths = AppStoragePaths(
        rootDir: dir.path,
        dbDir: path.join(dir.path, 'db'),
        cacheDir: path.join(dir.path, 'cache'),
        logsDir: path.join(dir.path, 'logs'),
        configDir: path.join(dir.path, 'config'),
        defaultDownloadsDir: path.join(dir.path, 'downloads'),
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          storagePathsProvider.overrideWithValue(paths),
          multiNodeDownloaderProvider.overrideWith((ref) {
            final dl = MultiNodeDownloader(
              downloadDio: ref.watch(networkClientsProvider).downloadDio,
              allowLoopbackForTest: true,
            );
            ref.onDispose(dl.cancelAll);
            return dl;
          }),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([
              _StubHlsDataSource(
                _StubHlsResolver('http://127.0.0.1:${server.port}/master.m3u8'),
              ),
            ]),
          ),
        ],
      );
      addTearDown(container.dispose);

      final store = container.read(downloadsStoreProvider.notifier);
      const video = VideoItem(
        id: 'mhls_siro',
        title: 'DEMO-5331',
        barcode: 'DEMO-5331',
        author: 'Tester',
        viewsCount: 10,
        viewsLabel: '10',
        publishDate: '2026-12-01',
        timestampDaysAgo: 0,
        duration: '05:00',
        sizeLabel: '120 MB',
        resolution: '1080P',
        category: '推荐',
        tags: [],
        company: 'Studio',
        series: '',
        isVip: false,
        posterSeed: 1,
        namedLines: [
          VideoStreamLine(name: 'STREAM 1', url: 'https://media.example.com/redirect/1', isEmbed: true),
        ],
        sourceId: 'mock_hls',
      );
      store.addDownload(video);

      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline)) {
        final task = container.read(downloadsStoreProvider).tasks.first;
        if (task.isCompleted || task.isError) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final doneTask = container.read(downloadsStoreProvider).tasks.first;
      expect(
        doneTask.isCompleted,
        isTrue,
        reason: 'status=${doneTask.status}, error=${doneTask.errorMessage}, logs=${container.read(logsProvider).map((l) => l.formattedLine).join(" || ")}',
      );
      expect(doneTask.totalBytes, seg1Plain.length + seg2Plain.length);
      final written = await File(doneTask.savePath).readAsBytes();
      expect(written, [...seg1Plain, ...seg2Plain]);
      expect(await Directory('${doneTask.savePath}.hls_tmp').exists(), isFalse);
    });
  });
}
