/// Extracts only the hostname portion of [rawUrl] for safe diagnostic logging
/// without leaking paths or query parameters.
String extractLogHost(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return '';
  return uri.host;
}

/// Redacts sensitive query parameters and header secrets inside [rawUrl].
String redactUrlForLog(String rawUrl) => redactLogMessage(rawUrl);

final RegExp _kHeaderSecretRe = RegExp(
  r'\b(Set-Cookie|Cookie|Authorization)\s*:\s*(?:(?!(?:Set-Cookie|Cookie|Authorization)\s*:)[^\r\n|])+',
  caseSensitive: false,
);

/// Matches sensitive URL query parameters (strictly preceded by `?` or `&`).
///
/// Matches existing `[REDACTED]` tokens atomically so repeated redaction is
/// strictly idempotent and never appends duplicate `]` characters.
final RegExp _kUrlQuerySecretRe = RegExp(
  r'([?&])(t|s|token|key|sig|sign|signature|auth|authorization|pass|password|pwd|cookie|secret|jwt|session|session_id|access_token|apikey|api_key)\s*=\s*(?:\[REDACTED\]+|[^\s&,\r\n)}\]"\x27#]+)',
  caseSensitive: false,
);

/// Matches case-insensitive high-confidence sensitive keys across structured
/// `key=value` log text while leaving internal diagnostic fields (`session=`,
/// `page=`, `order=`, `quality=`, `status=`, `line=`, `items=`, `elapsedMs=`)
/// intact.
final RegExp _kKvSecretRe = RegExp(
  r'(^|[,\s{(])(token|key|sig|sign|signature|auth|authorization|pass|password|pwd|cookie|secret|jwt|session_id|access_token|apikey|api_key)\s*=\s*(?:\[REDACTED\]+|[^\s&,\r\n)}\]"\x27#]+)',
  caseSensitive: false,
);

/// Masks sensitive credentials in diagnostic log messages, URLs, and stack
/// traces before entries are stored or exported.
///
/// - HTTP headers (case-insensitive): `Authorization:`, `Cookie:`, `Set-Cookie:`
/// - URL query keys (case-insensitive, `?`/`&`-prefixed): `t`, `s`, `token`,
///   `key`, `sig`, `sign`, `signature`, `auth`, `authorization`, `pass`,
///   `password`, `pwd`, `cookie`, `secret`, `jwt`, `session`, `session_id`,
///   `access_token`, `apikey`, `api_key`.
/// - Structured `key=value` fields exclude `session=` so internal playback
///   session IDs remain readable in diagnostic logs.
String redactLogMessage(String message) {
  if (message.isEmpty) return message;
  var masked = message.replaceAllMapped(_kHeaderSecretRe, (m) {
    final headerName = m.group(1)!;
    return '$headerName: [REDACTED]';
  });
  masked = masked.replaceAllMapped(_kUrlQuerySecretRe, (m) {
    final prefix = m.group(1)!;
    final param = m.group(2)!;
    return '$prefix$param=[REDACTED]';
  });
  masked = masked.replaceAllMapped(_kKvSecretRe, (m) {
    final prefix = m.group(1)!;
    final param = m.group(2)!;
    return '$prefix$param=[REDACTED]';
  });
  return masked;
}
