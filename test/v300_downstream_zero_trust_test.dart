import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

JsDnsLookup _publicDnsFor(String host, {String ip = '93.184.216.34'}) =>
    (String query) async {
      if (query == host) return [InternetAddress(ip)];
      return [InternetAddress('93.184.216.34')];
    };

JsSocketConnector _connectToLocalPort(int port) =>
    (InternetAddress pinned, int _, String sniHost, bool isHttps) =>
        Socket.startConnect(InternetAddress.loopbackIPv4, port);

Uint8List _validJpeg([int totalLen = 64]) => Uint8List.fromList([
  0xFF, 0xD8, 0xFF, 0xE0,
  ...List.filled(totalLen > 4 ? totalLen - 4 : 0, 0x42),
]);

Uint8List _validPng([int totalLen = 64]) => Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  ...List.filled(totalLen > 8 ? totalLen - 8 : 0, 0x11),
]);

void main() {
  group('1. Player (libmpv) & LocalStreamProxy Zero-Trust', () {
    test('blocks injection, dangerous schemes, UNC paths, private IPs, and CRLF headers', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_zt_player_');
      addTearDown(() => tempDir.delete(recursive: true));
      final offlineMp4 = File(path.join(tempDir.path, 'offline_ok.mp4'))
        ..writeAsBytesSync(List<int>.filled(1024, 1));

      const badTargets = <String>[
        'https://cdn.example.com/a.mp4\r\nX-Injected: 1',
        'https://cdn.example.com/a.mp4%0afoo',
        'https://cdn.example.com/a.mp4\u0000',
        'file:///etc/passwd',
        'av://lavfi:testsrc',
        'edl://%12%file:///etc/passwd',
        'lavfi://sine=frequency=1000',
        'concat:http://a|file:///etc/passwd',
        'subfile,,start,0,end,100,,:/etc/passwd',
        'pipe:0',
        'smb://192.168.1.2/share/v.mp4',
        r'\\192.168.1.2\share\v.mp4',
        'http://127.0.0.1:8080/v.mp4',
        'https://192.168.1.1/v.mp4',
        'http://127.0.0.1:59999/stream/fake?token=untrusted',
      ];
      for (final target in badTargets) {
        expect(
          () => MediaKitPlayerKernel.sanitizeOpenRequest(target),
          throwsA(isA<JsSecurityViolationException>()),
          reason: 'Should block $target',
        );
      }

      expect(
        () => MediaKitPlayerKernel.sanitizeOpenRequest(
          'https://cdn.example.com/video.mp4',
          headers: const {'Referer': 'https://a.com\r\nEvil: 1'},
        ),
        throwsA(isA<JsSecurityViolationException>()),
      );

      final remoteProps = MediaKitPlayerKernel.buildProtocolProperties(isLocalFile: false);
      expect(remoteProps['stream-lavf-o'], contains('protocol_whitelist=[http,https,tcp,tls,crypto]'));
      expect(remoteProps['demuxer-lavf-o'], contains('allowed_extensions=ALL'));
      expect(remoteProps['demuxer-lavf-o'], contains('protocol_whitelist=[http,https,tcp,tls,crypto]'));
      expect(remoteProps['stream-lavf-o'], isNot(contains('file')));
      expect(remoteProps['stream-lavf-o'], isNot(contains('lavfi')));

      final localTarget = MediaKitPlayerKernel.sanitizeOpenRequest(offlineMp4.path);
      expect(localTarget.isLocalFile, isTrue);
      expect(localTarget.target, offlineMp4.path);
      final localProps = MediaKitPlayerKernel.buildProtocolProperties(isLocalFile: true);
      expect(localProps['stream-lavf-o'], 'protocol_whitelist=file');

      final coordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => CompletedDownloadsIndex(const {}),
        readSettings: () => const AppSettingsState(defaultEngine: 'libmpv'),
        readCdnRouter: () => CdnSmartRouter(speedTester: CdnSpeedTester(dio: Dio())),
        readStreamProxy: () => LocalStreamProxy(dio: Dio()),
      );
      final localResolved = await coordinator.resolve(
        videoId: 'v_local',
        localPath: offlineMp4.path,
      );
      expect(localResolved?.isLocalFile, isTrue);
      expect(localResolved?.uriOrPath, offlineMp4.path);

      final evilResolved = await coordinator.resolve(
        videoId: 'v_evil',
        forceOnline: true,
        video: const VideoItem(
          id: 'v_evil', title: 'Evil', barcode: 'E', author: 'A',
          viewsCount: 1, viewsLabel: '1', publishDate: '2026-01-01',
          timestampDaysAgo: 0, duration: '01:00', sizeLabel: '1 MB',
          resolution: '1080P', category: '推荐', tags: [], company: '',
          series: '', isVip: false, posterSeed: 1,
          videoLines: ['file:///etc/passwd', 'http://192.168.1.1/a.mp4', 'concat:x'],
        ),
      );
      expect(evilResolved, isNull);
    });

    test('LocalStreamProxy blocks SSRF, redirect->loopback, and DNS rebinding while trusting own token & test loopback', () async {
      var secretHit = false;
      final secretServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => secretServer.close(force: true));
      secretServer.listen((req) async {
        secretHit = true;
        req.response..statusCode = 200..write('SECRET');
        await req.response.close();
      });

      final redirectServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => redirectServer.close(force: true));
      redirectServer.listen((req) async {
        if (req.uri.path == '/to-loopback') {
          req.response
            ..statusCode = 302
            ..headers.set('Location', 'http://127.0.0.1:${secretServer.port}/secret');
        } else if (req.uri.path == '/to-lan') {
          req.response
            ..statusCode = 302
            ..headers.set('Location', 'http://192.168.1.10/secret');
        } else {
          req.response..statusCode = 200..add(List<int>.filled(64, 9));
        }
        await req.response.close();
      });

      final failClosedProxy = LocalStreamProxy(
        dio: Dio(),
        dnsLookup: (host) async => host == 'rebind.example.com'
            ? [InternetAddress('127.0.0.1')]
            : [InternetAddress('93.184.216.34')],
        socketConnector: _connectToLocalPort(redirectServer.port),
      );
      addTearDown(failClosedProxy.dispose);

      for (final bad in const ['http://127.0.0.1/a.mp4', 'http://192.168.1.5/a.mp4', 'file:///etc/passwd', 'concat:a']) {
        await expectLater(
          () => failClosedProxy.registerSession(videoId: 'bad', cdnUrls: [bad]),
          throwsA(isA<JsSecurityViolationException>()),
        );
      }

      final client = HttpClient();
      addTearDown(client.close);

      for (final url in [
        'http://cdn.example.com/to-loopback',
        'http://cdn.example.com/to-lan',
        'http://rebind.example.com/v.mp4',
      ]) {
        final uri = await failClosedProxy.registerSession(videoId: 'v_ssrf', cdnUrls: [url]);
        expect(MediaKitPlayerKernel.sanitizeOpenRequest(uri.toString()).kind.name, 'localProxy');
        final req = await client.getUrl(uri);
        final resp = await req.close();
        await resp.drain<void>();
        expect(resp.statusCode, HttpStatus.forbidden, reason: 'Expected 403 for $url');
      }
      expect(secretHit, isFalse);

      final testProxy = LocalStreamProxy(dio: Dio(), allowLoopbackForTest: true);
      addTearDown(testProxy.dispose);
      final okUri = await testProxy.registerSession(
        videoId: 'v_ok',
        cdnUrls: ['http://127.0.0.1:${redirectServer.port}/ok.mp4'],
      );
      final okResp = await (await client.getUrl(okUri)).close();
      final body = await okResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(okResp.statusCode, HttpStatus.ok);
      expect(body.length, 64);
    });
  });

  group('2. MultiNodeDownloader & HlsStreamDownloader Zero-Trust', () {
    test('blocks private IPs, dangerous schemes, redirect->loopback, DNS rebinding, CRLF headers, and unsafe paths', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_zt_dl_');
      addTearDown(() => tempDir.delete(recursive: true));

      var secretHit = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/secret') secretHit = true;
        req.response
          ..statusCode = 302
          ..headers.set('Location', 'http://127.0.0.1:${server.port}/secret');
        await req.response.close();
      });

      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final downloader = MultiNodeDownloader(
        downloadDio: dio,
        dnsLookup: (h) async => h == 'rebind.example.com'
            ? [InternetAddress('127.0.0.1')]
            : [InternetAddress('93.184.216.34')],
        socketConnector: _connectToLocalPort(server.port),
      );
      addTearDown(downloader.cancelAll);

      for (final badUrl in const [
        'http://127.0.0.1/v.mp4',
        'http://192.168.1.10/v.mp4',
        'file:///etc/passwd',
        'concat:http://a|http://b',
        'http://cdn.example.com/redirect',
        'http://rebind.example.com/v.mp4',
      ]) {
        Object? err;
        await downloader.startDownload(
          videoId: 'v_bad',
          title: 'Bad',
          cdnUrls: [badUrl],
          outputFile: File(path.join(tempDir.path, 'ok.mp4')),
          onProgress: (_, _, _, _) {},
          onComplete: (_) => fail('Must not complete $badUrl'),
          onError: (e) => err = e,
        );
        expect(err, isA<JsSecurityViolationException>(), reason: 'Failed for $badUrl');
      }
      expect(secretHit, isFalse);

      // CRLF header injection
      Object? hdrErr;
      await downloader.startDownload(
        videoId: 'v_hdr',
        title: 'Hdr',
        cdnUrls: ['http://cdn.example.com/redirect'],
        headers: const {'Referer': 'https://a.com\r\nInjected: 1'},
        outputFile: File(path.join(tempDir.path, 'ok.mp4')),
        onProgress: (_, _, _, _) {},
        onComplete: (_) => fail('Must reject CRLF headers'),
        onError: (e) => hdrErr = e,
      );
      expect(hdrErr, isA<JsSecurityViolationException>());

      // Path traversal & Windows reserved device names
      for (final badPath in [
        path.join(tempDir.path, '..', 'escape.mp4'),
        path.join(tempDir.path, 'CON'),
        path.join(tempDir.path, 'NUL'),
        path.join(tempDir.path, 'CON.mp4'),
        path.join(tempDir.path, 'LPT1.mp4'),
      ]) {
        expect(
          () => resolveSafeDownloadFile(File(badPath)),
          throwsA(isA<JsSecurityViolationException>()),
          reason: 'Should reject path $badPath',
        );
      }
      expect(
        () => resolveDownloadTargetPath(
          customDownloadDir: tempDir.path,
          cacheDir: tempDir.path,
          fileKey: 'CON',
        ),
        throwsA(isA<JsSecurityViolationException>()),
      );
    });

    test('HlsStreamDownloader rejects poisoned .m3u8 segments, #EXT-X-KEY, and #EXT-X-MAP and cleans temp dir', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_zt_hls_');
      addTearDown(() => tempDir.delete(recursive: true));

      var activePlaylist = '';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response
          ..statusCode = 200
          ..headers.set('content-type', 'application/vnd.apple.mpegurl')
          ..write(activePlaylist);
        await req.response.close();
      });

      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final downloader = MultiNodeDownloader(
        downloadDio: dio,
        dnsLookup: _publicDnsFor('hls.example.com'),
        socketConnector: _connectToLocalPort(server.port),
      );
      addTearDown(downloader.cancelAll);

      const poisonedPlaylists = <String>[
        '#EXTM3U\n#EXTINF:5.0,\nfile:///etc/passwd\n#EXT-X-ENDLIST\n',
        '#EXTM3U\n#EXTINF:5.0,\nconcat:http://a/1.ts|file:///etc/passwd\n#EXT-X-ENDLIST\n',
        '#EXTM3U\n#EXTINF:5.0,\nsubfile:start,0,end,10,/etc/passwd\n#EXT-X-ENDLIST\n',
        '#EXTM3U\n#EXTINF:5.0,\nhttp://192.168.1.1/seg.ts\n#EXT-X-ENDLIST\n',
        '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="http://127.0.0.1/k.key"\n#EXTINF:5.0,\nhttp://hls.example.com/seg.ts\n#EXT-X-ENDLIST\n',
        '#EXTM3U\n#EXT-X-MAP:URI="file:///etc/shadow"\n#EXTINF:5.0,\nhttp://hls.example.com/seg.ts\n#EXT-X-ENDLIST\n',
      ];

      for (var i = 0; i < poisonedPlaylists.length; i++) {
        activePlaylist = poisonedPlaylists[i];
        final outFile = File(path.join(tempDir.path, 'hls_$i.mp4'));
        final tmpDir = resolveHlsTempDirectory(outFile, videoId: 'hls_$i');
        Object? err;
        await downloader.startDownload(
          videoId: 'hls_$i',
          title: 'Poisoned HLS $i',
          cdnUrls: ['http://hls.example.com/list_$i.m3u8'],
          outputFile: outFile,
          onProgress: (_, _, _, _) {},
          onComplete: (_) => fail('Must reject poisoned M3U8 #$i'),
          onError: (e) => err = e,
        );
        expect(err, isA<JsSecurityViolationException>(), reason: 'Playlist #$i');
        expect(tmpDir.existsSync(), isFalse);
      }
    });
  });

  group('3. CoverCacheManager Zero-Trust (SSRF, 8 MiB Cap, Magic Header)', () {
    test('blocks SSRF/redirects, oversized (>8 MiB) streams, and non-image HTML/JSON; allows valid JPEG/PNG', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_zt_cover_');
      addTearDown(() => tempDir.delete(recursive: true));

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        switch (req.uri.path) {
          case '/redirect-lan':
            req.response
              ..statusCode = 302
              ..headers.set('Location', 'http://192.168.1.1/admin');
          case '/huge.jpg':
            req.response.statusCode = 200;
            final jpegHeader = _validJpeg(64 * 1024);
            req.response.add(jpegHeader);
            final chunk = Uint8List.fromList(List.filled(64 * 1024, 0x33));
            for (var i = 0; i < 130; i++) {
              req.response.add(chunk);
            }
          case '/html.jpg':
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'image/jpeg')
              ..write('<html><body>not an image</body></html>');
          case '/json.jpg':
            req.response..statusCode = 200..write('{"secret":true}');
          case '/good.jpg':
            req.response..statusCode = 200..add(_validJpeg(128));
          case '/good.png':
            req.response..statusCode = 200..add(_validPng(128));
        }
        await req.response.close();
      });

      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final mgr = CoverCacheManager(
        cacheDir: tempDir.path,
        coverDio: dio,
        dnsLookup: _publicDnsFor('img.example.com'),
        socketConnector: _connectToLocalPort(server.port),
      );

      expect(await mgr.ensureCoverPersisted('c_lan', 'http://192.168.1.1/a.jpg'), isNull);
      expect(await mgr.ensureCoverPersisted('c_lo', 'http://127.0.0.1/a.jpg'), isNull);
      expect(await mgr.ensureCoverPersisted('c_file', 'file:///etc/passwd'), isNull);
      expect(await mgr.ensureCoverPersisted('c_redir', 'http://img.example.com/redirect-lan'), isNull);
      expect(await mgr.ensureCoverPersisted('c_huge', 'http://img.example.com/huge.jpg'), isNull);
      expect(await mgr.ensureCoverPersisted('c_html', 'http://img.example.com/html.jpg'), isNull);
      expect(await mgr.ensureCoverPersisted('c_json', 'http://img.example.com/json.jpg'), isNull);
      expect(File('${mgr.getCoverFile('c_huge').path}.tmp').existsSync(), isFalse);
      expect(await mgr.computeCacheBytes(), 0);

      final savedJpg = await mgr.ensureCoverPersisted('c_ok_jpg', 'http://img.example.com/good.jpg');
      final savedPng = await mgr.ensureCoverPersisted('c_ok_png', 'http://img.example.com/good.png');
      expect(savedJpg?.existsSync(), isTrue);
      expect(savedPng?.existsSync(), isTrue);
    });
  });

  group('4. CdnSmartRouter Anti-Amplification & Anti-SSRF', () {
    test('filters private/dangerous URLs, caps 30 candidates at 12, and blocks probe 302->127.0.0.1', () async {
      var secretProbeHit = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/secret') {
          secretProbeHit = true;
          req.response..statusCode = 206..add(List<int>.filled(64, 1));
        } else {
          req.response
            ..statusCode = 302
            ..headers.set('Location', 'http://127.0.0.1:${server.port}/secret');
        }
        await req.response.close();
      });

      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final tester = CdnSpeedTester(
        dio: dio,
        dnsLookup: _publicDnsFor('cdn.example.com'),
        socketConnector: _connectToLocalPort(server.port),
      );
      final router = CdnSmartRouter(speedTester: tester);

      final mixedCandidates = <String>[
        'http://127.0.0.1/1.mp4',
        'http://192.168.0.1/2.mp4',
        'http://10.0.0.5/3.mp4',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'http://169.254.169.254/latest/meta-data',
        for (var i = 1; i <= 24; i++) 'https://cdn$i.example.com/video.mp4',
      ];
      router.initializeNodes(mixedCandidates);
      expect(router.nodes.length, CdnSmartRouter.maxCandidateNodes);
      expect(router.nodes.length, 12);
      expect(
        router.nodes.every((n) => n.url.startsWith('https://cdn') && n.url.endsWith('.example.com/video.mp4')),
        isTrue,
      );

      final probeRes = await tester.testSingleNode(0, 'http://cdn.example.com/redirect');
      expect(probeRes.testSuccess, isFalse);
      expect(secretProbeHit, isFalse);
    });
  });

  group('5. WebChallengeNavGuard & CloudflareChallengeException Isolation', () {
    test('propagates manifest.allowedDomains through JsHostBridge and enforces strict HTTPS/domain/cookie lock', () async {
      final manifest = JsPluginManifestParser.parseFromSource(
        '/* @zako-manifest ${jsonEncode({
          'id': 'challenge_src',
          'name': 'ChallengeSource',
          'version': '1.0.0',
          'author': 'TestAuthor',
          'description': 'Challenge test plugin',
          'apiVersion': 1,
          'contentType': 'video',
          'permissions': ['webviewChallenge'],
          'allowedDomains': ['target.example.com', 'cdn.target.example.com'],
        })} */\n',
        sha256: 'a' * 64,
      );
      final bridge = JsHostBridge(
        networkGuard: JsNetworkGuard(),
        kvStore: InMemoryJsPluginKvStore(),
      );
      final session = bridge.startCallSession(
        manifest: manifest,
        cookieJar: JsMemoryCookieJar(),
      );

      await expectLater(
        () => session.dispatch(
          'challenge.throw',
          jsonEncode({'url': 'https://target.example.com/verify'}),
        ),
        throwsA(
          isA<CloudflareChallengeException>()
              .having((e) => e.sourceId, 'sourceId', 'challenge_src')
              .having((e) => e.targetUrl, 'targetUrl', 'https://target.example.com/verify')
              .having((e) => e.allowedDomains, 'allowedDomains', ['cdn.target.example.com', 'target.example.com']),
        ),
      );

      final guard = WebChallengeNavGuard(
        initialUrl: 'https://target.example.com/verify',
        allowedDomains: const ['target.example.com', 'cdn.target.example.com'],
      );
      expect(guard.evaluateInitialUrl('https://target.example.com/verify').allowed, isTrue);
      expect(guard.evaluateInitialUrl('http://target.example.com/verify').allowed, isFalse);

      for (final ok in const [
        'https://target.example.com/login',
        'https://sub.cdn.target.example.com/asset',
        'https://challenges.cloudflare.com/cdn-cgi/challenge-platform/h/b',
        'https://widget.turnstile.cloudflare.com/v0/api.js',
      ]) {
        final WebChallengeNavDecision decision = guard.evaluateNavigation(ok);
        expect(decision.allowed, isTrue, reason: 'Should allow $ok');
      }

      for (final blocked in const [
        'http://target.example.com/downgrade',
        'intent://scan/#Intent;scheme=zxing;end',
        'tel:10086',
        'mailto:attacker@evil.example.com',
        'sms:12345',
        'file:///etc/passwd',
        'content://media/external/file/1',
        'data:text/html,<script>alert(1)</script>',
        'javascript:alert(1)',
        'blob:https://target.example.com/123',
        'https://127.0.0.1/admin',
        'https://192.168.1.1/',
        'https://198.18.1.54/verify',
        'https://evil.example.com/phish',
      ]) {
        final WebChallengeNavDecision decision = guard.evaluateNavigation(blocked);
        expect(decision.allowed, isFalse, reason: 'Should block $blocked');
      }
      expect(guard.evaluateInitialUrl('https://198.18.1.54/verify').allowed, isFalse);

      expect(guard.isCookieOriginAllowed('https://target.example.com/done'), isTrue);
      expect(guard.isCookieOriginAllowed('https://cdn.target.example.com/done'), isTrue);
      expect(guard.isCookieOriginAllowed('https://challenges.cloudflare.com/'), isFalse);
      expect(guard.isCookieOriginAllowed('https://evil.example.com/'), isFalse);

      expect(
        guard.filterAndSanitizeCookieString('cf_clearance=ok123; Path=/; HttpOnly; __cf_bm=bm456'),
        'cf_clearance=ok123; __cf_bm=bm456',
      );
      expect(
        guard.filterAndSanitizeCookieString('cf_clearance=bad\r\nX-Evil: 1'),
        isEmpty,
      );
    });
  });

  group('6. TUN Fake-IP (198.18.0.0/15) Across Downstream Channels', () {
    test('allows DNS-resolved 198.18.1.54 across proxy/downloader/HLS/cover/CDN while blocking literal & mixed/private', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_zt_fakeip_');
      addTearDown(() => tempDir.delete(recursive: true));

      final mp4Bytes = Uint8List.fromList([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, ...List.filled(40 * 1024, 0x22)]);
      final tsBytes = Uint8List.fromList([0x47, 0x40, 0x00, 0x10, ...List.filled(40 * 1024, 0x33)]);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        switch (req.uri.path) {
          case '/v.mp4':
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.set('content-type', 'video/mp4')
              ..headers.set('accept-ranges', 'bytes')
              ..contentLength = mp4Bytes.length;
            if (req.method != 'HEAD') req.response.add(mp4Bytes);
          case '/list.m3u8':
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.set('content-type', 'application/vnd.apple.mpegurl')
              ..write('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:5.0,\nhttp://hls.example.com/seg0.ts\n#EXT-X-ENDLIST\n');
          case '/seg0.ts':
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.set('content-type', 'video/mp2t')
              ..contentLength = tsBytes.length
              ..add(tsBytes);
          case '/cover.jpg':
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.set('content-type', 'image/jpeg')
              ..add(_validJpeg(128));
          case '/probe.mp4':
            req.response
              ..statusCode = HttpStatus.partialContent
              ..headers.set('content-type', 'video/mp4')
              ..add(List<int>.filled(1024, 7));
        }
        await req.response.close();
      });

      final dialed = <({String ip, String sni})>[];
      var dnsResult = <InternetAddress>[InternetAddress('198.18.1.54')];
      Future<List<InternetAddress>> dnsFn(String _) async => dnsResult;
      Future<ConnectionTask<Socket>> connFn(InternetAddress pinned, int _, String sni, bool _) {
        dialed.add((ip: pinned.address, sni: sni));
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      }

      // 1. Literal 198.18.x.x URLs remain unconditionally blocked at entrypoints.
      expect(() => MediaKitPlayerKernel.sanitizeOpenRequest('http://198.18.0.1/v.mp4'), throwsA(isA<JsSecurityViolationException>()));
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final proxy = LocalStreamProxy(dio: dio, dnsLookup: dnsFn, socketConnector: connFn);
      final downloader = MultiNodeDownloader(downloadDio: dio, dnsLookup: dnsFn, socketConnector: connFn);
      final coverMgr = CoverCacheManager(cacheDir: tempDir.path, coverDio: dio, dnsLookup: dnsFn, socketConnector: connFn);
      final tester = CdnSpeedTester(dio: dio, dnsLookup: dnsFn, socketConnector: connFn);
      final router = CdnSmartRouter(speedTester: tester);
      addTearDown(proxy.dispose);
      addTearDown(downloader.cancelAll);

      await expectLater(() => proxy.registerSession(videoId: 'lit', cdnUrls: ['http://198.18.0.1/v.mp4']), throwsA(isA<JsSecurityViolationException>()));
      expect(await coverMgr.ensureCoverPersisted('lit_c', 'https://198.18.1.54/cover.jpg'), isNull);
      router.initializeNodes(const ['http://198.18.0.1/v.mp4', 'https://198.18.1.54/v.mp4']);
      expect(router.nodes, isEmpty);

      // 2. Domain DNS -> 198.18.1.54 succeeds across all 5 channels & preserves domain SNI.
      final httpClient = HttpClient();
      addTearDown(() => httpClient.close(force: true));
      final proxyUri = await proxy.registerSession(videoId: 'ok_p', cdnUrls: ['http://stream.example.com/v.mp4']);
      final proxyResp = await (await httpClient.getUrl(proxyUri)).close();
      await proxyResp.drain<void>();
      expect(proxyResp.statusCode, HttpStatus.ok);

      final mp4Out = File(path.join(tempDir.path, 'fakeip_direct.mp4'));
      Object? dlErr;
      await downloader.startDownload(
        videoId: 'ok_mp4', title: 'OK', cdnUrls: ['http://dl.example.com/v.mp4'], outputFile: mp4Out,
        onProgress: (_, _, _, _) {}, onComplete: (_) {}, onError: (e) => dlErr = e,
      );
      expect(dlErr, isNull);
      expect(mp4Out.existsSync(), isTrue);

      final hlsOut = File(path.join(tempDir.path, 'fakeip_hls.mp4'));
      Object? hlsErr;
      await downloader.startDownload(
        videoId: 'ok_hls', title: 'HLS', cdnUrls: ['http://hls.example.com/list.m3u8'], outputFile: hlsOut,
        onProgress: (_, _, _, _) {}, onComplete: (_) {}, onError: (e) => hlsErr = e,
      );
      expect(hlsErr, isNull);
      expect(hlsOut.existsSync(), isTrue);

      final coverFile = await coverMgr.ensureCoverPersisted('ok_c', 'http://img.example.com/cover.jpg');
      expect(coverFile?.existsSync(), isTrue);
      final probeRes = await tester.testSingleNode(0, 'http://cdn.example.com/probe.mp4');
      expect(probeRes.testSuccess, isTrue);
      expect(dialed.every((d) => d.ip == '198.18.1.54'), isTrue);
      expect(dialed.map((d) => d.sni), containsAll(['stream.example.com', 'dl.example.com', 'hls.example.com', 'img.example.com', 'cdn.example.com']));

      // 3. Mixed [198.18.1.54, 127.0.0.1] and real private/loopback DNS answers stay blocked without dialing.
      dialed.clear();
      final badBatches = [
        [InternetAddress('198.18.1.54'), InternetAddress('127.0.0.1')],
        [InternetAddress('127.0.0.1')],
        [InternetAddress('192.168.1.1')],
        [InternetAddress('10.0.0.1')],
        [InternetAddress('100.64.0.1')],
        [InternetAddress('::1')],
      ];
      for (var i = 0; i < badBatches.length; i++) {
        dnsResult = badBatches[i];
        final badProxyUri = await proxy.registerSession(
          videoId: 'bad_p_$i',
          cdnUrls: ['http://bad-stream-$i.example.com/v.mp4'],
        );
        final badProxyResp = await (await httpClient.getUrl(badProxyUri)).close();
        await badProxyResp.drain<void>();
        expect(badProxyResp.statusCode, HttpStatus.forbidden);

        Object? badDlErr;
        await downloader.startDownload(
          videoId: 'bad_dl_$i', title: 'Bad', cdnUrls: ['http://bad-dl-$i.example.com/v.mp4'],
          outputFile: File(path.join(tempDir.path, 'bad_$i.mp4')),
          onProgress: (_, _, _, _) {}, onComplete: (_) => fail('Must block'), onError: (e) => badDlErr = e,
        );
        expect(badDlErr, isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'DNS_REBINDING_BLOCKED'));
        expect(await coverMgr.ensureCoverPersisted('bad_c_$i', 'http://bad-img-$i.example.com/cover.jpg'), isNull);
        expect((await tester.testSingleNode(0, 'http://bad-cdn-$i.example.com/probe.mp4')).testSuccess, isFalse);
      }
      expect(dialed, isEmpty);
    });
  });

  group('Unified Network Proxy Routing & SSRF Defenses (v3.2.0)', () {
    tearDown(NetworkProxyRuntime.resetForTest);

    test('parses valid proxies, rejects bad schemes/ports/CRLF, and redacts passwords', () {
      const defaults = NetworkProxyConfig();
      expect(defaults.mode, NetworkProxyMode.direct);
      expect(defaults.statusPillLabel, '直连');

      final hostPort = NetworkProxyConfig.parseCustomProxyAddress('127.0.0.1:7890');
      expect(hostPort.error, isNull);
      expect(hostPort.config?.hostPort, '127.0.0.1:7890');
      expect(hostPort.config?.httpProxyUrl, 'http://127.0.0.1:7890');

      final withAuth = NetworkProxyConfig.parseCustomProxyAddress(
        'http://alice:s3cr3t@10.0.0.2:8080',
      );
      expect(withAuth.error, isNull);
      expect(withAuth.config?.hasAuth, isTrue);
      expect(withAuth.config?.httpProxyUrl, 'http://10.0.0.2:8080');
      expect(withAuth.config?.httpProxyUrlWithAuth, 'http://alice:s3cr3t@10.0.0.2:8080');
      expect(withAuth.config?.redactedSummary, isNot(contains('s3cr3t')));

      final ipv6 = NetworkProxyConfig.parseCustomProxyAddress('[::1]:7890');
      expect(ipv6.error, isNull);
      expect(ipv6.config?.hostPort, '[::1]:7890');

      for (final bad in [
        '',
        'socks5://127.0.0.1:1080',
        '127.0.0.1:0',
        '127.0.0.1:65536',
        'http://127.0.0.1:7890/path',
        '127.0.0.1:7890\r\nX:1',
        'http://127.0.0.1',
      ]) {
        final res = NetworkProxyConfig.parseCustomProxyAddress(bad);
        expect(res.config, isNull, reason: 'Should reject "$bad"');
        expect(res.error, isNotNull);
      }

      final roundTrip = NetworkProxyConfig.fromJson(withAuth.config!.toJson());
      expect(roundTrip, withAuth.config);
      expect(NetworkProxyConfig.fromJson(const {'mode': 'custom', 'host': '', 'port': 80}).mode, NetworkProxyMode.direct);
    });

    test('permits loopback proxy gateway with auth while blocking private target SSRF', () async {
      final proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxyServer.close(force: true));

      String? capturedAuth;
      String? capturedRequestUri;
      proxyServer.listen((req) async {
        capturedAuth = req.headers.value(HttpHeaders.proxyAuthorizationHeader);
        capturedRequestUri = req.uri.toString();
        req.response.statusCode = HttpStatus.ok;
        req.response.write('proxied-ok');
        await req.response.close();
      });

      final cfg = NetworkProxyConfig.custom(
        host: '127.0.0.1',
        port: proxyServer.port,
        username: 'u1',
        password: 'p1',
      );
      final client = JsNetworkGuard.createPinnedCanonicalClient(proxyConfig: cfg);
      addTearDown(() => client.close(force: true));

      // Public target routes through 127.0.0.1 proxy gateway and sends Proxy-Authorization.
      final resp = await client.send(
        method: 'GET',
        uri: Uri.parse('http://example.com/hello'),
      );
      final body = utf8.decode(
        await resp.stream.fold<List<int>>([], (a, b) => a..addAll(b)),
      );
      expect(resp.statusCode, HttpStatus.ok);
      expect(body, 'proxied-ok');
      expect(capturedRequestUri, contains('example.com/hello'));
      expect(capturedAuth, startsWith('Basic '));

      // Private/cloud-metadata target URLs routed to the proxy MUST be blocked with SSRF_BLOCKED.
      for (final target in [
        'http://10.0.0.1/secret',
        'http://192.168.1.1/router',
        'http://169.254.169.254/latest/meta-data/',
      ]) {
        await expectLater(
          client.send(method: 'GET', uri: Uri.parse(target)),
          throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'SSRF_BLOCKED')),
          reason: 'Should block SSRF target $target even via proxy',
        );
      }
      // Loopback target bypasses proxy and is blocked by direct SSRF/DNS-rebinding guard.
      await expectLater(
        client.send(method: 'GET', uri: Uri.parse('http://[::1]:8080/internal')),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'DNS_REBINDING_BLOCKED')),
      );

      // Loopback targets bypass external proxy completely (preventing LocalStreamProxy deadlock).
      expect(
        NetworkProxyRuntime.resolveDartFindProxy(Uri.parse('http://127.0.0.1:12345/hls/v/master.m3u8'), cfg),
        'DIRECT',
      );
      expect(
        NetworkProxyRuntime.resolveDartFindProxy(Uri.parse('http://localhost:12345/stream/v'), cfg),
        'DIRECT',
      );
      expect(
        NetworkProxyRuntime.resolveDartFindProxy(Uri.parse('http://[::1]:12345/stream/v'), cfg),
        'DIRECT',
      );
      expect(
        NetworkProxyRuntime.resolveDartFindProxy(
          Uri.parse('https://example.com/api'),
          const NetworkProxyConfig.system(),
          environmentOverride: {'https_proxy': 'http://127.0.0.1:7890'},
        ),
        'PROXY 127.0.0.1:7890',
      );
      NetworkProxyRuntime.setPlatformSystemProxy('127.0.0.1:7897');
      expect(
        NetworkProxyRuntime.resolveDartFindProxy(
          Uri.parse('https://example.com/api'),
          const NetworkProxyConfig.system(),
          environmentOverride: const {},
        ),
        'PROXY 127.0.0.1:7897',
      );
    });

    test('libmpv proxy props bypass LocalStreamProxy/offline files and Windows WebView2 args match mode', () {
      const custom = NetworkProxyConfig.custom(host: '127.0.0.1', port: 7890, username: 'a', password: 'b');
      expect(
        MediaKitPlayerKernel.buildProxyProperties(
          isLocalFile: false,
          isLocalProxy: true,
          targetUrl: 'http://127.0.0.1:50000/stream/v1?token=abc',
          proxyConfig: custom,
        )['http-proxy'],
        isEmpty,
      );
      expect(
        MediaKitPlayerKernel.buildProxyProperties(
          isLocalFile: true,
          targetUrl: r'C:\videos\offline.mp4',
          proxyConfig: custom,
        )['http-proxy'],
        isEmpty,
      );
      expect(
        MediaKitPlayerKernel.buildProxyProperties(
          isLocalFile: false,
          isLocalProxy: false,
          targetUrl: 'https://cdn.example.com/live.m3u8',
          proxyConfig: custom,
        )['http-proxy'],
        'http://a:b@127.0.0.1:7890',
      );
      expect(buildWindowsWebViewProxyArgs(const NetworkProxyConfig.direct()), '--no-proxy-server');
      expect(buildWindowsWebViewProxyArgs(const NetworkProxyConfig.system()), isNull);
      expect(
        buildWindowsWebViewProxyArgs(custom),
        '--proxy-server=http://127.0.0.1:7890 --proxy-bypass-list=localhost;127.0.0.1;[::1]',
      );
      expect(isLoopbackProxyBypassHost('127.0.0.2'), isTrue);
      expect(isLoopbackProxyBypassHost('example.com'), isFalse);
    });
  });
}
