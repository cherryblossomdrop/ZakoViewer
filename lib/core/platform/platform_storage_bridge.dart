import 'dart:io' show Directory, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

/// Resolved runtime directory layout for the application.
@immutable
class AppStoragePaths {
  const AppStoragePaths({
    required this.rootDir,
    required this.dbDir,
    required this.cacheDir,
    required this.logsDir,
    required this.configDir,
    this.defaultDownloadsDir = '',
    this.publicBackupsDisplayDir = '',
    this.publicLogsDisplayDir = '',
  });

  final String rootDir;
  final String dbDir;
  final String cacheDir;
  final String logsDir;
  final String configDir;
  final String defaultDownloadsDir;
  final String publicBackupsDisplayDir;
  final String publicLogsDisplayDir;
}

/// Pure Dart abstraction over platform-specific runtime storage directories.
abstract interface class PlatformStorageBridge {
  bool get isPortableMode;

  Future<AppStoragePaths> initialize();
}

/// Factory returning the active platform's [PlatformStorageBridge].
PlatformStorageBridge createPlatformStorageBridge() {
  if (kIsWeb) {
    return NoopStorageBridge();
  }
  if (Platform.isWindows) {
    return WindowsPortableStorageBridge();
  }
  if (Platform.isAndroid) {
    return AndroidStorageBridge();
  }
  return NoopStorageBridge();
}

/// Ensures zero residual storage on Windows by confining all data to `./data/`
/// next to the executable.
class WindowsPortableStorageBridge implements PlatformStorageBridge {
  WindowsPortableStorageBridge({this.executablePathOverride});

  final String? executablePathOverride;

  @override
  bool get isPortableMode => true;

  @override
  Future<AppStoragePaths> initialize() async {
    final exeDir = path.dirname(
      executablePathOverride ?? Platform.resolvedExecutable,
    );
    final rootDir = path.normalize(path.join(exeDir, 'data'));
    return _ensureSubdirectories(
      rootDir,
      defaultDownloadsDir: path.normalize(path.join(rootDir, 'downloads')),
      publicBackupsDisplayDir: path.normalize(
        path.join(rootDir, 'exports', 'Backups'),
      ),
      publicLogsDisplayDir: path.normalize(path.join(rootDir, 'logs')),
    );
  }
}

class AndroidStorageBridge implements PlatformStorageBridge {
  static const MethodChannel _channel = MethodChannel(
    'moe.zako.viewer/platform_storage',
  );

  @override
  bool get isPortableMode => false;

  @override
  Future<AppStoragePaths> initialize() async {
    String? baseDir;
    String? externalDir;
    try {
      baseDir = await _channel.invokeMethod<String>('getAppStorageDir');
    } on PlatformException {
      baseDir = null;
    } on MissingPluginException {
      baseDir = null;
    }
    try {
      externalDir = await _channel.invokeMethod<String>(
        'getExternalAppFilesDir',
      );
    } on PlatformException {
      externalDir = null;
    } on MissingPluginException {
      externalDir = null;
    }

    final resolvedRoot = (baseDir != null && baseDir.isNotEmpty)
        ? baseDir
        : path.join(Directory.systemTemp.path, 'zako_viewer_data');
    final downloadsRoot = (externalDir != null && externalDir.isNotEmpty)
        ? path.posix.join(externalDir, 'downloads')
        : path.posix.join(resolvedRoot, 'cache', 'downloads');

    return _ensureSubdirectories(
      resolvedRoot,
      defaultDownloadsDir: downloadsRoot,
      publicBackupsDisplayDir: '/storage/emulated/0/Download/ZakoViewer/Backups',
      publicLogsDisplayDir: '/storage/emulated/0/Download/ZakoViewer/Logs',
    );
  }
}

class NoopStorageBridge implements PlatformStorageBridge {
  @override
  bool get isPortableMode => false;

  @override
  Future<AppStoragePaths> initialize() async {
    final rootDir = path.join(Directory.systemTemp.path, 'zako_viewer_data');
    return _ensureSubdirectories(rootDir);
  }
}

Future<AppStoragePaths> _ensureSubdirectories(
  String rootDir, {
  String defaultDownloadsDir = '',
  String publicBackupsDisplayDir = '',
  String publicLogsDisplayDir = '',
}) async {
  final dbDir = path.join(rootDir, 'db');
  final cacheDir = path.join(rootDir, 'cache');
  final logsDir = path.join(rootDir, 'logs');
  final configDir = path.join(rootDir, 'config');

  await Future.wait([
    Directory(dbDir).create(recursive: true),
    Directory(cacheDir).create(recursive: true),
    Directory(logsDir).create(recursive: true),
    Directory(configDir).create(recursive: true),
    if (defaultDownloadsDir.isNotEmpty)
      Directory(defaultDownloadsDir).create(recursive: true),
  ]);

  return AppStoragePaths(
    rootDir: rootDir,
    dbDir: dbDir,
    cacheDir: cacheDir,
    logsDir: logsDir,
    configDir: configDir,
    defaultDownloadsDir: defaultDownloadsDir,
    publicBackupsDisplayDir: publicBackupsDisplayDir,
    publicLogsDisplayDir: publicLogsDisplayDir,
  );
}
