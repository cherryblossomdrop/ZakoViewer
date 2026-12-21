import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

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

Uint8List _buildSpoofedTs({int preambleBytes = 12, int packets = 4}) {
  final out = BytesBuilder(copy: false)
    ..add([0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(preambleBytes - 4, 0xAA)]);
  for (var p = 0; p < packets; p++) {
    final pkt = Uint8List(188)
      ..[0] = 0x47
      ..[1] = 0x40
      ..[2] = p & 0xFF
      ..[3] = 0x10
      ..fillRange(4, 188, (p + 1) * 17 & 0xFF);
    out.add(pkt);
  }
  return out.takeBytes();
}

Uint8List _buildPluginBytes({
  required String id,
  String version = '1.0.0',
  String? minHostVersion,
  bool includeMinHostField = true,
  String contentType = 'video',
}) {
  final manifest = <String, Object?>{
    'id': id,
    'name': 'Demo $id',
    'version': version,
    'author': 'Tester',
    'description': 'Test plugin for minHostVersion',
    'contentType': contentType,
    'apiVersion': 1,
    if (includeMinHostField && minHostVersion != null)
      'minHostVersion': minHostVersion,
    'allowedDomains': ['example.com'],
    'permissions': ['network'],
  };
  final exports = contentType == 'video'
      ? '{ getRecommend: async () => [], getVideoLists: async () => [], getVideoDetail: async () => null, searchVideos: async () => [] }'
      : '{ getCategories: async () => [], getArticles: async () => [], getArticleDetail: async () => null }';
  return Uint8List.fromList(
    utf8.encode(
      '/* @zako-manifest ${jsonEncode(manifest)} */\n'
      '(function () { "use strict"; globalThis.plugin = $exports; })();\n',
    ),
  );
}

class _StubJsExecutor implements JsEngineExecutor {
  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {}

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) async {
    if (methodName == '__zakoInspectExports') {
      return jsonEncode(const [
        'getRecommend',
        'getVideoLists',
        'getVideoDetail',
        'searchVideos',
      ]);
    }
    return 'null';
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  group('1. libmpv reconnect_at_eof & LocalStreamProxy Range/Content-Length', () {
    test('disables reconnect_at_eof everywhere and disables HTTP reconnect on local proxy', () {
      final base = MediaKitPlayerKernel.buildLowLatencyProperties();
      final remote = MediaKitPlayerKernel.buildProtocolProperties(
        isLocalFile: false,
      );
      final localProxy = MediaKitPlayerKernel.buildProtocolProperties(
        isLocalFile: false,
        isLocalProxy: true,
      );
      final localFile = MediaKitPlayerKernel.buildProtocolProperties(
        isLocalFile: true,
      );

      for (final props in [base, remote, localProxy]) {
        for (final key in const ['stream-lavf-o', 'demuxer-lavf-o']) {
          final val = props[key]!;
          expect(val, isNot(contains('reconnect_at_eof=1')));
          expect(val, contains('reconnect_at_eof=0'));
          for (final item in _splitLavfOptions(val)) {
            final eq = item.indexOf('=');
            expect(eq, greaterThan(0), reason: 'Invalid $key entry: $item');
            expect(eq, lessThan(item.length - 1), reason: 'Empty $key value: $item');
          }
        }
      }

      expect(localProxy['stream-lavf-o'], contains('reconnect=0'));
      expect(localProxy['stream-lavf-o'], contains('reconnect_streamed=0'));
      expect(localProxy['demuxer-lavf-o'], contains('reconnect=0'));
      expect(localProxy['demuxer-lavf-o'], contains('reconnect_streamed=0'));
      expect(localFile['stream-lavf-o'], 'protocol_whitelist=file');
      expect(localFile['demuxer-lavf-o'], 'protocol_whitelist=file');
    });

    test('HLS proxy sets exact stripped Content-Length, returns 416 on EOF Range, 206 on slice Range, and retries truncated upstream', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final rawTs = _buildSpoofedTs(preambleBytes: 12, packets: 4); // 764 raw -> 752 stripped
      final expectedClean = rawTs.sublist(12);
      var flakyHits = 0;

      server.listen((req) async {
        final p = req.uri.path;
        if (p == '/hls/master.m3u8') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nflaky.ts\n#EXTINF:4.0,\nbad.ts\n');
          await req.response.close();
          return;
        }
        if (p == '/hls/seg0.ts') {
          // Deliberately ignore Range header and always send 200 full spoofed TS.
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'image/png')
            ..contentLength = rawTs.length
            ..add(rawTs);
          await req.response.close();
          return;
        }
        if (p == '/hls/flaky.ts') {
          flakyHits++;
          if (flakyHits == 1) {
            final socket = await req.response.detachSocket(writeHeaders: false);
            socket.add(ascii.encode('HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nContent-Length: ${rawTs.length}\r\nConnection: close\r\n\r\n'));
            socket.add(rawTs.sublist(0, 200));
            await socket.flush();
            await socket.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'video/mp2t')
            ..contentLength = rawTs.length
            ..add(rawTs);
          await req.response.close();
          return;
        }
        if (p == '/hls/bad.ts') {
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.add(ascii.encode('HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nContent-Length: ${rawTs.length}\r\nConnection: close\r\n\r\n'));
          socket.add(rawTs.sublist(0, 100));
          await socket.flush();
          await socket.close();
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

      final masterUri = await proxy.registerSession(
        videoId: 'v_hls_fix',
        cdnUrls: ['http://127.0.0.1:${server.port}/hls/master.m3u8'],
        isHls: true,
      );
      final client = HttpClient();
      addTearDown(client.close);

      final plResp = await (await client.getUrl(masterUri)).close();
      expect(plResp.statusCode, 200);
      final plText = await utf8.decoder.bind(plResp).join();
      final segUris = const LineSplitter()
          .convert(plText)
          .where((l) => l.startsWith('http://127.0.0.1:'))
          .map(Uri.parse)
          .toList();
      expect(segUris.length, 3);

      // 1) Normal GET: exact Content-Length matches stripped bytes (752, not raw 764).
      final fullResp = await (await client.getUrl(segUris[0])).close();
      final fullBytes = await fullResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(fullResp.statusCode, 200);
      expect(fullResp.contentLength, expectedClean.length);
      expect(fullBytes.length, expectedClean.length);
      expect(fullBytes, expectedClean);

      // 2) EOF Range reconnect (upstream ignores Range and returns 200): must return 416.
      final eofReq = await client.getUrl(segUris[0]);
      eofReq.headers.set(HttpHeaders.rangeHeader, 'bytes=${expectedClean.length}-');
      final eofResp = await eofReq.close();
      final eofBytes = await eofResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(eofResp.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      expect(eofResp.headers.value(HttpHeaders.contentRangeHeader), 'bytes */${expectedClean.length}');
      expect(eofResp.contentLength, 0);
      expect(eofBytes, isEmpty);

      // 3) Valid byte slice Range: returns 206 with exact slice and Content-Range.
      final sliceReq = await client.getUrl(segUris[0]);
      sliceReq.headers.set(HttpHeaders.rangeHeader, 'bytes=188-375');
      final sliceResp = await sliceReq.close();
      final sliceBytes = await sliceResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(sliceResp.statusCode, HttpStatus.partialContent);
      expect(sliceResp.headers.value(HttpHeaders.contentRangeHeader), 'bytes 188-375/${expectedClean.length}');
      expect(sliceResp.contentLength, 188);
      expect(sliceBytes, expectedClean.sublist(188, 376));

      // 4) Truncated upstream on attempt 1 -> retried transparently inside proxy.
      final flakyResp = await (await client.getUrl(segUris[1])).close();
      final flakyBytes = await flakyResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(flakyHits, 2);
      expect(flakyResp.statusCode, 200);
      expect(flakyResp.contentLength, expectedClean.length);
      expect(flakyBytes, expectedClean);

      // 5) Repeatedly truncated upstream -> returns 502 instead of partial 200.
      final badResp = await (await client.getUrl(segUris[2])).close();
      await badResp.drain<void>();
      expect(badResp.statusCode, HttpStatus.badGateway);
    });

    test('direct /stream proxy rejects out-of-bounds Range with 416 and slices 200 into 206', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final payload = Uint8List.fromList(List<int>.generate(512, (i) => i & 0xFF));

      server.listen((req) async {
        // Deliberately ignore Range and respond 200 full body.
        req.response
          ..statusCode = 200
          ..headers.set('content-type', 'video/mp4')
          ..contentLength = payload.length
          ..add(payload);
        await req.response.close();
      });

      final dio = Dio();
      final proxy = LocalStreamProxy(dio: dio, allowLoopbackForTest: true);
      addTearDown(() async {
        await proxy.dispose();
        dio.close(force: true);
      });

      final streamUri = await proxy.registerSession(
        videoId: 'v_direct_range',
        cdnUrls: ['http://127.0.0.1:${server.port}/video.mp4'],
      );
      final client = HttpClient();
      addTearDown(client.close);

      final eofReq = await client.getUrl(streamUri);
      eofReq.headers.set(HttpHeaders.rangeHeader, 'bytes=512-');
      final eofResp = await eofReq.close();
      final eofBody = await eofResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(eofResp.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      expect(eofResp.headers.value(HttpHeaders.contentRangeHeader), 'bytes */512');
      expect(eofBody, isEmpty);

      final sliceReq = await client.getUrl(streamUri);
      sliceReq.headers.set(HttpHeaders.rangeHeader, 'bytes=100-199');
      final sliceResp = await sliceReq.close();
      final sliceBody = await sliceResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(sliceResp.statusCode, HttpStatus.partialContent);
      expect(sliceResp.headers.value(HttpHeaders.contentRangeHeader), 'bytes 100-199/512');
      expect(sliceResp.contentLength, 100);
      expect(sliceBody, payload.sublist(100, 200));
    });
  });

  group('2. CdnProbe round summary probe= label', () {
    test('reports probe=segment when real HLS segment is probed even if another line failed at manifest stage', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final segBytes = List<int>.filled(32 * 1024, 0x47);

      server.listen((req) async {
        if (req.uri.path == '/ok/media.m3u8') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXTINF:4.0,\nchunk.ts\n');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/ok/chunk.ts') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'video/mp2t')
            ..add(segBytes);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final logs = <String>[];
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final router = CdnSmartRouter(
        speedTester: CdnSpeedTester(
          dio: dio,
          allowLoopbackForTest: true,
          onDiagnostic: (_, _, msg) => logs.add(msg),
        ),
      );

      final winner = await router.autoSelectFastestNode(
        [
          'http://127.0.0.1:${server.port}/ok/media.m3u8',
          'http://127.0.0.1:${server.port}/missing/master.m3u8',
        ],
        names: const ['分片成功线', '清单失败线'],
      );
      expect(winner.testSuccess, isTrue);
      expect(winner.probeKind, 'segment');
      expect(logs.last, contains('probe=segment'));

      final mixedSummary = formatCdnProbeRoundSummary(
        mode: 'embed',
        nodes: [
          winner,
          const CdnNode(
            index: 1,
            name: '解析失败线',
            url: 'https://embed.example.com/e',
            probeKind: 'manifest',
            errorType: 'embed_resolve_empty',
          ),
        ],
        selected: winner,
        reason: 'highest_throughput',
      );
      expect(mixedSummary, contains('probe=segment'));
    });

    test('still reports probe=manifest or probe=manifest_only when no real segment bytes were fetched', () {
      final manifestOnly = formatCdnProbeRoundSummary(
        mode: 'full',
        nodes: const [
          CdnNode(
            index: 0,
            name: '仅清单',
            url: 'https://a.example.com/m.m3u8',
            probeKind: 'manifest_only',
            errorType: 'HttpStatus(404)',
          ),
        ],
        selected: null,
        reason: 'all_failed_fallback_first',
      );
      expect(manifestOnly, contains('probe=manifest_only'));

      final manifestOnlyHit = formatCdnProbeRoundSummary(
        mode: 'full',
        nodes: const [
          CdnNode(
            index: 0,
            name: '清单成功',
            url: 'https://a.example.com/m.m3u8',
            probeKind: 'manifest',
            testSuccess: true,
            probedBytes: 1024,
          ),
          CdnNode(
            index: 1,
            name: '分片403',
            url: 'https://b.example.com/s.ts',
            probeKind: 'segment',
            statusCode: 403,
            probedBytes: 0,
          ),
        ],
        selected: null,
        reason: 'highest_throughput',
      );
      expect(manifestOnlyHit, contains('probe=manifest'));
    });
  });

  group('3. Optional manifest minHostVersion compatibility gate', () {
    test('parses omitted, valid, and rejects malformed minHostVersion in manifest and record JSON', () {
      final oldManifest = JsPluginManifestParser.parseFromBytes(
        _buildPluginBytes(id: 'legacy_v1', includeMinHostField: false),
      );
      expect(oldManifest.minHostVersion, isNull);

      final prefixed = JsPluginManifestParser.parseFromBytes(
        _buildPluginBytes(id: 'min_v31', minHostVersion: 'v3.1.0'),
      );
      expect(prefixed.minHostVersion, '3.1.0');

      expect(
        () => JsPluginManifestParser.parseFromBytes(
          _buildPluginBytes(id: 'bad_min', minHostVersion: 'not-a-semver'),
        ),
        throwsA(isA<JsManifestException>()),
      );

      final rec = JsPluginRecord(
        manifest: prefixed,
        filePath: '',
        sha256: prefixed.sha256,
        enabled: true,
        isBundledDefault: false,
        installedAtMs: 1,
        updatedAtMs: 1,
      );
      final roundTrip = JsPluginRecord.fromJson(rec.toJson());
      expect(roundTrip?.manifest.minHostVersion, '3.1.0');
    });

    test('JsPluginManager allows omitted/equal/lower minHostVersion and rejects higher with HOST_VERSION_TOO_LOW', () async {
      final tmpDir = Directory.systemTemp.createTempSync('zako_min_host_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final container = ProviderContainer(
        overrides: [
          zakoLogSinkProvider.overrideWithValue(InMemoryLogSink(initial: const [])),
          storagePathsProvider.overrideWithValue(
            AppStoragePaths(
              rootDir: tmpDir.path,
              dbDir: tmpDir.path,
              cacheDir: tmpDir.path,
              logsDir: tmpDir.path,
              configDir: tmpDir.path,
              defaultDownloadsDir: tmpDir.path,
              pluginsDir: tmpDir.path,
            ),
          ),
          jsPluginExecutorFactoryProvider.overrideWithValue(_StubJsExecutor.new),
          jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => null),
        ],
      );
      addTearDown(container.dispose);

      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();

      // 1) Omitted minHostVersion (legacy plugin) -> allowed.
      final legacyPreview = await manager.prepareInstall(
        _buildPluginBytes(id: 'demo_compat', version: '1.0.0', includeMinHostField: false),
      );
      await manager.commitInstall(legacyPreview);

      // 2) Equal minHostVersion == kAppVersionName (3.1.0) -> allowed.
      final equalPreview = await manager.prepareInstall(
        _buildPluginBytes(id: 'demo_compat', version: '1.1.0', minHostVersion: kAppVersionName),
      );
      await manager.commitInstall(equalPreview);

      // 3) Lower minHostVersion -> allowed.
      final lowerPreview = await manager.prepareInstall(
        _buildPluginBytes(id: 'demo_compat', version: '1.2.0', minHostVersion: '3.0.0'),
      );
      await manager.commitInstall(lowerPreview);

      // 4) Higher minHostVersion on update -> rejected with HOST_VERSION_TOO_LOW.
      final parts = kAppVersionName.split('.').map(int.parse).toList();
      final nextPatchVersion = '${parts[0]}.${parts[1]}.${parts[2] + 1}';
      await expectLater(
        manager.prepareInstall(
          _buildPluginBytes(id: 'demo_compat', version: '1.3.0', minHostVersion: nextPatchVersion),
        ),
        throwsA(
          isA<JsSecurityViolationException>()
              .having((e) => e.code, 'code', 'HOST_VERSION_TOO_LOW')
              .having((e) => e.message, 'message', contains('v$nextPatchVersion')),
        ),
      );

      // 5) Higher minHostVersion on fresh install -> rejected with HOST_VERSION_TOO_LOW.
      await expectLater(
        manager.prepareInstall(
          _buildPluginBytes(id: 'demo_future', version: '1.0.0', minHostVersion: '4.0.0'),
        ),
        throwsA(
          isA<JsSecurityViolationException>()
              .having((e) => e.code, 'code', 'HOST_VERSION_TOO_LOW')
              .having((e) => e.message, 'message', contains('v4.0.0')),
        ),
      );
    });
  });
}
