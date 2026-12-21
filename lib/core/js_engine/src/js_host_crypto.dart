import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

import 'js_host_codec.dart';
import 'js_plugin_manifest.dart';

/// Pure-Dart cryptographic primitives exposed to sandboxed JS plugins via
/// `host.crypto.*`, keeping full backwards compatibility with v3.0.x calls.
abstract final class JsHostCrypto {
  static final math.Random _secureRandom = math.Random.secure();
  static const Set<int> _validGcmTagLengths = {96, 104, 112, 120, 128};

  /// Returns lowercase hex MD5 digest of UTF-8 [input].
  static String md5Hex(String input) =>
      md5.convert(utf8.encode(input)).toString();

  /// Returns lowercase hex SHA-256 digest of UTF-8 [input].
  static String sha256Hex(String input) =>
      sha256.convert(utf8.encode(input)).toString();

  /// Returns lowercase hex HMAC-SHA256 digest of UTF-8 [message] with [key].
  static String hmacSha256Hex(String key, String message) {
    final hmac = Hmac(sha256, utf8.encode(key));
    return hmac.convert(utf8.encode(message)).toString();
  }

  /// Generates [byteLength] (`1..64`) cryptographically secure random bytes
  /// formatted as lowercase hexadecimal.
  static String randomHex(int byteLength, {String? pluginId}) {
    if (byteLength < 1 || byteLength > 64) {
      throw JsSecurityViolationException(
        'randomHex 字节长度须在 1..64 之间（收到 $byteLength）',
        code: 'CRYPTO_INVALID_LENGTH',
        pluginId: pluginId,
      );
    }
    final bytes = List<int>.generate(
      byteLength,
      (_) => _secureRandom.nextInt(256),
      growable: false,
    );
    return JsHostCodec.bytesToHex(bytes);
  }

  /// Encodes UTF-8 [input] to standard Base64.
  static String base64EncodeText(String input) =>
      JsHostCodec.base64EncodeText(input);

  /// Decodes Base64 [input] (tolerating whitespace) to UTF-8 text.
  static String base64DecodeText(
    String input, {
    required int maxOutputBytes,
    String? pluginId,
  }) {
    final decoded = base64Decode(input.replaceAll(RegExp(r'\s+'), ''));
    if (decoded.length > maxOutputBytes) {
      throw JsSecurityViolationException(
        'Base64 解码输出超过上限 $maxOutputBytes 字节',
        code: 'CRYPTO_QUOTA_EXCEEDED',
        pluginId: pluginId,
      );
    }
    return utf8.decode(decoded, allowMalformed: true);
  }

  /// Decrypts AES (`ecb`, `cbc`, or `gcm`) ciphertext with configurable
  /// input/output encodings (`base64`, `hex`, `utf8`).
  static String aesDecrypt({
    required String cipherText,
    required String key,
    String iv = '',
    String mode = 'cbc',
    String cipherEncoding = 'base64',
    String keyEncoding = 'utf8',
    String ivEncoding = 'utf8',
    String outputEncoding = 'utf8',
    String aad = '',
    String aadEncoding = 'utf8',
    int tagLengthBits = 128,
    required int maxOutputBytes,
    String? pluginId,
  }) {
    final cipherBytes = _decodeEncodedBytes(
      cipherText,
      encoding: cipherEncoding,
      maxOutputBytes: maxOutputBytes,
      pluginId: pluginId,
    );
    if (cipherBytes.length > maxOutputBytes) {
      throw JsSecurityViolationException(
        'AES 密文体积超过上限 $maxOutputBytes 字节',
        code: 'CRYPTO_QUOTA_EXCEEDED',
        pluginId: pluginId,
      );
    }
    final keyBytes = _decodeEncodedBytes(
      key,
      encoding: keyEncoding,
      maxOutputBytes: 128,
      pluginId: pluginId,
    );
    if (keyBytes.length != 16 &&
        keyBytes.length != 24 &&
        keyBytes.length != 32) {
      throw JsSecurityViolationException(
        'AES 密钥长度必须为 16/24/32 字节',
        code: 'CRYPTO_INVALID_KEY',
        pluginId: pluginId,
      );
    }

    final normalizedMode = mode.trim().toLowerCase();
    final Uint8List plainBytes;
    if (normalizedMode == 'ecb') {
      final cipher = PaddedBlockCipherImpl(
        PKCS7Padding(),
        ECBBlockCipher(AESEngine()),
      );
      cipher.init(
        false,
        PaddedBlockCipherParameters<KeyParameter, Null>(
          KeyParameter(keyBytes),
          null,
        ),
      );
      plainBytes = cipher.process(cipherBytes);
    } else if (normalizedMode == 'cbc') {
      final ivBytes = _decodeEncodedBytes(
        iv,
        encoding: ivEncoding,
        maxOutputBytes: 128,
        pluginId: pluginId,
      );
      if (ivBytes.length != 16) {
        throw JsSecurityViolationException(
          'AES-CBC IV 长度必须为 16 字节',
          code: 'CRYPTO_INVALID_IV',
          pluginId: pluginId,
        );
      }
      final cipher = PaddedBlockCipherImpl(
        PKCS7Padding(),
        CBCBlockCipher(AESEngine()),
      );
      cipher.init(
        false,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(keyBytes), ivBytes),
          null,
        ),
      );
      plainBytes = cipher.process(cipherBytes);
    } else if (normalizedMode == 'gcm') {
      final ivBytes = _decodeEncodedBytes(
        iv,
        encoding: ivEncoding,
        maxOutputBytes: 128,
        pluginId: pluginId,
      );
      if (ivBytes.length < 12 || ivBytes.length > 64) {
        throw JsSecurityViolationException(
          'AES-GCM IV 长度须在 12..64 字节之间',
          code: 'CRYPTO_INVALID_IV',
          pluginId: pluginId,
        );
      }
      if (!_validGcmTagLengths.contains(tagLengthBits)) {
        throw JsSecurityViolationException(
          'AES-GCM tagLengthBits 仅支持 96/104/112/120/128',
          code: 'CRYPTO_INVALID_TAG_LENGTH',
          pluginId: pluginId,
        );
      }
      final aadBytes = aad.isEmpty
          ? Uint8List(0)
          : _decodeEncodedBytes(
              aad,
              encoding: aadEncoding,
              maxOutputBytes: maxOutputBytes,
              pluginId: pluginId,
            );
      final cipher = GCMBlockCipher(AESEngine());
      cipher.init(
        false,
        AEADParameters<KeyParameter>(
          KeyParameter(keyBytes),
          tagLengthBits,
          ivBytes,
          aadBytes,
        ),
      );
      try {
        plainBytes = cipher.process(cipherBytes);
      } on InvalidCipherTextException catch (e) {
        throw JsSecurityViolationException(
          'AES-GCM 认证解密失败: ${e.message}',
          code: 'CRYPTO_AUTH_FAILED',
          pluginId: pluginId,
        );
      }
    } else {
      throw JsSecurityViolationException(
        '不支持的 AES 模式: "$normalizedMode"',
        code: 'CRYPTO_UNSUPPORTED_MODE',
        pluginId: pluginId,
      );
    }

    return _encodeOutputBytes(plainBytes, outputEncoding, pluginId: pluginId);
  }

  static Uint8List _decodeEncodedBytes(
    String value, {
    required String encoding,
    required int maxOutputBytes,
    String? pluginId,
  }) {
    final norm = encoding.trim().toLowerCase();
    return switch (norm) {
      'utf8' || 'utf-8' => Uint8List.fromList(utf8.encode(value)),
      'hex' => Uint8List.fromList(
        JsHostCodec.decodeHexBytes(
          value,
          maxOutputBytes: maxOutputBytes,
          pluginId: pluginId,
        ),
      ),
      'base64' || 'b64' => Uint8List.fromList(
        JsHostCodec.decodeBase64Bytes(
          value,
          maxOutputBytes: maxOutputBytes,
          pluginId: pluginId,
          allowUrlSafe: true,
        ),
      ),
      _ => throw JsSecurityViolationException(
        '不支持的编码格式: "$encoding"（仅支持 base64 / hex / utf8）',
        code: 'CRYPTO_INVALID_ENCODING',
        pluginId: pluginId,
      ),
    };
  }

  static String _encodeOutputBytes(
    Uint8List bytes,
    String encoding, {
    String? pluginId,
  }) {
    final norm = encoding.trim().toLowerCase();
    return switch (norm) {
      'utf8' || 'utf-8' => utf8.decode(bytes),
      'hex' => JsHostCodec.bytesToHex(bytes),
      'base64' || 'b64' => base64.encode(bytes),
      _ => throw JsSecurityViolationException(
        '不支持的输出编码格式: "$encoding"（仅支持 utf8 / hex / base64）',
        code: 'CRYPTO_INVALID_ENCODING',
        pluginId: pluginId,
      ),
    };
  }
}
