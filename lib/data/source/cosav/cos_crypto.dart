import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

/// Result returned from background-isolate envelope decryption & JSON decoding.
class CosEnvelopeResult {
  const CosEnvelopeResult({
    this.errorCode,
    this.errorMessage,
    this.payload,
  });

  final int? errorCode;
  final String? errorMessage;
  final dynamic payload;

  bool get hasError => errorCode != null;
}

/// AES-256-ECB + PKCS7 codec matching Android v1.x `CosCrypto`, with
/// `Isolate.run` helpers to keep large JSON decoding off the UI isolate.
class CosCrypto {
  CosCrypto._();

  static const String cosKey = 'CosAppMakeBigMoneyCosplayAPPContent';

  /// 32-char lowercase MD5 hex string (`58de4cb9bf7ce1ab6fe84ca0889e8445`),
  /// whose 32 UTF-8 bytes serve as the 256-bit AES key.
  static final String keyHex = md5.convert(utf8.encode(cosKey)).toString();

  static final Uint8List _keyBytes = Uint8List.fromList(utf8.encode(keyHex));

  static PaddedBlockCipherImpl _buildCipher({required bool forEncryption}) {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      ECBBlockCipher(AESEngine()),
    );
    cipher.init(
      forEncryption,
      PaddedBlockCipherParameters<KeyParameter, Null>(
        KeyParameter(_keyBytes),
        null,
      ),
    );
    return cipher;
  }

  /// Decrypts AES-256-ECB PKCS7 Base64 [cipherTextBase64] to UTF-8 text.
  /// Returns an empty string on malformed or empty inputs.
  static String decrypt(String cipherTextBase64) {
    final normalized = cipherTextBase64.replaceAll(RegExp(r'\s+'), '');
    if (normalized.isEmpty) return '';
    try {
      final decoded = base64Decode(normalized);
      if (decoded.isEmpty) return '';
      final cipher = _buildCipher(forEncryption: false);
      final decryptedBytes = cipher.process(Uint8List.fromList(decoded));
      return utf8.decode(decryptedBytes);
    } catch (_) {
      return '';
    }
  }

  /// Encrypts UTF-8 [plainText] into AES-256-ECB PKCS7 Base64 ciphertext.
  static String encrypt(String plainText) {
    try {
      final cipher = _buildCipher(forEncryption: true);
      final plainBytes = Uint8List.fromList(utf8.encode(plainText));
      final encryptedBytes = cipher.process(plainBytes);
      return base64Encode(encryptedBytes);
    } catch (_) {
      return '';
    }
  }

  /// Decrypts [cipherTextBase64] inside a background isolate.
  static Future<String> decryptInIsolate(String cipherTextBase64) {
    return Isolate.run(() => decrypt(cipherTextBase64));
  }

  /// Decrypts [cipherTextBase64] and parses JSON inside a background isolate.
  static Future<dynamic> decryptAndDecodeJsonInIsolate(
    String cipherTextBase64,
  ) {
    return Isolate.run(() {
      final plain = decrypt(cipherTextBase64);
      if (plain.isEmpty) return null;
      return jsonDecode(plain);
    });
  }

  /// Parses [rawBody], validates the outer `CosApiResponse` envelope,
  /// decrypts `data` if encrypted, and decodes the inner JSON in one isolate hop.
  static Future<CosEnvelopeResult> parseAndDecryptEnvelopeInIsolate(
    String rawBody,
  ) {
    return Isolate.run(() => _parseAndDecryptEnvelopeSync(rawBody));
  }
}

CosEnvelopeResult _parseAndDecryptEnvelopeSync(String rawBody) {
  final trimmed = rawBody.trim();
  if (trimmed.isEmpty) {
    return const CosEnvelopeResult(
      errorCode: -1,
      errorMessage: '服务端返回空响应',
    );
  }

  dynamic outer;
  try {
    outer = jsonDecode(trimmed);
  } catch (_) {
    return const CosEnvelopeResult(
      errorCode: -1,
      errorMessage: '服务端响应格式异常',
    );
  }

  if (outer is! Map<String, dynamic>) {
    return CosEnvelopeResult(payload: outer);
  }

  final hasEnvelopeKeys = outer.containsKey('code') ||
      outer.containsKey('status') ||
      outer.containsKey('data');
  if (!hasEnvelopeKeys) {
    return CosEnvelopeResult(payload: outer);
  }

  final code = _asInt(outer['code']) ?? 0;
  final status = _asInt(outer['status']);
  final rawMsg = (outer['msg'] ?? outer['message'])?.toString().trim();
  final msg = (rawMsg != null && rawMsg.isNotEmpty) ? rawMsg : null;

  final isErrorCode = (code != 0 && code != 200) ||
      (status != null && status != 0 && status != 200);
  final dataField = outer['data'];
  final isDataEmpty =
      dataField == null || (dataField is String && dataField.trim().isEmpty);

  if (isErrorCode || (isDataEmpty && msg != null)) {
    final effectiveCode = code != 0 ? code : (status ?? -1);
    final effectiveMsg = msg ??
        (effectiveCode == 429
            ? '搜索请求过于频繁，请稍候再试'
            : '服务业务异常 (code=$effectiveCode)');
    return CosEnvelopeResult(
      errorCode: effectiveCode,
      errorMessage: effectiveMsg,
    );
  }

  if (dataField is String && dataField.trim().isNotEmpty) {
    final decrypted = CosCrypto.decrypt(dataField);
    if (decrypted.isNotEmpty) {
      try {
        return CosEnvelopeResult(payload: jsonDecode(decrypted));
      } catch (_) {
        return CosEnvelopeResult(payload: decrypted);
      }
    }
    final rawDataTrimmed = dataField.trim();
    if (rawDataTrimmed.startsWith('{') || rawDataTrimmed.startsWith('[')) {
      try {
        return CosEnvelopeResult(payload: jsonDecode(rawDataTrimmed));
      } catch (_) {}
    }
  } else if (dataField is Map || dataField is List) {
    return CosEnvelopeResult(payload: dataField);
  }

  return CosEnvelopeResult(payload: outer);
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}
