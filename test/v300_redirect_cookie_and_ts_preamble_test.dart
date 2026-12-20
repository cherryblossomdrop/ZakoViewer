import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pointycastle/export.dart';

import 'package:zako_viewer/core/download/src/download_security_guard.dart';
import 'package:zako_viewer/core/download/src/hls_playlist_parser.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';

Map<String, String> _captureHeaders(HttpRequest req) {
  final result = <String, String>{};
  req.headers.forEach((name, values) {
    result[name.toLowerCase()] = values.join('; ');
  });
  return result;
}

Uint8List _buildTsPackets(int count, {int seed = 1}) {
  const packetSize = 188;
  final out = Uint8List(count * packetSize);
  for (var p = 0; p < count; p++) {
    final base = p * packetSize;
    out[base] = 0x47;
    for (var j = 1; j < packetSize; j++) {
      final value = (p * 31 + j + seed) % 256;
      out[base + j] = value == 0x47 ? 0x46 : value;
    }
  }
  return out;
}

Uint8List _buildFakePngPreamble(int length, {List<int> decoyOffsets = const []}) {
  const pngMagic = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  final preamble = Uint8List(length);
  for (var i = 0; i < length; i++) {
    if (i < pngMagic.length) {
      preamble[i] = pngMagic[i];
    } else {
      final value = (i * 17 + 5) % 256;
      preamble[i] = value == 0x47 ? 0x45 : value;
    }
  }
  for (final offset in decoyOffsets) {
    if (offset > 0 && offset < length) {
      preamble[offset] = 0x47;
    }
  }
  return preamble;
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
  group('1. Cross-origin redirect strips Authorization and explicit Cookie', () {
    test('DownloadSecurityGuard strips Cookie & Authorization on 302/307 cross-origin redirects and preserves Referer/Origin/User-Agent', () async {
      final captured = <String, Map<String, String>>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final key = '${req.headers.value('host')}:${req.uri.path}';
        captured[key] = _captureHeaders(req);
        switch (req.uri.path) {
          case '/start-302':
            req.response
              ..statusCode = 302
              ..headers.set(
                'location',
                'http://cdn.other-host.example:${server.port}/final-302',
              );
          case '/start-307':
            req.response
              ..statusCode = 307
              ..headers.set(
                'location',
                'http://cdn.other-host.example:${server.port}/final-307',
              );
          case '/start-same':
            req.response
              ..statusCode = 302
              ..headers.set('location', '/final-same');
          default:
            req.response
              ..statusCode = 200
              ..write('ok');
        }
        await req.response.close();
      });

      final guard = DownloadSecurityGuard(
        dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
        socketConnector: (_, _, _, _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
      );
      final baseDio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );
      final guarded = guard.createGuardedDio(baseDio);
      addTearDown(() {
        if (guarded.ownsDio) guarded.dio.close(force: true);
        baseDio.close(force: true);
      });

      const requestHeaders = {
        'Authorization': 'Bearer dl-secret',
        'Cookie': 'sid=dl-cookie-123',
        'Referer': 'https://origin.example.com/watch/1',
        'Origin': 'https://origin.example.com',
        'User-Agent': 'ZakoTestAgent/3.0',
      };

      for (final code in ['302', '307']) {
        final res = await guard.sendGuarded<String>(
          dio: guarded.dio,
          method: 'GET',
          url: 'http://origin.example.com:${server.port}/start-$code',
          responseType: ResponseType.plain,
          headers: requestHeaders,
        );
        expect(res.response.statusCode, 200);
        expect(res.finalUrl.host, 'cdn.other-host.example');

        final hop1 = captured['origin.example.com:${server.port}:/start-$code']!;
        expect(hop1['authorization'], 'Bearer dl-secret');
        expect(hop1['cookie'], 'sid=dl-cookie-123');
        expect(hop1['referer'], 'https://origin.example.com/watch/1');
        expect(hop1['origin'], 'https://origin.example.com');
        expect(hop1['user-agent'], 'ZakoTestAgent/3.0');

        final hop2 =
            captured['cdn.other-host.example:${server.port}:/final-$code']!;
        expect(hop2['authorization'], isNull);
        expect(hop2['cookie'], isNull);
        expect(hop2['referer'], 'https://origin.example.com/watch/1');
        expect(hop2['origin'], 'https://origin.example.com');
        expect(hop2['user-agent'], 'ZakoTestAgent/3.0');
      }

      final sameRes = await guard.sendGuarded<String>(
        dio: guarded.dio,
        method: 'GET',
        url: 'http://origin.example.com:${server.port}/start-same',
        responseType: ResponseType.plain,
        headers: requestHeaders,
      );
      expect(sameRes.response.statusCode, 200);
      expect(sameRes.finalUrl.host, 'origin.example.com');

      final sameHop2 =
          captured['origin.example.com:${server.port}:/final-same']!;
      expect(sameHop2['authorization'], 'Bearer dl-secret');
      expect(sameHop2['cookie'], 'sid=dl-cookie-123');
      expect(sameHop2['referer'], 'https://origin.example.com/watch/1');
      expect(sameHop2['origin'], 'https://origin.example.com');
      expect(sameHop2['user-agent'], 'ZakoTestAgent/3.0');
    });

    test('JsNetworkGuard strips Authorization & explicit Cookie cross-origin while keeping target-domain CookieJar isolation', () async {
      final captured = <String, Map<String, String>>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final key = '${req.headers.value('host')}:${req.uri.path}';
        captured[key] = _captureHeaders(req);
        switch (req.uri.path) {
          case '/to-b':
            req.response
              ..statusCode = 302
              ..headers.set(
                'location',
                'http://b.example.net:${server.port}/target-b',
              );
          case '/to-c':
            req.response
              ..statusCode = 302
              ..headers.set(
                'location',
                'http://c.example.org:${server.port}/target-c',
              );
          case '/to-same':
            req.response
              ..statusCode = 302
              ..headers.set('location', '/target-same');
          default:
            req.response
              ..statusCode = 200
              ..write('ok');
        }
        await req.response.close();
      });

      final guard = JsNetworkGuard(
        dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
        socketConnector: (_, _, _, _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
      );
      final cookieJar = JsMemoryCookieJar()
        ..storeCookieHeader('a.example.com', 'jar_a=fromA')
        ..storeCookieHeader('b.example.net', 'jar_b=fromB');

      const requestHeaders = {
        'Authorization': 'Bearer js-secret',
        'Cookie': 'explicit_a=fromHeader',
        'Referer': 'https://a.example.com/list',
        'Origin': 'https://a.example.com',
        'User-Agent': 'ZakoJsAgent/3.0',
      };
      const allowlist = {'a.example.com', 'b.example.net', 'c.example.org'};

      final resB = await guard.send(
        JsGuardHttpRequest(
          url: 'http://a.example.com:${server.port}/to-b',
          headers: requestHeaders,
        ),
        allowedDomains: allowlist,
        cookieJar: cookieJar,
      );
      expect(resB.statusCode, 200);
      expect(resB.finalUrl.host, 'b.example.net');

      final hop1B = captured['a.example.com:${server.port}:/to-b']!;
      expect(hop1B['authorization'], 'Bearer js-secret');
      expect(hop1B['cookie'], contains('explicit_a=fromHeader'));
      expect(hop1B['cookie'], contains('jar_a=fromA'));

      final hop2B = captured['b.example.net:${server.port}:/target-b']!;
      expect(hop2B['authorization'], isNull);
      expect(hop2B['cookie'], 'jar_b=fromB');
      expect(hop2B['referer'], 'https://a.example.com/list');
      expect(hop2B['origin'], 'https://a.example.com');
      expect(hop2B['user-agent'], 'ZakoJsAgent/3.0');

      final resC = await guard.send(
        JsGuardHttpRequest(
          url: 'http://a.example.com:${server.port}/to-c',
          headers: requestHeaders,
        ),
        allowedDomains: allowlist,
        cookieJar: cookieJar,
      );
      expect(resC.statusCode, 200);
      expect(resC.finalUrl.host, 'c.example.org');

      final hop2C = captured['c.example.org:${server.port}:/target-c']!;
      expect(hop2C['authorization'], isNull);
      expect(hop2C['cookie'], isNull);
      expect(hop2C['referer'], 'https://a.example.com/list');
      expect(hop2C['origin'], 'https://a.example.com');
      expect(hop2C['user-agent'], 'ZakoJsAgent/3.0');

      final sameRes = await guard.send(
        JsGuardHttpRequest(
          url: 'http://a.example.com:${server.port}/to-same',
          headers: requestHeaders,
        ),
        allowedDomains: allowlist,
        cookieJar: cookieJar,
      );
      expect(sameRes.statusCode, 200);
      expect(sameRes.finalUrl.host, 'a.example.com');

      final sameHop2 = captured['a.example.com:${server.port}:/target-same']!;
      expect(sameHop2['authorization'], 'Bearer js-secret');
      expect(sameHop2['cookie'], contains('explicit_a=fromHeader'));
      expect(sameHop2['cookie'], contains('jar_a=fromA'));
      expect(sameHop2['referer'], 'https://a.example.com/list');
      expect(sameHop2['origin'], 'https://a.example.com');
      expect(sameHop2['user-agent'], 'ZakoJsAgent/3.0');
    });
  });

  group('2. HLS mergeAndDecryptSegmentsIsolate spoofed TS 0x47 preamble stripping', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('zako_ts_preamble_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('passes standard 0x47-prefixed TS through byte-for-byte unchanged', () {
      final ts = _buildTsPackets(3, seed: 11);
      final segFile = File(path.join(tempDir.path, 'std.ts'))
        ..writeAsBytesSync(ts);
      final outPath = path.join(tempDir.path, 'std.out.ts');

      HlsPlaylistParser.mergeAndDecryptSegmentsIsolate(
        initPath: null,
        segments: [
          {'path': segFile.path, 'key': null, 'iv': null},
        ],
        partPath: outPath,
      );

      expect(File(outPath).readAsBytesSync(), ts);
    });

    test('strips fake PNG preamble with decoy 0x47 across 3-packet, 2-packet, and AES-128 encrypted TS', () {
      // 3-packet TS preceded by 96-byte fake PNG containing a decoy 0x47 whose +188 byte is not 0x47.
      final preamble3 = _buildFakePngPreamble(96, decoyOffsets: [20]);
      final ts3 = _buildTsPackets(3, seed: 23);
      final spoofed3 = Uint8List.fromList([...preamble3, ...ts3]);
      final seg3File = File(path.join(tempDir.path, 'spoofed3.ts'))
        ..writeAsBytesSync(spoofed3);
      final out3Path = path.join(tempDir.path, 'spoofed3.out.ts');

      HlsPlaylistParser.mergeAndDecryptSegmentsIsolate(
        initPath: null,
        segments: [
          {'path': seg3File.path, 'key': null, 'iv': null},
        ],
        partPath: out3Path,
      );
      expect(File(out3Path).readAsBytesSync(), ts3);

      // 2-packet TS exercising boundary where i + 376 >= payload.length.
      final preamble2 = _buildFakePngPreamble(48, decoyOffsets: [12]);
      final ts2 = _buildTsPackets(2, seed: 37);
      final spoofed2 = Uint8List.fromList([...preamble2, ...ts2]);
      final seg2File = File(path.join(tempDir.path, 'spoofed2.ts'))
        ..writeAsBytesSync(spoofed2);
      final out2Path = path.join(tempDir.path, 'spoofed2.out.ts');

      HlsPlaylistParser.mergeAndDecryptSegmentsIsolate(
        initPath: null,
        segments: [
          {'path': seg2File.path, 'key': null, 'iv': null},
        ],
        partPath: out2Path,
      );
      expect(File(out2Path).readAsBytesSync(), ts2);

      // AES-128-CBC encrypted PNG-spoofed TS: strip occurs AFTER decryption.
      final key = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final iv = Uint8List.fromList(List.generate(16, (i) => 16 - i));
      final encPayload = _encryptAes128Cbc(spoofed3, key, iv);
      final encFile = File(path.join(tempDir.path, 'enc_spoofed.ts'))
        ..writeAsBytesSync(encPayload);
      final encOutPath = path.join(tempDir.path, 'enc_spoofed.out.ts');

      HlsPlaylistParser.mergeAndDecryptSegmentsIsolate(
        initPath: null,
        segments: [
          {'path': encFile.path, 'key': key, 'iv': iv},
        ],
        partPath: encOutPath,
      );
      expect(File(encOutPath).readAsBytesSync(), ts3);
    });

    test('does not strip fMP4 segments when initPath is provided', () {
      final initBytes = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, // ftyp
        0x69, 0x73, 0x6F, 0x6D, 0x00, 0x00, 0x00, 0x00,
      ]);
      final fmp4Seg = Uint8List(640);
      fmp4Seg[4] = 0x6D; // m
      fmp4Seg[5] = 0x6F; // o
      fmp4Seg[6] = 0x6F; // o
      fmp4Seg[7] = 0x66; // f
      // Plant 0x47 at offset, offset+188, offset+376 to ensure fMP4 is skipped.
      fmp4Seg[16] = 0x47;
      fmp4Seg[16 + 188] = 0x47;
      fmp4Seg[16 + 376] = 0x47;

      final initFile = File(path.join(tempDir.path, 'init.mp4'))
        ..writeAsBytesSync(initBytes);
      final segFile = File(path.join(tempDir.path, 'seg.m4s'))
        ..writeAsBytesSync(fmp4Seg);
      final outPath = path.join(tempDir.path, 'fmp4.out.mp4');

      HlsPlaylistParser.mergeAndDecryptSegmentsIsolate(
        initPath: initFile.path,
        segments: [
          {'path': segFile.path, 'key': null, 'iv': null},
        ],
        partPath: outPath,
      );

      expect(File(outPath).readAsBytesSync(), [...initBytes, ...fmp4Seg]);
    });

    test('leaves payload untouched when no sync pattern exists within first 2048 bytes', () {
      final longPreamble = _buildFakePngPreamble(2060);
      final ts = _buildTsPackets(3, seed: 53);
      final farSpoofed = Uint8List.fromList([...longPreamble, ...ts]);
      final farFile = File(path.join(tempDir.path, 'far.ts'))
        ..writeAsBytesSync(farSpoofed);
      final farOutPath = path.join(tempDir.path, 'far.out.ts');

      HlsPlaylistParser.mergeAndDecryptSegmentsIsolate(
        initPath: null,
        segments: [
          {'path': farFile.path, 'key': null, 'iv': null},
        ],
        partPath: farOutPath,
      );
      expect(File(farOutPath).readAsBytesSync(), farSpoofed);

      final nonTs = Uint8List.fromList(List.generate(512, (i) => (i * 3) % 200));
      final nonTsFile = File(path.join(tempDir.path, 'raw.bin'))
        ..writeAsBytesSync(nonTs);
      final nonTsOutPath = path.join(tempDir.path, 'raw.out.bin');

      HlsPlaylistParser.mergeAndDecryptSegmentsIsolate(
        initPath: null,
        segments: [
          {'path': nonTsFile.path, 'key': null, 'iv': null},
        ],
        partPath: nonTsOutPath,
      );
      expect(File(nonTsOutPath).readAsBytesSync(), nonTs);
    });
  });
}
