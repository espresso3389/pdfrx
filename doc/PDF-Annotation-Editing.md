# PDF Annotation Editing

`pdfrx_engine` provides standard PDF annotation inspection and editing APIs on [PdfPage](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPage-class.html) via the `PdfPageAnnotationEditing` extension, backed by PDFium on native platforms (Android, iOS, Windows, macOS, Linux) and Web (PDFium WASM), and by PDFKit on Apple platforms (`pdfrx_coregraphics`).

## Backend Support

| Backend | `supportsAnnotationEditing` | Behavior |
|---|---|---|
| Native PDFium (`pdfrx_engine` / `pdfrx`) | `true` | Full support |
| Web PDFium WASM (`pdfrx`) | `true` | Full support |
| CoreGraphics (`pdfrx_coregraphics`) | `true` | PDFKit annotation editing; full PDF save with the limitations below |

The CoreGraphics backend supports Highlight, Underline, StrikeOut, Text, FreeText, Square,
Circle, and Ink. PDFKit drops Squiggly geometry when saving, so adding/updating
Squiggly annotations and encoding documents containing them throw `UnsupportedError`.
Setting `subject`, `creationDate`, or translucent colors is also rejected because
PDFKit does not preserve those values when saving. Author/title, contents,
modification date, opaque colors, borders and supported geometry can be edited.
For `PdfFreeTextAnnotation`, PDFKit renders text natively using CoreText (`font`, `fontColor`, `alignment`, background `interiorColor`, and `borderWidth`).
PDFKit saves are not a lossless rewrite of arbitrary PDF metadata.
Annotation operations run on its
serial native worker and emit the same content-change events as PDFium. PDFKit may
create associated popup annotations and normalize sticky-note icon bounds; reload
annotations before reusing indices or bounds after editing or saving.

CoreGraphics `encodePdf()` supports full saves of unencrypted documents with their
original page order and rotation. Incremental encoding, encrypted-document encoding
(including `removeSecurity: true`), and saving a rearranged page list throw
`UnsupportedError`. `assemble()` remains unimplemented.

Check `page.supportsAnnotationEditing` before invoking annotation editing methods when targeting backends that may not support editing.

## Annotation Model (`PdfAnnotation`)

`PdfAnnotation` is a `sealed class` hierarchy representing standard PDF annotations:

- `PdfTextMarkupAnnotation` — `Highlight`, `Underline`, `Squiggly`, and `StrikeOut` (`PdfTextMarkupType`)
- `PdfTextAnnotation` — sticky note (`Text`) annotations with optional `iconName` (e.g., `'Note'`, `'Comment'`)
- `PdfFreeTextAnnotation` — free-text (`FreeText`) boxes with `fontSize`, `fontFace`, `textColor`, `interiorColor`, `borderWidth`, `textAlign`, `textVerticalAlign`, and optional pre-laid-out `appearanceRuns` (for multilingual embedded fonts and rasterized emoji runs)
- `PdfShapeAnnotation` — `Square` and `Circle` (`PdfShapeAnnotationType`) with `borderWidth` and optional `interiorColor`
- `PdfInkAnnotation` — freehand `Ink` annotations with one or more `strokes` and `borderWidth`
- `PdfUnknownAnnotation` — existing annotations of other subtypes (such as `Link`, `Widget`, `Stamp`) returned by `loadAnnotations()`, as well as metadata-only `PdfAnnotation(...)` instances attached to `PdfLink`

Colors use `0xAARRGGBB` integers (matching `PdfPage.render(backgroundColor: ...)`). Coordinates use standard PDF page coordinates (origin at bottom-left, same as `PdfLink.rects` and `PdfPageRawText`).

All `PdfAnnotation` subclasses also support an optional `name` property mapped to the standard PDF `/NM` (unique annotation name) entry. Setting a stable `name` lets editors track annotations reliably across reloads, saves, and index shifts caused by insertions, deletions, or `replaceAnnotation(...)`.

> Note: Per ISO 32000-1, PDF markup annotations share a single opacity value (`/CA`) across stroke `color` and `interiorColor`. On PDFium (native and Web WASM), setting or changing `PdfTextAnnotation.iconName` throws `UnsupportedError` because PDFium's C API cannot write PDF Name objects (`/Name`); existing `/Name` entries are read and preserved when unchanged on update. Updating a shape to clear `interiorColor` (`null`) or overriding an existing `/BS` border-style dictionary may recreate the annotation and return its updated `index`.

## Adding Annotations

```dart
final page = document.pages[0];

// Text markup (highlight, underline, squiggly, strikeOut)
// If `rect` is omitted, it is computed from `rects`.
await page.addAnnotation(
  PdfTextMarkupAnnotation(
    markupType: PdfTextMarkupType.highlight,
    rects: [PdfRect(72, 650, 280, 636)],
    color: 0x66FFEA00,
    title: 'Reviewer',
    content: 'Key passage',
  ),
);

// Sticky note
await page.addAnnotation(
  const PdfTextAnnotation(
    rect: PdfRect(320, 680, 344, 656),
    color: 0xFFFFD60A,
    title: 'Alice',
    content: 'Review this paragraph',
  ),
);

// Geometric shape (square or circle)
await page.addAnnotation(
  const PdfShapeAnnotation(
    shapeType: PdfShapeAnnotationType.square,
    rect: PdfRect(100, 700, 240, 620),
    borderWidth: 2.0,
    color: 0xFFFF2D20,
    interiorColor: 0xFFFFCCCC,
    content: 'Key figure',
  ),
);

// Multi-stroke freehand ink
// If `rect` is omitted, it is computed from `strokes` and `borderWidth`.
await page.addAnnotation(
  PdfInkAnnotation(
    strokes: const [
      [PdfPoint(120, 400), PdfPoint(145, 412), PdfPoint(180, 405)],
      [PdfPoint(200, 400), PdfPoint(230, 420)],
    ],
    borderWidth: 3.0,
    color: 0xFFFF2D20,
  ),
);
```

## FreeText, Custom Fonts, and Multilingual / Emoji Appearances

`PdfFreeTextAnnotation` supports custom TrueType/OpenType fonts registered via `Pdfrx.entries.addFontData(...)` or `Pdfrx.entries.addFontFile(...)` (including fonts resolved by `PdfFontManager`).

For wrapped, multilingual (CJK / Arabic / Hebrew / Thai / Cyrillic / Greek), or emoji-containing FreeText annotations, pass the annotation through `prepareFreeTextAppearance(...)` before calling `addAnnotation` or `updateAnnotation`:

```dart
// Optional: resolve script fonts via an existing PdfFontManager
final resolveFont = createFreeTextFontResolverFromManager(fontManager);

final freeText = await prepareFreeTextAppearance(
  PdfFreeTextAnnotation(
    rect: const PdfRect(72, 560, 320, 480),
    content: 'Hello 日本語 😀',
    fontSize: 14,
    textColor: 0xFF111827,
    interiorColor: 0xFFFFFBEB,
    color: 0xFFD97706,
    borderWidth: 1.0,
    textAlign: PdfTextAlignment.left,
  ),
  options: PdfFreeTextAppearanceOptions(
    languages: const ['ja-JP', 'en'],
    resolveFont: resolveFont,
    // Optional: supply a PdfEmojiRenderer to rasterize emoji graphemes into RGBA image runs.
  ),
);

await page.addAnnotation(freeText);
```

On PDFium (native and Web WASM), `FPDF_ANNOT_FREETEXT` does not accept custom page objects directly in its `/AP` stream, so `pdfrx_engine` stores the semantic `FreeText` annotation alongside a managed companion `Stamp` appearance (hidden from `loadAnnotations()`, updated in place on `updateAnnotation()`, and removed automatically on `removeAnnotation()`). Fonts referenced by `fontFace` or `PdfFreeTextRun.fontFace` are loaded from the registered font cache and embedded into the PDF via `FPDFText_LoadFont`.

> Tips for `prepareFreeTextAppearance`:
> - `createFreeTextFontResolverFromManager(fontManager)` registers missing script fonts with `reloadFonts: false` and caches resolved face names so repeated FreeText edits do not trigger full font-directory reloads.
> - When supplying `renderEmoji`, return straight RGBA8888 bytes (`PdfFreeTextRunImage`). On Flutter Web, rasterizing emoji via an offscreen HTML5 2D `<canvas>` (`CanvasRenderingContext2D.fillText` + `getImageData`) uses the browser's native color emoji engine synchronously without depending on CanvasKit fallback font downloads.

## Loading, Updating, and Removing Annotations

```dart
// Load all annotations on the page (0-based `index` is populated on each item)
final annotations = await page.loadAnnotations();
for (final annot in annotations) {
  switch (annot) {
    case PdfTextMarkupAnnotation():
      print('#${annot.index} ${annot.markupType.name}: ${annot.rects}');
    case PdfTextAnnotation():
      print('#${annot.index} note: ${annot.content}');
    case PdfFreeTextAnnotation():
      print('#${annot.index} freeText: ${annot.content}');
    case PdfShapeAnnotation():
      print('#${annot.index} ${annot.shapeType.name}: ${annot.rect}');
    case PdfInkAnnotation():
      print('#${annot.index} ink (${annot.strokes.length} strokes)');
    case PdfUnknownAnnotation():
      print('#${annot.index} ${annot.subtype.name}');
  }
}

// Update an existing annotation in place (subtype must match)
await page.updateAnnotation(
  0,
  const PdfShapeAnnotation(
    name: 'annot-1',
    shapeType: PdfShapeAnnotationType.square,
    rect: PdfRect(100, 700, 240, 620),
    borderWidth: 2.0,
    color: 0xFF007AFF,
    content: 'Updated figure',
  ),
);

// Atomically replace an annotation with a different subtype (e.g. Square -> FreeText)
await page.replaceAnnotation(
  0,
  PdfFreeTextAnnotation(
    name: 'annot-1',
    rect: const PdfRect(100, 700, 240, 620),
    content: 'Converted to text box',
    fontSize: 14,
  ),
);

// Remove an annotation by zero-based index
await page.removeAnnotation(0);
```

## Viewer Refresh and Saving Changes

Mutations (`addAnnotation`, `updateAnnotation`, `replaceAnnotation`, `removeAnnotation`) set `document.hasUnsavedChanges` to `true` and automatically emit a `PdfDocumentPageStatusChangedEvent` with `PdfPageStatusChange.modified(isContentChanged: true, isTextChanged: false)`:

- `PdfViewer` and `PdfPageView` re-render the affected page while retaining the previous bitmap as a placeholder until the updated tile is ready, avoiding blank-white flicker during edits.
- Because `isTextChanged` is `false`, `PdfViewer` preserves the active text selection and cached page text across annotation-only edits (so applying or recoloring text markups does not clear the user's selection).
- `PdfViewerController.associateFontManager(...)` checks `hasUnsavedChanges` and refreshes in place via `invalidate()` instead of reloading from disk when unsaved edits exist.

When applying many edits at once (for example, bulk additions, moves, pastes, deletions, or batch undo/redo), wrap them in `document.batchUpdates(...)` so page status change notifications are coalesced and emitted once at the end:

```dart
await document.batchUpdates(() async {
  for (final annot in annotationsToAdd) {
    await page.addAnnotation(annot);
  }
});
```

Nested `batchUpdates` calls are supported, and if the callback throws after some edits have already been applied, the partial changes are still flushed on exit.

Persist the modified PDF using `document.encodePdf()` or `document.saveTo(...)`:

```dart
final updatedBytes = await document.encodePdf();
await File(outputPath).writeAsBytes(updatedBytes, flush: true);
```
