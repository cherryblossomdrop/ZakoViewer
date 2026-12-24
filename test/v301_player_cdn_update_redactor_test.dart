import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';

class _FakeDiagKernel implements PlayerKernel, PlayerKernelDiagnostics {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _speed = StreamController<int?>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _size = StreamController<PlayerVideoSize>.broadcast();
  final _error = StreamController<String>.broadcast();
  final _log = StreamController<PlayerKernelLogEntry>.broadcast();
  final List<String> openedUris = [];
  bool paused = false;
  bool disposed = false;

  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _dur.stream;
  @override
  Stream<Duration> get bufferStream => _buf.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<int?> get bufferingSpeedStream => _speed.stream;
  @override
  Stream<bool> get completedStream => _completed.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => _size.stream;
  @override
  Stream<String> get errorStream => _error.stream;
  @override
  Stream<PlayerKernelLogEntry> get logStream => _log.stream;
  @override
  PlayerVideoHandle? get videoController => null;

  void emitLog(String prefix, String level, String text) =>
      _log.add(PlayerKernelLogEntry(prefix: prefix, level: level, text: text));
  void emitError(String err) => _error.add(err);

  @override
  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true, Duration? initialPosition}) async {
    paused = false;
    openedUris.add(uriOrPath);
  }

  @override
  Future<void> play() async => paused = false;
  @override
  Future<void> pause() async => paused = true;
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await Future.wait([
      _pos.close(), _dur.close(), _buf.close(), _playing.close(), _buffering.close(),
      _speed.close(), _completed.close(), _size.close(), _error.close(), _log.close(),
    ]);
  }
}

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.handler);
  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(
  Map<String, Object?> body, {
  int statusCode = 200,
  Map<String, List<String>> headers = const {},
}) => ResponseBody.fromString(
  jsonEncode(body),
  statusCode,
  headers: {Headers.contentTypeHeader: ['application/json; charset=utf-8'], ...headers},
);

List<String> _splitLavfOptions(String raw) {
  final parts = <String>[];
  final buf = StringBuffer();
  var bracketDepth = 0;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == '[') {
      bracketDepth++;
    } else if (ch == ']' && bracketDepth > 0) {
      bracketDepth--;
    } else if (ch == ',' && bracketDepth == 0) {
      parts.add(buf.toString());
      buf.clear();
      continue;
    }
    buf.write(ch);
  }
  if (buf.isNotEmpty) parts.add(buf.toString());
  return parts;
}

Uint8List _buildSpoofedTsPacketStream({int preambleBytes = 12, int packets = 4}) {
  final out = BytesBuilder(copy: false)
    ..add([0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(preambleBytes - 4, 0xAA)]);
  for (var p = 0; p < packets; p++) {
    final pkt = Uint8List(188)
      ..[0] = 0x47
      ..[1] = 0x40
      ..[2] = p & 0xFF
      ..[3] = 0x10
      ..fillRange(4, 188, p + 1);
    out.add(pkt);
  }
  return out.takeBytes();
}

void main() {
  group('1. CdnProbe real HLS segment probing & anti-distortion', () {
    test('resolves 2-hop m3u8 to real segment, rejects manifest-200/segment-403 fake-alive, and avoids 1ms speed distortion', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final bigSegment = List<int>.filled(48 * 1024, 0x55);
      final tinySegment = List<int>.filled(4 * 1024, 0x22);
      final seenSegHeaders = <String, String?>{};
      final seenRangeOnManifest = <String?>[];

      server.listen((req) async {
        final p = req.uri.path;
        if (p == '/good/master.m3u8' || p == '/bad403/master.m3u8') {
          seenRangeOnManifest.add(req.headers.value('range'));
          final prefix = p.startsWith('/good') ? '/good' : '/bad403';
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000\n$prefix/low.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\n$prefix/media.m3u8\n');
          await req.response.close();
          return;
        }
        if (p == '/good/media.m3u8' || p == '/bad403/media.m3u8') {
          if (p == '/good/media.m3u8') seenRangeOnManifest.add(req.headers.value('range'));
          final segName = p == '/good/media.m3u8' ? 'seg0.ts' : 'blocked.ts';
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXTINF:4.0,\n$segName\n');
          await req.response.close();
          return;
        }
        if (p == '/good/seg0.ts') {
          seenSegHeaders['referer'] = req.headers.value('referer');
          seenSegHeaders['range'] = req.headers.value('range');
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'video/mp2t')
            ..add(bigSegment.sublist(0, 24 * 1024));
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 45));
          req.response.add(bigSegment.sublist(24 * 1024));
          await req.response.close();
          return;
        }
        if (p == '/bad403/blocked.ts') {
          req.response.statusCode = 403;
          await req.response.close();
          return;
        }
        if (p == '/tiny/media.m3u8') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXTINF:1.0,\ntiny.ts\n');
          await req.response.close();
          return;
        }
        if (p == '/tiny/tiny.ts') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'video/mp2t')
            ..add(tinySegment);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final tester = CdnSpeedTester(dio: dio, allowLoopbackForTest: true);
      final base = 'http://127.0.0.1:${server.port}';
      final badUrl = '$base/bad403/master.m3u8';
      final goodUrl = '$base/good/master.m3u8';
      final tinyUrl = '$base/tiny/media.m3u8';

      final ranked = await tester.testAllNodes(
        [badUrl, goodUrl],
        names: const ['假活线路', '健康线路'],
        lineHeaders: const [{'Referer': 'https://ref.example.com/'}, {'Referer': 'https://ref.example.com/'}],
      );
      expect(seenRangeOnManifest.every((r) => r == null), isTrue);
      expect(seenSegHeaders['referer'], 'https://ref.example.com/');
      expect(seenSegHeaders['range'], isNull);

      expect(ranked.first.name, '健康线路');
      expect(ranked.first.testSuccess, isTrue);
      expect(ranked.first.probeKind, 'segment');
      expect(ranked.first.url, goodUrl);
      expect(ranked.first.speedBps, greaterThan(0));
      expect(ranked.first.probedBytes, bigSegment.length);

      expect(ranked.last.name, '假活线路');
      expect(ranked.last.testSuccess, isFalse);
      expect(ranked.last.statusCode, 403);
      expect(ranked.last.probeKind, 'segment');
      expect(ranked.last.errorType, 'segment_http_403');

      final tinyNode = await tester.testSingleNode(0, tinyUrl, name: '极小分片');
      expect(tinyNode.testSuccess, isTrue);
      expect(tinyNode.probedBytes, tinySegment.length);
      expect(tinyNode.speedBps, -1);
      expect(tinyNode.displaySpeed, '--');

      expect(formatCdnProbeRoundSummary(mode: 'full', nodes: ranked, selected: ranked.first, reason: 'highest_throughput'), contains('probe=segment'));
      expect(
        formatCdnProbeRoundSummary(
          mode: 'full',
          nodes: const [CdnNode(index: 0, name: '清单失败', url: 'https://a.example.com/x.m3u8', probeKind: 'manifest_only', errorType: 'HttpStatus(404)')],
          selected: null,
          reason: 'all_failed_fallback_first',
        ),
        contains('probe=manifest_only'),
      );
    });
  });

  group('2. MediaKit options, HLS header proxy & startup failover', () {
    test('libmpv configuration omits invalid osc and formats all lavf-o entries as key=value', () {
      expect(MediaKitPlayerKernel.buildPlayerConfiguration().osc, isTrue);
      final baseProps = MediaKitPlayerKernel.buildLowLatencyProperties();
      expect(baseProps.containsKey('osc'), isFalse);
      expect(baseProps['osd-level'], '0');

      for (final map in [
        baseProps,
        MediaKitPlayerKernel.buildProtocolProperties(isLocalFile: false),
        MediaKitPlayerKernel.buildProtocolProperties(isLocalFile: true),
      ]) {
        for (final key in const ['stream-lavf-o', 'demuxer-lavf-o']) {
          final items = _splitLavfOptions(map[key]!);
          expect(items, isNotEmpty);
          for (final item in items) {
            final eq = item.indexOf('=');
            expect(eq, greaterThan(0), reason: 'Invalid $key item: "$item"');
            expect(eq, lessThan(item.length - 1), reason: 'Empty value in $key: "$item"');
          }
        }
      }
      expect(baseProps['demuxer-lavf-o'], contains('allowed_extensions=ALL'));
      expect(baseProps['demuxer-lavf-o'], contains('protocol_whitelist=[http,https,tcp,tls,crypto]'));
      expect(baseProps['stream-lavf-o'], contains('protocol_whitelist=[http,https,tcp,tls,crypto]'));

      final split = MediaKitPlayerKernel.splitMpvHeaders(const {
        'User-Agent': 'CustomUA/1.0',
        'Referer': 'https://ref.example.com/',
        'Origin': 'https://ref.example.com',
      });
      expect(split.userAgent, 'CustomUA/1.0');
      expect(split.referrer, 'https://ref.example.com/');
      expect(split.extraHeaders, {'Origin': 'https://ref.example.com'});
    });

    test('auto-enables LocalStreamProxy for anti-hotlink HLS, rewrites segment URLs, and strips spoofed 0x47 preamble', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final tsPayload = _buildSpoofedTsPacketStream(preambleBytes: 12, packets: 4);
      server.listen((req) async {
        if (req.headers.value('referer') != 'https://origin.example.com/' ||
            req.headers.value('origin') != 'https://origin.example.com') {
          req.response.statusCode = 403;
          await req.response.close();
          return;
        }
        if (req.uri.path == '/hls/master.m3u8') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXTINF:4.0,\nchunk0.ts\n');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/hls/chunk0.ts') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'image/png')
            ..add(tsPayload);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final dio = Dio();
      final proxy = LocalStreamProxy(dio: dio, allowLoopbackForTest: true);
      addTearDown(() async {
        await proxy.dispose();
        dio.close(force: true);
      });
      final coordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => CompletedDownloadsIndex(const {}),
        readSettings: () => const AppSettingsState(defaultEngine: 'libmpv (推荐)', autoCdnRoute: false),
        readCdnRouter: () => CdnSmartRouter(speedTester: CdnSpeedTester(dio: dio, allowLoopbackForTest: true)),
        readStreamProxy: () => proxy,
        readDefaultStreamHeaders: (_) => const {'Referer': 'https://origin.example.com/', 'Origin': 'https://origin.example.com'},
        allowLoopbackForTest: true,
      );

      final resolved = await coordinator.resolve(
        videoId: 'hls_vid_1',
        forceOnline: true,
        video: VideoItem(
          id: 'hls_vid_1', title: 'HLS', barcode: 'H', author: 'A', viewsCount: 1, viewsLabel: '1',
          publishDate: '2026-01-01', timestampDaysAgo: 0, duration: '00:10', sizeLabel: '1 MB',
          resolution: '1080P', category: '推荐', tags: const [], company: '', series: '', isVip: false,
          posterSeed: 1, videoLines: ['http://127.0.0.1:${server.port}/hls/master.m3u8'],
        ),
      );
      expect(resolved, isNotNull);
      expect(resolved!.usesProxy, isTrue);
      expect(resolved.proxyReason, 'hls_header_proxy');
      expect(resolved.uriOrPath, contains('/hls/hls_vid_1/master.m3u8'));

      final client = HttpClient();
      addTearDown(client.close);
      final plResp = await (await client.getUrl(Uri.parse(resolved.uriOrPath))).close();
      final rewritten = await utf8.decoder.bind(plResp).join();
      expect(plResp.statusCode, 200);
      final segLine = const LineSplitter().convert(rewritten).firstWhere((l) => l.startsWith('http://127.0.0.1:'));
      expect(segLine, contains('/hls/hls_vid_1/'));
      expect(segLine, contains('.ts?token='));

      final segResp = await (await client.getUrl(Uri.parse(segLine))).close();
      final segBytes = await segResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(segResp.statusCode, 200);
      expect(segBytes.first, 0x47);
      expect(segBytes.length, 188 * 4);
    });

    test('VideoDetailNotifier switches lines on Failed to open / 3x 403 and enters explicit error when exhausted', () async {
      final createdKernels = <_FakeDiagKernel>[];
      final dio = Dio();
      final proxy = LocalStreamProxy(dio: dio, allowLoopbackForTest: true);
      addTearDown(() async {
        await proxy.dispose();
        dio.close(force: true);
      });
      final video = VideoItem(
        id: 'failover_v1', title: 'Failover Test', barcode: 'F', author: 'A', viewsCount: 1, viewsLabel: '1',
        publishDate: '2026-01-01', timestampDaysAgo: 0, duration: '01:00', sizeLabel: '1 MB',
        resolution: '720P', category: '推荐', tags: const [], company: '', series: '', isVip: false,
        posterSeed: 1,
        namedLines: const [
          VideoStreamLine(name: '线路 1', url: 'https://line1.example.com/a.m3u8'),
          VideoStreamLine(name: '线路 2', url: 'https://line2.example.com/b.m3u8'),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          zakoLogSinkProvider.overrideWithValue(InMemoryLogSink(initial: const [])),
          localStreamProxyProvider.overrideWithValue(proxy),
          playerKernelFactoryProvider.overrideWithValue(() {
            final k = _FakeDiagKernel();
            createdKernels.add(k);
            return k;
          }),
          playbackSourceCoordinatorProvider.overrideWithValue(
            PlaybackSourceCoordinator(
              readCompletedDownloads: () => CompletedDownloadsIndex(const {}),
              readSettings: () => const AppSettingsState(autoCdnRoute: false, defaultEngine: 'libmpv (推荐)'),
              readCdnRouter: () => CdnSmartRouter(speedTester: CdnSpeedTester(dio: dio)),
              readStreamProxy: () => proxy,
            ),
          ),
          videosByIdProvider.overrideWithValue({video.id: video}),
        ],
      );
      addTearDown(container.dispose);

      final sessionArgs = PlayerSessionArgs(videoId: video.id);
      final sub = container.listen(playerSessionProvider(sessionArgs), (_, _) {});
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(createdKernels.single.openedUris.single, 'https://line1.example.com/a.m3u8');

      createdKernels.first.emitError('Failed to open https://line1.example.com/a.m3u8');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(createdKernels.first.openedUris.last, 'https://line2.example.com/b.m3u8');
      expect(container.read(playerSessionProvider(sessionArgs)).activeNodeLabel, '线路 2');

      for (var i = 1; i <= 3; i++) {
        createdKernels.first.emitLog('ffmpeg', 'error', 'HTTP error 403 Forbidden seg$i.ts');
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final finalState = container.read(playerSessionProvider(sessionArgs));
      expect(finalState.isBuffering, isFalse);
      expect(finalState.isPlaying, isFalse);
      expect(finalState.playbackError, contains('403'));
      expect(createdKernels.first.paused, isTrue);
    });
  });

  group('3. LogRedactor idempotence & session field preservation', () {
    test('preserves internal session= fields while redacting query secrets idempotently without extra brackets', () {
      const sample =
          'create: session=706ba3, videoId=v1 | open: session=session_1 '
          '| GET https://cdn.example.com/v.m3u8?session=qsec99&t=11&s=22&token=tok33&page=2 '
          '| Authorization: Bearer secret_b | Cookie: cf=abc | Set-Cookie: sid=xyz';
      final once = redactLogMessage(sample);
      expect(once, contains('session=706ba3'));
      expect(once, contains('session=session_1'));
      expect(once, contains('?session=[REDACTED]'));
      expect(once, contains('t=[REDACTED]'));
      expect(once, contains('s=[REDACTED]'));
      expect(once, contains('token=[REDACTED]'));
      expect(once, contains('page=2'));
      expect(once, contains('Authorization: [REDACTED]'));
      expect(once, contains('Cookie: [REDACTED]'));
      expect(once, contains('Set-Cookie: [REDACTED]'));
      expect(once, isNot(contains('qsec99')));
      expect(once, isNot(contains('tok33')));

      var current = once;
      for (var i = 0; i < 5; i++) {
        current = redactLogMessage(current);
        expect(current, equals(once));
        expect(current, isNot(contains(']]')));
      }
      expect(redactLogMessage('token=[REDACTED]]]]]'), 'token=[REDACTED]');
    });
  });

  group('4. AppUpdateService GitHub 403/429 web_redirect fallback & ETag cache', () {
    test('falls back to releases/latest 302 Location on 403/429 for newer and up-to-date tags', () async {
      final logs = <String>[];
      final newerAdapter = _MockAdapter((opts) async {
        if (opts.path.contains('api.github.com')) {
          return _jsonResponse({'message': 'API rate limit'}, statusCode: 403);
        }
        expect(opts.followRedirects, isFalse);
        return ResponseBody.fromString('', 302, headers: {'location': ['https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.0.2']});
      });
      final androidRes = await AppUpdateService(
        dio: Dio()..httpClientAdapter = newerAdapter,
        targetPlatform: TargetPlatform.android,
        onLog: (_, _, msg) => logs.add(msg),
      ).checkForUpdate(currentVersion: '3.0.1');
      expect(androidRes.status, AppUpdateCheckStatus.updateAvailable);
      expect(androidRes.updateInfo!.version, '3.0.2');
      expect(androidRes.updateInfo!.htmlUrl, 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.0.2');
      expect(androidRes.updateInfo!.assetUrl, 'https://github.com/cherryblossomdrop/ZakoViewer/releases/download/v3.0.2/ZakoViewer-3.0.2-arm64-v8a-release.apk');
      expect(androidRes.updateInfo!.releaseNotes, contains('限流降级通道'));
      expect(logs.any((l) => l.contains('fallback=web_redirect')), isTrue);

      final winRes = await AppUpdateService(
        dio: Dio()..httpClientAdapter = newerAdapter,
        targetPlatform: TargetPlatform.windows,
      ).checkForUpdate(currentVersion: '3.0.1');
      expect(winRes.updateInfo!.assetUrl, 'https://github.com/cherryblossomdrop/ZakoViewer/releases/download/v3.0.2/ZakoViewer-3.0.2-windows-x86_64-release-portable.zip');

      final sameVerAdapter = _MockAdapter((opts) async {
        if (opts.path.contains('api.github.com')) {
          return _jsonResponse({'message': 'too many'}, statusCode: 429);
        }
        return ResponseBody.fromString('', 302, headers: {'location': ['https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.0.1']});
      });
      final sameRes = await AppUpdateService(dio: Dio()..httpClientAdapter = sameVerAdapter).checkForUpdate(currentVersion: '3.0.1');
      expect(sameRes.status, AppUpdateCheckStatus.upToDate);
      expect(sameRes.errorMessage, isNull);
    });

    test('reports rate limit only when both API and fallback fail, and reuses ETag cache on 304', () async {
      final failRes = await AppUpdateService(
        dio: Dio()..httpClientAdapter = _MockAdapter((_) async => _jsonResponse({'message': 'blocked'}, statusCode: 403)),
      ).checkForUpdate(currentVersion: '3.0.1');
      expect(failRes.status, AppUpdateCheckStatus.error);
      expect(failRes.errorMessage, '检查更新请求受限，请稍后再试');

      var calls = 0;
      String? sentIfNoneMatch;
      final etagAdapter = _MockAdapter((opts) async {
        calls++;
        sentIfNoneMatch = opts.headers['If-None-Match']?.toString();
        if (calls == 1) {
          return _jsonResponse(
            {'tag_name': 'v3.0.9', 'draft': false, 'prerelease': false, 'body': 'cached notes', 'html_url': 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.0.9'},
            headers: const {'etag': ['"etag-v309"']},
          );
        }
        return ResponseBody.fromString('', 304);
      });
      final etagSvc = AppUpdateService(dio: Dio()..httpClientAdapter = etagAdapter);
      expect((await etagSvc.checkForUpdate(currentVersion: '3.0.1')).status, AppUpdateCheckStatus.updateAvailable);
      final second = await etagSvc.checkForUpdate(currentVersion: '3.0.1');
      expect(second.status, AppUpdateCheckStatus.updateAvailable);
      expect(second.updateInfo!.version, '3.0.9');
      expect(sentIfNoneMatch, '"etag-v309"');
    });
  });
}
