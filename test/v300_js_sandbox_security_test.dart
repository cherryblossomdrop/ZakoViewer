import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

Uint8List _pluginBytes(
  String body, {
  String id = 'demo.source',
  List<String> allowedDomains = const ['example.com'],
  List<String> permissions = const ['network', 'kvStorage', 'webviewChallenge'],
  String? videoIdPattern = r'^[a-z0-9_-]{3,24}$',
}) {
  final map = <String, Object?>{
    'id': id,
    'name': 'Demo Source',
    'version': '1.0.0',
    'author': 'Zako',
    'description': 'Zero-trust test plugin',
    'contentType': 'video',
    'apiVersion': 1,
    'videoIdPattern': ?videoIdPattern,
    'allowedDomains': allowedDomains,
    'permissions': permissions,
  };
  return Uint8List.fromList(utf8.encode('/* @zako-manifest ${jsonEncode(map)} */\n$body'));
}

String _aesCbcEncryptBase64(String plain, String key, String iv) {
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()));
  cipher.init(
    true,
    PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
      ParametersWithIV<KeyParameter>(
        KeyParameter(Uint8List.fromList(utf8.encode(key))),
        Uint8List.fromList(utf8.encode(iv)),
      ),
      null,
    ),
  );
  return base64Encode(cipher.process(Uint8List.fromList(utf8.encode(plain))));
}

typedef _FakeInvokeHandler =
    Future<String> Function(String method, String argsJson, JsHostRequestDispatcher onHost);

class _FakeExecutor implements JsEngineExecutor {
  _FakeExecutor(this.handler);

  final _FakeInvokeHandler handler;
  late JsHostRequestDispatcher _onHostRequest;

  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {
    _onHostRequest = onHostRequest;
  }

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) => handler(methodName, argsJson, _onHostRequest);

  @override
  Future<void> dispose() async {}
}

void main() {
  group('1. Static Manifest, Lockdown Script & Zero-Execution Gate', () {
    test('parses @zako-manifest and pure JSON without executing JS', () {
      final bytes = _pluginBytes('globalThis.plugin = { ping: () => "ok" };');
      final JsPluginManifest m1 = JsPluginManifestParser.parseFromBytes(bytes);
      expect(m1.id, 'demo.source');
      expect(m1.contentType, JsPluginContentType.video);
      expect(m1.hasPermission(JsPluginPermission.network), isTrue);
      expect(m1.sha256, sha256.convert(bytes).toString());

      final jsonOnly = jsonEncode({
        'id': 'news.feed',
        'name': 'News',
        'version': '1.0.0',
        'author': 'Zako',
        'description': 'Article feed',
        'contentType': 'article',
        'apiVersion': 1,
        'allowedDomains': ['news.example.com.'],
        'permissions': <String>[],
      });
      final m2 = JsPluginManifestParser.parseFromBytes(Uint8List.fromList(utf8.encode(jsonOnly)));
      expect(m2.contentType, JsPluginContentType.article);
      expect(m2.allowedDomains, {'news.example.com'});

      final lockdown = buildJsBootstrapLockdownScript(
        pluginId: m1.id,
        permissions: m1.permissions,
        policy: const JsSandboxPolicy(),
      );
      expect(lockdown, contains('SharedArrayBuffer'));
      expect(lockdown, contains('async function*'));
    });

    test('zero-execution: malicious script never spawns executor & blocks ReDoS', () async {
      var spawnCount = 0;
      JsEngineExecutor makeExecutor() {
        spawnCount++;
        return _FakeExecutor((_, _, _) async => 'null');
      }
      final JsEngineExecutorFactory factory = makeExecutor;
      final runtime = JsSandboxRuntime(executorFactory: factory);
      addTearDown(runtime.disposeAll);

      await expectLater(
        runtime.loadPlugin(_pluginBytes('eval("pwn()");')),
        throwsA(isA<JsSecurityViolationException>()),
      );
      expect(spawnCount, 0);

      for (final pattern in [
        r'(a+)+$',
        r'(.*)*',
        r'(\w+)+',
        r'(a|aa)+',
        r'([a-z]+){2,}',
        r'(a)\1+',
        r'(?<=foo)bar',
        r'.*.*',
        'a' * 129,
      ]) {
        expect(() => validateSafeRegexPattern(pattern), throwsA(isA<JsManifestException>()));
      }
      expect(() => validateSafeRegexPattern(r'^[a-z0-9_-]{3,24}$'), returnsNormally);
    });
  });

  group('2. Static Source Auditor & Anti-Tamper', () {
    test('rejects bytecode, NUL, invalid UTF-8, >512KiB, SHA mismatch, dangerous JS', () {
      final valid = _pluginBytes('globalThis.plugin = {};');
      final JsPluginAuditReport okReport = auditPluginSource(
        valid,
        expectedSha256: sha256.convert(valid).toString(),
      );
      expect(okReport.passed, isTrue);
      final List<JsAuditFinding> infos = okReport.findings;
      expect(infos.any((f) => f.severity == JsAuditSeverity.info), isTrue);
      expect(auditPluginSource(valid, expectedSha256: '0' * 64).passed, isFalse);

      for (final badBytes in [
        Uint8List.fromList([0x02, 0x00, 0x41, 0x42]),
        Uint8List.fromList([0x41, 0x00, 0x42]),
        Uint8List.fromList([0xFF, 0xFE, 0xFD]),
        _pluginBytes('const x = "${'a' * (520 * 1024)}";'),
      ]) {
        expect(auditPluginSource(badBytes).passed, isFalse);
      }

      for (final poison in [
        'eval("1")',
        'new Function("return 1")',
        'import("https://evil.test/x.js")',
        'Atomics.wait',
        'new SharedArrayBuffer(8)',
        'WebAssembly.compile',
        '({}).constructor.constructor("return 1")()',
        'import * as std from "std";',
        "import os from 'os';",
      ]) {
        expect(auditPluginSource(_pluginBytes(poison)).passed, isFalse, reason: poison);
      }

      for (final badDomain in ['*', '*.example.com', '127.0.0.1', 'localhost', 'a.local', 'a.internal', 'intranet']) {
        expect(
          auditPluginSource(_pluginBytes('const a = 1;', allowedDomains: [badDomain])).passed,
          isFalse,
          reason: badDomain,
        );
      }
    });
  });

  group('3. Anti-DNS-Rebinding & SSRF Network Guard', () {
    test('blocks non-conventional IPs and URL parser confusion', () {
      for (final url in const [
        'http://2130706433/',
        'http://0x7f000001/',
        'http://0177.0.0.1/',
        'http://127.1/',
        'http://[::ffff:7f00:1]/',
        'http://0.0.0.0/',
        'http://169.254.169.254/latest/meta-data/',
        'http://100.64.0.1/',
        'http://[fc00::1]/',
        'http://[fe80::1]/',
        'https://198.18.1.54/api',
        'http://198.18.0.1/video.mp4',
        'http://198.19.255.254/api',
        'http://[::ffff:198.18.1.54]/api',
        'http://0xc6120136/',
        'http://3323068726/',
        'https://allowed.com@127.0.0.1/',
        r'https://allowed.com\@127.0.0.1/',
      ]) {
        expect(
          () => JsNetworkGuard.normalizeAndValidateUrl(url),
          throwsA(isA<JsSecurityViolationException>()),
          reason: url,
        );
      }
      for (final literal in const [
        'https://198.18.1.54/api',
        'http://198.18.0.1/video.mp4',
      ]) {
        expect(
          () => sanitizeExternalMediaUrl(literal),
          throwsA(
            isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'UNSAFE_MEDIA_IP'),
          ),
          reason: literal,
        );
      }
      expect(isNonConventionalIpHost('0x7f000001'), isTrue);
      expect(isBlockedIpAddress(InternetAddress('192.168.1.1')), isTrue);
      expect(isBlockedIpAddress(InternetAddress('93.184.216.34')), isFalse);
      expect(isBlockedIpAddress(InternetAddress('198.18.1.54')), isTrue);
      expect(isBlockedIpAddress(InternetAddress('198.19.0.1')), isTrue);
      expect(isBlockedIpAddress(InternetAddress('198.18.1.54'), allowFakeIpRange: true), isFalse);
      expect(isBlockedIpAddress(InternetAddress('198.19.255.254'), allowFakeIpRange: true), isFalse);
      for (final stillBlocked in const [
        '::ffff:198.18.1.54',
        '127.0.0.1',
        '192.168.1.1',
        '10.0.0.1',
        '100.64.0.1',
        '::1',
        'fc00::1',
      ]) {
        expect(
          isBlockedIpAddress(InternetAddress(stillBlocked), allowFakeIpRange: true),
          isTrue,
          reason: stillBlocked,
        );
      }
    });

    test('blocks 307/302 redirect to loopback, DNS rebinding, and >4MiB response', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/ok') {
          req.response
            ..statusCode = 200
            ..headers.set('set-cookie', 'sid=abc123; Path=/')
            ..write('ok');
        } else if (req.uri.path == '/redir-loopback') {
          req.response
            ..statusCode = 307
            ..headers.set('location', 'http://127.0.0.1:${server.port}/secret');
        } else if (req.uri.path == '/huge') {
          req.response.statusCode = 200;
          final chunk = Uint8List(512 * 1024);
          for (var i = 0; i < 10; i++) {
            req.response.add(chunk);
          }
        }
        await req.response.close();
      });

      var lookupCount = 0;
      Future<List<InternetAddress>> rebindLookupFn(String host) async {
        lookupCount++;
        return (host == 'rebind.example.com' && lookupCount >= 2)
            ? [InternetAddress('127.0.0.1')]
            : [InternetAddress('93.184.216.34')];
      }
      Future<ConnectionTask<Socket>> localConnectorFn(
        InternetAddress _,
        int _,
        String _,
        bool _,
      ) => Socket.startConnect(InternetAddress.loopbackIPv4, server.port);

      final JsDnsLookup rebindLookup = rebindLookupFn;
      final JsSocketConnector localConnector = localConnectorFn;

      final guard = JsNetworkGuard(dnsLookup: rebindLookup, socketConnector: localConnector);
      final cookieJar = JsMemoryCookieJar();
      final JsGuardHttpResponse res1 = await guard.send(
        JsGuardHttpRequest(url: 'http://rebind.example.com:${server.port}/ok'),
        allowedDomains: const {'rebind.example.com'},
        cookieJar: cookieJar,
      );
      expect(res1.bodyText, 'ok');

      await expectLater(
        guard.send(
          JsGuardHttpRequest(url: 'http://rebind.example.com:${server.port}/ok'),
          allowedDomains: const {'rebind.example.com'},
          cookieJar: cookieJar,
        ),
        throwsA(isA<JsSecurityViolationException>()),
      );

      final guard2 = JsNetworkGuard(
        dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
        socketConnector: localConnector,
      );
      for (final path in ['/redir-loopback', '/huge']) {
        await expectLater(
          guard2.send(
            JsGuardHttpRequest(url: 'http://allowed.example.com:${server.port}$path'),
            allowedDomains: const {'allowed.example.com'},
          ),
          throwsA(isA<JsSecurityViolationException>()),
        );
      }
    });

    test('allows DNS-resolved TUN Fake-IP (198.18.0.0/15) for domains with SNI while blocking literal/mixed/private', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/redir-fakeip') {
          req.response
            ..statusCode = 302
            ..headers.set('location', 'http://198.18.1.54:${server.port}/evil');
        } else {
          req.response
            ..statusCode = 200
            ..write('fakeip-ok');
        }
        await req.response.close();
      });

      final connects = <({String ip, String sni, bool isHttps})>[];
      var dnsResult = <InternetAddress>[InternetAddress('198.18.1.54')];
      Future<List<InternetAddress>> fakeLookup(String _) async => dnsResult;
      Future<ConnectionTask<Socket>> captureConnector(
        InternetAddress pinned,
        int _,
        String sniHost,
        bool isHttps,
      ) {
        connects.add((ip: pinned.address, sni: sniHost, isHttps: isHttps));
        if (isHttps) {
          return Future<ConnectionTask<Socket>>.error(const FormatException('CAPTURED_SNI_PROBE'));
        }
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      }

      final guard = JsNetworkGuard(dnsLookup: fakeLookup, socketConnector: captureConnector);
      final okRes = await guard.send(
        JsGuardHttpRequest(url: 'http://fakeip.example.com:${server.port}/api'),
        allowedDomains: const {'fakeip.example.com'},
      );
      expect(okRes.bodyText, 'fakeip-ok');
      expect(connects.single, (ip: '198.18.1.54', sni: 'fakeip.example.com', isHttps: false));

      // Verify HTTPS preserves original domain as TLS SNI while pinning 198.18.1.54.
      connects.clear();
      final pinnedHttpsClient = JsNetworkGuard.createPinnedCanonicalClient(
        dnsLookup: fakeLookup,
        socketConnector: captureConnector,
      );
      addTearDown(() => pinnedHttpsClient.close(force: true));
      await expectLater(
        () => pinnedHttpsClient.send(
          method: 'GET',
          uri: Uri.parse('https://fakeip.example.com/api'),
        ),
        throwsA(isA<FormatException>().having((e) => e.message, 'msg', 'CAPTURED_SNI_PROBE')),
      );
      expect(connects.single, (ip: '198.18.1.54', sni: 'fakeip.example.com', isHttps: true));

      // Literal Fake-IP and redirect->literal Fake-IP remain blocked without dialing.
      connects.clear();
      for (final literalUrl in [
        'http://198.18.1.54:${server.port}/api',
        'https://198.18.1.54/api',
      ]) {
        await expectLater(
          guard.send(JsGuardHttpRequest(url: literalUrl)),
          throwsA(isA<JsSecurityViolationException>()),
        );
      }
      await expectLater(
        () => pinnedHttpsClient.send(
          method: 'GET',
          uri: Uri.parse('https://198.18.1.54/api'),
        ),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'DNS_REBINDING_BLOCKED')),
      );
      await expectLater(
        guard.send(
          JsGuardHttpRequest(url: 'http://fakeip.example.com:${server.port}/redir-fakeip'),
          allowedDomains: const {'fakeip.example.com'},
        ),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'UNSAFE_MEDIA_IP')),
      );
      expect(connects.length, 1); // Only the initial /redir-fakeip hop dialed before 302 block.

      // Mixed or real private/loopback/mapped DNS results are rejected as a batch without dialing.
      connects.clear();
      for (final badBatch in [
        [InternetAddress('198.18.1.54'), InternetAddress('127.0.0.1')],
        [InternetAddress('127.0.0.1')],
        [InternetAddress('192.168.1.1')],
        [InternetAddress('10.0.0.1')],
        [InternetAddress('100.64.0.1')],
        [InternetAddress('::1')],
        [InternetAddress('::ffff:198.18.1.54')],
      ]) {
        dnsResult = badBatch;
        await expectLater(
          guard.send(
            JsGuardHttpRequest(url: 'http://fakeip.example.com:${server.port}/api'),
            allowedDomains: const {'fakeip.example.com'},
          ),
          throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'DNS_REBINDING_BLOCKED')),
          reason: 'Should block ${badBatch.map((a) => a.address).join(',')}',
        );
      }
      expect(connects, isEmpty);
    });
  });

  group('4. Output & Media Sanitizers', () {
    test('blocks CVE-2026-123095, M3U8 injection, __proto__, traversal, CRLF, BiDi', () {
      for (final raw in const [
        'https://cdn.example.com/a.mp4\r\n--demuxer=lavf',
        'https://cdn.example.com/a.mp4%0a--script=evil',
        'https://cdn.example.com/a.mp4%0d%00',
        'file:///etc/passwd',
        'content://media/external/video/1',
        'av://lavfi:testsrc',
        'edl://%0%test',
        'lavfi://sine',
        'concat:http://a.com/1|http://a.com/2',
        'subfile://test',
        'pipe://0',
        'fd://1',
        'memory://abc',
        'smb://nas/video.mp4',
        'ftp://example.com/a.mp4',
        'data:text/plain,hi',
        'javascript:alert(1)',
        r'\\fileserver\share\movie.mp4',
      ]) {
        expect(() => JsOutputSanitizer.sanitizeExternalMediaUrl(raw), throwsA(isA<JsSecurityViolationException>()));
      }
      expect(sanitizeExternalMediaUrl('https://cdn.example.com/play.m3u8').host, 'cdn.example.com');

      final base = Uri.parse('https://cdn.example.com/hls/index.m3u8');
      expect(
        sanitizePlaylistSubUrls('#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\nseg1.ts\n', base).length,
        2,
      );
      for (final badM3u8 in [
        '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="file:///etc/passwd"\nseg1.ts\n',
        '#EXTM3U\nhttp://127.0.0.1/secret.ts\n',
      ]) {
        expect(() => sanitizePlaylistSubUrls(badM3u8, base), throwsA(isA<JsSecurityViolationException>()));
      }

      final clean = sanitizeJsonPayload(
        '{"ok":1,"__proto__":{"p":true},"nested":{"constructor":"x","prototype":"y","v":2}}',
      ) as Map<String, Object?>;
      expect(clean.containsKey('__proto__'), isFalse);
      expect((clean['nested'] as Map).containsKey('constructor'), isFalse);
      expect((clean['nested'] as Map).containsKey('prototype'), isFalse);
      expect(() => sanitizeJsonPayload('${'[' * 20}1${']' * 20}', maxDepth: 16), throwsA(isA<JsSecurityViolationException>()));

      expect(sanitizeSafeIdentifier('../../etc/passwd'), 'etc_passwd');
      for (final reserved in ['CON', 'nul', 'COM1', 'LPT9.txt']) {
        expect(() => sanitizeSafeIdentifier(reserved), throwsA(isA<JsSecurityViolationException>()));
      }

      expect(() => sanitizeHttpHeaders({'X-Test': 'ok\r\nEvil: 1'}), throwsA(isA<JsSecurityViolationException>()));
      expect(
        sanitizeHttpHeaders({
          'Host': 'evil.com',
          'Transfer-Encoding': 'chunked',
          'Proxy-Authorization': 'Basic x',
          'Connection': 'keep-alive',
          'X-Custom': 'safe',
        }),
        {'X-Custom': 'safe'},
      );
      expect(sanitizeDisplayText('safe\u001B[31mred\u202Egpj.exe'), 'saferedgpj.exe');
      expect(sanitizeLogText('Bearer secret_tok_123\nforged\u2066'), isNot(contains('\n')));
    });
  });

  group('5. Host Quotas, Bridge & Circuit Breaker', () {
    test('normal bridge flow + anti-amplification quotas + 3-strike breaker', () async {
      final logged = <String>[];
      void logCbFn(Object level, String tag, String msg) =>
          logged.add('$level|$tag|$msg');
      final JsPluginLogCallback logCb = logCbFn;
      final JsPluginKvStore kvStore = InMemoryJsPluginKvStore();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response
          ..statusCode = 200
          ..write('<html><body><a href="/v/1">Title</a></body></html>');
        await req.response.close();
      });

      final netGuard = JsNetworkGuard(
        dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
        socketConnector: (_, _, _, _) => Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
      );
      final cipher = _aesCbcEncryptBase64('hello', '1234567890123456', '6543210987654321');
      final cancelToken = RequestCancelToken();

      final runtime = JsSandboxRuntime(
        networkGuard: netGuard,
        kvStore: kvStore,
        onLog: logCb,
        executorFactory: () => _FakeExecutor((method, _, onHost) async {
          switch (method) {
            case 'normal':
              final httpRes = jsonDecode(
                await onHost('http.request', jsonEncode({'url': 'http://example.com:${server.port}/p'})),
              ) as Map<String, dynamic>;
              final text = jsonDecode(
                await onHost('html.select', jsonEncode({'html': httpRes['body'], 'css': 'a'})),
              ) as List<dynamic>;
              final href = jsonDecode(
                await onHost('html.selectAttr', jsonEncode({'html': httpRes['body'], 'css': 'a', 'attr': 'href'})),
              ) as List<dynamic>;
              final plain = jsonDecode(
                await onHost(
                  'crypto.aesDecrypt',
                  jsonEncode({'cipherBase64': cipher, 'key': '1234567890123456', 'iv': '6543210987654321'}),
                ),
              );
              await onHost('kv.set', jsonEncode({'key': 'k1', 'value': 'v1'}));
              final kvVal = jsonDecode(await onHost('kv.get', jsonEncode({'key': 'k1'})));
              await onHost('log', jsonEncode({'level': 'INFO', 'msg': 'done'}));
              return jsonEncode({'title': text.first, 'href': href.first, 'plain': plain, 'kv': kvVal});
            case 'challenge':
              await onHost('challenge.throw', jsonEncode({'url': 'https://example.com/cf'}));
            case 'hugeHtml':
              await onHost('html.select', jsonEncode({'html': 'x' * (2 * 1024 * 1024 + 10), 'css': 'div'}));
            case 'kvOverflow':
              for (var i = 0; i < 10; i++) {
                await onHost('kv.set', jsonEncode({'key': 'k$i', 'value': 'a' * (30 * 1024)}));
              }
            case 'timeout':
              throw const JsExecutionTimeoutException(Duration(milliseconds: 50));
          }
          return 'null';
        }),
      );
      addTearDown(runtime.disposeAll);

      await runtime.loadPlugin(_pluginBytes('// fake'));
      final out = await runtime.invoke('demo.source', 'normal', cancelToken: cancelToken) as Map<String, Object?>;
      expect(out, {'title': 'Title', 'href': '/v/1', 'plain': 'hello', 'kv': 'v1'});
      expect(logged.single, contains('[JsPlugin:demo.source]'));

      await expectLater(runtime.invoke('demo.source', 'challenge'), throwsA(isA<CloudflareChallengeException>()));
      await expectLater(runtime.invoke('demo.source', 'hugeHtml'), throwsA(isA<JsSecurityViolationException>()));
      await expectLater(runtime.invoke('demo.source', 'kvOverflow'), throwsA(isA<JsSecurityViolationException>()));
      expect(runtime.consecutiveFailures('demo.source'), 2);
      await expectLater(runtime.invoke('demo.source', 'timeout'), throwsA(isA<JsExecutionTimeoutException>()));
      expect(runtime.isCircuitOpen('demo.source'), isTrue);
      await expectLater(
        runtime.invoke('demo.source', 'normal'),
        throwsA(isA<JsPluginCircuitOpenException>().having((e) => e.code, 'code', 'PLUGIN_QUARANTINED')),
      );
      expect(logged.any((l) => l.contains('PLUGIN_QUARANTINED')), isTrue);

      // Transient network/cancel/challenge faults x5 must NOT open the circuit.
      final netRt = JsSandboxRuntime(
        networkGuard: netGuard,
        kvStore: kvStore,
        executorFactory: () => _FakeExecutor((method, _, onHost) async {
          if (method == 'cancel') throw createRequestCancelledError(path: 'https://example.com');
          if (method == 'netTimeout') throw createNetworkTimeoutError(timeout: const Duration(seconds: 1));
          if (method == 'cf') await onHost('challenge.throw', jsonEncode({'url': 'https://example.com/cf'}));
          return jsonEncode({'ok': true});
        }),
      );
      addTearDown(netRt.disposeAll);
      await netRt.loadPlugin(_pluginBytes('// net', id: 'net.ok'));
      for (var i = 0; i < 5; i++) {
        await expectLater(netRt.invoke('net.ok', 'cancel'), throwsA(anything));
        await expectLater(netRt.invoke('net.ok', 'netTimeout'), throwsA(anything));
        await expectLater(netRt.invoke('net.ok', 'cf'), throwsA(isA<CloudflareChallengeException>()));
      }
      expect(netRt.isCircuitOpen('net.ok'), isFalse);
      expect(await netRt.invoke('net.ok', 'ok'), {'ok': true});

      final deniedBridge = JsHostBridge(networkGuard: netGuard, kvStore: kvStore);
      final limited = JsPluginManifestParser.parseFromBytes(
        _pluginBytes('// limited', id: 'limited.src', permissions: const []),
      );
      final session = deniedBridge.startCallSession(manifest: limited, cookieJar: JsMemoryCookieJar());
      await expectLater(session.dispatch('kv.get', '{"key":"a"}'), throwsA(isA<JsSecurityViolationException>()));
      await expectLater(
        session.dispatch('challenge.throw', '{"url":"https://example.com/"}'),
        throwsA(isA<JsSecurityViolationException>()),
      );
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('6. Real QuickJS-NG DLL Red-Team Integration', skip: realDllPath.isEmpty, () {
    test('enforces lockdown, 4 hidden ctors, async host bridge, OOM, and timeout isolation', () async {
      final logs = <String>[];
      final runtime = JsSandboxRuntime(
        policy: const JsSandboxPolicy(
          callTimeout: Duration(milliseconds: 300),
          memoryLimitBytes: 24 * 1024 * 1024,
          maxStackBytes: 512 * 1024,
        ),
        onLog: (_, tag, msg) => logs.add('$tag:$msg'),
        executorFactory: QuickJsIsolateExecutor.new,
      );
      addTearDown(runtime.disposeAll);

      final probePlugin = _pluginBytes('''
        globalThis.plugin = {
          async probeSecurity() {
            const names = [
              "ev" + "al",
              "Func" + "tion",
              "Atom" + "ics",
              "SharedArray" + "Buffer",
              "Web" + "Assembly",
              "In" + "tl",
              "sendMessage",
              "setTimeout"
            ];
            const globals = {};
            for (const k of names) {
              globals[k] = typeof globalThis[k];
            }
            const ctorKey = "con" + "structor";
            const samples = [() => {}, async function () {}, function* () {}, async function* () {}];
            const ctorBlocked = [];
            for (const fn of samples) {
              try { fn[ctorKey]("return 1")(); ctorBlocked.push(false); }
              catch (e) { ctorBlocked.push(true); }
            }
            const md5Hex = await host.crypto.md5("zako");
            const picked = await host.html.select("<div><b>OK</b></div>", "b");
            await host.kv.set("token", "v300");
            const kvVal = await host.kv.get("token");
            await host.log("INFO", "qjs-ok");
            return { globals, ctorBlocked, md5Hex, picked, kvVal };
          },
          badToJson() { return { toJSON() { throw new Error("evil-toJSON"); } }; },
          oomBomb() { return new ArrayBuffer(64 * 1024 * 1024).byteLength; },
          spinLoop() {
            const end = Date.now() + 900;
            while (Date.now() < end) {}
            return "escaped";
          }
        };
      ''', id: 'real.qjs');

      await runtime.loadPlugin(probePlugin);
      final res = await runtime.invoke('real.qjs', 'probeSecurity') as Map<String, Object?>;
      expect(res['globals'], {
        'eval': 'undefined',
        'Function': 'undefined',
        'Atomics': 'undefined',
        'SharedArrayBuffer': 'undefined',
        'WebAssembly': 'undefined',
        'Intl': 'undefined',
        'sendMessage': 'undefined',
        'setTimeout': 'undefined',
      });
      expect(res['ctorBlocked'], [true, true, true, true]);
      expect(res['picked'], ['OK']);
      expect(res['kvVal'], 'v300');
      expect(res['md5Hex'], md5.convert(utf8.encode('zako')).toString());
      expect(logs, contains('[JsPlugin:real.qjs]:qjs-ok'));

      await expectLater(runtime.invoke('real.qjs', 'badToJson'), throwsA(isA<JsSandboxException>()));
      await expectLater(
        runtime.invoke('real.qjs', 'oomBomb'),
        throwsA(isA<JsSandboxException>().having((e) => e.message.toLowerCase(), 'msg', contains('out of memory'))),
      );
      await expectLater(runtime.invoke('real.qjs', 'spinLoop'), throwsA(isA<JsExecutionTimeoutException>()));
    });
  });
}
