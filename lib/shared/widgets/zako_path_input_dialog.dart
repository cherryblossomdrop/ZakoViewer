import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_controls.dart';
import 'zako_text_field.dart';

/// Picks a directory via the native platform picker, falling back to
/// [showPathInputFallbackDialog] when the native picker is unavailable.
Future<String?> pickPlatformDirectoryOrFallback({
  required BuildContext context,
  required WidgetRef ref,
  required String title,
  String initialPath = '',
}) async {
  final bridge = ref.read(storageBridgeProvider);
  try {
    return await bridge.pickDirectory(
      initialDirectory: initialPath.trim().isEmpty ? null : initialPath.trim(),
      dialogTitle: title,
    );
  } on UnsupportedError {
    // Fall back to lightweight manual path input dialog below.
  } on MissingPluginException {
    // Fall back to lightweight manual path input dialog below.
  } on PlatformException {
    // Fall back to lightweight manual path input dialog below.
  }
  if (!context.mounted) return null;
  return showPathInputFallbackDialog(
    context: context,
    ref: ref,
    title: title,
    isDirectory: true,
    initialPath: initialPath,
  );
}

/// Picks a single file via the native platform picker, falling back to
/// [showPathInputFallbackDialog] when the native picker is unavailable.
Future<String?> pickPlatformFileOrFallback({
  required BuildContext context,
  required WidgetRef ref,
  required String title,
  String initialPath = '',
  List<String>? allowedExtensions,
}) async {
  final bridge = ref.read(storageBridgeProvider);
  try {
    return await bridge.pickFile(
      allowedExtensions: allowedExtensions,
      initialDirectory: initialPath.trim().isEmpty ? null : initialPath.trim(),
      dialogTitle: title,
    );
  } on UnsupportedError {
    // Fall back to lightweight manual path input dialog below.
  } on MissingPluginException {
    // Fall back to lightweight manual path input dialog below.
  } on PlatformException {
    // Fall back to lightweight manual path input dialog below.
  }
  if (!context.mounted) return null;
  return showPathInputFallbackDialog(
    context: context,
    ref: ref,
    title: title,
    isDirectory: false,
    initialPath: initialPath,
    allowedExtensions: allowedExtensions,
  );
}

/// Picks one or more files via the native platform picker, falling back to
/// [showPathInputFallbackDialog] when the native picker is unavailable.
Future<List<String>> pickPlatformFilesOrFallback({
  required BuildContext context,
  required WidgetRef ref,
  required String title,
  String initialPath = '',
  List<String>? allowedExtensions,
}) async {
  final bridge = ref.read(storageBridgeProvider);
  try {
    return await bridge.pickFiles(
      allowedExtensions: allowedExtensions,
      initialDirectory: initialPath.trim().isEmpty ? null : initialPath.trim(),
      dialogTitle: title,
    );
  } on UnsupportedError {
    // Fall back to lightweight manual path input dialog below.
  } on MissingPluginException {
    // Fall back to lightweight manual path input dialog below.
  } on PlatformException {
    // Fall back to lightweight manual path input dialog below.
  }
  if (!context.mounted) return const [];
  final fallbackPath = await showPathInputFallbackDialog(
    context: context,
    ref: ref,
    title: title,
    isDirectory: false,
    initialPath: initialPath,
    allowedExtensions: allowedExtensions,
  );
  final trimmed = fallbackPath?.trim() ?? '';
  if (trimmed.isEmpty) return const [];
  return List<String>.unmodifiable([trimmed]);
}

/// Lightweight fallback dialog for manually pasting or entering a local path
/// when the native OS file/folder picker is unavailable.
Future<String?> showPathInputFallbackDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String title,
  required bool isDirectory,
  String initialPath = '',
  List<String>? allowedExtensions,
}) async {
  final quickPaths = await ref
      .read(storageBridgeProvider)
      .resolveQuickPaths(ref.read(storagePathsProvider));
  if (!context.mounted) return null;

  return showDialog<String>(
    context: context,
    barrierColor: AppTokens.of(context).overlayScrimColor,
    builder: (_) => _PathInputFallbackDialog(
      title: title,
      isDirectory: isDirectory,
      initialPath: initialPath,
      allowedExtensions: allowedExtensions,
      quickPaths: quickPaths,
    ),
  );
}

class _PathInputFallbackDialog extends StatefulWidget {
  const _PathInputFallbackDialog({
    required this.title,
    required this.isDirectory,
    required this.initialPath,
    required this.quickPaths,
    this.allowedExtensions,
  });

  final String title;
  final bool isDirectory;
  final String initialPath;
  final List<String>? allowedExtensions;
  final List<StorageQuickPath> quickPaths;

  @override
  State<_PathInputFallbackDialog> createState() =>
      _PathInputFallbackDialogState();
}

class _PathInputFallbackDialogState extends State<_PathInputFallbackDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialPath,
  );
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? _validatePath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return widget.isDirectory ? '请输入目录路径' : '请输入文件路径';
    }
    if (RegExp(r'[\x00-\x1F]').hasMatch(trimmed)) {
      return '路径包含非法控制字符';
    }
    final exts = widget.allowedExtensions;
    if (!widget.isDirectory && exts != null && exts.isNotEmpty) {
      final lower = trimmed.toLowerCase();
      final matched = exts.any((ext) {
        final normalized = ext.startsWith('.')
            ? ext.toLowerCase()
            : '.${ext.toLowerCase()}';
        return lower.endsWith(normalized);
      });
      if (!matched) {
        return '仅支持 ${exts.join(' / ')} 文件';
      }
    }
    return null;
  }

  void _submit() {
    final error = _validatePath(_controller.text);
    if (error != null) {
      setState(() => _errorText = error);
      return;
    }
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    return ZakoDialogShell(
      title: widget.title,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.isDirectory
                ? '系统目录选择器暂不可用，请粘贴或输入完整目录路径：'
                : '系统文件选择器暂不可用，请粘贴或输入完整文件路径：',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          SizedBox(height: tokens.sm),
          ZakoTextField(
            controller: _controller,
            autofocus: true,
            hintText: widget.isDirectory ? '例如 D:\\Downloads' : '例如 D:\\file.zip',
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
          ),
          if (_errorText != null) ...[
            SizedBox(height: tokens.xs),
            Text(
              _errorText!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.dangerColor,
              ),
            ),
          ],
          if (widget.quickPaths.isNotEmpty) ...[
            SizedBox(height: tokens.sm),
            Wrap(
              spacing: tokens.xs,
              runSpacing: tokens.xs,
              children: [
                for (final item in widget.quickPaths)
                  ZakoChip(
                    label: item.label,
                    onTap: () {
                      _controller.text = item.path;
                      if (_errorText != null) {
                        setState(() => _errorText = null);
                      }
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.outlined,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '确认路径',
          variant: ZakoButtonVariant.filled,
          onPressed: _submit,
        ),
      ],
    );
  }
}
