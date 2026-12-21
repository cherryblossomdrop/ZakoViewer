import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/src/hls_playlist_parser.dart';
import 'package:zako_viewer/core/download/src/hls_stream_downloader.dart';
import 'package:zako_viewer/core/download/src/download_security_guard.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/js_engine/src/js_host_bridge.dart'
    show JsHostCallSession;
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

Uint8List _manifestPluginBytes(
  String body, {
  String id = 'demo.sdk310',
  List<String> allowedDomains = const ['example.com'],
  List<String> permissions = const [],
}) {
  final manifest = <String, Object?>{
    'id': id,
    'name': 'Demo SDK 3.1',
    'version': '1.0.0',
    'author': 'Zako',
    'description': 'v3.1.0 SDK primitives test plugin',
    'contentType': 'video',
    'apiVersion': 1,
    'videoIdPattern': r'^demo_[0-9]+$',
    'allowedDomains': allowedDomains,
    'permissions': permissions,
  };
  return Uint8List.fromList(
    utf8.encode('/* @zako-manifest ${jsonEncode(manifest)} */\n$body'),
  );
}

String _aesEncryptBase64(
  String plain,
  String key, {
  String iv = '',
  String mode = 'cbc',
  String aad = '',
}) {
  final keyBytes = Uint8List.fromList(utf8.encode(key));
  final plainBytes = Uint8List.fromList(utf8.encode(plain));
  final normMode = mode.toLowerCase();
  if (normMode == 'ecb') {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      ECBBlockCipher(AESEngine()),
    )..init(true, PaddedBlockCipherParameters<KeyParameter, Null>(KeyParameter(keyBytes), null));
    return base64Encode(cipher.process(plainBytes));
  }
  final ivBytes = Uint8List.fromList(utf8.encode(iv));
  if (normMode == 'gcm') {
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        true,
        AEADParameters<KeyParameter>(
          KeyParameter(keyBytes),
          128,
          ivBytes,
          Uint8List.fromList(utf8.encode(aad)),
        ),
      );
    return base64Encode(cipher.process(plainBytes));
  }
  final cipher = PaddedBlockCipherImpl(
    PKCS7Padding(),
    CBCBlockCipher(AESEngine()),
  )..init(
      true,
      PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
        ParametersWithIV<KeyParameter>(KeyParameter(keyBytes), ivBytes),
        null,
      ),
    );
  return base64Encode(cipher.process(plainBytes));
}

Matcher _throwsJsCode(String code) => throwsA(
  isA<JsSecurityViolationException>().having((e) => e.code, 'code', code),
);

JsHostCallSession _newSession({
  JsSandboxPolicy policy = const JsSandboxPolicy(),
}) {
  final manifest = JsPluginManifestParser.parseFromBytes(
    _manifestPluginBytes('// session'),
    policy: policy,
  );
  final bridge = JsHostBridge(
    networkGuard: JsNetworkGuard(policy: policy),
    kvStore: InMemoryJsPluginKvStore(policy: policy),
    policy: policy,
  );
  return bridge.startCallSession(
    manifest: manifest,
    cookieJar: JsMemoryCookieJar(),
  );
}

class _StubVideoSource extends VideoDataSource {
  _StubVideoSource({
    required this.resolver,
    this.probeDio,
  });

  final StreamLineResolver resolver;
  @override
  final Dio? probeDio;
  @override
  bool get supportsQualitySelection => false;

  @override
  String get id => 'stub_hls';
  @override
  String get displayName => 'Stub HLS';
  @override
  StreamLineResolver get streamResolver => resolver;
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('demo_');

  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async =>
      null;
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
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

class _SimpleResolver implements StreamLineResolver {
  _SimpleResolver(this._fn);
  final Future<ResolvedStreamResult?> Function(VideoStreamLine line) _fn;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) =>
      _fn(line);

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;
}

const String _sampleMasterM3u8 = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=854x480,CODECS="avc1.4d401e,mp4a.40.2"
480/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"
https://cdn.example.com/hls/1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2"
../720/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=9000000,RESOLUTION=3840x2160
javascript:alert(1)
''';

const String _sampleMediaM3u8 = '''
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:6
#EXT-X-MAP:URI="init.mp4"
#EXT-X-KEY:METHOD=AES-128,URI="keys/k.bin",IV=0x00000000000000000000000000000001
#EXTINF:5.5,
seg_000.m4s
#EXTINF:6.5,
seg_001.m4s
#EXT-X-KEY:METHOD=NONE
#EXTINF:4.0,
seg_002.m4s
#EXT-X-ENDLIST
''';

void main() {
  group('1. host.codec primitives', () {
    test('base64, base64Url, and hex binary round-trips with padding tolerance', () {
      const text = '你好 ZakoViewer v3.1+102 🚀?a=1&b=2';
      final b64 = JsHostCodec.base64EncodeText(text);
      expect(JsHostCodec.base64DecodeText(b64), text);
      expect(
        JsHostCodec.base64DecodeText(
          ' ${b64.replaceAll('=', '')}\n ',
        ),
        text,
      );

      final b64Url = JsHostCodec.base64UrlEncodeText('>>>???<<<你好');
      expect(b64Url.contains('='), isFalse);
      expect(b64Url.contains('+'), isFalse);
      expect(b64Url.contains('/'), isFalse);
      expect(JsHostCodec.base64UrlDecodeText(b64Url), '>>>???<<<你好');

      // Non-UTF-8 raw binary round-trip: base64 <-> hex
      const rawBytes = <int>[0x00, 0xFF, 0xFE, 0x80, 0x13, 0x37, 0xDE, 0xAD, 0xBE, 0xEF];
      final rawB64 = base64Encode(rawBytes);
      final rawHex = JsHostCodec.base64ToHex(rawB64);
      expect(rawHex, '00fffe801337deadbeef');
      expect(JsHostCodec.hexToBase64('0x$rawHex'), rawB64);
      expect(JsHostCodec.hexToBase64('00 FF FE 80 13 37 DE AD BE EF'), rawB64);

      expect(
        () => JsHostCodec.base64DecodeText('a'),
        _throwsJsCode('CODEC_INVALID_BASE64'),
      );
      expect(
        () => JsHostCodec.hexToBase64('xyz'),
        _throwsJsCode('CODEC_INVALID_HEX'),
      );
    });

    test('decodeHtmlEntities handles named, decimal, hex, invalid code points and keeps tags', () {
      const input =
          '<b>A &amp; B &lt;C&gt; &quot;D&quot; &apos;E&#39; &nbsp;&hellip;&mdash;&ndash;</b> '
          '&#20013;&#x6587; &#x1F600; &#0; &#xD800; &#x9999999; &unknownEntity;';
      final decoded = JsHostCodec.decodeHtmlEntities(input);
      expect(
        decoded,
        '<b>A & B <C> "D" \'E\' \u00A0\u2026\u2014\u2013</b> '
        '中文 😀 &#0; &#xD800; &#x9999999; &unknownEntity;',
      );
    });

    test('parseSetCookies and mergeCookieHeader handle Expires commas and overrides', () {
      const setCookie =
          'sid=abc123; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/; HttpOnly; Secure, '
          'cf_clearance=tok_v2; expires=Thu, 22 Oct 2026 07:28:00 GMT; Domain=.example.com; SameSite=Lax, '
          'theme=dark; Max-Age=3600, old_flag=; Path=/';
      final parsed = JsHostCodec.parseSetCookies(setCookie);
      expect(parsed, {
        'sid': 'abc123',
        'cf_clearance': 'tok_v2',
        'theme': 'dark',
        'old_flag': '',
      });

      final merged = JsHostCodec.mergeCookieHeader(
        'sid=old; keep=1; old_flag=yes',
        setCookie,
      );
      expect(merged, 'sid=abc123; keep=1; cf_clearance=tok_v2; theme=dark');
    });

    test('resolveUrl resolves safely and blocks dangerous schemes', () {
      expect(
        JsHostCodec.resolveUrl('https://cdn.example.com/v/dir/master.m3u8', '../720/index.m3u8'),
        'https://cdn.example.com/v/720/index.m3u8',
      );
      expect(
        JsHostCodec.resolveUrl('https://cdn.example.com/v/master.m3u8', '//edge.example.com/a.m3u8'),
        'https://edge.example.com/a.m3u8',
      );
      expect(
        JsHostCodec.resolveUrl('https://cdn.example.com/', 'javascript:alert(1)'),
        '',
      );
      expect(
        JsHostCodec.resolveUrl('https://cdn.example.com/', 'data:text/html,hi'),
        '',
      );
      expect(
        JsHostCodec.resolveUrl('https://cdn.example.com/', 'file:///etc/passwd'),
        '',
      );
      expect(
        JsHostCodec.resolveUrl('https://cdn.example.com/', r'..\secret'),
        '',
      );
    });

    test('enforces 2 MiB input cap and 200-call quota on host.codec', () async {
      final session = _newSession();
      final oversized = 'a' * (2 * 1024 * 1024 + 1);
      await expectLater(
        session.dispatch('codec.base64Encode', jsonEncode({'text': oversized})),
        _throwsJsCode('JSON_PAYLOAD_TOO_LARGE'),
      );
      final narrowSession = _newSession(
        policy: const JsSandboxPolicy(maxCodecInputBytes: 64),
      );
      await expectLater(
        narrowSession.dispatch(
          'codec.base64Encode',
          jsonEncode({'text': 'a' * 65}),
        ),
        _throwsJsCode('HOST_ARG_TOO_LARGE'),
      );
      for (var i = 0; i < 200; i++) {
        await session.dispatch('codec.base64Encode', '{"text":"ok"}');
      }
      await expectLater(
        session.dispatch('codec.base64Encode', '{"text":"overflow"}'),
        _throwsJsCode('CODEC_QUOTA_EXCEEDED'),
      );
    });
  });

  group('2. host.hls.parseM3u8 primitives', () {
    test('parses Master playlist variants sorted descending and filters unsafe URIs', () {
      final ParsedHlsPlaylist parsed = JsHostHls.parseM3u8(
        _sampleMasterM3u8,
        'https://cdn.example.com/stream/v1/master.m3u8',
        durationSecHint: 80,
      );
      expect(parsed.isMaster, isTrue);
      expect(parsed.segmentCount, 0);
      expect(parsed.firstSegmentUrl, isNull);
      expect(parsed.variants.length, 3);
      expect(parsed.variants.map((v) => v.label).toList(), ['1080P', '720P', '480P']);
      expect(parsed.variants.map((v) => v.bandwidth).toList(), [5000000, 2500000, 1200000]);
      expect(parsed.variants[0].codecs, 'avc1.640028,mp4a.40.2');
      expect(parsed.variants[1].url, 'https://cdn.example.com/stream/720/index.m3u8');
      expect(parsed.variants[2].url, 'https://cdn.example.com/stream/v1/480/index.m3u8');
      // 5,000,000 bps * 80 s / 8 = 50,000,000 bytes
      expect(parsed.estimatedBytes, 50000000);

      final withoutDur = JsHostHls.parseM3u8(
        _sampleMasterM3u8,
        'https://cdn.example.com/stream/v1/master.m3u8',
      );
      expect(withoutDur.estimatedBytes, isNull);
    });

    test('parses Media playlist duration, segments, encryption, initMap, and firstSegmentUrl', () {
      final parsed = JsHostHls.parseM3u8(
        _sampleMediaM3u8,
        'https://cdn.example.com/hls/720/index.m3u8',
      );
      expect(parsed.isMaster, isFalse);
      expect(parsed.variants, isEmpty);
      expect(parsed.segmentCount, 3);
      expect(parsed.totalDurationSec, closeTo(16.0, 0.001));
      expect(parsed.isEncrypted, isTrue);
      expect(parsed.hasInitMap, isTrue);
      expect(parsed.firstSegmentUrl, 'https://cdn.example.com/hls/720/seg_000.m4s');
    });

    test('enforces 2 MiB input cap and 30-call quota on host.hls', () async {
      final session = _newSession();
      final oversized = '#EXTM3U\n${'x' * (2 * 1024 * 1024)}';
      await expectLater(
        session.dispatch(
          'hls.parseM3u8',
          jsonEncode({'content': oversized, 'baseUrl': 'https://cdn.example.com/a.m3u8'}),
        ),
        _throwsJsCode('JSON_PAYLOAD_TOO_LARGE'),
      );
      final narrowSession = _newSession(
        policy: const JsSandboxPolicy(maxHlsInputBytes: 64),
      );
      await expectLater(
        narrowSession.dispatch(
          'hls.parseM3u8',
          jsonEncode({
            'content': '#EXTM3U\n${'x' * 80}',
            'baseUrl': 'https://cdn.example.com/a.m3u8',
          }),
        ),
        _throwsJsCode('HOST_ARG_TOO_LARGE'),
      );
      for (var i = 0; i < 30; i++) {
        await session.dispatch(
          'hls.parseM3u8',
          jsonEncode({'content': '#EXTM3U\n', 'baseUrl': 'https://cdn.example.com/a.m3u8'}),
        );
      }
      await expectLater(
        session.dispatch(
          'hls.parseM3u8',
          jsonEncode({'content': '#EXTM3U\n', 'baseUrl': 'https://cdn.example.com/a.m3u8'}),
        ),
        _throwsJsCode('HLS_QUOTA_EXCEEDED'),
      );
    });
  });

  group('3. host.crypto expanded primitives & v3.0 compatibility', () {
    test('sha256, md5, hmacSha256 (RFC 4231 vector), and randomHex bounds', () async {
      final session = _newSession();
      expect(
        JsHostCrypto.randomHex(8),
        matches(RegExp(r'^[0-9a-f]{16}$')),
      );
      expect(
        jsonDecode(await session.dispatch('crypto.md5', '{"input":"zako"}')),
        md5.convert(utf8.encode('zako')).toString(),
      );
      expect(
        jsonDecode(await session.dispatch('crypto.sha256', '{"input":"zako"}')),
        sha256.convert(utf8.encode('zako')).toString(),
      );
      // RFC 4231 test case 2: key="Jefe", data="what do ya want for nothing?"
      final hmacRes = jsonDecode(
        await session.dispatch(
          'crypto.hmacSha256',
          jsonEncode({'key': 'Jefe', 'message': 'what do ya want for nothing?'}),
        ),
      );
      expect(
        hmacRes,
        '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843',
      );
      final rand16 = jsonDecode(
        await session.dispatch('crypto.randomHex', '{"byteLength":16}'),
      ) as String;
      expect(rand16, matches(RegExp(r'^[0-9a-f]{32}$')));
      await expectLater(
        session.dispatch('crypto.randomHex', '{"byteLength":0}'),
        _throwsJsCode('CRYPTO_INVALID_LENGTH'),
      );
      await expectLater(
        session.dispatch('crypto.randomHex', '{"byteLength":65}'),
        _throwsJsCode('CRYPTO_INVALID_LENGTH'),
      );
    });

    test('aesDecrypt keeps v3.0 cbc/ecb compatibility and supports gcm + hex encodings', () async {
      final session = _newSession();
      const key = '1234567890123456';
      const iv16 = 'abcdefghijklmnop';
      const iv12 = 'abcdefghijkl';
      const secret = 'hello-v310-crypto';

      final cbcB64 = _aesEncryptBase64(secret, key, iv: iv16, mode: 'cbc');
      final ecbB64 = _aesEncryptBase64(secret, key, mode: 'ecb');
      final gcmB64 = _aesEncryptBase64(secret, key, iv: iv12, mode: 'gcm', aad: 'hdr');

      expect(
        jsonDecode(
          await session.dispatch(
            'crypto.aesDecrypt',
            jsonEncode({'cipherBase64': cbcB64, 'key': key, 'iv': iv16, 'mode': 'cbc'}),
          ),
        ),
        secret,
      );
      expect(
        jsonDecode(
          await session.dispatch(
            'crypto.aesDecrypt',
            jsonEncode({'cipherBase64': ecbB64, 'key': key, 'iv': '', 'mode': 'ecb'}),
          ),
        ),
        secret,
      );

      final cipherHex = JsHostCodec.base64ToHex(gcmB64);
      final keyHex = JsHostCodec.bytesToHex(utf8.encode(key));
      final ivHex = JsHostCodec.bytesToHex(utf8.encode(iv12));
      expect(
        jsonDecode(
          await session.dispatch(
            'crypto.aesDecrypt',
            jsonEncode({
              'cipherBase64': cipherHex,
              'key': keyHex,
              'iv': ivHex,
              'mode': 'gcm',
              'options': {
                'cipherEncoding': 'hex',
                'keyEncoding': 'hex',
                'ivEncoding': 'hex',
                'aad': 'hdr',
              },
            }),
          ),
        ),
        secret,
      );

      final tamperedBytes = base64Decode(gcmB64);
      tamperedBytes[tamperedBytes.length - 1] ^= 0xFF;
      await expectLater(
        session.dispatch(
          'crypto.aesDecrypt',
          jsonEncode({
            'cipherBase64': base64Encode(tamperedBytes),
            'key': key,
            'iv': iv12,
            'mode': 'gcm',
            'options': {'aad': 'hdr'},
          }),
        ),
        _throwsJsCode('CRYPTO_AUTH_FAILED'),
      );
    });
  });

  group('4. Host Master M3U8 takeover', () {
    late HttpServer server;
    late String baseUrl;
    final requestedPaths = <String>[];
    final fakeTs = Uint8List.fromList(
      List<int>.generate(188 * 200, (i) => i % 188 == 0 ? 0x47 : (i & 0xFF)),
    );

    setUp(() async {
      requestedPaths.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        requestedPaths.add(req.uri.path);
        switch (req.uri.path) {
          case '/master.m3u8':
            req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
            req.response.write('''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080
$baseUrl/1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
$baseUrl/720/index.m3u8
''');
          case '/1080/index.m3u8':
            req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
            req.response.write('#EXTM3U\n#EXTINF:5.0,\n$baseUrl/1080/seg0.ts\n#EXTINF:5.0,\n$baseUrl/1080/seg1.ts\n#EXT-X-ENDLIST\n');
          case '/720/index.m3u8':
            req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
            req.response.write('#EXTM3U\n#EXTINF:5.0,\n$baseUrl/720/seg0.ts\n#EXTINF:5.0,\n$baseUrl/720/seg1.ts\n#EXT-X-ENDLIST\n');
          case '/720/seg0.ts':
          case '/720/seg1.ts':
          case '/1080/seg0.ts':
          case '/1080/seg1.ts':
            req.response.headers.contentType = ContentType('video', 'mp2t');
            req.response.add(fakeTs);
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('selectVariantForQuality, expandMasterM3u8IfNeeded, and preserve plugin size', () async {
      expect(
        HlsPlaylistParser.selectVariantForQuality(
          '$baseUrl/master.m3u8',
          _sampleMasterM3u8.replaceAll('https://cdn.example.com', baseUrl),
          targetQuality: '720P',
        )?.label,
        '720P',
      );
      expect(
        HlsPlaylistParser.selectVariantForQuality(
          '$baseUrl/master.m3u8',
          _sampleMasterM3u8.replaceAll('https://cdn.example.com', baseUrl),
          targetQuality: '',
        )?.label,
        '1080P',
      );

      final dio = Dio();
      addTearDown(() => dio.close(force: true));

      final expanded = await expandMasterM3u8IfNeeded(
        resolved: ResolvedStreamResult(url: '$baseUrl/master.m3u8'),
        dio: dio,
        durationSeconds: 100,
        allowLoopbackForTest: true,
      );
      expect(expanded.capabilities.supportsQualitySelection, isTrue);
      expect(expanded.capabilities.isHls, isTrue);
      expect(expanded.qualities.map((q) => q.label).toList(), ['自动', '1080P', '720P']);
      // 4,000,000 * 100 / 8 = 50,000,000
      expect(expanded.estimatedBytes, 50000000);
      expect(expanded.qualities[1].estimatedBytes, 50000000);
      expect(expanded.qualities[2].estimatedBytes, 25000000);

      final pluginSized = await expandMasterM3u8IfNeeded(
        resolved: ResolvedStreamResult(url: '$baseUrl/master.m3u8', estimatedBytes: 1234567),
        dio: dio,
        durationSeconds: 100,
        allowLoopbackForTest: true,
      );
      expect(pluginSized.estimatedBytes, 1234567);

      // Media playlist is untouched
      final mediaUntouched = await expandMasterM3u8IfNeeded(
        resolved: ResolvedStreamResult(url: '$baseUrl/720/index.m3u8'),
        dio: dio,
        durationSeconds: 10,
        allowLoopbackForTest: true,
      );
      expect(mediaUntouched.qualities, isEmpty);
      expect(mediaUntouched.estimatedBytes, isNull);

      // Direct MP4 never triggers manifest HTTP request
      final beforeCount = requestedPaths.length;
      final mp4Untouched = await expandMasterM3u8IfNeeded(
        resolved: ResolvedStreamResult(url: '$baseUrl/video.mp4'),
        dio: dio,
        allowLoopbackForTest: true,
      );
      expect(mp4Untouched.url, '$baseUrl/video.mp4');
      expect(requestedPaths.length, beforeCount);
    });

    test('HlsStreamDownloader selects 720P variant and initializes estimate from BANDWIDTH * duration', () async {
      final tmpDir = Directory.systemTemp.createTempSync('zako_hls310_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final dio = Dio();
      addTearDown(() => dio.close(force: true));

      final downloader = HlsStreamDownloader(
        dio: dio,
        minValidBytes: 1024,
        securityGuard: const DownloadSecurityGuard(allowLoopbackForTest: true),
      );
      final reportedTotals = <int>[];
      final outFile = File('${tmpDir.path}/out.mp4');
      final partFile = File('${tmpDir.path}/out.mp4.part');
      final bytes = await downloader.download(
        videoId: 'demo_720',
        playlistUrl: '$baseUrl/master.m3u8',
        outputFile: outFile,
        partFile: partFile,
        headers: const {},
        threadCount: 2,
        cancelToken: CancelToken(),
        isCancelled: () => false,
        targetQuality: '720P',
        onProgress: (_, total, _, _) => reportedTotals.add(total),
      );
      expect(bytes, fakeTs.length * 2);
      expect(requestedPaths, contains('/720/seg0.ts'));
      expect(requestedPaths, isNot(contains('/1080/seg0.ts')));
      // Initial estimate before segments complete: 2,000,000 * 10 / 8 = 2,500,000
      expect(reportedTotals.first, 2500000);
    });

    test('DownloadProbeService and PlaybackSourceCoordinator expand Master M3U8 automatically', () async {
      final dio = Dio();
      addTearDown(() => dio.close(force: true));

      final source = _StubVideoSource(
        probeDio: dio,
        resolver: _SimpleResolver(
          (line) async => ResolvedStreamResult(url: line.url),
        ),
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
          downloadProbeServiceProvider.overrideWith(
            (ref) => DownloadProbeService(ref, allowLoopbackForTest: true),
          ),
        ],
      );
      addTearDown(container.dispose);

      final video = VideoItem(
        id: 'demo_100',
        title: 'Master HLS Demo',
        coverUrl: '',
        barcode: 'DEMO-100',
        author: 'A',
        company: 'C',
        series: 'S',
        viewsCount: 1,
        viewsLabel: '1',
        publishDate: '2026-12-21',
        timestampDaysAgo: 0,
        duration: '00:01:40', // 100s
        sizeLabel: '',
        resolution: '',
        category: 'Demo',
        tags: const [],
        isVip: false,
        posterSeed: 1,
        sourceId: 'stub_hls',
        namedLines: [VideoStreamLine(name: '线路 1', url: '$baseUrl/master.m3u8')],
      );

      final probeSnap = await container.read(downloadProbeServiceProvider).probeForDownload(video: video);
      expect(probeSnap.supportsQualitySelection, isTrue);
      expect(probeSnap.qualities.map((q) => q.label).toList(), ['自动', '1080P', '720P']);
      expect(probeSnap.estimatedBytes, 50000000);

      final coordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => CompletedDownloadsIndex({}),
        readSettings: () => AppSettingsState(defaultEngine: 'libmpv'),
        readCdnRouter: () => CdnSmartRouter(speedTester: CdnSpeedTester(dio: dio)),
        readStreamProxy: () => LocalStreamProxy(allowLoopbackForTest: true),
        streamResolver: source.streamResolver,
        probeDio: dio,
        allowLoopbackForTest: true,
      );
      final playback = await coordinator.resolve(
        videoId: video.id,
        video: video,
        useProxy: false,
      );
      expect(playback, isNotNull);
      expect(playback!.capabilities.supportsQualitySelection, isTrue);
      expect(playback.qualities.map((q) => q.label).toList(), ['自动', '1080P', '720P']);
      expect(playback.estimatedBytes, 50000000);
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('5. Real QuickJS-NG DLL SDK v3.1.0 Integration', skip: realDllPath.isEmpty, () {
    test('invokes host.codec, host.hls, and expanded host.crypto through JsPayloadValve', () async {
      final runtime = JsSandboxRuntime(
        executorFactory: QuickJsIsolateExecutor.new,
      );
      addTearDown(runtime.disposeAll);

      const key = '1234567890123456';
      const iv12 = 'abcdefghijkl';
      final gcmCipherB64 = _aesEncryptBase64('secret-stream', key, iv: iv12, mode: 'gcm');
      final masterJson = jsonEncode(_sampleMasterM3u8);
      final mediaJson = jsonEncode(_sampleMediaM3u8);

      final plugin = _manifestPluginBytes('''
        globalThis.plugin = {
          async runPrimitives() {
            const b64 = await host.codec.base64Encode("你好Zako");
            const b64Dec = await host.codec.base64Decode(b64.replace(/=+\$/, ""));
            const u64 = await host.codec.base64UrlEncode("a+b/c?d");
            const u64Dec = await host.codec.base64UrlDecode(u64);
            const hex = await host.codec.base64ToHex("/+8=");
            const backB64 = await host.codec.hexToBase64(hex);
            const htmlDec = await host.codec.decodeHtmlEntities("A&amp;B&#39;&#x4e2d;&mdash;");
            const cookies = await host.codec.parseSetCookies("s=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly, k=2; Path=/");
            const merged = await host.codec.mergeCookieHeader("s=0; keep=ok", "s=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT, k=2");
            const safeUrl = await host.codec.resolveUrl("https://cdn.example.com/a/b.m3u8", "../c.m3u8");
            const blockedUrl = await host.codec.resolveUrl("https://cdn.example.com/", "javascript:alert(1)");

            const master = await host.hls.parseM3u8($masterJson, "https://cdn.example.com/v/master.m3u8", 80);
            const media = await host.hls.parseM3u8($mediaJson, "https://cdn.example.com/v/index.m3u8");

            const hmac = await host.crypto.hmacSha256("Jefe", "what do ya want for nothing?");
            const randHex = await host.crypto.randomHex(16);
            const gcmPlain = await host.crypto.aesDecrypt("$gcmCipherB64", "$key", "$iv12", "gcm");
            const sha = await host.crypto.sha256("zako");
            const md5Val = await host.crypto.md5("zako");

            return {
              b64Dec, u64Dec, hex, backB64, htmlDec, cookies, merged,
              safeUrl, blockedUrl, master, media, hmac, randHex, gcmPlain, sha, md5Val
            };
          },
          async resolveStream() {
            const master = await host.hls.parseM3u8($masterJson, "https://cdn.example.com/v/master.m3u8", 80);
            const qualities = [{ id: "auto", label: "自动", url: "https://cdn.example.com/v/master.m3u8", isAuto: true }];
            for (const v of master.variants) {
              qualities.push({
                id: v.height + "p",
                label: v.label,
                url: v.url,
                height: v.height,
                bandwidth: v.bandwidth
              });
            }
            return {
              url: "https://cdn.example.com/v/master.m3u8",
              qualities: qualities,
              estimatedBytes: master.estimatedBytes,
              capabilities: { supportsQualitySelection: true, isHls: true, supportsSizeEstimate: true }
            };
          }
        };
      ''');

      await runtime.loadPlugin(plugin);
      final out = await runtime.invoke('demo.sdk310', 'runPrimitives') as Map<String, Object?>;
      expect(out['b64Dec'], '你好Zako');
      expect(out['u64Dec'], 'a+b/c?d');
      expect(out['hex'], 'ffef');
      expect(out['backB64'], '/+8=');
      expect(out['htmlDec'], "A&B'中—");
      expect(out['cookies'], {'s': '1', 'k': '2'});
      expect(out['merged'], 's=1; keep=ok; k=2');
      expect(out['safeUrl'], 'https://cdn.example.com/c.m3u8');
      expect(out['blockedUrl'], '');
      expect(out['hmac'], '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843');
      expect(out['randHex'], matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(out['gcmPlain'], 'secret-stream');
      expect(out['sha'], sha256.convert(utf8.encode('zako')).toString());
      expect(out['md5Val'], md5.convert(utf8.encode('zako')).toString());

      final master = out['master']! as Map<String, Object?>;
      expect(master['isMaster'], isTrue);
      expect((master['variants']! as List).length, 3);
      expect(master['estimatedBytes'], 50000000);

      final media = out['media']! as Map<String, Object?>;
      expect(media['isMaster'], isFalse);
      expect(media['segmentCount'], 3);
      expect(media['isEncrypted'], isTrue);
      expect(media['hasInitMap'], isTrue);

      final rawStream = await runtime.invoke('demo.sdk310', 'resolveStream');
      final sanitized = JsPayloadValve().sanitizeResolvedStream(
        rawStream,
        sourceId: 'demo.sdk310',
      );
      expect(sanitized, isNotNull);
      expect(sanitized!.qualities.map((q) => q.label).toList(), ['自动', '1080P', '720P', '480P']);
      expect(sanitized.estimatedBytes, 50000000);
    });
  });
}
