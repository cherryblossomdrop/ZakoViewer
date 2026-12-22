import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';

/// Collapsible full-width description card shown on the video detail page.
/// Defaults to 3 lines and shows a gentle toggle only when text overflows.
class DetailDescriptionCard extends StatefulWidget {
  const DetailDescriptionCard({
    super.key,
    required this.description,
  });

  final String description;

  @override
  State<DetailDescriptionCard> createState() => _DetailDescriptionCardState();
}

class _DetailDescriptionCardState extends State<DetailDescriptionCard> {
  static const int _kCollapsedMaxLines = 3;
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant DetailDescriptionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.description != widget.description) {
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.description.trim();
    if (text.isEmpty) return const SizedBox.shrink();

    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bodyStyle = theme.textTheme.bodyMedium?.copyWith(
      color: colorScheme.onSurfaceVariant,
      height: 1.5,
    );

    return SizedBox(
      width: double.infinity,
      child: ZakoGlassSurface(
        padding: EdgeInsets.all(tokens.md),
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : tokens.dialogMaxWidth;
            final painter = TextPainter(
              text: TextSpan(text: text, style: bodyStyle),
              maxLines: _kCollapsedMaxLines,
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout(maxWidth: maxWidth);
            final hasOverflow = painter.didExceedMaxLines;
            painter.dispose();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '简介',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: tokens.headingWeight,
                      ),
                    ),
                    const Spacer(),
                    if (hasOverflow)
                      ZakoButton(
                        label: _expanded ? '收起' : '展开',
                        variant: ZakoButtonVariant.ghost,
                        compact: true,
                        onPressed: () => setState(() => _expanded = !_expanded),
                      ),
                  ],
                ),
                SizedBox(height: tokens.xs),
                Text(
                  text,
                  style: bodyStyle,
                  maxLines: _expanded ? null : _kCollapsedMaxLines,
                  overflow: _expanded
                      ? TextOverflow.visible
                      : TextOverflow.ellipsis,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Renders structured `metadataLinks` grouped by entity kind when available;
/// falls back 100% compatibly to plain-text search chips for legacy plugins.
class DetailMetadataLinksSection extends StatelessWidget {
  const DetailMetadataLinksSection({
    super.key,
    required this.video,
    required this.onSelectEntity,
    required this.onLegacySearchTag,
  });

  final VideoItem video;
  final ValueChanged<VideoMetadataLink> onSelectEntity;
  final ValueChanged<String> onLegacySearchTag;

  static const List<VideoMetadataLinkKind> _kKindOrder = [
    VideoMetadataLinkKind.actor,
    VideoMetadataLinkKind.studio,
    VideoMetadataLinkKind.series,
    VideoMetadataLinkKind.tag,
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (video.metadataLinks.isEmpty) {
      final legacyTags = <String>[
        video.author,
        video.company,
        video.series,
        ...video.tags,
      ].where((t) => t.trim().isNotEmpty).toSet().toList();
      if (legacyTags.isEmpty) return const SizedBox.shrink();
      return Wrap(
        spacing: tokens.sm,
        runSpacing: tokens.xs,
        children: [
          for (final tag in legacyTags)
            ZakoChip(
              label: tag,
              onTap: () => onLegacySearchTag(tag),
            ),
        ],
      );
    }

    final grouped = <VideoMetadataLinkKind, List<VideoMetadataLink>>{};
    for (final link in video.metadataLinks) {
      grouped.putIfAbsent(link.kind, () => []).add(link);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final kind in _kKindOrder)
          if (grouped[kind] case final links? when links.isNotEmpty) ...[
            Padding(
              padding: EdgeInsets.only(bottom: tokens.xs),
              child: Text(
                kind.displayLabel,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: tokens.emphasisWeight,
                ),
              ),
            ),
            Wrap(
              spacing: tokens.sm,
              runSpacing: tokens.xs,
              children: [
                for (final link in links)
                  ZakoChip(
                    label: link.label,
                    onTap: () => onSelectEntity(link),
                  ),
              ],
            ),
            SizedBox(height: tokens.sm),
          ],
      ],
    );
  }
}
