import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_glass_surface.dart';

/// Debounced theme-aware floating toast pill / WinUI flyout capsule.
abstract final class ZakoToast {
  static OverlayEntry? _activeEntry;
  static Timer? _dismissTimer;

  static void show(
    BuildContext context,
    String message, {
    bool isLong = false,
  }) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return;

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    dismiss();

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayContext) => _ZakoToastOverlay(
        message: trimmed,
        onDismiss: () {
          if (_activeEntry == entry) {
            dismiss();
          } else if (entry.mounted) {
            entry.remove();
          }
        },
      ),
    );

    _activeEntry = entry;
    overlay.insert(entry);
    _dismissTimer = Timer(
      Duration(milliseconds: isLong ? 3200 : 2000),
      dismiss,
    );
  }

  static void dismiss() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    final entry = _activeEntry;
    _activeEntry = null;
    if (entry != null && entry.mounted) {
      entry.remove();
    }
  }
}

class _ZakoToastOverlay extends StatefulWidget {
  const _ZakoToastOverlay({
    required this.message,
    required this.onDismiss,
  });

  final String message;
  final VoidCallback onDismiss;

  @override
  State<_ZakoToastOverlay> createState() => _ZakoToastOverlayState();
}

class _ZakoToastOverlayState extends State<_ZakoToastOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.medium,
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottomOffset = safeBottom + tokens.navBarHeight + tokens.lg;

    final curved = CurvedAnimation(
      parent: _controller,
      curve: AppMotion.emphasized,
    );

    final radius = BorderRadius.circular(tokens.toastRadius);

    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.toastBgColor,
        borderRadius: radius,
        border: Border.all(
          color: tokens.toastBorderColor,
          width: tokens.borderWidth,
        ),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: tokens.compactThumbWidth,
          maxWidth: tokens.dialogMaxWidth,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.xl,
            vertical: tokens.intermediate,
          ),
          child: Text(
            widget.message,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: tokens.toastFgColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );

    if (tokens.blurSigma > 0.15) {
      surface = ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: tokens.blurSigma,
                  sigmaY: tokens.blurSigma,
                ),
                child: const SizedBox.expand(),
              ),
            ),
            const Positioned.fill(child: ZakoAcrylicGlassSheen()),
            surface,
          ],
        ),
      );
    }

    final pill = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: tokens.floatingShadows,
      ),
      child: surface,
    );

    return Positioned(
      left: tokens.xl,
      right: tokens.xl,
      bottom: bottomOffset,
      child: IgnorePointer(
        ignoring: false,
        child: Center(
          child: FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.35),
                end: Offset.zero,
              ).animate(curved),
              child: Material(
                type: MaterialType.transparency,
                child: GestureDetector(
                  onTap: widget.onDismiss,
                  child: pill,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
