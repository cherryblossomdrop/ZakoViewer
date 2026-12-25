import 'dart:io' show Directory, File, Platform, Process, ProcessStartMode;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:permission_handler/permission_handler.dart';

import 'platform_capability_models.dart';
import 'platform_storage_bridge.dart';

export 'platform_capability_models.dart';
part 'android_capabilities_bridge.dart';

List<String> _dedupeCleanPaths(Iterable<String> raw, {bool posix = false}) {
  final seen = <String>{};
  final result = <String>[];
  for (final entry in raw) {
    final trimmed = entry.trim();
    if (trimmed.isEmpty) continue;
    final normalized = posix
        ? path.posix.normalize(trimmed.replaceAll(r'\', '/'))
        : trimmed.replaceAll(RegExp(r'[/\\]+$'), '');
    if (normalized.isNotEmpty && seen.add(normalized)) {
      result.add(normalized);
    }
  }
  return List<String>.unmodifiable(result);
}

/// Pure-Dart abstraction over OS capabilities: external players, launcher icons,
/// public file export, and runtime storage permissions.
abstract interface class PlatformCapabilitiesBridge {
  bool get supportsThemeColorCustomization;
  bool get supportsDynamicLauncherIcon;
  List<String> get supportedHwDecModes;
  List<String> get supportedPlayerEngines;
  bool get usesDesktopMouseWheelControls;
  bool get supportsSystemShareSheet;

  List<String> candidateDownloadDirectories(AppStoragePaths paths);
  Future<List<String>> listBrowsableRoots(AppStoragePaths paths);
  Future<List<ExternalPlayerApp>> queryExternalPlayers();
  Future<bool> launchExternalPlayer({
    required String urlOrPath,
    String? playerId,
    String? title,
    Map<String, String> headers = const {},
  });
  Future<void> syncLauncherIcon({
    String iconStyle = 'color',
    required bool followTheme,
    required int? seedColorArgb,
  });
  Future<PublicExportResult?> exportPublicFileDetailed({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  });
  Future<String?> exportPublicFile({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  });
  Future<bool> shareExportedFile({
    required String shareTarget,
    required String mimeType,
    required String title,
  });
  Future<void> setKeepScreenOn(bool enabled);
  Future<bool> checkStoragePermission();
  Future<bool> requestStoragePermission();
  Future<({String cookie, String userAgent})> readWebViewClearance(
    String url, {
    String? userDataPath,
    String? additionalArguments,
  });
  Future<String> resolveSystemHttpProxy();
  Future<bool> syncWebViewProxy({
    required String mode,
    String proxyUrl = '',
  });

  /// Deletes native WebView cookies for exactly [domains] (callers must
  /// already exclude domains shared with other installed plugins).
  /// Returns `false` honestly when the platform cannot perform the clear;
  /// an empty [domains] list is a successful no-op.
  Future<bool> clearWebViewCookies(
    List<String> domains, {
    String? userDataPath,
    String? additionalArguments,
  });
  Future<bool> openExternalUrl(String url);
}

/// Factory returning the active platform's [PlatformCapabilitiesBridge].
PlatformCapabilitiesBridge createPlatformCapabilitiesBridge({
  required String portableRootDir,
  PlatformDiagnosticLogger? onDiagnostic,
}) {
  if (kIsWeb) return NoopCapabilitiesBridge();
  if (Platform.isWindows) {
    return WindowsCapabilitiesBridge(
      portableRootDir: portableRootDir,
      onDiagnostic: onDiagnostic,
    );
  }
  if (Platform.isAndroid) return AndroidCapabilitiesBridge(onDiagnostic: onDiagnostic);
  return NoopCapabilitiesBridge();
}

/// Deterministic no-op capabilities bridge used in tests and unsupported targets.
class NoopCapabilitiesBridge implements PlatformCapabilitiesBridge {
  NoopCapabilitiesBridge({
    this.supportsThemeColorCustomization = true,
    this.supportsDynamicLauncherIcon = true,
    this.supportedHwDecModes = kAndroidHwDecModes,
    this.supportedPlayerEngines = kAndroidPlayerEngines,
    this.usesDesktopMouseWheelControls = false,
  });

  @override
  final bool supportsThemeColorCustomization;
  @override
  final bool supportsDynamicLauncherIcon;
  @override
  final List<String> supportedHwDecModes;
  @override
  final List<String> supportedPlayerEngines;
  @override
  final bool usesDesktopMouseWheelControls;
  String? lastOpenedUrl;
  int openUrlCallCount = 0;
  bool openUrlSuccess = true;
  List<String> lastClearedWebViewDomains = const [];
  bool clearWebViewCookiesResult = true;

  @override
  bool get supportsSystemShareSheet => false;

  @override
  List<String> candidateDownloadDirectories(AppStoragePaths paths) =>
      _dedupeCleanPaths([
        if (paths.defaultDownloadsDir.isNotEmpty) paths.defaultDownloadsDir,
        if (paths.cacheDir.isNotEmpty) '${paths.cacheDir}/downloads',
        './data/cache/downloads',
        './data/downloads',
      ]);

  @override
  Future<List<String>> listBrowsableRoots(AppStoragePaths paths) async =>
      candidateDownloadDirectories(paths);

  @override
  Future<List<ExternalPlayerApp>> queryExternalPlayers() async => kPresetExternalPlayers;
  @override
  Future<bool> launchExternalPlayer({
    required String urlOrPath,
    String? playerId,
    String? title,
    Map<String, String> headers = const {},
  }) async => urlOrPath.trim().isNotEmpty;
  @override
  Future<void> syncLauncherIcon({
    String iconStyle = 'color',
    required bool followTheme,
    required int? seedColorArgb,
  }) async {}
  @override
  Future<PublicExportResult?> exportPublicFileDetailed({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  }) async => null;
  @override
  Future<String?> exportPublicFile({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  }) async => null;
  @override
  Future<bool> shareExportedFile({
    required String shareTarget,
    required String mimeType,
    required String title,
  }) async => false;
  @override
  Future<void> setKeepScreenOn(bool enabled) async {}
  @override
  Future<bool> checkStoragePermission() async => true;
  @override
  Future<bool> requestStoragePermission() async => true;
  @override
  Future<({String cookie, String userAgent})> readWebViewClearance(
    String url, {
    String? userDataPath,
    String? additionalArguments,
  }) async => (cookie: '', userAgent: '');

  @override
  Future<String> resolveSystemHttpProxy() async => '';

  @override
  Future<bool> syncWebViewProxy({
    required String mode,
    String proxyUrl = '',
  }) async => true;

  @override
  Future<bool> clearWebViewCookies(
    List<String> domains, {
    String? userDataPath,
    String? additionalArguments,
  }) async {
    lastClearedWebViewDomains = List<String>.unmodifiable(domains);
    return clearWebViewCookiesResult;
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return false;
    }
    lastOpenedUrl = uri.toString();
    openUrlCallCount += 1;
    return openUrlSuccess;
  }
}

/// Portable Windows implementation: discovers players on disk without Registry
/// access and keeps all exported files strictly inside [portableRootDir].
class WindowsCapabilitiesBridge implements PlatformCapabilitiesBridge {
  WindowsCapabilitiesBridge({
    required this.portableRootDir,
    this.onDiagnostic,
  });

  static const String _tag = 'WindowsCapabilities';
  static const MethodChannel _windowsChannel = MethodChannel(
    'moe.zako.viewer/windows_capabilities',
  );
  final String portableRootDir;
  final PlatformDiagnosticLogger? onDiagnostic;

  @override
  bool get supportsThemeColorCustomization => false;
  @override
  bool get supportsDynamicLauncherIcon => false;
  @override
  List<String> get supportedHwDecModes => kWindowsHwDecModes;
  @override
  List<String> get supportedPlayerEngines => kWindowsPlayerEngines;
  @override
  bool get usesDesktopMouseWheelControls => true;
  @override
  bool get supportsSystemShareSheet => false;

  @override
  List<String> candidateDownloadDirectories(AppStoragePaths paths) =>
      _dedupeCleanPaths([
        if (paths.defaultDownloadsDir.isNotEmpty) paths.defaultDownloadsDir,
        if (paths.cacheDir.isNotEmpty && !paths.cacheDir.startsWith('./data'))
          '${paths.cacheDir}/downloads',
        './data/downloads',
        './data/cache/downloads',
      ]);

  @override
  Future<List<String>> listBrowsableRoots(AppStoragePaths paths) async {
    final roots = <String>[];
    if (paths.rootDir.trim().isNotEmpty) roots.add(path.normalize(paths.rootDir));
    for (var code = 67; code <= 90; code++) {
      final drive = '${String.fromCharCode(code)}:\\';
      if (Directory(drive).existsSync()) {
        roots.add(drive);
      }
    }
    return List<String>.unmodifiable(roots);
  }

  void _log(PlatformDiagnosticLevel level, String msg) =>
      onDiagnostic?.call(level, _tag, msg);

  @override
  Future<List<ExternalPlayerApp>> queryExternalPlayers() async {
    final discovered = <ExternalPlayerApp>[
      const ExternalPlayerApp(name: '系统默认', id: 'system_default'),
    ];
    final seenIds = <String>{'system_default'};

    final pathEntries = (Platform.environment['PATH'] ?? '')
        .split(';')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final programFiles = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
    final programFilesX86 =
        Platform.environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';

    final candidates = <(String name, List<String> paths)>[
      ('mpv', [for (final dir in pathEntries) path.join(dir, 'mpv.exe'), path.join(programFiles, 'mpv', 'mpv.exe')]),
      ('VLC', [for (final dir in pathEntries) path.join(dir, 'vlc.exe'), path.join(programFiles, 'VideoLAN', 'VLC', 'vlc.exe'), path.join(programFilesX86, 'VideoLAN', 'VLC', 'vlc.exe')]),
      ('PotPlayer', [path.join(programFiles, 'DAUM', 'PotPlayer', 'PotPlayerMini64.exe'), path.join(programFilesX86, 'DAUM', 'PotPlayer', 'PotPlayerMini.exe')]),
    ];

    for (final (label, exeCandidates) in candidates) {
      for (final exe in exeCandidates) {
        if (File(exe).existsSync() && seenIds.add(exe)) {
          discovered.add(ExternalPlayerApp(name: label, id: exe));
          break;
        }
      }
    }
    return discovered;
  }

  @override
  Future<bool> launchExternalPlayer({required String urlOrPath, String? playerId, String? title, Map<String, String> headers = const {}}) async {
    final target = urlOrPath.trim();
    if (target.isEmpty) return false;
    try {
      if (playerId != null && playerId != 'system_default' && File(playerId).existsSync()) {
        await Process.start(playerId, [target], mode: ProcessStartMode.detached);
      } else {
        await Process.start('cmd', ['/c', 'start', '', target], mode: ProcessStartMode.detached);
      }
      return true;
    } catch (error) {
      _log(PlatformDiagnosticLevel.warn, 'Failed to launch external player: $error');
      return false;
    }
  }

  @override
  Future<void> syncLauncherIcon({String iconStyle = 'color', required bool followTheme, required int? seedColorArgb}) async {}

  @override
  Future<PublicExportResult?> exportPublicFileDetailed({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  }) async {
    final baseRoot = portableRootDir.trim().isNotEmpty
        ? portableRootDir.trim()
        : path.join(path.dirname(Platform.resolvedExecutable), 'data');
    final safeName = path.basename(fileName);
    final cleanSub = subDir.trim().toLowerCase().contains('log')
        ? path.join(baseRoot, 'logs')
        : path.join(baseRoot, 'exports', subDir.trim());
    final targetDir = path.normalize(cleanSub);
    await Directory(targetDir).create(recursive: true);
    final destFile = File(path.normalize(path.join(targetDir, safeName)));
    if (bytes != null) {
      await destFile.writeAsBytes(bytes, flush: true);
      return PublicExportResult(
        displayPath: destFile.path,
        shareTarget: destFile.path,
        fileName: safeName,
      );
    }
    if (sourcePath != null && File(sourcePath).existsSync()) {
      await File(sourcePath).copy(destFile.path);
      return PublicExportResult(
        displayPath: destFile.path,
        shareTarget: destFile.path,
        fileName: safeName,
      );
    }
    return null;
  }

  @override
  Future<String?> exportPublicFile({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  }) async =>
      (await exportPublicFileDetailed(
        fileName: fileName,
        sourcePath: sourcePath,
        bytes: bytes,
        subDir: subDir,
        mimeType: mimeType,
      ))
          ?.displayPath;

  @override
  Future<bool> shareExportedFile({
    required String shareTarget,
    required String mimeType,
    required String title,
  }) async {
    final target = path.normalize(shareTarget.trim());
    if (target.isEmpty) return false;
    try {
      await Process.start(
        'explorer.exe',
        ['/select,$target'],
        mode: ProcessStartMode.detached,
      );
      return true;
    } catch (error) {
      _log(PlatformDiagnosticLevel.warn, 'Failed opening Explorer for $target: $error');
      return false;
    }
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

  @override
  Future<bool> checkStoragePermission() async => true;
  @override
  Future<bool> requestStoragePermission() async => true;
  @override
  Future<({String cookie, String userAgent})> readWebViewClearance(
    String url, {
    String? userDataPath,
    String? additionalArguments,
  }) async {
    final trimmed = url.trim();
    final dataPath = userDataPath?.trim() ?? '';
    if (trimmed.isEmpty || dataPath.isEmpty) {
      return (cookie: '', userAgent: '');
    }
    try {
      final raw = await _windowsChannel.invokeMapMethod<dynamic, dynamic>(
        'getWebViewCookies',
        {
          'url': trimmed,
          'userDataPath': dataPath,
          if (additionalArguments != null && additionalArguments.trim().isNotEmpty)
            'additionalArguments': additionalArguments.trim(),
        },
      );
      final cookie = (raw?['cookie'] ?? '').toString().trim();
      final userAgent = (raw?['userAgent'] ?? '').toString().trim();
      return (cookie: cookie, userAgent: userAgent);
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'getWebViewCookies failed: ${e.message}');
      return (cookie: '', userAgent: '');
    } on MissingPluginException {
      return (cookie: '', userAgent: '');
    }
  }

  @override
  Future<String> resolveSystemHttpProxy() async {
    try {
      final raw = await _windowsChannel.invokeMethod<String>('getSystemHttpProxy');
      return raw?.trim() ?? '';
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'getSystemHttpProxy failed: ${e.message}');
      return '';
    } on MissingPluginException {
      return '';
    }
  }

  @override
  Future<bool> syncWebViewProxy({
    required String mode,
    String proxyUrl = '',
  }) async => true;

  @override
  Future<bool> clearWebViewCookies(
    List<String> domains, {
    String? userDataPath,
    String? additionalArguments,
  }) async {
    final cleaned = [
      for (final domain in domains)
        if (domain.trim().isNotEmpty) domain.trim().toLowerCase(),
    ];
    if (cleaned.isEmpty) return true;
    final dataPath = (userDataPath?.trim().isNotEmpty ?? false)
        ? userDataPath!.trim()
        : path.join(
            portableRootDir.trim().isNotEmpty
                ? portableRootDir.trim()
                : path.join(path.dirname(Platform.resolvedExecutable), 'data'),
            'cache',
            'webview',
          );
    try {
      final ok = await _windowsChannel.invokeMethod<bool>(
        'clearWebViewCookies',
        {
          'domains': cleaned,
          'userDataPath': dataPath,
          if (additionalArguments != null &&
              additionalArguments.trim().isNotEmpty)
            'additionalArguments': additionalArguments.trim(),
        },
      );
      return ok ?? false;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'clearWebViewCookies failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return false;
    }
    try {
      await Process.start(
        'explorer.exe',
        [uri.toString()],
        mode: ProcessStartMode.detached,
      );
      return true;
    } catch (error) {
      _log(PlatformDiagnosticLevel.warn, 'Failed opening external URL $uri: $error');
      return false;
    }
  }
}
