import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/download/download_api.dart';

(int, int)? _parseRange(String? header, int totalLength) {
  if (header == null || !header.startsWith('bytes=')) return null;
  final parts = header.substring(6).split('-');
  if (parts.length != 2) return null;
  final start = int.tryParse(parts[0]) ?? 0;
  final end = parts[1].isEmpty
      ? totalLength - 1
      : (int.tryParse(parts[1]) ?? (totalLength - 1)).clamp(0, totalLength - 1);
  return (start, end);
}

Dio _createLocalDio() => Dio(
  BaseOptions(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 5),
    sendTimeout: const Duration(seconds: 5),
  ),
);

Future<HttpServer> _startRangeServer({
  required Uint8List Function() payloadProvider,
  required Future<void> Function(
    HttpRequest req,
    Uint8List slice,
    (int, int) range,
    int total,
  ) onGetRange,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((req) async {
    final payload = payloadProvider();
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
    await onGetRange(req, slice, range, payload.length);
  });
  return server;
}

Future<void> _sendRangeSlice(
  HttpRequest req,
  Uint8List slice,
  (int, int) range,
  int total, {
  int? dripChunkBytes,
  Duration dripDelay = Duration.zero,
}) async {
  req.response
    ..statusCode = 206
    ..headers.set('Accept-Ranges', 'bytes')
    ..headers.set('Content-Range', 'bytes ${range.$1}-${range.$2}/$total')
    ..headers.set('Content-Length', slice.length);
  if (dripChunkBytes == null) {
    req.response.add(slice);
    await req.response.close();
    return;
  }
  var offset = 0;
  try {
    while (offset < slice.length) {
      final step = math.min(dripChunkBytes, slice.length - offset);
      req.response.add(slice.sublist(offset, offset + step));
      await req.response.flush();
      offset += step;
      if (offset < slice.length && dripDelay > Duration.zero) {
        await Future<void>.delayed(dripDelay);
      }
    }
    await req.response.close();
  } catch (_) {}
}

Future<File> _runDownload(
  MultiNodeDownloader downloader, {
  required String videoId,
  required String url,
  required File outputFile,
  required int threadCount,
  int? minSplitBytes,
  void Function(int)? onOptimalThreadsDetected,
}) {
  final done = Completer<File>();
  downloader.startDownload(
    videoId: videoId,
    title: videoId,
    cdnUrls: [url],
    outputFile: outputFile,
    threadCount: threadCount,
    minSplitBytes: minSplitBytes ?? 2 * 1024 * 1024,
    onOptimalThreadsDetected: onOptimalThreadsDetected,
    onProgress: (_, _, _, _) {},
    onComplete: (f) {
      if (!done.isCompleted) done.complete(f);
    },
    onError: (e) {
      if (!done.isCompleted) done.completeError(e);
    },
  );
  return done.future.timeout(const Duration(seconds: 20));
}

class _FlakyUnknownResetAdapter implements HttpClientAdapter {
  _FlakyUnknownResetAdapter({
    required this.payload,
    required this.failuresBeforeSuccess,
  });

  final Uint8List payload;
  final int failuresBeforeSuccess;
  int getAttempts = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.method == 'HEAD') {
      return ResponseBody.fromBytes(
        const [],
        200,
        headers: {
          'accept-ranges': ['bytes'],
          'content-length': ['${payload.length}'],
        },
      );
    }
    getAttempts++;
    if (getAttempts <= failuresBeforeSuccess) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.unknown,
        error: const SocketException('Connection reset by peer'),
      );
    }
    final range =
        _parseRange(options.headers['Range']?.toString(), payload.length) ??
        (0, payload.length - 1);
    final slice = payload.sublist(range.$1, range.$2 + 1);
    return ResponseBody.fromBytes(
      slice,
      206,
      headers: {
        'accept-ranges': ['bytes'],
        'content-range': ['bytes ${range.$1}-${range.$2}/${payload.length}'],
        'content-length': ['${slice.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('MultiNodeDownloader Batch 1 Stability Fixes', () {
    test(
      'forbids splitting below 2 MiB and caps stolen slices to floor(remaining / 1 MiB)',
      () async {
        final payload3m = Uint8List.fromList(
          List.generate(3 * 1024 * 1024, (i) => (i * 3) % 251),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_brake_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        var currentPayload = payload3m;
        var slowStartByte = 0;
        final server = await _startRangeServer(
          payloadProvider: () => currentPayload,
          onGetRange: (req, slice, range, total) => _sendRangeSlice(
            req,
            slice,
            range,
            total,
            dripChunkBytes: range.$1 == slowStartByte ? 256 * 1024 : null,
            dripDelay: const Duration(milliseconds: 55),
          ),
        );
        final dio = _createLocalDio();
        addTearDown(() => dio.close(force: true));

        // 1) 3 MiB across 2 threads => 1.5 MiB each (< 2 MiB), must not split.
        final logs3m = <String>[];
        final dl1 = MultiNodeDownloader(
          downloadDio: dio,
          allowLoopbackForTest: true,
          retryBaseDelay: const Duration(milliseconds: 20),
          onLog: (_, _, msg) => logs3m.add(msg),
        );
        addTearDown(dl1.cancelAll);
        final res3m = await _runDownload(
          dl1,
          videoId: 'sub2m',
          url: 'http://127.0.0.1:${server.port}/sub2m.mp4',
          outputFile: File(path.join(tempDir.path, 'sub2m.mp4')),
          threadCount: 2,
        );
        expect(await res3m.readAsBytes(), equals(payload3m));
        expect(logs3m.any((m) => m.contains('Reallocated')), isFalse);

        // 2) Pre-seed 11 completed 1 KiB spans + 1 slow 3.5 MiB span with 12 threads.
        // Remaining 3.5 MiB => floor(3.5 MiB / 1 MiB) = 3 parts => <= 2 new chunks.
        const tinySpan = 1024;
        const prefixLen = 11 * tinySpan;
        final payloadTail = Uint8List.fromList(
          List.generate(prefixLen + 3600 * 1024, (i) => (i * 7) % 253),
        );
        currentPayload = payloadTail;
        slowStartByte = prefixLen;

        final outTail = File(path.join(tempDir.path, 'tail_cap.mp4'));
        final raf = await File('${outTail.path}.part').open(mode: FileMode.write);
        await raf.truncate(payloadTail.length);
        await raf.setPosition(0);
        await raf.writeFrom(payloadTail.sublist(0, prefixLen));
        await raf.close();

        final metaBuf = StringBuffer()
          ..writeln('TOTAL:${payloadTail.length}:12');
        for (var i = 0; i < 11; i++) {
          final start = i * tinySpan;
          metaBuf.writeln('$i:$start:${start + tinySpan - 1}:$tinySpan:');
        }
        metaBuf.writeln('11:$prefixLen:${payloadTail.length - 1}:0:');
        await File('${outTail.path}.meta').writeAsString(metaBuf.toString());

        final logsTail = <String>[];
        final dl2 = MultiNodeDownloader(
          downloadDio: dio,
          allowLoopbackForTest: true,
          retryBaseDelay: const Duration(milliseconds: 20),
          onLog: (_, _, msg) => logsTail.add(msg),
        );
        addTearDown(dl2.cancelAll);
        final resTail = await _runDownload(
          dl2,
          videoId: 'tail_cap',
          url: 'http://127.0.0.1:${server.port}/tail.mp4',
          outputFile: outTail,
          threadCount: 12,
        );
        expect(await resTail.readAsBytes(), equals(payloadTail));
        final reallocLogs =
            logsTail.where((m) => m.contains('Reallocated')).toList();
        expect(reallocLogs.length, lessThanOrEqualTo(1));
        if (reallocLogs.isNotEmpty) {
          final m = RegExp(r'across (\d+) threads').firstMatch(reallocLogs.single);
          expect(int.parse(m!.group(1)!), lessThanOrEqualTo(2));
        }
      },
    );

    test(
      'suppresses repeated work-stealing during cooldown and retry jitter quiet window',
      () async {
        final payload = Uint8List.fromList(
          List.generate(1024 * 1024, (i) => (i * 5) % 247),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_cool_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        var failedOnce = false;
        final server = await _startRangeServer(
          payloadProvider: () => payload,
          onGetRange: (req, slice, range, total) async {
            if (range.$1 == 0 && !failedOnce) {
              failedOnce = true;
              req.response.statusCode = 503;
              await req.response.close();
              return;
            }
            await _sendRangeSlice(
              req,
              slice,
              range,
              total,
              dripChunkBytes: range.$1 == 0 ? 32 * 1024 : null,
              dripDelay: const Duration(milliseconds: 25),
            );
          },
        );
        final dio = _createLocalDio();
        addTearDown(() => dio.close(force: true));

        final quietLogs = <String>[];
        final quietDl = MultiNodeDownloader(
          downloadDio: dio,
          allowLoopbackForTest: true,
          retryBaseDelay: const Duration(milliseconds: 25),
          reallocCooldown: const Duration(seconds: 5),
          jitterQuietWindow: const Duration(seconds: 5),
          onLog: (_, _, msg) => quietLogs.add(msg),
        );
        addTearDown(quietDl.cancelAll);
        final resQuiet = await _runDownload(
          quietDl,
          videoId: 'quiet_win',
          url: 'http://127.0.0.1:${server.port}/q.mp4',
          outputFile: File(path.join(tempDir.path, 'quiet.mp4')),
          threadCount: 4,
          minSplitBytes: 64 * 1024,
        );
        expect(await resQuiet.readAsBytes(), equals(payload));
        expect(quietLogs.any((m) => m.contains('Reallocated')), isFalse);

        final coolLogs = <String>[];
        final coolDl = MultiNodeDownloader(
          downloadDio: dio,
          allowLoopbackForTest: true,
          retryBaseDelay: const Duration(milliseconds: 25),
          reallocCooldown: const Duration(seconds: 5),
          jitterQuietWindow: Duration.zero,
          onLog: (_, _, msg) => coolLogs.add(msg),
        );
        addTearDown(coolDl.cancelAll);
        final resCool = await _runDownload(
          coolDl,
          videoId: 'cool_win',
          url: 'http://127.0.0.1:${server.port}/c.mp4',
          outputFile: File(path.join(tempDir.path, 'cool.mp4')),
          threadCount: 4,
          minSplitBytes: 64 * 1024,
        );
        expect(await resCool.readAsBytes(), equals(payload));
        expect(
          coolLogs.where((m) => m.contains('Reallocated')).length,
          lessThanOrEqualTo(1),
        );
      },
    );

    test(
      'halves real effective concurrency min(limit, activeChunks) on tail rejection (2 -> 1)',
      () async {
        const span = 64 * 1024;
        final payload = Uint8List.fromList(
          List.generate(span * 3, (i) => (i * 11) % 251),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_eff_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final outFile = File(path.join(tempDir.path, 'tail_eff.mp4'));
        final raf = await File('${outFile.path}.part').open(mode: FileMode.write);
        await raf.truncate(payload.length);
        await raf.setPosition(span);
        await raf.writeFrom(payload.sublist(span, span * 2));
        await raf.close();
        await File('${outFile.path}.meta').writeAsString(
          'TOTAL:${payload.length}:3\n'
          '0:0:${span - 1}:0:\n'
          '1:$span:${span * 2 - 1}:$span:\n'
          '2:${span * 2}:${payload.length - 1}:0:\n',
        );

        var inFlight = 0;
        final server = await _startRangeServer(
          payloadProvider: () => payload,
          onGetRange: (req, slice, range, total) async {
            inFlight++;
            try {
              await Future<void>.delayed(const Duration(milliseconds: 30));
              if (inFlight >= 2) {
                req.response.statusCode = 429;
                await req.response.close();
                return;
              }
              await _sendRangeSlice(req, slice, range, total);
            } finally {
              inFlight--;
            }
          },
        );
        final dio = _createLocalDio();
        addTearDown(() => dio.close(force: true));

        final logs = <String>[];
        int? optimalThreads;
        final dl = MultiNodeDownloader(
          downloadDio: dio,
          allowLoopbackForTest: true,
          retryBaseDelay: const Duration(milliseconds: 25),
          onLog: (_, _, msg) => logs.add(msg),
        );
        addTearDown(dl.cancelAll);

        final res = await _runDownload(
          dl,
          videoId: 'eff_tail',
          url: 'http://127.0.0.1:${server.port}/tail_eff.mp4',
          outputFile: outFile,
          threadCount: 16,
          onOptimalThreadsDetected: (n) => optimalThreads = n,
        );
        expect(await res.readAsBytes(), equals(payload));
        expect(optimalThreads, 1);
        expect(
          logs.any(
            (m) => m.contains('2 active threads (limit 16); stepping down to 1'),
          ),
          isTrue,
        );
        expect(logs.any((m) => m.contains('stepping down to 8')), isFalse);
      },
    );

    test(
      'remembers safe host concurrency across pause/resume with user cap and TTL expiry',
      () async {
        final payload = Uint8List.fromList(
          List.generate(512 * 1024, (i) => (i * 17) % 251),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_host_cap_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        var inFlight = 0;
        var maxInFlight = 0;
        var allowSlowFinish = false;
        final steppedDownGate = Completer<void>();

        final server = await _startRangeServer(
          payloadProvider: () => payload,
          onGetRange: (req, slice, range, total) async {
            inFlight++;
            if (inFlight > maxInFlight) maxInFlight = inFlight;
            try {
              await Future<void>.delayed(const Duration(milliseconds: 25));
              if (inFlight > 4) {
                req.response.statusCode = 429;
                await req.response.close();
                return;
              }
              if (!allowSlowFinish) {
                await Future<void>.delayed(const Duration(milliseconds: 120));
              }
              await _sendRangeSlice(req, slice, range, total);
            } catch (_) {
            } finally {
              inFlight--;
            }
          },
        );
        final dio = _createLocalDio();
        addTearDown(() => dio.close(force: true));

        var now = DateTime(2026, 12, 13, 20, 0, 0);
        final logs = <String>[];
        final dl = MultiNodeDownloader(
          downloadDio: dio,
          allowLoopbackForTest: true,
          retryBaseDelay: const Duration(milliseconds: 25),
          hostConcurrencyTtl: const Duration(minutes: 20),
          clock: () => now,
          onLog: (_, _, msg) {
            logs.add(msg);
            if (msg.contains('stepping down to 4') &&
                !steppedDownGate.isCompleted) {
              steppedDownGate.complete();
            }
          },
        );
        addTearDown(dl.cancelAll);

        final url = 'http://127.0.0.1:${server.port}/video.mp4';
        final out1 = File(path.join(tempDir.path, 'host_resume.mp4'));
        final run1 = dl.startDownload(
          videoId: 'host_1',
          title: 'Host1',
          cdnUrls: [url],
          outputFile: out1,
          threadCount: 16,
          onProgress: (_, _, _, _) {},
          onComplete: (_) {},
          onError: (e) => fail('Unexpected error on paused run: $e'),
        );
        await steppedDownGate.future.timeout(const Duration(seconds: 10));
        dl.pauseDownload('host_1');
        await run1;
        while (inFlight > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(dl.cachedSafeThreadsForUrl(url), lessThanOrEqualTo(4));

        allowSlowFinish = true;
        maxInFlight = 0;
        final res2 = await _runDownload(
          dl,
          videoId: 'host_1',
          url: url,
          outputFile: out1,
          threadCount: 16,
        );
        expect(await res2.readAsBytes(), equals(payload));
        expect(maxInFlight, lessThanOrEqualTo(4));
        expect(
          logs.any((m) => m.contains('Applying cached safe concurrency 4')),
          isTrue,
        );

        maxInFlight = 0;
        final res3 = await _runDownload(
          dl,
          videoId: 'host_2',
          url: url,
          outputFile: File(path.join(tempDir.path, 'host_cap_user.mp4')),
          threadCount: 2,
        );
        expect(await res3.readAsBytes(), equals(payload));
        expect(maxInFlight, lessThanOrEqualTo(2));

        now = now.add(const Duration(minutes: 21));
        expect(dl.cachedSafeThreadsForUrl(url), isNull);
      },
    );

    test(
      'logs underlying SocketException on DioExceptionType.unknown and applies jittered exponential backoff',
      () async {
        final payload = Uint8List.fromList(
          List.generate(64 * 1024, (i) => (i * 19) % 256),
        );
        final tempDir = await Directory.systemTemp.createTemp('zako_unknown_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final dio = Dio();
        dio.httpClientAdapter = _FlakyUnknownResetAdapter(
          payload: payload,
          failuresBeforeSuccess: 3,
        );
        addTearDown(() => dio.close(force: true));

        final defaultDl = MultiNodeDownloader(downloadDio: dio);
        expect(defaultDl.retryBaseDelay, const Duration(seconds: 1));
        expect(defaultDl.maxRetryDelay, const Duration(seconds: 8));

        final logs = <String>[];
        final dl = MultiNodeDownloader(
          downloadDio: dio,
          retryBaseDelay: const Duration(milliseconds: 40),
          maxRetryDelay: const Duration(milliseconds: 120),
          random: math.Random(42),
          onLog: (_, _, msg) => logs.add(msg),
        );
        expect(dl.retryBaseDelay, const Duration(milliseconds: 40));

        final res = await _runDownload(
          dl,
          videoId: 'unknown_err',
          url: 'https://cdn.example.com/reset.mp4',
          outputFile: File(path.join(tempDir.path, 'reset.mp4')),
          threadCount: 1,
        );
        expect(await res.readAsBytes(), equals(payload));

        final retryLogs = logs.where((m) => m.contains('interrupted')).toList();
        expect(retryLogs.length, 3);
        for (final line in retryLogs) {
          expect(
            line,
            contains('unknown: SocketException: Connection reset by peer'),
          );
          expect(line, isNot(contains('(unknown)')));
        }

        final delays = [
          for (final line in retryLogs)
            int.parse(RegExp(r'retrying in (\d+)ms').firstMatch(line)!.group(1)!),
        ];
        expect(delays[0], inInclusiveRange(40, 50));
        expect(delays[1], inInclusiveRange(80, 100));
        expect(delays[2], inInclusiveRange(102, 120));
        expect(delays[1], greaterThan(delays[0]));
        expect(delays[2], lessThanOrEqualTo(120));
      },
    );
  });
}
