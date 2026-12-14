import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Default minimum valid media file size (32 KiB) to reject tiny `.m3u8` / HTML error payloads.
const int kDefaultMinValidMediaBytes = 32 * 1024;

/// Thrown when a download response or written artifact is non-media content
/// (such as an HTML error page, raw `.m3u8` playlist text, or truncated file).
class InvalidDownloadContentException implements IOException {
  const InvalidDownloadContentException(this.reason, {this.detail = ''});

  /// Concise human-readable error shown on the download task card.
  final String reason;

  /// Technical diagnostic details for structured logs.
  final String detail;

  @override
  String toString() => detail.isEmpty ? reason : '$reason ($detail)';
}

final RegExp _kM3u8UrlRe = RegExp(
  r'\.m3u8(?:$|[?#&])',
  caseSensitive: false,
);

/// Returns `true` when [url] looks like an HLS `.m3u8` playlist URL.
bool isHlsPlaylistUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  final target = uri != null ? '${uri.path}?${uri.query}' : trimmed;
  return _kM3u8UrlRe.hasMatch(target);
}

/// Returns `true` when [contentType] identifies an HLS playlist (`mpegurl`).
bool isHlsContentType(String? contentType) {
  final lower = (contentType ?? '').trim().toLowerCase();
  if (lower.isEmpty) return false;
  return lower.contains('mpegurl') || lower.contains('m3u8');
}

/// Returns `true` when [contentType] indicates an HTML, XML, or JSON error payload.
bool isHtmlOrErrorContentType(String? contentType) {
  final lower = (contentType ?? '').trim().toLowerCase();
  if (lower.isEmpty) return false;
  return lower.contains('text/html') ||
      lower.contains('application/xhtml') ||
      lower.contains('application/json') ||
      lower.contains('text/xml') ||
      lower.contains('application/xml');
}

/// Returns `true` when [headBytes] begins with forbidden playlist/HTML/JSON text magic.
bool isForbiddenTextMagic(Uint8List headBytes) {
  if (headBytes.isEmpty) return false;
  var offset = 0;
  // Skip UTF-8 BOM if present.
  if (headBytes.length >= 3 &&
      headBytes[0] == 0xEF &&
      headBytes[1] == 0xBB &&
      headBytes[2] == 0xBF) {
    offset = 3;
  }
  while (offset < headBytes.length) {
    final b = headBytes[offset];
    if (b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D) {
      offset++;
      continue;
    }
    break;
  }
  if (offset >= headBytes.length) return false;
  final end = (offset + 64).clamp(offset, headBytes.length);
  final prefix = ascii.decode(
    headBytes.sublist(offset, end),
    allowInvalid: true,
  ).toUpperCase();
  return prefix.startsWith('#EXTM3U') ||
      prefix.startsWith('<!DOCTYPE') ||
      prefix.startsWith('<HTML') ||
      prefix.startsWith('<HEAD') ||
      prefix.startsWith('<BODY') ||
      prefix.startsWith('<SCRIPT') ||
      prefix.startsWith('<?XML') ||
      prefix.startsWith('{"');
}

/// Validates HTTP status code and `Content-Type` before saving a direct file stream.
void validateDirectResponse({
  required int? statusCode,
  required String? contentType,
  required String url,
}) {
  if (statusCode != null && statusCode >= 400) {
    final reason = (statusCode == 401 ||
            statusCode == 403 ||
            statusCode == 404 ||
            statusCode == 410)
        ? '链接已失效'
        : (statusCode == 429 || statusCode == 503)
        ? '服务器限流'
        : '服务器异常';
    throw InvalidDownloadContentException(
      reason,
      detail: 'HTTP $statusCode for $url',
    );
  }
  if (isHlsContentType(contentType)) {
    throw InvalidDownloadContentException(
      'HLS 流需走分片下载',
      detail: 'Unexpected HLS contentType=$contentType for $url',
    );
  }
  if (isHtmlOrErrorContentType(contentType)) {
    throw InvalidDownloadContentException(
      '链接返回无效网页',
      detail: 'Unexpected contentType=$contentType for $url',
    );
  }
}

/// Validates that [file] exists, meets [minBytes], and has no forbidden text magic header.
Future<int> validateDownloadedMediaFile(
  File file, {
  int minBytes = kDefaultMinValidMediaBytes,
}) async {
  if (!await file.exists()) {
    throw const InvalidDownloadContentException(
      '文件校验失败（文件不存在）',
      detail: 'Output file missing before validation',
    );
  }
  final length = await file.length();
  if (length < minBytes) {
    throw InvalidDownloadContentException(
      '文件校验失败（内容过小）',
      detail: 'File size $length B < minimum $minBytes B (${file.path})',
    );
  }
  final raf = await file.open(mode: FileMode.read);
  final Uint8List head;
  try {
    final readLen = length < 512 ? length : 512;
    head = await raf.read(readLen);
  } finally {
    await raf.close();
  }
  if (isForbiddenTextMagic(head)) {
    throw InvalidDownloadContentException(
      '文件校验失败（非视频内容）',
      detail: 'Detected playlist/HTML/JSON magic header in ${file.path}',
    );
  }
  return length;
}

/// Best-effort cleanup of incomplete `.part` / `.meta` files after validation failure.
Future<void> cleanupDirtyDownloadFiles(List<File> files) async {
  for (final file in files) {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
