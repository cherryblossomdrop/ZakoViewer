import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'js_output_sanitizer.dart';
import 'js_plugin_manifest.dart';

/// Severity of a static plugin audit finding.
enum JsAuditSeverity { info, warning, critical }

/// Individual static audit issue reported before any JS runtime starts.
@immutable
class JsAuditFinding {
  const JsAuditFinding({
    required this.code,
    required this.severity,
    required this.message,
    this.line,
  });

  final String code;
  final JsAuditSeverity severity;
  final String message;
  final int? line;
}

/// Structured report produced by [auditPluginSource] for UI review and gates.
@immutable
class JsPluginAuditReport {
  const JsPluginAuditReport({
    required this.passed,
    required this.sha256,
    required this.byteLength,
    required this.findings,
    this.manifest,
  });

  final bool passed;
  final String sha256;
  final int byteLength;
  final JsPluginManifest? manifest;
  final List<JsAuditFinding> findings;

  List<JsAuditFinding> get criticalFindings => findings
      .where((f) => f.severity == JsAuditSeverity.critical)
      .toList(growable: false);
}

final List<_ForbiddenPatternRule> _kForbiddenJsPatterns = [
  _ForbiddenPatternRule(
    code: 'FORBIDDEN_EVAL',
    regex: RegExp(r'''(?:\beval\s*\(|(?:\[\s*['"]eval['"]\s*\]))'''),
    message: '禁止调用或索引动态 eval',
  ),
  _ForbiddenPatternRule(
    code: 'FORBIDDEN_FUNCTION_CTOR',
    regex: RegExp(r'\bFunction\s*\('),
    message: '禁止通过 new Function / Function() 动态编译脚本',
  ),
  _ForbiddenPatternRule(
    code: 'FORBIDDEN_DYNAMIC_IMPORT',
    regex: RegExp(r'\bimport\s*\('),
    message: '禁止动态 import() 远端或本地模块',
  ),
  _ForbiddenPatternRule(
    code: 'FORBIDDEN_WASM',
    regex: RegExp(r'\bWebAssembly\b'),
    message: '禁止加载或编译 WebAssembly',
  ),
  _ForbiddenPatternRule(
    code: 'FORBIDDEN_ATOMICS_SAB',
    regex: RegExp(r'\b(?:Atomics|SharedArrayBuffer)\b'),
    message: '禁止访问 Atomics 或 SharedArrayBuffer',
  ),
  _ForbiddenPatternRule(
    code: 'FORBIDDEN_CTOR_CHAIN',
    regex: RegExp(
      r'''constructor\s*(?:\.\s*constructor|\[\s*['"]constructor['"]\s*\])''',
    ),
    message: '禁止通过 constructor.constructor 链逃逸沙箱',
  ),
  _ForbiddenPatternRule(
    code: 'FORBIDDEN_QJS_SYS_MODULE',
    regex: RegExp(
      r'''(?:from|import)\s+['"](?:std|os|bjson)['"]''',
    ),
    message: '禁止导入 QuickJS 原生系统模块 (std/os/bjson)',
  ),
];

/// Runs pre-execution static integrity, bytecode, manifest, domain, and source
/// security checks on [rawBytes] before any QuickJS-NG context is created.
JsPluginAuditReport auditPluginSource(
  Uint8List rawBytes, {
  String? expectedSha256,
  JsSandboxPolicy policy = const JsSandboxPolicy(),
}) {
  final findings = <JsAuditFinding>[];
  final actualSha256 = sha256.convert(rawBytes).toString().toLowerCase();

  if (expectedSha256 != null &&
      expectedSha256.trim().toLowerCase() != actualSha256) {
    findings.add(
      const JsAuditFinding(
        code: 'SHA256_MISMATCH',
        severity: JsAuditSeverity.critical,
        message: '插件文件 SHA-256 指纹与预期不一致，疑似已被篡改',
      ),
    );
  }

  if (rawBytes.isEmpty) {
    findings.add(
      const JsAuditFinding(
        code: 'EMPTY_SOURCE',
        severity: JsAuditSeverity.critical,
        message: '插件源码为空',
      ),
    );
    return _buildReport(actualSha256, rawBytes.length, null, findings);
  }

  if (rawBytes.length > policy.maxSourceBytes) {
    findings.add(
      JsAuditFinding(
        code: 'SOURCE_TOO_LARGE',
        severity: JsAuditSeverity.critical,
        message: '插件源码 ${rawBytes.length} 字节超出上限 ${policy.maxSourceBytes} 字节',
      ),
    );
  }

  final binaryReason = _detectBinaryOrBytecode(rawBytes);
  if (binaryReason != null) {
    findings.add(
      JsAuditFinding(
        code: 'BINARY_OR_BYTECODE_REJECTED',
        severity: JsAuditSeverity.critical,
        message: binaryReason,
      ),
    );
    return _buildReport(actualSha256, rawBytes.length, null, findings);
  }

  final String source;
  try {
    source = utf8.decode(rawBytes, allowMalformed: false);
  } on FormatException {
    findings.add(
      const JsAuditFinding(
        code: 'INVALID_UTF8',
        severity: JsAuditSeverity.critical,
        message: '插件文件包含非法 UTF-8 编码',
      ),
    );
    return _buildReport(actualSha256, rawBytes.length, null, findings);
  }

  JsPluginManifest? manifest;
  try {
    manifest = JsPluginManifestParser.parseFromSource(
      source,
      sha256: actualSha256,
      policy: policy,
    );
  } on JsManifestException catch (e) {
    findings.add(
      JsAuditFinding(
        code: e.code,
        severity: JsAuditSeverity.critical,
        message: e.message,
      ),
    );
  }

  if (manifest != null) {
    for (final domain in manifest.allowedDomains) {
      final domainError = _auditAllowedDomain(domain);
      if (domainError != null) {
        findings.add(
          JsAuditFinding(
            code: 'UNSAFE_ALLOWED_DOMAIN',
            severity: JsAuditSeverity.critical,
            message: domainError,
          ),
        );
      }
    }
    if (manifest.permissions.contains(JsPluginPermission.webviewChallenge)) {
      findings.add(
        const JsAuditFinding(
          code: 'PRIVILEGED_PERMISSION_WEBVIEW',
          severity: JsAuditSeverity.info,
          message: '插件声明了受控人机验证弹窗权限 (webviewChallenge)',
        ),
      );
    }
  }

  final stripped = _stripJsCommentsPreservingLines(source);
  final lines = const LineSplitter().convert(stripped);
  for (var idx = 0; idx < lines.length; idx++) {
    final lineText = lines[idx];
    for (final rule in _kForbiddenJsPatterns) {
      if (rule.regex.hasMatch(lineText)) {
        findings.add(
          JsAuditFinding(
            code: rule.code,
            severity: JsAuditSeverity.critical,
            message: '${rule.message} (第 ${idx + 1} 行)',
            line: idx + 1,
          ),
        );
      }
    }
  }

  return _buildReport(actualSha256, rawBytes.length, manifest, findings);
}

JsPluginAuditReport _buildReport(
  String sha256Hex,
  int byteLength,
  JsPluginManifest? manifest,
  List<JsAuditFinding> findings,
) {
  final hasCritical = findings.any((f) => f.severity == JsAuditSeverity.critical);
  return JsPluginAuditReport(
    passed: !hasCritical && manifest != null,
    sha256: sha256Hex,
    byteLength: byteLength,
    manifest: manifest,
    findings: List<JsAuditFinding>.unmodifiable(findings),
  );
}

String? _detectBinaryOrBytecode(Uint8List bytes) {
  if (bytes.contains(0)) {
    return '检测到空字节 (0x00)，拒绝二进制/QuickJS 字节码载荷';
  }
  final b0 = bytes[0];
  // QuickJS bytecode header versions & binary magic headers (ELF, PE, ZIP).
  if (b0 >= 0x01 && b0 <= 0x08) {
    return '检测到疑似 QuickJS 编译字节码魔数 (0x${b0.toRadixString(16)})';
  }
  if (bytes.length >= 2 && b0 == 0x4D && bytes[1] == 0x5A) {
    return '检测到 PE 可执行文件魔数';
  }
  if (bytes.length >= 4 &&
      ((b0 == 0x7F && bytes[1] == 0x45 && bytes[2] == 0x4C && bytes[3] == 0x46) ||
          (b0 == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04))) {
    return '检测到 ELF/ZIP 二进制魔数';
  }
  for (final byte in bytes) {
    if (byte < 0x09 || (byte > 0x0D && byte < 0x20 && byte != 0x1B) || byte == 0x7F) {
      return '检测到非文本控制字节 0x${byte.toRadixString(16)}，仅允许纯 UTF-8 JS 源码';
    }
  }
  return null;
}

String? _auditAllowedDomain(String domain) {
  if (domain.contains('*')) {
    return '白名单域名禁止使用通配符 "*": "$domain"';
  }
  if (domain.contains('/') ||
      domain.contains(':') ||
      domain.contains('@') ||
      domain.contains(r'\') ||
      RegExp(r'\s').hasMatch(domain)) {
    return '白名单域名格式非法: "$domain"';
  }
  final normalized = normalizeHost(domain);
  if (normalized.isEmpty ||
      isLocalOrInternalHostname(normalized) ||
      isNonConventionalIpHost(normalized)) {
    return '白名单域名禁止指向本机、内网或非常规 IP: "$domain"';
  }
  if (InternetAddress.tryParse(normalized) != null) {
    return '白名单域名禁止直接使用 IP 字面量: "$domain"';
  }
  if (!normalized.contains('.')) {
    return '白名单域名必须包含完整多级域名: "$domain"';
  }
  return null;
}

String _stripJsCommentsPreservingLines(String input) {
  final buf = StringBuffer();
  var i = 0;
  final n = input.length;
  while (i < n) {
    final c = input[i];
    final next = i + 1 < n ? input[i + 1] : '';
    if (c == '\'' || c == '"' || c == '`') {
      final quote = c;
      buf.write(quote);
      i++;
      while (i < n) {
        final sc = input[i];
        if (sc == r'\' && i + 1 < n) {
          buf.write(input.substring(i, i + 2));
          i += 2;
          continue;
        }
        buf.write(sc);
        i++;
        if (sc == quote) break;
      }
      continue;
    }
    if (c == '/' && next == '/') {
      i += 2;
      while (i < n && input[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '/' && next == '*') {
      i += 2;
      while (i < n) {
        if (input[i] == '*' && i + 1 < n && input[i + 1] == '/') {
          i += 2;
          break;
        }
        if (input[i] == '\n') buf.write('\n');
        i++;
      }
      continue;
    }
    buf.write(c);
    i++;
  }
  return buf.toString();
}

class _ForbiddenPatternRule {
  const _ForbiddenPatternRule({
    required this.code,
    required this.regex,
    required this.message,
  });

  final String code;
  final RegExp regex;
  final String message;
}
