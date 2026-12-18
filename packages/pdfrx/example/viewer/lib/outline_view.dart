import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Document outline (table of contents) sidebar panel.
class OutlineView extends StatelessWidget {
  const OutlineView({required this.outline, required this.controller, super.key});

  final List<PdfOutlineNode>? outline;
  final PdfViewerController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final list = _getOutlineList(outline, 0).toList();

    if (list.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_book_outlined, size: 36, color: colorScheme.onSurfaceVariant.withValues(alpha: 0.45)),
            const SizedBox(height: 8),
            Text(
              'No table of contents',
              style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      itemCount: list.length,
      itemBuilder: (context, index) {
        final item = list[index];
        final isTopLevel = item.level == 0;
        return Padding(
          padding: EdgeInsets.only(left: item.level * 14.0, bottom: 2),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: item.node.dest != null ? () => controller.goToDest(item.node.dest) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: [
                    Container(
                      width: isTopLevel ? 6 : 4,
                      height: isTopLevel ? 6 : 4,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isTopLevel ? colorScheme.primary : colorScheme.outlineVariant,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.node.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: isTopLevel
                            ? theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)
                            : theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Iterable<({PdfOutlineNode node, int level})> _getOutlineList(List<PdfOutlineNode>? outline, int level) sync* {
    if (outline == null) return;
    for (final node in outline) {
      yield (node: node, level: level);
      yield* _getOutlineList(node.children, level + 1);
    }
  }
}
