# Exploring tagged PDF structure

A tagged PDF can identify headings, paragraphs, and other elements on a page. With the PDFium backend on native and Web, you can use these tags to build a table of contents for a document without bookmarks or highlight the text belonging to a heading.

## Inspect a page in the example app

From the repository root, start the [structure explorer](../packages/pdfrx/example/structure_explorer/):

```sh
cd packages/pdfrx/example/structure_explorer
flutter pub get
flutter run
```

1. Choose **Open PDF** and select a local tagged PDF.
2. Expand a tag to see its children. Select a heading or content slot to highlight its resolved text on the page.
3. Tap highlighted or other tagged text in the preview to reveal the corresponding content slot in the tree.
4. Use the page arrows to inspect another page. An untagged page still has a preview.

## Read headings in Dart

Call `loadStructTree()` directly on a loaded page. With progressive loading, call `ensureLoaded()` on the original page from `document.pages` before applying rotation or page numbering. The resulting structure snapshot visits H1 through H6 in logical order through its `headings` iterable, even when the PDF stores the text in a different order.

```dart
import 'package:pdfrx/pdfrx.dart';

Stream<({int level, String label, int pageNumber, PdfRect? target})> headingsOn(PdfPage page) async* {
  final tree = await page.loadStructTree();
  if (tree == null) return;

  for (final heading in tree.headings) {
    final label = heading.actualText ?? heading.displayText;
    if (label == null || label.isEmpty) continue;
    yield (level: heading.headingLevel!, label: label, pageNumber: tree.pageNumber, target: heading.firstContentRect);
  }
}
```

For a document-wide list, visit each page and retain its page number alongside each heading. A page can have no structure tree, or a tree with no numbered headings. A backend without structure support throws `UnsupportedError`.

## Choose the detail level

| Argument to `loadStructTree` | Available data |
| --- | --- |
| `detail: PdfStructDetail.hierarchy` | Tags, element metadata, and ordered content slots. Use this to browse the tree without resolving text. |
| `detail: PdfStructDetail.text` | Also resolves text runs for labels. |
| `detail: PdfStructDetail.textAndRects` (default) | Also requests page-space rectangles for navigation, highlighting, and hit testing. |

To inspect all tags, start at `tree.roots` and walk each element's `children` in order. A child is either another `PdfStructElement` or a `PdfStructContent` slot. A resolved slot exposes its text through `PdfStructResolved.runs`. Each run's `rects` uses PDF page coordinates. See [Coordinate Conversion](Coordinate-Conversion.md) when drawing a viewer overlay.

Marked-content IDs are local to a content stream. If a page and a Form XObject reuse an ID and PDFium cannot identify the intended stream, the slot stays in the tree with reason `PdfStructUnresolvedReason.ambiguousScope`. An element containing an unresolved slot has a null `displayText`. A PDF-supplied `actualText` may still provide a label. Use `firstContentRect` when available and fall back to the page number when the start position is unknown.
