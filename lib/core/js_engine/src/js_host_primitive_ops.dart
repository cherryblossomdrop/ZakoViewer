import 'dart:convert';

import 'package:html/parser.dart' as html_parser;
import 'package:zako_viewer/core/logger/logger_api.dart';

import 'js_host_codec.dart';
import 'js_host_crypto.dart';
import 'js_host_hls.dart';
import 'js_output_sanitizer.dart';
import 'js_plugin_kv_store.dart';
import 'js_plugin_manifest.dart';
import 'js_quota_pool.dart';

/// Callback invoked when a sandboxed plugin emits a sanitized log line.
typedef JsPluginLogCallback =
    void Function(ZakoLogLevel level, String tag, String message);

/// Quota-gated stateless `host.*` primitives (html/crypto/codec/hls/log/kv)
/// for one plugin session. Transport (`http.request`, WebView challenge)
/// stays in the bridge session so its security boundary remains separate;
/// every method here consumes its quota before touching plugin input.
class JsHostPrimitiveOps {
  JsHostPrimitiveOps({
    required this.manifest,
    required this.policy,
    required this.quota,
    required this.kvStore,
    this.onLog,
  });

  final JsPluginManifest manifest;
  final JsSandboxPolicy policy;
  final JsHostQuotaPool quota;
  final JsPluginKvStore kvStore;
  final JsPluginLogCallback? onLog;

  String get pluginId => manifest.id;

  List<String> handleHtmlSelect(
    Map<String, Object?> args, {
    required String? attr,
  }) {
    quota.consumeHtml();
    final html = requireString(
      args,
      'html',
      maxBytes: policy.maxHtmlInputBytes,
      allowEmpty: true,
    );
    final css = requireString(
      args,
      'css',
      maxBytes: policy.maxCssSelectorChars * 4,
    );
    if (css.length > policy.maxCssSelectorChars) {
      throw JsSecurityViolationException(
        'CSS 选择器长度 ${css.length} 超过上限 ${policy.maxCssSelectorChars}',
        code: 'CSS_SELECTOR_TOO_LONG',
        pluginId: pluginId,
      );
    }
    final doc = html_parser.parse(html);
    final elements = doc.querySelectorAll(css);
    final limit = elements.length > policy.maxHtmlNodesPerCall
        ? policy.maxHtmlNodesPerCall
        : elements.length;
    final out = <String>[];
    for (var i = 0; i < limit; i++) {
      final el = elements[i];
      if (attr == null) {
        out.add(el.text);
      } else {
        out.add(el.attributes[attr] ?? '');
      }
    }
    return out;
  }

  String handleHash(Map<String, Object?> args, {required bool isSha256}) {
    quota.consumeCrypto();
    final input = requireString(
      args,
      'input',
      maxBytes: policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    return isSha256 ? JsHostCrypto.sha256Hex(input) : JsHostCrypto.md5Hex(input);
  }

  String handleHmacSha256(Map<String, Object?> args) {
    quota.consumeCrypto();
    final key = requireString(
      args,
      'key',
      maxBytes: policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    final message = requireString(
      args,
      'message',
      maxBytes: policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    return JsHostCrypto.hmacSha256Hex(key, message);
  }

  String handleRandomHex(Map<String, Object?> args) {
    quota.consumeCrypto();
    final rawLen = args['byteLength'];
    final byteLength = switch (rawLen) {
      int v => v,
      num v when v.isFinite && v == v.roundToDouble() => v.toInt(),
      _ => throw JsSecurityViolationException(
        '宿主接口缺少整数参数 "byteLength"',
        code: 'INVALID_HOST_ARG',
        pluginId: pluginId,
      ),
    };
    return JsHostCrypto.randomHex(byteLength, pluginId: pluginId);
  }

  String handleBase64Encode(Map<String, Object?> args) {
    quota.consumeCrypto();
    final input = requireString(
      args,
      'input',
      maxBytes: policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    return JsHostCrypto.base64EncodeText(input);
  }

  String handleBase64Decode(Map<String, Object?> args) {
    quota.consumeCrypto();
    final input = requireString(
      args,
      'input',
      maxBytes: policy.maxCryptoInputBytes * 2,
      allowEmpty: true,
    );
    return JsHostCrypto.base64DecodeText(
      input,
      maxOutputBytes: policy.maxCryptoInputBytes,
      pluginId: pluginId,
    );
  }

  String handleAesDecrypt(Map<String, Object?> args) {
    quota.consumeCrypto();
    final cipherText = requireString(
      args,
      'cipherBase64',
      maxBytes: policy.maxCryptoInputBytes * 2,
    );
    final keyStr = requireString(args, 'key', maxBytes: 256);
    final ivStr = args['iv'] is String ? args['iv']! as String : '';
    final mode = args['mode'] is String ? args['mode']! as String : 'cbc';
    final opts = args['options'] is Map
        ? args['options']! as Map
        : const <Object?, Object?>{};
    String optStr(String name, String fallback) =>
        opts[name] is String ? opts[name]! as String : fallback;
    final tagBits = opts['tagLengthBits'] is num
        ? (opts['tagLengthBits']! as num).toInt()
        : 128;

    return JsHostCrypto.aesDecrypt(
      cipherText: cipherText,
      key: keyStr,
      iv: ivStr,
      mode: mode,
      cipherEncoding: optStr('cipherEncoding', 'base64'),
      keyEncoding: optStr('keyEncoding', 'utf8'),
      ivEncoding: optStr('ivEncoding', 'utf8'),
      outputEncoding: optStr('outputEncoding', 'utf8'),
      aad: optStr('aad', ''),
      aadEncoding: optStr('aadEncoding', 'utf8'),
      tagLengthBits: tagBits,
      maxOutputBytes: policy.maxCryptoInputBytes,
      pluginId: pluginId,
    );
  }

  String handleCodecSingleText(
    Map<String, Object?> args,
    String key,
    String Function(String value) transform,
  ) {
    quota.consumeCodec();
    final value = requireString(
      args,
      key,
      maxBytes: policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    return transform(value);
  }

  Map<String, String> handleCodecParseSetCookies(Map<String, Object?> args) {
    quota.consumeCodec();
    final header = requireString(
      args,
      'setCookieHeader',
      maxBytes: policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    return JsHostCodec.parseSetCookies(header);
  }

  String handleCodecMergeCookieHeader(Map<String, Object?> args) {
    quota.consumeCodec();
    final existing = requireString(
      args,
      'existingCookie',
      maxBytes: policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    final incoming = requireString(
      args,
      'setCookieHeader',
      maxBytes: policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    return JsHostCodec.mergeCookieHeader(existing, incoming);
  }

  String handleCodecResolveUrl(Map<String, Object?> args) {
    quota.consumeCodec();
    final baseUrl = requireString(
      args,
      'baseUrl',
      maxBytes: 4096,
      allowEmpty: true,
    );
    final relativeUrl = requireString(
      args,
      'relativeUrl',
      maxBytes: 4096,
      allowEmpty: true,
    );
    return JsHostCodec.resolveUrl(baseUrl, relativeUrl);
  }

  Map<String, Object?> handleHlsParseM3u8(Map<String, Object?> args) {
    quota.consumeHls();
    final content = requireString(
      args,
      'content',
      maxBytes: policy.maxHlsInputBytes,
      allowEmpty: true,
    );
    final baseUrl = requireString(
      args,
      'baseUrl',
      maxBytes: 4096,
      allowEmpty: true,
    );
    final rawDuration = args['durationSec'];
    final durationHint = rawDuration is num && rawDuration.isFinite && rawDuration > 0
        ? rawDuration.toDouble()
        : null;
    return JsHostHls.parseM3u8(
      content,
      baseUrl,
      durationSecHint: durationHint,
    ).toJson();
  }

  bool handleLog(Map<String, Object?> args) {
    quota.consumeLog();
    final rawLevel = args['level'] is String ? args['level'] as String : 'INFO';
    final rawMsg = args['msg'] == null ? '' : args['msg'].toString();
    final safeMsg = JsOutputSanitizer.sanitizeLogText(
      rawMsg,
      maxLength: policy.maxLogEntryBytes,
    );
    onLog?.call(
      ZakoLogLevel.fromLabel(rawLevel),
      '[JsPlugin:$pluginId]',
      safeMsg,
    );
    return true;
  }

  String? handleKvGet(Map<String, Object?> args) {
    _requireKvPermission();
    final key = requireString(args, 'key', maxBytes: policy.maxKvKeyBytes);
    return kvStore.get(pluginId, key);
  }

  bool handleKvSet(Map<String, Object?> args) {
    _requireKvPermission();
    final key = requireString(args, 'key', maxBytes: policy.maxKvKeyBytes);
    final rawVal = args['value'];
    if (rawVal is! String) {
      throw JsSecurityViolationException(
        'KV 值必须为字符串',
        code: 'KV_VALUE_INVALID',
        pluginId: pluginId,
      );
    }
    kvStore.set(pluginId, key, rawVal);
    return true;
  }

  bool handleKvRemove(Map<String, Object?> args) {
    _requireKvPermission();
    final key = requireString(args, 'key', maxBytes: policy.maxKvKeyBytes);
    kvStore.remove(pluginId, key);
    return true;
  }

  void _requireKvPermission() {
    if (!manifest.hasPermission(JsPluginPermission.kvStorage)) {
      throw JsSecurityViolationException(
        '插件未声明 kvStorage 权限，禁止访问持久化存储',
        code: 'PERMISSION_DENIED',
        pluginId: pluginId,
      );
    }
  }

  /// Reads a required string host argument bounded by [maxBytes] UTF-8 bytes.
  String requireString(
    Map<String, Object?> args,
    String key, {
    required int maxBytes,
    bool allowEmpty = false,
  }) {
    final val = args[key];
    if (val is! String) {
      throw JsSecurityViolationException(
        '宿主接口缺少字符串参数 "$key"',
        code: 'INVALID_HOST_ARG',
        pluginId: pluginId,
      );
    }
    if (!allowEmpty && val.isEmpty) {
      throw JsSecurityViolationException(
        '宿主接口参数 "$key" 不能为空',
        code: 'INVALID_HOST_ARG',
        pluginId: pluginId,
      );
    }
    final byteLen = utf8.encode(val).length;
    if (byteLen > maxBytes) {
      throw JsSecurityViolationException(
        '宿主接口参数 "$key" 体积 $byteLen 字节超过上限 $maxBytes 字节',
        code: 'HOST_ARG_TOO_LARGE',
        pluginId: pluginId,
      );
    }
    return val;
  }
}
