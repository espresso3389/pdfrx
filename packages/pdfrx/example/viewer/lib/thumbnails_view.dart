import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Interactive page organizer and editor sidebar panel.
///
/// Supports drag-to-reorder, rotating 90° clockwise, duplicating, deleting,
/// importing pages from another PDF or JPEG image, and saving the edited PDF.
class ThumbnailsView extends StatelessWidget {
  const ThumbnailsView({
    required this.documentRef,
    required this.controller,
    required this.currentPageNumber,
    this.darkMode,
    this.isModified = false,
    this.isBusy = false,
    this.onPagesEdited,
    this.onImportPdf,
    this.onImportJpeg,
    this.onSavePdf,
    super.key,
  });

  final PdfDocumentRef? documentRef;
  final PdfViewerController? controller;
  final int currentPageNumber;
  final PdfDarkModeSettings? darkMode;
  final bool isModified;
  final bool isBusy;
  final VoidCallback? onPagesEdited;
  final VoidCallback? onImportPdf;
  final VoidCallback? onImportJpeg;
  final VoidCallback? onSavePdf;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (documentRef == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.layers_outlined, size: 36, color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5)),
            const SizedBox(height: 8),
            Text('No document loaded', style: TextStyle(color: colorScheme.onSurfaceVariant)),
          ],
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: isBusy ? null : onImportPdf,
                  icon: const Icon(Icons.note_add_outlined, size: 16),
                  label: const Text('+ PDF'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: isBusy ? null : onImportJpeg,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
                  label: const Text('+ JPEG'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  ),
                ),
              ),
              if (onSavePdf != null) ...[
                const SizedBox(width: 6),
                IconButton.filledTonal(
                  tooltip: isModified ? 'Save edited PDF' : 'Save PDF',
                  onPressed: isBusy ? null : onSavePdf,
                  icon: Badge(isLabelVisible: isModified, smallSize: 7, child: const Icon(Icons.save_alt, size: 18)),
                  style: IconButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Row(
            children: [
              Icon(Icons.drag_indicator, size: 14, color: colorScheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  'Drag to reorder • Rotate, duplicate, or remove pages',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: PdfDocumentViewBuilder(
            documentRef: documentRef!,
            builder: (context, document) {
              if (document == null) {
                return const Center(child: CircularProgressIndicator());
              }
              final pages = document.pages;
              return ReorderableListView.builder(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 24),
                buildDefaultDragHandles: false,
                proxyDecorator: (child, index, animation) {
                  return AnimatedBuilder(
                    animation: animation,
                    builder: (context, child) {
                      final t = Curves.easeOutCubic.transform(animation.value);
                      return MouseRegion(
                        cursor: SystemMouseCursors.grabbing,
                        child: Transform.scale(
                          scale: 1.0 + 0.025 * t,
                          child: Material(color: Colors.transparent, elevation: 0, child: child),
                        ),
                      );
                    },
                    child: child,
                  );
                },
                itemCount: pages.length,
                onReorderItem: (oldIndex, newIndex) {
                  if (oldIndex == newIndex) return;
                  final updated = pages.toList();
                  final moved = updated.removeAt(oldIndex);
                  updated.insert(newIndex, moved);
                  document.pages = updated;
                  onPagesEdited?.call();
                },
                itemBuilder: (context, index) {
                  final page = pages[index];
                  final pageNumber = index + 1;
                  final isCurrent = pageNumber == currentPageNumber;
                  final rotationDeg = page.rotation.index * 90;

                  return _ThumbnailCard(
                    key: ValueKey('thumb_${document.hashCode}_${identityHashCode(page)}_$index'),
                    index: index,
                    document: document,
                    pageNumber: pageNumber,
                    totalPages: pages.length,
                    rotationDegrees: rotationDeg,
                    isCurrent: isCurrent,
                    darkMode: darkMode,
                    onTap: () => controller?.goToPage(pageNumber: pageNumber, anchor: PdfPageAnchor.top),
                    onRotateCW: () {
                      final updated = pages.toList();
                      updated[index] = updated[index].rotatedCW90();
                      document.pages = updated;
                      onPagesEdited?.call();
                    },
                    onDuplicate: () {
                      final updated = pages.toList();
                      updated.insert(index + 1, updated[index]);
                      document.pages = updated;
                      onPagesEdited?.call();
                    },
                    onDelete: pages.length > 1
                        ? () {
                            final updated = pages.toList()..removeAt(index);
                            document.pages = updated;
                            onPagesEdited?.call();
                          }
                        : null,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ThumbnailCard extends StatelessWidget {
  const _ThumbnailCard({
    required this.index,
    required this.document,
    required this.pageNumber,
    required this.totalPages,
    required this.rotationDegrees,
    required this.isCurrent,
    required this.darkMode,
    required this.onTap,
    required this.onRotateCW,
    required this.onDuplicate,
    required this.onDelete,
    super.key,
  });

  final int index;
  final PdfDocument document;
  final int pageNumber;
  final int totalPages;
  final int rotationDegrees;
  final bool isCurrent;
  final PdfDarkModeSettings? darkMode;
  final VoidCallback onTap;
  final VoidCallback onRotateCW;
  final VoidCallback onDuplicate;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: isCurrent ? colorScheme.primaryContainer.withValues(alpha: 0.35) : colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCurrent ? colorScheme.primary : colorScheme.outlineVariant.withValues(alpha: 0.55),
          width: isCurrent ? 1.8 : 1,
        ),
      ),
      child: Column(
        children: [
          ReorderableDragStartListener(
            index: index,
            child: _DraggableCardBody(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      height: 176,
                      width: double.infinity,
                      child: PdfPageView(
                        document: document,
                        pageNumber: pageNumber,
                        alignment: Alignment.center,
                        darkMode: darkMode,
                        decoration: BoxDecoration(
                          color: darkMode != null
                              ? Color((darkMode!.toneCurve ?? PdfDarkModeToneCurve.invertedLightness).paperColor)
                              : Colors.white,
                          border: darkMode != null
                              ? Border.all(color: Colors.white.withValues(alpha: 0.22), width: 1)
                              : null,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: darkMode != null ? 0.4 : 0.18),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: isCurrent ? colorScheme.primary : colorScheme.surface.withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.4)),
                        ),
                        child: Text(
                          '$pageNumber',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: isCurrent ? colorScheme.onPrimary : colorScheme.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    if (rotationDegrees != 0)
                      Positioned(
                        top: 0,
                        right: 0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: colorScheme.secondaryContainer.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '$rotationDegrees°',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSecondaryContainer,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
            child: Row(
              children: [
                Expanded(
                  child: ReorderableDragStartListener(
                    index: index,
                    child: _DraggableGripArea(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                        child: Row(
                          children: [
                            Icon(
                              Icons.drag_indicator,
                              size: 18,
                              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Rotate 90° clockwise',
                  onPressed: onRotateCW,
                  icon: const Icon(Icons.rotate_right, size: 17),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: 'Duplicate page',
                  onPressed: onDuplicate,
                  icon: const Icon(Icons.control_point_duplicate_outlined, size: 17),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: onDelete != null ? 'Delete page' : 'Cannot delete the only page',
                  onPressed: onDelete,
                  icon: Icon(
                    Icons.delete_outline,
                    size: 17,
                    color: onDelete != null ? colorScheme.error : colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DraggableCardBody extends StatefulWidget {
  const _DraggableCardBody({required this.onTap, required this.child});
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_DraggableCardBody> createState() => _DraggableCardBodyState();
}

class _DraggableCardBodyState extends State<_DraggableCardBody> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: _pressed ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
      child: Listener(
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: InkWell(
          mouseCursor: _pressed ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
          onTap: widget.onTap,
          child: widget.child,
        ),
      ),
    );
  }
}

class _DraggableGripArea extends StatefulWidget {
  const _DraggableGripArea({required this.child});
  final Widget child;

  @override
  State<_DraggableGripArea> createState() => _DraggableGripAreaState();
}

class _DraggableGripAreaState extends State<_DraggableGripArea> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: _pressed ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
      child: Listener(
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: widget.child,
      ),
    );
  }
}
