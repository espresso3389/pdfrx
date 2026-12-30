# PDF Annotation Editing

pdfrx provides native PDFium-backed APIs for creating, inspecting, and removing annotations directly on [PdfPage](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPage-class.html) instances and saving the modified document with `encodePdf()`.

## Overview

The annotation editing APIs (`PdfPageAnnotationEditor` / `PdfPageAnnotationExt`) support:

- **Geometric shapes**: rectangles, ovals (`PdfShapeAnnotationType`), straight lines, and multi-point vector paths (triangles, polygons, stars, arrows)
- **Freehand ink strokes**: polyline ink annotations
- **Text markups**: highlight, underline, strikethrough, and squiggly (`PdfTextMarkupAnnotationType`)
- **Sticky notes**: `FPDF_ANNOT_TEXT` popup note annotations with optional callout card offset
- **Free-text boxes**: text annotations with configurable color, font size, and rotation
- **Loading & removing**: inspect existing editable annotations via `loadEditableAnnotations()` and delete by index via `removeAnnotation()`

## Adding Annotations

All creation methods are exposed as extension helpers on `PdfPage` via `PdfPageAnnotationExt` (in `pdfrx_engine`) and return the created annotation's index (`Future<int?>`), or `null` if the page backend does not support annotation editing.

### Shapes, Lines, and Vector Paths

```dart
final page = document.pages[0];

// Rectangle or oval
await page.addShapeAnnotation(
  type: PdfShapeAnnotationType.rectangle,
  rect: PdfRect(100, 700, 240, 620), // left, top, right, bottom in PDF coords
  color: 0xFFFF2D20,
  fillColor: 0x33FF2D20,
  strokeWidth: 2.0,
  note: 'Key figure',
);

// Straight line
await page.addLineAnnotation(
  start: PdfPoint(80, 500),
  end: PdfPoint(300, 500),
  color: 0xFF007AFF,
  strokeWidth: 2.5,
);

// Closed or open vector path (e.g. triangle, polygon, star, arrow)
await page.addPathAnnotation(
  points: [
    PdfPoint(200, 450),
    PdfPoint(250, 360),
    PdfPoint(150, 360),
  ],
  closed: true,
  color: 0xFFFF8C00,
  strokeWidth: 2.0,
);
```

### Ink Strokes

```dart
await page.addInkStrokeAnnotation(
  points: [
    PdfPoint(120, 400),
    PdfPoint(145, 412),
    PdfPoint(180, 405),
  ],
  color: 0xFFFF2D20,
  strokeWidth: 3.0,
);
```

### Text Markups

Pass page-coordinate `PdfRect` quads (for example from a text selection range):

```dart
await page.addTextMarkupAnnotation(
  type: PdfTextMarkupAnnotationType.highlight, // underline, strikethrough, squiggly
  rects: [PdfRect(72, 650, 280, 636)],
  color: 0x66FFEA00,
);
```

### Sticky Notes and Free-Text Boxes

```dart
// Sticky note
await page.addStickyNoteAnnotation(
  rect: PdfRect(320, 680, 344, 656),
  color: 0xFFFF8C00,
  note: 'Review this paragraph',
  cardOffset: PdfPoint(36, -24),
);

// Free-text box
await page.addTextBoxAnnotation(
  rect: PdfRect(100, 320, 260, 280),
  text: 'Important note',
  color: 0xFF1C1C1E,
  fontSize: 14.0,
  rotationDegrees: 0.0,
);
```

## Loading and Removing Annotations

Use `loadEditableAnnotations()` to inspect editable annotations on a page, and `removeAnnotation(annotIndex)` to delete one:

```dart
final annotations = await page.loadEditableAnnotations();
for (final annot in annotations) {
  debugPrint('${annot.subtype} #${annot.annotIndex} at ${annot.rect}');
}

if (annotations.isNotEmpty) {
  await page.removeAnnotation(annotations.first.annotIndex);
}
```

Each `PdfEditableAnnotation` includes `annotIndex`, `pageNumber`, `subtype` (`PdfEditableAnnotSubtype`), `rect`, `color`, `strokeWidth`, `fillColor`, `note`, `inkPoints`, `quadRects`, `cardOffset`, `fontSize`, and `rotationDegrees`.

## Saving Changes and Refreshing the Viewer

After modifying annotations on one or more pages, persist the PDF bytes with `encodePdf()` and refresh the viewer if needed:

```dart
final updatedBytes = await document.encodePdf();
await File(pdfPath).writeAsBytes(updatedBytes, flush: true);

// Refresh rendered page tiles in PdfViewer
controller.invalidate();
```

To toggle whether annotations are rendered in `PdfViewer`, set `PdfViewerParams.annotationRenderingMode` (`PdfAnnotationRenderingMode.annotationAndForms` or `PdfAnnotationRenderingMode.none`).
