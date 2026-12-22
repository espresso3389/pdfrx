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

Native and Web PDFium apply the same HSL lightness curve to the solid fill and stroke
colors of text and paths, including those inside form XObjects. This preserves the
hue and saturation of colored chart series and table cells. The default curve,
`L -> 1 - L`, swaps black and white, leaves pure red and blue unchanged, and turns
dark red into light red. Shading objects and raster images, including scanned pages, are skipped.
Pattern fills and other paints without a single RGB color have no defined hue mapping. A graph stored as a screenshot therefore keeps its original background.

Supply a curve to choose the paper tone, text brightness and midtone response.
For example, this maps white paper to approximately `#141414` and black ink to
`#EBEBEB`. Cache the curve and reuse it when rebuilding the viewer.

```dart
final readingCurve = PdfDarkModeToneCurve((lightness) => 0.08 + 0.84 * (1 - lightness));

PdfViewer.file(
  filePath,
  params: PdfViewerParams(darkMode: PdfDarkModeSettings(toneCurve: readingCurve)),
)
```

The function maps a lightness in [0, 1] to a finite value in [0, 1]. It is sampled
once for the 511 possible lightness values of an 8-bit RGB input. The Dart worker
and Web worker consume those same samples. A decreasing curve with endpoints
inside (0, 1) avoids pure black and white. HSL lightness does not guarantee a
minimum contrast ratio; check the intended documents, especially colored text
on colored fills. The viewer refreshes its rendered images when the curve changes.

### Preserve grouped vector artwork

By default, the tone curve recolors text and vector paths while leaving raster
images unchanged. Set `preserveVectorArtwork: true` to preserve complete vector
drawings stored as PDF Form XObjects, including text labels inside those
drawings. Page-level text and paths continue to follow the tone curve:

```dart
PdfViewer.file(
  filePath,
  params: PdfViewerParams(
    darkMode: PdfDarkModeSettings(toneCurve: readingCurve, preserveVectorArtwork: true),
  ),
)
```

These options control different content. With `excludeImages: true`, PDFium
preserves raster images. With `excludeImages: false`, it inverts the whole page,
including images. `preserveVectorArtwork` preserves grouped Form XObjects, such
as a vector graph included as a separate PDF, while recoloring ordinary page
content. It follows PDF object grouping instead of guessing from path colors or
shapes: content drawn directly on the page is still recolored. Native and Web
PDFium support this option. CoreGraphics uses full-page inversion regardless
of these PDFium-specific options.

### Migrating existing calls

In both `PdfViewerParams` and `PdfPage.renderForDisplay`, replace `darkMode: true`
with `darkMode: const PdfDarkModeSettings()`. Omit the argument or pass `null`
for light mode. Move `excludeImages` into the settings object and rename
`darkModeToneCurve` to `toneCurve` inside it. For example:

```dart
final settings = isDark ? PdfDarkModeSettings(toneCurve: readingCurve) : null;
final params = PdfViewerParams(darkMode: settings);
final image = await page.renderForDisplay(darkMode: settings);
```

For engine use, call `readingCurve.run(() => page.render(flags: PdfPageRenderFlags.darkMode))`.
An explicit render background overrides the inferred paper color. With
`excludeImages: false`, the viewer uses full RGB inversion, including images.
The experimental CoreGraphics renderer also uses full-page inversion and does
not apply the object color curve.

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
