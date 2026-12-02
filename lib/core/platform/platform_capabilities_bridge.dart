import 'dart:io' show Directory, File, Platform, Process, ProcessStartMode;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:permission_handler/permission_handler.dart';

import '../logger/zako_logger.dart';
import 'platform_storage_bridge.dart';

typedef CapabilityDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

const List<String> kAndroidHwDecModes = <String>[
  'auto-safe', 'mediacodec', 'mediacodec-copy', 'no (软解)',
];

const List<String> kWindowsHwDecModes = <String>[
  'auto-safe', 'd3d11va', 'd3d11va-copy', 'no (软解)',
];

/// Normalizes [mode] to an entry in [supported], falling back safely.
String normalizeHwDecForPlatform(String mode, List<String> supported) =>
    supported.contains(mode)
    ? mode
    : (supported.isNotEmpty ? supported.first : 'auto-safe');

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

/// Installed or preset external video player descriptor.
@immutable
class ExternalPlayerApp {
  const ExternalPlayerApp({required this.name, required this.id});

  final String name;
  final String id;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExternalPlayerApp && name == other.name && id == other.id;

  @override
  int get hashCode => Object.hash(name, id);
}

const List<ExternalPlayerApp> kPresetExternalPlayers = [
  ExternalPlayerApp(name: '系统默认', id: 'system_default'),
  ExternalPlayerApp(name: 'MPV-Android', id: 'is.xyz.mpv'),
  ExternalPlayerApp(name: 'VLC', id: 'org.videolan.vlc'),
  ExternalPlayerApp(name: 'MX Player', id: 'com.mxtech.videoplayer.ad'),
];

/// Pure-Dart abstraction over OS capabilities: external players, launcher icons,
/// public file export, and runtime storage permissions.
abstract interface class PlatformCapabilitiesBridge {
  bool get supportsThemeColorCustomization;
  bool get supportsDynamicLauncherIcon;
  List<String> get supportedHwDecModes;
  bool get usesDesktopMouseWheelControls;

  List<String> candidateDownloadDirectories(AppStoragePaths paths);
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
  Future<String?> exportPublicFile({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  });
  Future<bool> checkStoragePermission();
  Future<bool> requestStoragePermission();
  Future<({String cookie, String userAgent})> readWebViewClearance(String url);
}

/// Factory returning the active platform's [PlatformCapabilitiesBridge].
PlatformCapabilitiesBridge createPlatformCapabilitiesBridge({
  required String portableRootDir,
  CapabilityDiagnosticLogger? onDiagnostic,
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
    this.usesDesktopMouseWheelControls = false,
  });

  @override
  final bool supportsThemeColorCustomization;
  @override
  final bool supportsDynamicLauncherIcon;
  @override
  final List<String> supportedHwDecModes;
  @override
  final bool usesDesktopMouseWheelControls;

  @override
  List<String> candidateDownloadDirectories(AppStoragePaths paths) =>
      _dedupeCleanPaths([
        if (paths.cacheDir.isNotEmpty) '${paths.cacheDir}/downloads',
        './data/cache/downloads',
        './data/downloads',
      ]);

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
  Future<String?> exportPublicFile({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  }) async => null;
  @override
  Future<bool> checkStoragePermission() async => true;
  @override
  Future<bool> requestStoragePermission() async => true;
  @override
  Future<({String cookie, String userAgent})> readWebViewClearance(String url) async =>
      (cookie: '', userAgent: '');
}

/// Portable Windows implementation: discovers players on disk without Registry
/// access and keeps all exported files strictly inside [portableRootDir].
class WindowsCapabilitiesBridge implements PlatformCapabilitiesBridge {
  WindowsCapabilitiesBridge({
    required this.portableRootDir,
    this.onDiagnostic,
  });

  static const String _tag = 'WindowsCapabilities';
  final String portableRootDir;
  final CapabilityDiagnosticLogger? onDiagnostic;

  @override
  bool get supportsThemeColorCustomization => false;
  @override
  bool get supportsDynamicLauncherIcon => false;
  @override
  List<String> get supportedHwDecModes => kWindowsHwDecModes;
  @override
  bool get usesDesktopMouseWheelControls => true;

  @override
  List<String> candidateDownloadDirectories(AppStoragePaths paths) =>
      _dedupeCleanPaths([
        if (paths.cacheDir.isNotEmpty && !paths.cacheDir.startsWith('./data'))
          '${paths.cacheDir}/downloads',
        './data/downloads',
        './data/cache/downloads',
      ]);

  void _log(ZakoLogLevel level, String msg) => onDiagnostic?.call(level, _tag, msg);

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
      _log(ZakoLogLevel.warn, 'Failed to launch external player: $error');
      return false;
    }
  }

  @override
  Future<void> syncLauncherIcon({String iconStyle = 'color', required bool followTheme, required int? seedColorArgb}) async {}

  @override
  Future<String?> exportPublicFile({required String fileName, String? sourcePath, List<int>? bytes, String subDir = 'ZakoViewer', String mimeType = 'application/octet-stream'}) async {
    final baseRoot = portableRootDir.trim().isNotEmpty ? portableRootDir.trim() : path.join(path.dirname(Platform.resolvedExecutable), 'data');
    final safeName = path.basename(fileName);
    final targetDir = subDir.trim().toLowerCase().contains('log')
        ? path.join(baseRoot, 'logs')
        : path.join(baseRoot, 'exports', subDir.trim());
    await Directory(targetDir).create(recursive: true);
    final destFile = File(path.join(targetDir, safeName));
    if (bytes != null) {
      await destFile.writeAsBytes(bytes, flush: true);
      return destFile.path;
    }
    if (sourcePath != null && File(sourcePath).existsSync()) {
      await File(sourcePath).copy(destFile.path);
      return destFile.path;
    }
    return null;
  }

  @override
  Future<bool> checkStoragePermission() async => true;
  @override
  Future<bool> requestStoragePermission() async => true;
  @override
  Future<({String cookie, String userAgent})> readWebViewClearance(String url) async => (cookie: '', userAgent: '');
}

/// Android native bridge communicating via `moe.zako.viewer/platform_capabilities`
/// and `permission_handler`.
class AndroidCapabilitiesBridge implements PlatformCapabilitiesBridge {
  AndroidCapabilitiesBridge({this.onDiagnostic});

  static const String _tag = 'AndroidCapabilities';
  static const MethodChannel _channel = MethodChannel(
    'moe.zako.viewer/platform_capabilities',
  );

  final CapabilityDiagnosticLogger? onDiagnostic;

  @override
  bool get supportsThemeColorCustomization => true;
  @override
  bool get supportsDynamicLauncherIcon => true;
  @override
  List<String> get supportedHwDecModes => kAndroidHwDecModes;
  @override
  bool get usesDesktopMouseWheelControls => false;

  @override
  List<String> candidateDownloadDirectories(AppStoragePaths paths) =>
      _dedupeCleanPaths([
        if (paths.cacheDir.isNotEmpty) '${paths.cacheDir}/downloads',
        if (paths.rootDir.isNotEmpty) '${paths.rootDir}/downloads',
        '/storage/emulated/0/Download/ZakoViewer',
      ], posix: true);

  void _log(ZakoLogLevel level, String msg) => onDiagnostic?.call(level, _tag, msg);

  @override
  Future<List<ExternalPlayerApp>> queryExternalPlayers() async {
    final players = <ExternalPlayerApp>[kPresetExternalPlayers.first];
    try {
      final raw = await _channel.invokeListMethod<dynamic>('getVideoPlayers');
      if (raw != null) {
        final seen = <String>{'system_default'};
        for (final item in raw) {
          if (item is Map) {
            final name = (item['name'] ?? '').toString().trim();
            final id = (item['id'] ?? '').toString().trim();
            if (name.isNotEmpty && id.isNotEmpty && seen.add(id)) {
              players.add(ExternalPlayerApp(name: name, id: id));
            }
          }
        }
      }
    } on PlatformException catch (e) {
      _log(ZakoLogLevel.warn, 'getVideoPlayers failed: ${e.message}');
    } on MissingPluginException {
      return kPresetExternalPlayers;
    }
    return players;
  }

  @override
  Future<bool> launchExternalPlayer({required String urlOrPath, String? playerId, String? title, Map<String, String> headers = const {}}) async {
    final target = urlOrPath.trim();
    if (target.isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('openExternalPlayer', {
        'url': target,
        'packageName': (playerId == null || playerId == 'system_default') ? null : playerId,
        'title': title,
        'headers': headers,
      });
      return ok ?? false;
    } on PlatformException catch (e) {
      _log(ZakoLogLevel.warn, 'openExternalPlayer failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> syncLauncherIcon({String iconStyle = 'color', required bool followTheme, required int? seedColorArgb}) async {
    final preset = resolveLauncherIconPreset(followTheme, seedColorArgb, iconStyle: iconStyle);
    try {
      await _channel.invokeMethod<void>('applyLauncherIcon', {'preset': preset});
    } on PlatformException catch (e) {
      _log(ZakoLogLevel.warn, 'applyLauncherIcon failed: ${e.message}');
    } on MissingPluginException {
      // Ignore in test environments.
    }
  }

  @override
  Future<String?> exportPublicFile({required String fileName, String? sourcePath, List<int>? bytes, String subDir = 'ZakoViewer', String mimeType = 'application/octet-stream'}) async {
    final normalizedSub = subDir.trim().toLowerCase() == 'logs'
        ? 'ZakoViewer/Logs'
        : (subDir.trim().startsWith('ZakoViewer') ? subDir.trim() : 'ZakoViewer/${subDir.trim()}');
    try {
      return await _channel.invokeMethod<String>('exportPublicFile', {
        'fileName': path.basename(fileName),
        'sourcePath': sourcePath,
        'bytes': bytes != null ? Uint8List.fromList(bytes) : null,
        'subDir': normalizedSub,
        'mimeType': mimeType,
      });
    } on PlatformException catch (e) {
      _log(ZakoLogLevel.warn, 'exportPublicFile failed: ${e.message}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<bool> checkStoragePermission() async {
    try {
      final nativeGranted =
          await _channel.invokeMethod<bool>('hasStoragePermission');
      if (nativeGranted != null) return nativeGranted;
    } on PlatformException {
      // Fallback to permission_handler below.
    } on MissingPluginException {
      return true;
    }
    return await Permission.storage.isGranted ||
        await Permission.manageExternalStorage.isGranted;
  }

  @override
  Future<bool> requestStoragePermission() async {
    if (await checkStoragePermission()) return true;
    try {
      final storageStatus = await Permission.storage.request();
      if (storageStatus.isGranted) return true;
      final manageStatus = await Permission.manageExternalStorage.request();
      if (manageStatus.isGranted) return true;
      if (manageStatus.isPermanentlyDenied || manageStatus.isDenied) {
        await _channel.invokeMethod<void>('openManageStorageSettings');
      }
    } on PlatformException catch (e) {
      _log(ZakoLogLevel.warn, 'requestStoragePermission failed: ${e.message}');
    } on MissingPluginException {
      return false;
    }
    return checkStoragePermission();
  }

  @override
  Future<({String cookie, String userAgent})> readWebViewClearance(
    String url,
  ) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return (cookie: '', userAgent: '');
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'getWebViewClearance',
        {'url': trimmed},
      );
      final cookie = (raw?['cookie'] ?? '').toString().trim();
      final userAgent = (raw?['userAgent'] ?? '').toString().trim();
      return (cookie: cookie, userAgent: userAgent);
    } on PlatformException catch (e) {
      _log(ZakoLogLevel.warn, 'getWebViewClearance failed: ${e.message}');
      return (cookie: '', userAgent: '');
    } on MissingPluginException {
      return (cookie: '', userAgent: '');
    }
  }

  @visibleForTesting
  static String resolveLauncherIconPreset(
    bool followTheme,
    int? seedColorArgb, {
    String? iconStyle,
  }) {
    if (iconStyle != null && iconStyle != 'monet_line') return 'default';
    if (iconStyle == null && !followTheme) return 'default';
    if (!followTheme) return 'monet';
    if (seedColorArgb == null) return 'monet';
    final hsv = HSVColor.fromColor(Color(seedColorArgb));
    if (hsv.saturation < 0.12) return 'monet';
    final hue = hsv.hue;
    if (hue < 20.0 || hue >= 352.0) return 'red';
    if (hue < 94.0) return 'yellow';
    if (hue < 169.0) return 'green';
    if (hue < 198.0) return 'teal';
    if (hue < 239.0) return 'blue';
    if (hue < 304.0) return 'purple';
    return 'pink';
  }
}
