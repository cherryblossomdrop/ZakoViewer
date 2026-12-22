import 'dart:io';

import 'package:flutter/foundation.dart';

/// Outbound HTTP/HTTPS proxy routing policy shared across Dart HTTP clients,
/// `libmpv`, and embedded WebViews.
enum NetworkProxyMode {
  direct('直连 / 兼容 TUN', '直连'),
  system('跟随系统代理', '系统代理'),
  custom('自定义 HTTP 代理', '自定义');

  const NetworkProxyMode(this.displayName, this.pillLabel);

  final String displayName;
  final String pillLabel;

  static NetworkProxyMode fromName(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    for (final value in values) {
      if (value.name == normalized) return value;
    }
    return NetworkProxyMode.direct;
  }
}

/// Immutable, validated network proxy configuration.
@immutable
class NetworkProxyConfig {
  const NetworkProxyConfig({
    this.mode = NetworkProxyMode.direct,
    this.host = '',
    this.port = 0,
    this.username = '',
    this.password = '',
  });

  const NetworkProxyConfig.direct() : this(mode: NetworkProxyMode.direct);

  const NetworkProxyConfig.system() : this(mode: NetworkProxyMode.system);

  const NetworkProxyConfig.custom({
    required String host,
    required int port,
    String username = '',
    String password = '',
  }) : this(
         mode: NetworkProxyMode.custom,
         host: host,
         port: port,
         username: username,
         password: password,
       );

  final NetworkProxyMode mode;
  final String host;
  final int port;
  final String username;
  final String password;

  bool get isValid {
    if (mode != NetworkProxyMode.custom) return true;
    return host.trim().isNotEmpty &&
        port >= 1 &&
        port <= 65535 &&
        !_containsControlOrWhitespace(host);
  }

  bool get hasAuth => username.isNotEmpty;

  String get _formattedHost {
    final trimmed = host.trim();
    if (trimmed.contains(':') && !trimmed.startsWith('[')) {
      return '[$trimmed]';
    }
    return trimmed;
  }

  String get hostPort => isValid && mode == NetworkProxyMode.custom
      ? '$_formattedHost:$port'
      : '';

  /// Proxy URL without embedded credentials (safe for logs and WebView flags).
  String get httpProxyUrl =>
      hostPort.isEmpty ? '' : 'http://$hostPort';

  /// Proxy URL including URL-encoded basic auth credentials for `libmpv`.
  String get httpProxyUrlWithAuth {
    if (hostPort.isEmpty) return '';
    if (!hasAuth) return httpProxyUrl;
    final user = Uri.encodeComponent(username);
    final pass = Uri.encodeComponent(password);
    return 'http://$user:$pass@$hostPort';
  }

  String get statusPillLabel => mode.pillLabel;

  /// Human-readable summary guaranteed never to expose proxy passwords.
  String get redactedSummary => switch (mode) {
    NetworkProxyMode.direct => '直连',
    NetworkProxyMode.system => '系统代理',
    NetworkProxyMode.custom =>
      isValid ? (hasAuth ? '自定义 ($hostPort, 已认证)' : '自定义 ($hostPort)') : '自定义 (未配置)',
  };

  /// Parses `host:port` or `http(s)://[user:pass@]host:port` into a validated
  /// [NetworkProxyConfig] with strict host, scheme, and port-range checks.
  static ({NetworkProxyConfig? config, String? error}) parseCustomProxyAddress(
    String raw, {
    String username = '',
    String password = '',
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return (config: null, error: '请输入代理地址，例如 127.0.0.1:7890');
    }
    if (_containsControlOrWhitespace(trimmed) || trimmed.contains(r'\')) {
      return (config: null, error: '代理地址不能包含空格、换行或反斜杠');
    }
    if (trimmed.startsWith('//')) {
      return (config: null, error: '请填写完整的 host:port 或 http://host:port');
    }

    var candidate = trimmed;
    final schemeSep = candidate.indexOf('://');
    if (schemeSep != -1) {
      final scheme = candidate.substring(0, schemeSep).toLowerCase();
      if (scheme != 'http' && scheme != 'https') {
        return (
          config: null,
          error: '仅支持 HTTP/HTTPS 代理，请填写混合端口或 HTTP 端口（不支持 $scheme://）',
        );
      }
    } else {
      candidate = 'http://$candidate';
    }

    final uri = Uri.tryParse(candidate);
    if (uri == null || !uri.hasAuthority) {
      return (config: null, error: '代理地址格式无效，示例：127.0.0.1:7890');
    }
    if ((uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      return (config: null, error: '代理地址不能包含路径、查询参数或锚点');
    }

    final cleanHost = _stripIpv6Brackets(uri.host.trim());
    if (cleanHost.isEmpty || _containsControlOrWhitespace(cleanHost)) {
      return (config: null, error: '代理主机名不能为空或包含非法字符');
    }
    if (!uri.hasPort || uri.port < 1 || uri.port > 65535) {
      return (config: null, error: '请输入合法端口号（1 - 65535）');
    }

    var resolvedUser = username.trim();
    var resolvedPass = password;
    if (uri.userInfo.isNotEmpty && resolvedUser.isEmpty) {
      final colonIdx = uri.userInfo.indexOf(':');
      if (colonIdx == -1) {
        resolvedUser = Uri.decodeComponent(uri.userInfo);
      } else {
        resolvedUser = Uri.decodeComponent(uri.userInfo.substring(0, colonIdx));
        resolvedPass = Uri.decodeComponent(uri.userInfo.substring(colonIdx + 1));
      }
    }
    if (_containsControlOrWhitespace(resolvedUser) ||
        resolvedPass.contains('\r') ||
        resolvedPass.contains('\n') ||
        resolvedPass.contains('\u0000')) {
      return (config: null, error: '代理认证凭据包含非法控制字符');
    }

    return (
      config: NetworkProxyConfig.custom(
        host: cleanHost,
        port: uri.port,
        username: resolvedUser,
        password: resolvedPass,
      ),
      error: null,
    );
  }

  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'host': host,
    'port': port,
    'username': username,
    'password': password,
  };

  factory NetworkProxyConfig.fromJson(Object? raw) {
    if (raw is! Map) return const NetworkProxyConfig.direct();
    final mode = NetworkProxyMode.fromName(raw['mode'] as String?);
    if (mode == NetworkProxyMode.direct) return const NetworkProxyConfig.direct();
    if (mode == NetworkProxyMode.system) return const NetworkProxyConfig.system();

    final host = raw['host'] is String ? (raw['host']! as String).trim() : '';
    final rawPort = raw['port'];
    final port = rawPort is num ? rawPort.toInt() : 0;
    final username =
        raw['username'] is String ? (raw['username']! as String).trim() : '';
    final password =
        raw['password'] is String ? raw['password']! as String : '';
    final parsed = NetworkProxyConfig.custom(
      host: host,
      port: port,
      username: username,
      password: password,
    );
    return parsed.isValid ? parsed : const NetworkProxyConfig.direct();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NetworkProxyConfig &&
          mode == other.mode &&
          host == other.host &&
          port == other.port &&
          username == other.username &&
          password == other.password;

  @override
  int get hashCode => Object.hash(mode, host, port, username, password);
}

final RegExp _kControlOrSpaceRe = RegExp(r'[\x00-\x20\x7f]');

bool _containsControlOrWhitespace(String value) =>
    _kControlOrSpaceRe.hasMatch(value);

String _stripIpv6Brackets(String host) {
  if (host.startsWith('[') && host.endsWith(']') && host.length >= 2) {
    return host.substring(1, host.length - 1);
  }
  return host;
}

/// Returns `true` when [rawHost] points to local loopback and must ALWAYS
/// bypass outbound HTTP proxies to prevent deadlocks with `LocalStreamProxy`.
bool isLoopbackProxyBypassHost(String rawHost) {
  var host = _stripIpv6Brackets(rawHost.trim().toLowerCase());
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty) return false;
  if (host == 'localhost' || host.endsWith('.localhost')) return true;
  final ip = InternetAddress.tryParse(host);
  return ip != null && ip.isLoopback;
}

/// Process-wide reactive proxy routing snapshot shared by all network layers.
class NetworkProxyRuntime {
  NetworkProxyRuntime._();

  static NetworkProxyConfig _current = const NetworkProxyConfig.direct();
  static String? _platformSystemProxyHostPort;
  static int _revision = 0;

  static NetworkProxyConfig get current => _current;
  static String? get platformSystemProxyHostPort => _platformSystemProxyHostPort;
  static int get revision => _revision;

  static void setCurrent(NetworkProxyConfig config) {
    if (_current == config) return;
    _current = config;
    _revision++;
  }

  static void setPlatformSystemProxy(String? rawHostPort) {
    final normalized = _normalizeSystemProxyHostPort(rawHostPort);
    if (_platformSystemProxyHostPort == normalized) return;
    _platformSystemProxyHostPort = normalized;
    _revision++;
  }

  @visibleForTesting
  static void resetForTest() {
    _current = const NetworkProxyConfig.direct();
    _platformSystemProxyHostPort = null;
    _revision = 0;
  }

  static String? _normalizeSystemProxyHostPort(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parsed = NetworkProxyConfig.parseCustomProxyAddress(trimmed);
    return parsed.config?.hostPort;
  }

  /// Resolves Dart `HttpClient.findProxy` directive for [uri].
  ///
  /// Loopback hosts (`127.0.0.0/8`, `::1`, `localhost`) are ALWAYS `'DIRECT'`.
  static String resolveDartFindProxy(
    Uri uri,
    NetworkProxyConfig config, {
    Map<String, String>? environmentOverride,
    String? systemProxyOverride,
  }) {
    if (isLoopbackProxyBypassHost(uri.host)) return 'DIRECT';
    return switch (config.mode) {
      NetworkProxyMode.direct => 'DIRECT',
      NetworkProxyMode.custom =>
        config.isValid ? 'PROXY ${config.hostPort}' : 'DIRECT',
      NetworkProxyMode.system => _resolveSystemFindProxy(
        uri,
        environmentOverride: environmentOverride,
        systemProxyOverride: systemProxyOverride,
      ),
    };
  }

  static String _resolveSystemFindProxy(
    Uri uri, {
    Map<String, String>? environmentOverride,
    String? systemProxyOverride,
  }) {
    final fromEnv = HttpClient.findProxyFromEnvironment(
      uri,
      environment: environmentOverride,
    );
    if (fromEnv.trim().toUpperCase() != 'DIRECT') {
      return fromEnv;
    }
    final platform =
        _normalizeSystemProxyHostPort(systemProxyOverride) ??
        _platformSystemProxyHostPort;
    return platform != null && platform.isNotEmpty ? 'PROXY $platform' : 'DIRECT';
  }

  /// Resolves an HTTP proxy URL for external media engines such as `libmpv`.
  ///
  /// Loopback targets ALWAYS return `''` (never proxied).
  static String resolveExternalHttpProxyUrl(
    Uri targetUri,
    NetworkProxyConfig config, {
    Map<String, String>? environmentOverride,
    String? systemProxyOverride,
  }) {
    if (isLoopbackProxyBypassHost(targetUri.host)) return '';
    if (config.mode == NetworkProxyMode.direct) return '';
    if (config.mode == NetworkProxyMode.custom) {
      return config.isValid ? config.httpProxyUrlWithAuth : '';
    }
    final directive = _resolveSystemFindProxy(
      targetUri,
      environmentOverride: environmentOverride,
      systemProxyOverride: systemProxyOverride,
    );
    final match = RegExp(
      r'\bPROXY\s+([^\s;]+)',
      caseSensitive: false,
    ).firstMatch(directive);
    final hp = match?.group(1)?.trim() ?? '';
    if (hp.isEmpty) return '';
    return hp.contains('://') ? hp : 'http://$hp';
  }

  /// Configures [client] proxy routing and optional custom basic-auth credentials.
  ///
  /// When [config] is `null`, [findProxy] and [authenticateProxy] read
  /// [current] dynamically on every request so long-lived `Dio` pools switch
  /// proxy settings immediately without recreation.
  static void configureHttpClientProxy(
    HttpClient client, [
    NetworkProxyConfig? config,
    Map<String, String>? environmentOverride,
  ]) {
    NetworkProxyConfig resolveConfig() => config ?? _current;
    client.findProxy = (Uri uri) => resolveDartFindProxy(
      uri,
      resolveConfig(),
      environmentOverride: environmentOverride,
    );
    client.authenticateProxy = (String host, int port, String scheme, String? realm) async {
      final active = resolveConfig();
      if (active.mode == NetworkProxyMode.custom &&
          active.isValid &&
          active.hasAuth &&
          _stripIpv6Brackets(host.trim().toLowerCase()) ==
              _stripIpv6Brackets(active.host.trim().toLowerCase()) &&
          port == active.port) {
        client.addProxyCredentials(
          active.host,
          active.port,
          realm ?? '',
          HttpClientBasicCredentials(active.username, active.password),
        );
        return true;
      }
      return false;
    };
  }
}
