import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';

/// Formats a buffering throughput sample in bytes/sec into a concise Chinese label.
String formatBufferingSpeedLabel(int? bytesPerSec) {
  if (bytesPerSec == null || bytesPerSec <= 0) {
    return '正在缓冲...';
  }
  if (bytesPerSec >= 1024 * 1024) {
    return '正在缓冲 ${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }
  if (bytesPerSec >= 1024) {
    return '正在缓冲 ${(bytesPerSec / 1024).round()} KB/s';
  }
  return '正在缓冲 $bytesPerSec B/s';
}

/// Borderless translucent dark capsule showing real-time online buffering speed.
class PlayerBufferingSpeedPill extends StatelessWidget {
  const PlayerBufferingSpeedPill({
    super.key,
    this.speedBytesPerSec,
  });

  final int? speedBytesPerSec;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final useAcrylic = tokens.usesAcrylicBlur && tokens.blurSigma > 0.15;
    final pillRadius = BorderRadius.circular(tokens.pillRadius);
    final label = formatBufferingSpeedLabel(speedBytesPerSec);

    final pill = DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.badgeBgColor.withValues(alpha: useAcrylic ? 0.54 : 0.68),
        borderRadius: pillRadius,
        boxShadow: [
          BoxShadow(
            color: tokens.badgeBgColor.withValues(alpha: 0.28),
            blurRadius: 12.0,
            blurStyle: BlurStyle.outer,
            offset: Offset.zero,
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.md,
          vertical: tokens.compact,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: tokens.iconXs,
              height: tokens.iconXs,
              child: CircularProgressIndicator(
                strokeWidth: 2.0,
                color: tokens.badgeFgColor,
              ),
            ),
            SizedBox(width: tokens.xs),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: tokens.badgeFgColor,
                fontWeight: tokens.emphasisWeight,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );

    if (!useAcrylic) return pill;
    return ClipRRect(
      borderRadius: pillRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: tokens.blurSigma * 0.45,
          sigmaY: tokens.blurSigma * 0.45,
        ),
        child: pill,
      ),
    );
  }
}
