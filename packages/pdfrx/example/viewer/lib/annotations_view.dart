import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'annotation_editor_controller.dart';

/// Sidebar tab listing PDF annotations on the current page, synced with [AnnotationEditorController].
class AnnotationsView extends StatelessWidget {
  const AnnotationsView({
    super.key,
    required this.controller,
    required this.viewerController,
    required this.currentPageNumber,
  });

  final AnnotationEditorController controller;
  final PdfViewerController viewerController;
  final int currentPageNumber;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.document == null) {
          return const Center(child: Text('Open a PDF to inspect annotations'));
        }
        if (!controller.supportsEditing) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('Annotation editing is not supported on this backend.', textAlign: TextAlign.center),
            ),
          );
        }

        final pageNumber = currentPageNumber.clamp(1, controller.document!.pages.length);
        unawaited(controller.ensurePageLoaded(pageNumber));
        final items = controller.annotationsForPage(pageNumber);

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Page $pageNumber (${items.length})',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: controller.toggleToolbar,
                    icon: Icon(controller.toolbarOpen ? Icons.close : Icons.edit_outlined, size: 16),
                    label: Text(controller.toolbarOpen ? 'Done' : 'Edit'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: items.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          'No annotations on page $pageNumber.\nClick Edit to draw shapes, ink, notes, or FreeText.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
                        ),
                      ),
                    )
                  : Material(
                      type: MaterialType.transparency,
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const Divider(height: 1, indent: 12, endIndent: 12),
                        itemBuilder: (context, i) {
                          final item = items[i];
                          final a = item.annotation;
                          final selected =
                              controller.selectionPageNumber == pageNumber &&
                              controller.selectedObjectIds.contains(item.objectId);
                          final swatch = a.color != null ? Color(a.color!) : cs.outline;
                          return ListTile(
                            dense: true,
                            selected: selected,
                            selectedTileColor: cs.primaryContainer.withValues(alpha: 0.35),
                            leading: Container(
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                color: swatch.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: swatch),
                              ),
                              child: Icon(_iconFor(a), size: 15, color: swatch),
                            ),
                            title: Text(
                              _labelFor(a),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                            subtitle: (a.content != null && a.content!.isNotEmpty)
                                ? Text(
                                    a.content!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 11),
                                  )
                                : null,
                            trailing: a is PdfUnknownAnnotation
                                ? null
                                : IconButton(
                                    tooltip: 'Delete',
                                    icon: Icon(Icons.delete_outline, size: 17, color: cs.error),
                                    onPressed: () => unawaited(controller.deleteObjects(pageNumber, {item.objectId})),
                                  ),
                            onTap: () {
                              if (a is! PdfUnknownAnnotation) {
                                if (!controller.toolbarOpen) controller.setToolbarOpen(true);
                                controller.selectSingle(pageNumber, item.objectId);
                              }
                              if (a.rect != null && viewerController.isReady) {
                                final page = controller.document!.pages[pageNumber - 1];
                                final pageLayout = viewerController.layout.pageLayouts[pageNumber - 1];
                                final docRect = a.rect!.toRectInDocument(page: page, pageRect: pageLayout);
                                unawaited(viewerController.ensureVisible(docRect, margin: 40));
                              }
                            },
                          );
                        },
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  static IconData _iconFor(PdfAnnotation a) => switch (a) {
    PdfTextMarkupAnnotation() => Icons.border_color,
    PdfTextAnnotation() => Icons.sticky_note_2_outlined,
    PdfFreeTextAnnotation() => Icons.title,
    PdfShapeAnnotation() => a.shapeType == PdfShapeAnnotationType.circle ? Icons.circle_outlined : Icons.crop_square,
    PdfInkAnnotation() => Icons.draw_outlined,
    PdfUnknownAnnotation() => Icons.label_outline,
  };

  static String _labelFor(PdfAnnotation a) => switch (a) {
    PdfTextMarkupAnnotation() => '${a.markupType.name[0].toUpperCase()}${a.markupType.name.substring(1)}',
    PdfTextAnnotation() => 'Sticky Note',
    PdfFreeTextAnnotation() => 'FreeText',
    PdfShapeAnnotation() => a.shapeType == PdfShapeAnnotationType.circle ? 'Ellipse' : 'Rectangle',
    PdfInkAnnotation() => 'Ink (${a.strokes.length} stroke${a.strokes.length == 1 ? '' : 's'})',
    PdfUnknownAnnotation() => a.subtype.name,
  };
}
