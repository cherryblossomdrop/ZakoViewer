import 'dart:io' show Directory, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import 'platform_file_picker_helper.dart';

/// Semantic kind of a platform quick-jump directory entry.
enum StorageQuickPathKind {
  appDownloads,
  desktop,
  downloads,
  documents,
  videos,
  externalRoot,
  folder,
}

/// Platform-resolved quick navigation shortcut exposed by [PlatformStorageBridge].
@immutable
class StorageQuickPath {
  const StorageQuickPath({
    required this.label,
    required this.path,
    this.kind = StorageQuickPathKind.folder,
  });

  final String label;
  final String path;
  final StorageQuickPathKind kind;
}

/// Resolved runtime directory layout for the application.
@immutable
class AppStoragePaths {
  const AppStoragePaths({
    required this.rootDir,
    required this.dbDir,
    required this.cacheDir,
    required this.logsDir,
    required this.configDir,
    this.pluginsDir = '',
    this.defaultDownloadsDir = '',
    this.publicBackupsDisplayDir = '',
    this.publicLogsDisplayDir = '',
  });

  final String rootDir;
  final String dbDir;
  final String cacheDir;
  final String logsDir;
  final String configDir;
  final String pluginsDir;
  final String defaultDownloadsDir;
  final String publicBackupsDisplayDir;
  final String publicLogsDisplayDir;

  /// Returns [pluginsDir] if populated, or derives `<rootDir>/plugins` when
  /// [rootDir] is available.
  String get effectivePluginsDir {
    final direct = pluginsDir.trim();
    if (direct.isNotEmpty) return direct;
    final root = rootDir.trim();
    return root.isNotEmpty ? path.join(root, 'plugins') : '';
  }
}

/// Test/override callback signature for directory picking.
typedef PickDirectoryOverride =
    Future<String?> Function({String? initialDirectory, String? dialogTitle});

/// Test/override callback signature for single-file picking.
typedef PickFileOverride =
    Future<String?> Function({
      List<String>? allowedExtensions,
      String? initialDirectory,
      String? dialogTitle,
    });

/// Test/override callback signature for multi-file picking.
typedef PickFilesOverride =
    Future<List<String>> Function({
      List<String>? allowedExtensions,
      String? initialDirectory,
      String? dialogTitle,
    });

/// Pure Dart abstraction over platform-specific runtime storage directories.
abstract interface class PlatformStorageBridge {
  bool get isPortableMode;

  Future<AppStoragePaths> initialize();

  Future<List<StorageQuickPath>> resolveQuickPaths(AppStoragePaths paths);

  /// Opens the native OS directory picker; returns `null` if cancelled.
  /// Throws [UnsupportedError] when no native picker is available.
  Future<String?> pickDirectory({
    String? initialDirectory,
    String? dialogTitle,
  });

  /// Opens the native OS single-file picker; returns a readable local file
  /// path or `null` if cancelled. Throws [UnsupportedError] when unavailable.
  Future<String?> pickFile({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  });

  /// Opens the native OS multi-file picker; returns an ordered, deduplicated
  /// list of readable local file paths, or an empty list if cancelled.
  /// Throws [UnsupportedError] when unavailable.
  Future<List<String>> pickFiles({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  });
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
  WindowsPortableStorageBridge({
    this.executablePathOverride,
    this.environmentOverride,
    this.pickDirectoryOverride,
    this.pickFileOverride,
    this.pickFilesOverride,
  });

  final String? executablePathOverride;
  final Map<String, String>? environmentOverride;
  final PickDirectoryOverride? pickDirectoryOverride;
  final PickFileOverride? pickFileOverride;
  final PickFilesOverride? pickFilesOverride;

  String? _cacheDir;

  @override
  bool get isPortableMode => true;

  @override
  Future<AppStoragePaths> initialize() async {
    final exeDir = path.dirname(
      executablePathOverride ?? Platform.resolvedExecutable,
    );
    final rootDir = path.normalize(path.join(exeDir, 'data'));
    final paths = await ensureBaseDirectories(
      rootDir,
      defaultDownloadsDir: path.normalize(path.join(rootDir, 'downloads')),
      publicBackupsDisplayDir: path.normalize(
        path.join(rootDir, 'exports', 'Backups'),
      ),
      publicLogsDisplayDir: path.normalize(path.join(rootDir, 'logs')),
    );
    _cacheDir = paths.cacheDir;
    return paths;
  }

  @override
  Future<String?> pickDirectory({
    String? initialDirectory,
    String? dialogTitle,
  }) {
    final override = pickDirectoryOverride;
    if (override != null) {
      return override(
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
    }
    return pickNativeDirectory(
      initialDirectory: initialDirectory,
      dialogTitle: dialogTitle,
    );
  }

  @override
  Future<String?> pickFile({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  }) {
    final override = pickFileOverride;
    if (override != null) {
      return override(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
    }
    return pickNativeFile(
      allowedExtensions: allowedExtensions,
      initialDirectory: initialDirectory,
      dialogTitle: dialogTitle,
      stagingDir: _cacheDir != null ? path.join(_cacheDir!, 'picked') : null,
    );
  }

  @override
  Future<List<String>> pickFiles({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  }) async {
    final multiOverride = pickFilesOverride;
    if (multiOverride != null) {
      final raw = await multiOverride(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
      return normalizeAndDedupePickedPaths(raw, caseInsensitive: true);
    }
    final singleOverride = pickFileOverride;
    if (singleOverride != null) {
      final single = await singleOverride(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
      return single == null
          ? const []
          : normalizeAndDedupePickedPaths([single], caseInsensitive: true);
    }
    return pickNativeFiles(
      allowedExtensions: allowedExtensions,
      initialDirectory: initialDirectory,
      dialogTitle: dialogTitle,
      stagingDir: _cacheDir != null ? path.join(_cacheDir!, 'picked') : null,
    );
  }

  @override
  Future<List<StorageQuickPath>> resolveQuickPaths(AppStoragePaths paths) async {
    final env = environmentOverride ?? Platform.environment;
    final userProfile = _resolveWindowsUserProfile(env);
    final candidates = <StorageQuickPath>[
      if (paths.defaultDownloadsDir.trim().isNotEmpty)
        StorageQuickPath(
          label: '便携下载',
          path: path.normalize(paths.defaultDownloadsDir.trim()),
          kind: StorageQuickPathKind.appDownloads,
        ),
      if (userProfile.isNotEmpty) ...[
        StorageQuickPath(
          label: '桌面',
          path: path.join(userProfile, 'Desktop'),
          kind: StorageQuickPathKind.desktop,
        ),
        StorageQuickPath(
          label: '下载',
          path: path.join(userProfile, 'Downloads'),
          kind: StorageQuickPathKind.downloads,
        ),
        StorageQuickPath(
          label: '文档',
          path: path.join(userProfile, 'Documents'),
          kind: StorageQuickPathKind.documents,
        ),
        StorageQuickPath(
          label: '视频',
          path: path.join(userProfile, 'Videos'),
          kind: StorageQuickPathKind.videos,
        ),
      ],
    ];
    return _filterExistingQuickPaths(candidates, caseInsensitive: true);
  }

  String _resolveWindowsUserProfile(Map<String, String> env) {
    final direct = (env['USERPROFILE'] ?? '').trim();
    if (direct.isNotEmpty) return path.normalize(direct);
    final drive = (env['HOMEDRIVE'] ?? '').trim();
    final homePath = (env['HOMEPATH'] ?? '').trim();
    if (drive.isNotEmpty && homePath.isNotEmpty) {
      return path.normalize('$drive$homePath');
    }
    return '';
  }
}

class AndroidStorageBridge implements PlatformStorageBridge {
  AndroidStorageBridge({
    this.externalRootOverride = '/storage/emulated/0',
    this.appStorageDirOverride,
    this.pickDirectoryOverride,
    this.pickFileOverride,
    this.pickFilesOverride,
  });

  static const MethodChannel _channel = MethodChannel(
    'moe.zako.viewer/platform_storage',
  );

  final String externalRootOverride;
  final String? appStorageDirOverride;
  final PickDirectoryOverride? pickDirectoryOverride;
  final PickFileOverride? pickFileOverride;
  final PickFilesOverride? pickFilesOverride;

  String? _cacheDir;

  @override
  bool get isPortableMode => false;

  @override
  Future<AppStoragePaths> initialize() async {
    String? baseDir = appStorageDirOverride;
    String? externalDir;
    if (baseDir == null || baseDir.isEmpty) {
      try {
        baseDir = await _channel.invokeMethod<String>('getAppStorageDir');
      } on PlatformException {
        baseDir = null;
      } on MissingPluginException {
        baseDir = null;
      }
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

    final paths = await ensureBaseDirectories(
      resolvedRoot,
      defaultDownloadsDir: downloadsRoot,
      publicBackupsDisplayDir: '/storage/emulated/0/Download/ZakoViewer/Backups',
      publicLogsDisplayDir: '/storage/emulated/0/Download/ZakoViewer/Logs',
    );
    _cacheDir = paths.cacheDir;
    return paths;
  }

  @override
  Future<String?> pickDirectory({
    String? initialDirectory,
    String? dialogTitle,
  }) {
    final override = pickDirectoryOverride;
    if (override != null) {
      return override(
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
    }
    return pickNativeDirectory(
      initialDirectory: initialDirectory,
      dialogTitle: dialogTitle,
      externalRoot: externalRootOverride,
    );
  }

  @override
  Future<String?> pickFile({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  }) {
    final override = pickFileOverride;
    if (override != null) {
      return override(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
    }
    return pickNativeFile(
      allowedExtensions: allowedExtensions,
      initialDirectory: initialDirectory,
      dialogTitle: dialogTitle,
      stagingDir: _cacheDir != null ? path.join(_cacheDir!, 'picked') : null,
    );
  }

  @override
  Future<List<String>> pickFiles({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  }) async {
    final multiOverride = pickFilesOverride;
    if (multiOverride != null) {
      final raw = await multiOverride(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
      return normalizeAndDedupePickedPaths(raw, caseInsensitive: false);
    }
    final singleOverride = pickFileOverride;
    if (singleOverride != null) {
      final single = await singleOverride(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
      return single == null
          ? const []
          : normalizeAndDedupePickedPaths([single], caseInsensitive: false);
    }
    return pickNativeFiles(
      allowedExtensions: allowedExtensions,
      initialDirectory: initialDirectory,
      dialogTitle: dialogTitle,
      stagingDir: _cacheDir != null ? path.join(_cacheDir!, 'picked') : null,
    );
  }

  @override
  Future<List<StorageQuickPath>> resolveQuickPaths(AppStoragePaths paths) async {
    final extRoot = externalRootOverride.trim().isNotEmpty
        ? path.normalize(externalRootOverride.trim())
        : '/storage/emulated/0';
    final candidates = <StorageQuickPath>[
      if (paths.defaultDownloadsDir.trim().isNotEmpty)
        StorageQuickPath(
          label: '应用下载',
          path: path.normalize(paths.defaultDownloadsDir.trim()),
          kind: StorageQuickPathKind.appDownloads,
        ),
      StorageQuickPath(
        label: 'Download',
        path: path.join(extRoot, 'Download'),
        kind: StorageQuickPathKind.downloads,
      ),
      StorageQuickPath(
        label: 'Documents',
        path: path.join(extRoot, 'Documents'),
        kind: StorageQuickPathKind.documents,
      ),
      StorageQuickPath(
        label: 'Movies',
        path: path.join(extRoot, 'Movies'),
        kind: StorageQuickPathKind.videos,
      ),
      StorageQuickPath(
        label: '存储根目录',
        path: extRoot,
        kind: StorageQuickPathKind.externalRoot,
      ),
    ];
    return _filterExistingQuickPaths(candidates);
  }
}

class NoopStorageBridge implements PlatformStorageBridge {
  const NoopStorageBridge({
    this.quickPathsOverride,
    this.pickDirectoryOverride,
    this.pickFileOverride,
    this.pickFilesOverride,
  });

  final List<StorageQuickPath>? quickPathsOverride;
  final PickDirectoryOverride? pickDirectoryOverride;
  final PickFileOverride? pickFileOverride;
  final PickFilesOverride? pickFilesOverride;

  @override
  bool get isPortableMode => false;

  @override
  Future<AppStoragePaths> initialize() async {
    final rootDir = path.join(Directory.systemTemp.path, 'zako_viewer_data');
    return ensureBaseDirectories(rootDir);
  }

  @override
  Future<String?> pickDirectory({
    String? initialDirectory,
    String? dialogTitle,
  }) {
    final override = pickDirectoryOverride;
    if (override != null) {
      return override(
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
    }
    return Future<String?>.error(
      UnsupportedError('Native directory picker unavailable'),
    );
  }

  @override
  Future<String?> pickFile({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  }) {
    final override = pickFileOverride;
    if (override != null) {
      return override(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
    }
    return Future<String?>.error(
      UnsupportedError('Native file picker unavailable'),
    );
  }

  @override
  Future<List<String>> pickFiles({
    List<String>? allowedExtensions,
    String? initialDirectory,
    String? dialogTitle,
  }) async {
    final multiOverride = pickFilesOverride;
    if (multiOverride != null) {
      final raw = await multiOverride(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
      return normalizeAndDedupePickedPaths(raw);
    }
    final singleOverride = pickFileOverride;
    if (singleOverride != null) {
      final single = await singleOverride(
        allowedExtensions: allowedExtensions,
        initialDirectory: initialDirectory,
        dialogTitle: dialogTitle,
      );
      return single == null
          ? const []
          : normalizeAndDedupePickedPaths([single]);
    }
    return Future<List<String>>.error(
      UnsupportedError('Native file picker unavailable'),
    );
  }

  @override
  Future<List<StorageQuickPath>> resolveQuickPaths(AppStoragePaths paths) async {
    if (quickPathsOverride != null) {
      return _filterExistingQuickPaths(quickPathsOverride!);
    }
    final candidates = <StorageQuickPath>[
      if (paths.defaultDownloadsDir.trim().isNotEmpty)
        StorageQuickPath(
          label: '默认下载',
          path: path.normalize(paths.defaultDownloadsDir.trim()),
          kind: StorageQuickPathKind.appDownloads,
        ),
      if (paths.rootDir.trim().isNotEmpty)
        StorageQuickPath(
          label: '数据根目录',
          path: path.normalize(paths.rootDir.trim()),
          kind: StorageQuickPathKind.folder,
        ),
    ];
    return _filterExistingQuickPaths(candidates);
  }
}

Future<List<StorageQuickPath>> _filterExistingQuickPaths(
  List<StorageQuickPath> candidates, {
  bool caseInsensitive = false,
}) async {
  final result = <StorageQuickPath>[];
  final seen = <String>{};
  for (final item in candidates) {
    final trimmed = item.path.trim();
    if (trimmed.isEmpty) continue;
    final normalized = path.normalize(trimmed);
    final dedupeKey = caseInsensitive ? normalized.toLowerCase() : normalized;
    if (!seen.add(dedupeKey)) continue;
    try {
      if (await Directory(normalized).exists()) {
        result.add(
          StorageQuickPath(
            label: item.label,
            path: normalized,
            kind: item.kind,
          ),
        );
      }
    } catch (_) {
      // Skip inaccessible directories.
    }
  }
  return List<StorageQuickPath>.unmodifiable(result);
}

Future<AppStoragePaths> ensureBaseDirectories(
  String rootDir, {
  String defaultDownloadsDir = '',
  String publicBackupsDisplayDir = '',
  String publicLogsDisplayDir = '',
}) async {
  final dbDir = path.join(rootDir, 'db');
  final cacheDir = path.join(rootDir, 'cache');
  final logsDir = path.join(rootDir, 'logs');
  final configDir = path.join(rootDir, 'config');
  final pluginsDir = path.join(rootDir, 'plugins');

  await Future.wait([
    Directory(dbDir).create(recursive: true),
    Directory(cacheDir).create(recursive: true),
    Directory(logsDir).create(recursive: true),
    Directory(configDir).create(recursive: true),
    Directory(pluginsDir).create(recursive: true),
    if (defaultDownloadsDir.isNotEmpty)
      Directory(defaultDownloadsDir).create(recursive: true),
  ]);

  return AppStoragePaths(
    rootDir: rootDir,
    dbDir: dbDir,
    cacheDir: cacheDir,
    logsDir: logsDir,
    configDir: configDir,
    pluginsDir: pluginsDir,
    defaultDownloadsDir: defaultDownloadsDir,
    publicBackupsDisplayDir: publicBackupsDisplayDir,
    publicLogsDisplayDir: publicLogsDisplayDir,
  );
}

/// Resolves and ensures a cache subdirectory inside [paths.cacheDir],
/// falling back to `./data/cache/<subDir>` next to the executable.
Future<String> ensureAppCacheSubDir(
  AppStoragePaths paths,
  String subDir,
) async {
  final cacheDir = paths.cacheDir.trim();
  final targetDir = cacheDir.isNotEmpty
      ? path.join(cacheDir, subDir)
      : path.join(
          path.dirname(Platform.resolvedExecutable),
          'data',
          'cache',
          subDir,
        );
  await Directory(targetDir).create(recursive: true);
  return targetDir;
}
