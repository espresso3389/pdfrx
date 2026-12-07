# Dark/Night Mode Support

Use [PdfViewerParams.pageImageColorFilter](https://pub.dev/documentation/pdfrx/latest/pdfrx/PdfViewerParams/pageImageColorFilter.html) to change the rendered PDF page colors while leaving link highlights, selection, and widget overlays unchanged.

```dart
const invertColors = ColorFilter.matrix([
  -1, 0, 0, 0, 255,
  0, -1, 0, 0, 255,
  0, 0, -1, 0, 255,
  0, 0, 0, 1, 0,
]);

PdfViewer.file(
  filePath,
  params: PdfViewerParams(
    backgroundColor: darkMode ? Colors.black : Colors.grey,
    pageImageColorFilter: darkMode ? invertColors : null,
  ),
)
```

The filter also affects photographs and other page artwork. Choose a different color matrix if simple inversion does not suit your documents. [`backgroundColor`](https://pub.dev/documentation/pdfrx/latest/pdfrx/PdfViewerParams/backgroundColor.html) controls the area around pages separately.

## Recolor PDF content while rendering

On native PDFium platforms, `PdfViewerParams.darkMode` recolors PDF text and
vector objects as PDFium renders them. This keeps raster images (such as
photographs) in their original colors by default, while the page background is
black. Set `excludeImages: false` to recolor embedded images too; this can make
some illustrations or scans hard to read.

```dart
PdfViewer.file(
  filePath,
  params: PdfViewerParams(
    darkMode: true,
    excludeImages: true, // Keep photos and other raster images unchanged.
    backgroundColor: Colors.black,
  ),
)
```

The viewer clears its rendered page images when these settings change, so they
can be toggled while the document is open. This object-level rendering mode is
available on the native PDFium backend; the WASM backend throws
`UnsupportedError` when `darkMode` is enabled. Use `pageImageColorFilter` or
`ColorFiltered` for the WASM backend and for other color-filtering behavior.

## Filtering the Whole Viewer

Wrap the viewer in Flutter's `ColorFiltered` widget only when you also want to filter its highlights and overlays:

```dart
ColorFiltered(
  colorFilter: darkMode
      ? invertColors
      : const ColorFilter.mode(Colors.white, BlendMode.dst),
  child: PdfViewer.file(filePath),
)
```

The matrix avoids the `BlendMode.difference` path associated with the Android diagonal-line report in [pdfrx #492](https://github.com/espresso3389/pdfrx/issues/492). The original whole-viewer inversion technique was contributed by [pckimlong](https://github.com/pckimlong).
