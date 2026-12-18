import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

class Marker {
  Marker(this.color, this.range);
  final Color color;
  final PdfPageTextRange range;
}

/// Color-coded text highlight markers sidebar panel.
class MarkersView extends StatelessWidget {
  const MarkersView({required this.markers, super.key, this.onTap, this.onDeleteTap});

  final List<Marker> markers;
  final void Function(Marker marker)? onTap;
  final void Function(Marker marker)? onDeleteTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (markers.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.border_color_outlined, size: 36, color: colorScheme.onSurfaceVariant.withValues(alpha: 0.45)),
              const SizedBox(height: 8),
              Text('No highlights yet', style: theme.textTheme.titleSmall?.copyWith(color: colorScheme.onSurface)),
              const SizedBox(height: 4),
              Text(
                'Select text on a page, then pick a highlight color in the bottom bar.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(10),
      itemCount: markers.length,
      itemBuilder: (context, index) {
        final marker = markers[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => onTap?.call(marker),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.5)),
                ),
                child: IntrinsicHeight(
                  child: Row(
                    children: [
                      Container(
                        width: 5,
                        decoration: BoxDecoration(
                          color: marker.color,
                          borderRadius: const BorderRadius.horizontal(left: Radius.circular(9)),
                        ),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Page ${marker.range.pageNumber}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                marker.range.text.trim(),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove highlight',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.delete_outline, size: 18, color: colorScheme.onSurfaceVariant),
                        onPressed: () => onDeleteTap?.call(marker),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
