import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'network_client_provider.dart';

const String kGithubLatestReleaseApiUrl =
    'https://api.github.com/repos/cherryblossomdrop/ZakoViewer/releases/latest';
const String kGithubLatestReleaseHtmlUrl =
    'https://github.com/cherryblossomdrop/ZakoViewer/releases/latest';
const String _kFallbackReleaseNotes =
    '当前处于限流降级通道，完整更新日志请前往发布页查看';

final RegExp _kDigitsOnlyRe = RegExp(r'^\d+$');
final RegExp _kReleaseTagPathRe = RegExp(r'/releases/tag/([^/?#]+)');
const Set<int> _kWebRedirectStatuses = {301, 302, 303, 307, 308};

/// Strips whitespace, leading `v`/`V`, and `+build` metadata from a version string.
String normalizeVersionTag(String raw) {
  var value = raw.trim();
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1).trim();
  }
  final plusIdx = value.indexOf('+');
  if (plusIdx != -1) {
    value = value.substring(0, plusIdx).trim();
  }
  return value;
}

/// Pure Dart semantic version comparator.
///
/// Returns `> 0` when [remote] is newer than [current], `< 0` when older,
/// and `0` when equal (ignoring leading `v` and `+build` metadata).
int compareSemVer(String remote, String current) {
  final r = _parseSemVer(remote);
  final c = _parseSemVer(current);

  final maxCore = r.core.length > c.core.length ? r.core.length : c.core.length;
  for (var i = 0; i < maxCore; i++) {
    final rv = i < r.core.length ? r.core[i] : 0;
    final cv = i < c.core.length ? c.core[i] : 0;
    if (rv != cv) return rv.compareTo(cv);
  }

  if (r.prerelease == null && c.prerelease == null) return 0;
  if (r.prerelease == null) return 1;
  if (c.prerelease == null) return -1;

  final rp = r.prerelease!;
  final cp = c.prerelease!;
  final minPre = rp.length < cp.length ? rp.length : cp.length;
  for (var i = 0; i < minPre; i++) {
    final a = rp[i];
    final b = cp[i];
    if (a == b) continue;
    final aIsNum = _kDigitsOnlyRe.hasMatch(a);
    final bIsNum = _kDigitsOnlyRe.hasMatch(b);
    if (aIsNum && bIsNum) {
      return int.parse(a).compareTo(int.parse(b));
    }
    if (aIsNum != bIsNum) {
      return aIsNum ? -1 : 1;
    }
    return a.compareTo(b);
  }
  return rp.length.compareTo(cp.length);
}

({List<int> core, List<String>? prerelease}) _parseSemVer(String raw) {
  final normalized = normalizeVersionTag(raw);
  if (normalized.isEmpty) {
    return (core: const [0, 0, 0], prerelease: null);
  }
  final dashIdx = normalized.indexOf('-');
  final corePart = dashIdx == -1 ? normalized : normalized.substring(0, dashIdx);
  final prePart = dashIdx == -1 ? '' : normalized.substring(dashIdx + 1).trim();
  final core = [
    for (final seg in corePart.split('.'))
      int.tryParse(seg.trim()) ?? 0,
  ];
  final prerelease = prePart.isEmpty
      ? null
      : [
          for (final seg in prePart.split('.'))
            if (seg.trim().isNotEmpty) seg.trim(),
        ];
  return (
    core: core.isEmpty ? const [0, 0, 0] : core,
    prerelease: (prerelease == null || prerelease.isEmpty) ? null : prerelease,
  );
}

/// Outcome category for an update check attempt.
enum AppUpdateCheckStatus { updateAvailable, upToDate, ignored, error }

/// Release metadata returned when a newer stable version is available.
@immutable
class AppUpdateInfo {
  const AppUpdateInfo({
    required this.version,
    required this.releaseNotes,
    required this.htmlUrl,
    this.assetUrl = '',
    this.publishedAt = '',
  });

  final String version;
  final String releaseNotes;
  final String htmlUrl;
  final String assetUrl;
  final String publishedAt;

  /// Prefers the platform-matched direct asset link and falls back to [htmlUrl].
  String get downloadUrl => assetUrl.isNotEmpty ? assetUrl : htmlUrl;
}

/// Structured result of calling [AppUpdateService.checkForUpdate].
@immutable
class AppUpdateCheckResult {
  const AppUpdateCheckResult._({
    required this.status,
    this.updateInfo,
    this.errorMessage,
  });

  const AppUpdateCheckResult.available(AppUpdateInfo info)
    : this._(status: AppUpdateCheckStatus.updateAvailable, updateInfo: info);

  const AppUpdateCheckResult.upToDate()
    : this._(status: AppUpdateCheckStatus.upToDate);

  const AppUpdateCheckResult.ignored(AppUpdateInfo info)
    : this._(status: AppUpdateCheckStatus.ignored, updateInfo: info);

  const AppUpdateCheckResult.error(String message)
    : this._(status: AppUpdateCheckStatus.error, errorMessage: message);

  final AppUpdateCheckStatus status;
  final AppUpdateInfo? updateInfo;
  final String? errorMessage;
}

/// Pure leaf service querying GitHub Releases for newer stable versions.
///
/// Accepts `currentVersion` explicitly so `core/network` stays cycle-free.
class AppUpdateService {
  AppUpdateService({
    required this._dio,
    TargetPlatform? targetPlatform,
    this.timeout = const Duration(seconds: 8),
    this.endpointUrl = kGithubLatestReleaseApiUrl,
    this.fallbackHtmlUrl = kGithubLatestReleaseHtmlUrl,
    this.onLog,
  }) : _targetPlatform = targetPlatform ?? defaultTargetPlatform;

  final Dio _dio;
  final TargetPlatform _targetPlatform;
  final Duration timeout;
  final String endpointUrl;
  final String fallbackHtmlUrl;
  final void Function(String level, String tag, String message)? onLog;

  String? _cachedEtag;
  Map<String, Object?>? _cachedReleasePayload;

  void _log(String level, String message) =>
      onLog?.call(level, 'AppUpdate', message);

  Future<AppUpdateCheckResult> checkForUpdate({
    required String currentVersion,
    String? ignoredVersion,
    bool respectIgnored = false,
    bool silent = false,
  }) async {
    final uri = Uri.tryParse(endpointUrl.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'https') {
      const msg = '更新地址无效，仅支持 HTTPS';
      _log(silent ? 'DEBUG' : 'WARN', msg);
      return const AppUpdateCheckResult.error(msg);
    }

    final normalizedCurrent = normalizeVersionTag(currentVersion);
    final userAgent =
        'ZakoViewer/$normalizedCurrent (Flutter; ${_targetPlatform.name})';

    try {
      final requestHeaders = <String, String>{
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': userAgent,
        if (_cachedEtag != null && _cachedEtag!.isNotEmpty)
          'If-None-Match': _cachedEtag!,
      };
      final response = await _dio
          .get<Object?>(
            endpointUrl,
            options: Options(
              headers: requestHeaders,
              sendTimeout: timeout,
              receiveTimeout: timeout,
              responseType: ResponseType.json,
              validateStatus: (status) => status != null && status < 500,
            ),
          )
          .timeout(timeout);

      final statusCode = response.statusCode ?? 0;
      if (statusCode == 304 && _cachedReleasePayload != null) {
        _log('DEBUG', 'GitHub API 304 Not Modified; reusing cached release payload');
        return _evaluateApiPayload(
          data: _cachedReleasePayload!,
          currentVersion: currentVersion,
          normalizedCurrent: normalizedCurrent,
          ignoredVersion: ignoredVersion,
          respectIgnored: respectIgnored,
          silent: silent,
        );
      }
      if (statusCode == 403 || statusCode == 429) {
        _log(
          silent ? 'DEBUG' : 'WARN',
          'GitHub API HTTP $statusCode, fallback=web_redirect',
        );
        return await _checkViaWebRedirectFallback(
          userAgent: userAgent,
          currentVersion: currentVersion,
          normalizedCurrent: normalizedCurrent,
          ignoredVersion: ignoredVersion,
          respectIgnored: respectIgnored,
          silent: silent,
        );
      }
      if (statusCode != 200) {
        final msg = '检查更新失败 (HTTP $statusCode)';
        _log(silent ? 'DEBUG' : 'WARN', msg);
        return AppUpdateCheckResult.error(msg);
      }

      final data = response.data;
      if (data is! Map) {
        const msg = '更新响应格式异常';
        _log(silent ? 'DEBUG' : 'WARN', msg);
        return const AppUpdateCheckResult.error(msg);
      }
      final payload = <String, Object?>{
        for (final entry in data.entries) entry.key.toString(): entry.value,
      };
      final etag = response.headers.value('etag')?.trim();
      if (etag != null && etag.isNotEmpty) {
        _cachedEtag = etag;
        _cachedReleasePayload = payload;
      }

      return _evaluateApiPayload(
        data: payload,
        currentVersion: currentVersion,
        normalizedCurrent: normalizedCurrent,
        ignoredVersion: ignoredVersion,
        respectIgnored: respectIgnored,
        silent: silent,
      );
    } on TimeoutException {
      const msg = '检查更新超时，请检查网络连接';
      _log(silent ? 'DEBUG' : 'WARN', msg);
      return const AppUpdateCheckResult.error(msg);
    } on DioException catch (e) {
      final msg = isNetworkTimeoutError(e)
          ? '检查更新超时，请检查网络连接'
          : '检查更新失败，请检查网络连接';
      _log(silent ? 'DEBUG' : 'WARN', 'Update check Dio error: ${e.type}');
      return AppUpdateCheckResult.error(msg);
    } catch (e) {
      const msg = '检查更新失败，请稍后重试';
      _log(silent ? 'DEBUG' : 'WARN', 'Update check error: $e');
      return const AppUpdateCheckResult.error(msg);
    }
  }

  AppUpdateCheckResult _evaluateApiPayload({
    required Map<String, Object?> data,
    required String currentVersion,
    required String normalizedCurrent,
    required String? ignoredVersion,
    required bool respectIgnored,
    required bool silent,
  }) {
    if (data['draft'] == true || data['prerelease'] == true) {
      _log('DEBUG', 'Skipping draft or prerelease entry');
      return const AppUpdateCheckResult.upToDate();
    }

    final tagName = (data['tag_name'] ?? '').toString().trim();
    final remoteVersion = normalizeVersionTag(tagName);
    if (remoteVersion.isEmpty) {
      const msg = '未解析到远端版本号';
      _log(silent ? 'DEBUG' : 'WARN', msg);
      return const AppUpdateCheckResult.error(msg);
    }

    if (compareSemVer(remoteVersion, currentVersion) <= 0) {
      _log(
        'INFO',
        'Already up to date (remote=$remoteVersion, current=$normalizedCurrent)',
      );
      return const AppUpdateCheckResult.upToDate();
    }

    final rawHtmlUrl = (data['html_url'] ?? '').toString().trim();
    final htmlUrl = _isHttpsUrl(rawHtmlUrl)
        ? rawHtmlUrl
        : kGithubLatestReleaseHtmlUrl;
    final assetUrl = _pickPlatformAssetUrl(data['assets']);
    final body = (data['body'] ?? '').toString().trim();
    final publishedAt = (data['published_at'] ?? '').toString().trim();

    return _finalizeUpdateInfo(
      info: AppUpdateInfo(
        version: remoteVersion,
        releaseNotes: body,
        htmlUrl: htmlUrl,
        assetUrl: assetUrl,
        publishedAt: publishedAt,
      ),
      ignoredVersion: ignoredVersion,
      respectIgnored: respectIgnored,
      sourceTag: 'api',
    );
  }

  Future<AppUpdateCheckResult> _checkViaWebRedirectFallback({
    required String userAgent,
    required String currentVersion,
    required String normalizedCurrent,
    required String? ignoredVersion,
    required bool respectIgnored,
    required bool silent,
  }) async {
    const rateLimitedMsg = '检查更新请求受限，请稍后再试';
    final fallbackUri = Uri.tryParse(fallbackHtmlUrl.trim());
    if (fallbackUri == null ||
        fallbackUri.scheme.toLowerCase() != 'https' ||
        fallbackUri.host.isEmpty) {
      _log(silent ? 'DEBUG' : 'WARN', 'Invalid fallbackHtmlUrl, fallback=web_redirect');
      return const AppUpdateCheckResult.error(rateLimitedMsg);
    }

    try {
      final resp = await _dio
          .get<String>(
            fallbackHtmlUrl,
            options: Options(
              headers: {
                'User-Agent': userAgent,
                'Accept': 'text/html',
              },
              followRedirects: false,
              maxRedirects: 0,
              responseType: ResponseType.plain,
              sendTimeout: timeout,
              receiveTimeout: timeout,
              validateStatus: (s) => s != null && s < 500,
            ),
          )
          .timeout(timeout);
      final status = resp.statusCode ?? 0;
      final location = resp.headers.value('location')?.trim() ?? '';
      if (!_kWebRedirectStatuses.contains(status) || location.isEmpty) {
        _log(
          silent ? 'DEBUG' : 'WARN',
          'Web redirect fallback failed (status=$status, fallback=web_redirect)',
        );
        return const AppUpdateCheckResult.error(rateLimitedMsg);
      }

      final match = _kReleaseTagPathRe.firstMatch(location);
      final rawTag = match?.group(1);
      if (rawTag == null || rawTag.isEmpty) {
        _log(
          silent ? 'DEBUG' : 'WARN',
          'Web redirect Location missing release tag (fallback=web_redirect)',
        );
        return const AppUpdateCheckResult.error(rateLimitedMsg);
      }
      final tag = Uri.decodeComponent(rawTag).trim();
      final remoteVersion = normalizeVersionTag(tag);
      if (remoteVersion.isEmpty) {
        _log(
          silent ? 'DEBUG' : 'WARN',
          'Web redirect fallback empty version tag (fallback=web_redirect)',
        );
        return const AppUpdateCheckResult.error(rateLimitedMsg);
      }

      if (compareSemVer(remoteVersion, currentVersion) <= 0) {
        _log(
          'INFO',
          'Already up to date (remote=$remoteVersion, current=$normalizedCurrent, fallback=web_redirect)',
        );
        return const AppUpdateCheckResult.upToDate();
      }

      final baseReleasesPath = _buildRepoBaseUrl(fallbackUri);
      final htmlUrl = '$baseReleasesPath/releases/tag/$tag';
      final assetUrl = _buildFallbackAssetUrl(
        repoBaseUrl: baseReleasesPath,
        tag: tag,
        version: remoteVersion,
      );
      return _finalizeUpdateInfo(
        info: AppUpdateInfo(
          version: remoteVersion,
          releaseNotes: _kFallbackReleaseNotes,
          htmlUrl: htmlUrl,
          assetUrl: assetUrl,
        ),
        ignoredVersion: ignoredVersion,
        respectIgnored: respectIgnored,
        sourceTag: 'web_redirect',
      );
    } on TimeoutException {
      _log(silent ? 'DEBUG' : 'WARN', 'Web redirect fallback timeout (fallback=web_redirect)');
      return const AppUpdateCheckResult.error(rateLimitedMsg);
    } on DioException catch (e) {
      _log(
        silent ? 'DEBUG' : 'WARN',
        'Web redirect fallback Dio error: ${e.type} (fallback=web_redirect)',
      );
      return const AppUpdateCheckResult.error(rateLimitedMsg);
    } catch (e) {
      _log(
        silent ? 'DEBUG' : 'WARN',
        'Web redirect fallback error: $e (fallback=web_redirect)',
      );
      return const AppUpdateCheckResult.error(rateLimitedMsg);
    }
  }

  AppUpdateCheckResult _finalizeUpdateInfo({
    required AppUpdateInfo info,
    required String? ignoredVersion,
    required bool respectIgnored,
    required String sourceTag,
  }) {
    final cleanIgnored = ignoredVersion?.trim() ?? '';
    if (respectIgnored &&
        cleanIgnored.isNotEmpty &&
        compareSemVer(info.version, cleanIgnored) == 0) {
      _log(
        'INFO',
        'Skipping ignored update version v${info.version} (fallback=$sourceTag)',
      );
      return AppUpdateCheckResult.ignored(info);
    }

    _log(
      'INFO',
      'Update available: v${info.version} (asset=${info.assetUrl.isNotEmpty ? "matched" : "html_fallback"}, fallback=$sourceTag)',
    );
    return AppUpdateCheckResult.available(info);
  }

  String _buildRepoBaseUrl(Uri fallbackUri) {
    final path = fallbackUri.path;
    final idx = path.indexOf('/releases/');
    final repoPath = idx != -1 ? path.substring(0, idx) : '';
    if (repoPath.isEmpty) {
      return 'https://github.com/cherryblossomdrop/ZakoViewer';
    }
    return Uri(
      scheme: 'https',
      host: fallbackUri.host,
      port: fallbackUri.hasPort ? fallbackUri.port : null,
      path: repoPath,
    ).toString();
  }

  String _buildFallbackAssetUrl({
    required String repoBaseUrl,
    required String tag,
    required String version,
  }) {
    final assetName = switch (_targetPlatform) {
      TargetPlatform.android => 'ZakoViewer-$version-arm64-v8a-release.apk',
      TargetPlatform.windows => 'ZakoViewer-$version-windows-x86_64-release-portable.zip',
      _ => '',
    };
    if (assetName.isEmpty) return '';
    return '$repoBaseUrl/releases/download/$tag/$assetName';
  }

  /// Opt-in silent startup check that sends zero requests when [autoCheckEnabled] is `false`.
  Future<AppUpdateInfo?> checkOnStartup({
    required bool autoCheckEnabled,
    required String currentVersion,
    String? ignoredVersion,
    Duration delay = const Duration(milliseconds: 2500),
  }) async {
    if (!autoCheckEnabled) {
      _log('DEBUG', 'Startup check skipped (reason=auto_check_disabled)');
      return null;
    }
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    final result = await checkForUpdate(
      currentVersion: currentVersion,
      ignoredVersion: ignoredVersion,
      respectIgnored: true,
      silent: true,
    );
    return result.status == AppUpdateCheckStatus.updateAvailable
        ? result.updateInfo
        : null;
  }

  String _pickPlatformAssetUrl(Object? rawAssets) {
    if (rawAssets is! List) return '';
    final suffix = switch (_targetPlatform) {
      TargetPlatform.android => 'arm64-v8a-release.apk',
      TargetPlatform.windows => 'windows-x86_64-release-portable.zip',
      _ => '',
    };
    if (suffix.isEmpty) return '';

    for (final entry in rawAssets) {
      if (entry is! Map) continue;
      final name = (entry['name'] ?? '').toString().trim().toLowerCase();
      final url = (entry['browser_download_url'] ?? '').toString().trim();
      if (name.endsWith(suffix) && _isHttpsUrl(url)) {
        return url;
      }
    }
    return '';
  }

  static bool _isHttpsUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    return uri != null &&
        uri.scheme.toLowerCase() == 'https' &&
        uri.host.isNotEmpty;
  }
}

/// Shared [AppUpdateService] backed by the lazy API Dio pool.
final appUpdateServiceProvider = Provider<AppUpdateService>(
  (ref) => AppUpdateService(
    dio: ref.watch(networkClientsProvider).apiDio,
    onLog: (level, tag, message) =>
        ref.read(logsProvider.notifier).appendLog(level, tag, message),
  ),
);
