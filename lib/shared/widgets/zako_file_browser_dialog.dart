import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../../core/platform/platform_providers.dart';
import '../../core/platform/platform_storage_bridge.dart';
import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_file_browser_widgets.dart';

enum _BrowserMode { folder, file }

/// Opens an interactive built-in folder picker modal allowing navigation,
/// parent traversal, root/drive switching, and folder creation.
Future<String?> showZakoFolderBrowserDialog({
  required BuildContext context,
  required WidgetRef ref,
  String initialPath = '',
  String title = '选择下载目录',
}) {
  final tokens = AppTokens.of(context);
  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (_) => _ZakoFileBrowserDialog(
      mode: _BrowserMode.folder,
      initialPath: initialPath,
      title: title,
      allowedExtensions: const [],
    ),
  );
}

/// Opens an interactive built-in file picker modal filtered by [allowedExtensions].
Future<String?> showZakoFileBrowserDialog({
  required BuildContext context,
  required WidgetRef ref,
  String initialPath = '',
  List<String> allowedExtensions = const ['.zip', '.json'],
  String title = '选择备份文件',
}) {
  final tokens = AppTokens.of(context);
  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (_) => _ZakoFileBrowserDialog(
      mode: _BrowserMode.file,
      initialPath: initialPath,
      title: title,
      allowedExtensions: allowedExtensions,
    ),
  );
}

class _ZakoFileBrowserDialog extends ConsumerStatefulWidget {
  const _ZakoFileBrowserDialog({
    required this.mode,
    required this.initialPath,
    required this.title,
    required this.allowedExtensions,
  });

  final _BrowserMode mode;
  final String initialPath;
  final String title;
  final List<String> allowedExtensions;

  @override
  ConsumerState<_ZakoFileBrowserDialog> createState() =>
      _ZakoFileBrowserDialogState();
}

class _ZakoFileBrowserDialogState extends ConsumerState<_ZakoFileBrowserDialog>
    with WidgetsBindingObserver {
  List<String> _roots = const [];
  List<StorageQuickPath> _quickPaths = const [];
  Directory? _currentDir;
  bool _showingRootList = false;
  bool _hasStoragePermission = true;
  bool _loading = true;
  int _loadEpoch = 0;
  List<Directory> _subFolders = const [];
  List<BrowserFileEntry> _matchingFiles = const [];
  BrowserFileEntry? _selectedFile;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initializeBrowser());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshPermissionAndEntries());
    }
  }

  Future<void> _initializeBrowser() async {
    final paths = ref.read(storagePathsProvider);
    final bridge = ref.read(platformCapabilitiesBridgeProvider);
    final storageBridge = ref.read(storageBridgeProvider);
    final rootsFuture = bridge.listBrowsableRoots(paths);
    final quickPathsFuture = storageBridge.resolveQuickPaths(paths);
    final grantedFuture = bridge.checkStoragePermission();
    final roots = await rootsFuture;
    final quickPaths = await quickPathsFuture;
    final granted = await grantedFuture;
    final startDir = await _resolveInitialDir(roots, paths);
    if (!mounted) return;
    _roots = roots;
    _quickPaths = quickPaths;
    _hasStoragePermission = granted;
    _currentDir = startDir;
    _showingRootList = startDir == null;
    await _loadCurrentEntries();
  }

  Future<Directory?> _resolveInitialDir(
    List<String> roots,
    AppStoragePaths paths,
  ) async {
    final candidates = <String>[
      if (widget.initialPath.trim().isNotEmpty) widget.initialPath.trim(),
      if (widget.mode == _BrowserMode.file &&
          paths.publicBackupsDisplayDir.trim().isNotEmpty)
        paths.publicBackupsDisplayDir.trim(),
      if (paths.defaultDownloadsDir.trim().isNotEmpty)
        paths.defaultDownloadsDir.trim(),
      ...roots,
    ];
    for (final raw in candidates) {
      final dir = Directory(raw);
      try {
        if (await dir.exists()) return dir;
      } catch (_) {
        // Skip inaccessible candidate.
      }
    }
    return roots.isNotEmpty ? Directory(roots.first) : Directory.current;
  }

  Future<void> _refreshPermissionAndEntries() async {
    final granted = await ref
        .read(platformCapabilitiesBridgeProvider)
        .checkStoragePermission();
    if (!mounted) return;
    _hasStoragePermission = granted;
    await _loadCurrentEntries();
  }

  Future<void> _loadCurrentEntries() async {
    final epoch = ++_loadEpoch;
    final dir = _currentDir;
    if (_showingRootList || dir == null) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _subFolders = const [];
        _matchingFiles = const [];
        _selectedFile = null;
      });
      return;
    }

    setState(() => _loading = true);
    final dirs = <Directory>[];
    final files = <BrowserFileEntry>[];
    final exts = [for (final e in widget.allowedExtensions) e.toLowerCase()];

    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (epoch != _loadEpoch) return;
        final name = path.basename(entity.path);
        if (name.startsWith('.')) continue;
        if (entity is Directory) {
          dirs.add(entity);
        } else if (entity is File && widget.mode == _BrowserMode.file) {
          final lower = name.toLowerCase();
          if (exts.isEmpty || exts.any(lower.endsWith)) {
            final stat = await entity.stat();
            files.add(
              BrowserFileEntry(
                file: entity,
                sizeBytes: stat.size,
                modified: stat.modified,
              ),
            );
          }
        }
      }
      dirs.sort(
        (a, b) => path
            .basename(a.path)
            .toLowerCase()
            .compareTo(path.basename(b.path).toLowerCase()),
      );
      files.sort((a, b) => b.modified.compareTo(a.modified));
    } catch (_) {
      // Directory unreadable without permission; keep lists empty.
    }

    if (!mounted || epoch != _loadEpoch) return;
    setState(() {
      _loading = false;
      _subFolders = List<Directory>.unmodifiable(dirs);
      _matchingFiles = List<BrowserFileEntry>.unmodifiable(files);
      _selectedFile = null;
    });
  }

  bool get _canGoUp {
    if (_showingRootList || _currentDir == null) return false;
    final currentNorm = _normalizePath(_currentDir!.path);
    final isAndroidPrimary = currentNorm == '/storage/emulated/0';
    if (isAndroidPrimary) return false;
    final parent = _currentDir!.parent;
    if (_normalizePath(parent.path) == currentNorm) {
      return _roots.length > 1;
    }
    return true;
  }

  String _normalizePath(String p) {
    final normalized = path.normalize(p.trim());
    if (normalized.length > 3 &&
        (normalized.endsWith('/') || normalized.endsWith('\\'))) {
      return normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  Future<void> _goUp() async {
    final dir = _currentDir;
    if (dir == null) return;
    final currentNorm = _normalizePath(dir.path);
    final parent = dir.parent;
    if (_normalizePath(parent.path) == currentNorm) {
      if (_roots.length > 1) {
        setState(() {
          _showingRootList = true;
          _currentDir = null;
        });
        await _loadCurrentEntries();
      }
      return;
    }
    _currentDir = parent;
    _showingRootList = false;
    await _loadCurrentEntries();
  }

  Future<void> _openDirectory(Directory dir) async {
    _currentDir = dir;
    _showingRootList = false;
    await _loadCurrentEntries();
  }

  Future<String?> _jumpToPath(String rawInput) async {
    var trimmed = rawInput.trim();
    if ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
        (trimmed.startsWith('\'') && trimmed.endsWith('\''))) {
      if (trimmed.length >= 2) {
        trimmed = trimmed.substring(1, trimmed.length - 1).trim();
      }
    }
    if (trimmed.isEmpty) {
      return '请输入有效目录路径';
    }
    final normalized = path.normalize(trimmed);
    final targetDir = Directory(normalized);
    try {
      final entityType = await FileSystemEntity.type(
        normalized,
        followLinks: true,
      );
      if (entityType == FileSystemEntityType.notFound) {
        return '目标路径不存在';
      }
      if (entityType != FileSystemEntityType.directory) {
        return '目标路径不是文件夹';
      }
      await targetDir.list(followLinks: false).take(1).toList();
    } on FileSystemException {
      return '无法读取该目录，请检查访问权限';
    } catch (_) {
      return '目录路径无效或不可访问';
    }
    if (!mounted) return null;
    await _openDirectory(targetDir);
    return null;
  }

  Future<void> _requestPermission() async {
    final granted = await ref
        .read(platformCapabilitiesBridgeProvider)
        .requestStoragePermission();
    if (!mounted) return;
    _hasStoragePermission = granted;
    await _loadCurrentEntries();
  }

  Future<void> _createFolder() async {
    final dir = _currentDir;
    if (dir == null || _showingRootList) return;
    final created = await promptCreateSubFolder(
      context: context,
      parentDir: dir,
    );
    if (created != null && mounted) {
      await _loadCurrentEntries();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isFolderMode = widget.mode == _BrowserMode.folder;
    final showRootChoices = _showingRootList;
    final hasItems = showRootChoices
        ? _roots.isNotEmpty
        : (_subFolders.isNotEmpty || _matchingFiles.isNotEmpty);

    final emptySlotCount = (!showRootChoices && !hasItems) ? 1 : 0;
    final parentSlotCount = _canGoUp ? 1 : 0;
    final entryCount = showRootChoices
        ? _roots.length
        : _subFolders.length + _matchingFiles.length;
    final totalRows = parentSlotCount + entryCount + emptySlotCount;

    return ZakoDialogShell(
      title: widget.title,
      titleTrailing: (isFolderMode && !showRootChoices)
          ? ZakoIconButton(
              icon: icons.createFolder,
              tooltip: '新建文件夹',
              tonal: true,
              iconColor: colorScheme.primary,
              buttonSize: tokens.compactControlHeight,
              iconSize: tokens.iconMd,
              onPressed: _createFolder,
            )
          : null,
      maxWidth: tokens.sheetMaxWidth,
      content: SizedBox(
        width: tokens.sheetMaxWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BrowserPathBanner(
              displayPath: showRootChoices
                  ? '选择存储根目录 / 磁盘分区'
                  : (_currentDir?.path ?? ''),
              editablePath: showRootChoices ? '' : (_currentDir?.path ?? ''),
              onSubmitPath: _jumpToPath,
            ),
            BrowserQuickPathsBar(
              quickPaths: _quickPaths,
              currentPath: showRootChoices ? '' : (_currentDir?.path ?? ''),
              onSelectPath: (p) => unawaited(_openDirectory(Directory(p))),
            ),
            if (!_hasStoragePermission)
              BrowserPermissionBanner(onRequestPermission: _requestPermission),
            SizedBox(height: tokens.sm),
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: tokens.heroCardHeight * 0.9,
                  maxHeight: tokens.dialogMaxWidth * 0.78,
                ),
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ListView.builder(
                        shrinkWrap: true,
                        scrollCacheExtent: ScrollCacheExtent.pixels(
                          tokens.scrollCacheExtent,
                        ),
                        itemCount: totalRows,
                        itemBuilder: (context, index) {
                          var cursor = index;
                          if (_canGoUp) {
                            if (cursor == 0) {
                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  BrowserParentRow(onTap: _goUp),
                                  Divider(
                                    height: tokens.xs,
                                    color: tokens.dividerColor,
                                  ),
                                ],
                              );
                            }
                            cursor -= 1;
                          }
                          if (showRootChoices) {
                            final root = _roots[cursor];
                            return BrowserFolderRow(
                              name: root,
                              onTap: () => _openDirectory(Directory(root)),
                            );
                          }
                          if (!hasItems) {
                            return Padding(
                              padding: EdgeInsets.symmetric(
                                vertical: tokens.xl,
                                horizontal: tokens.md,
                              ),
                              child: Center(
                                child: Text(
                                  isFolderMode
                                      ? '当前目录下无子文件夹，可点击右上角新建'
                                      : '当前目录下暂无 .zip / .json 备份文件',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            );
                          }
                          if (cursor < _subFolders.length) {
                            final folder = _subFolders[cursor];
                            return BrowserFolderRow(
                              name: path.basename(folder.path),
                              onTap: () => _openDirectory(folder),
                            );
                          }
                          final fileEntry =
                              _matchingFiles[cursor - _subFolders.length];
                          return BrowserFileRow(
                            entry: fileEntry,
                            selected:
                                _selectedFile?.file.path == fileEntry.file.path,
                            onTap: () =>
                                setState(() => _selectedFile = fileEntry),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        ZakoButton(
          label: '取消选择',
          variant: ZakoButtonVariant.ghost,
          compact: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: isFolderMode ? '选定目录' : '选定文件',
          variant: ZakoButtonVariant.filled,
          compact: true,
          onPressed: isFolderMode
              ? (!showRootChoices && _currentDir != null
                    ? () => Navigator.of(context).pop(_currentDir!.path)
                    : null)
              : (_selectedFile != null
                    ? () => Navigator.of(context).pop(_selectedFile!.file.path)
                    : null),
        ),
      ],
    );
  }
}
