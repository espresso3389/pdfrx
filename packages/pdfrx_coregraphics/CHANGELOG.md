# 0.8.0

- Add PDFKit-backed annotation editing (`loadAnnotations`, `addAnnotation`, `updateAnnotation`, `replaceAnnotation`, `removeAnnotation`) for Highlight, Underline, StrikeOut, Text, FreeText, Square, Circle, and Ink annotations, full unencrypted PDF saving via `encodePdf()`, `hasUnsavedChanges`, and `PdfDocument.batchUpdates(...)`. [#945](https://github.com/espresso3389/pdfrx/pull/945)
- Update to `pdfrx_engine` 0.12.0 for use with `pdfrx` 3.10.0.

# 0.7.2

- Collapse the active clip region when a clipping operator (`W` / `W*`) is applied to an empty path during `PdfPage.loadImages()` scanning. [#938](https://github.com/espresso3389/pdfrx/issues/938)
- Updated to `pdfrx_engine` 0.11.2.

# 0.7.1

- Prevent `PdfDocument.loadOutline()` on iOS and macOS from looping forever on PDFs with circular outline references by tracking visited outline dictionaries during traversal. [#940](https://github.com/espresso3389/pdfrx/issues/940), [#941](https://github.com/espresso3389/pdfrx/pull/941)

# 0.7.0

- Implement `PdfPageImageObject.clipped` on iOS and macOS, intersecting image bounds with PDF clipping paths, form XObject `/BBox`, and the page `CropBox`, and supporting cropped bitmap decoding. [#938](https://github.com/espresso3389/pdfrx/issues/938)
- Update to `pdfrx_engine` 0.11.0 for use with `pdfrx` 3.9.0.

# 0.6.1

- Support dark rendering on iOS and macOS. Both `darkMode` and `invertColors` invert the entire page, including embedded images. [#916](https://github.com/espresso3389/pdfrx/pull/916)

# 0.6.0

- Implement `PdfPage.loadImages()` for named image XObjects on macOS and iOS, including repeated placements and transformed forms. `loadImage()` decodes the selected image at its intrinsic resolution. Inline images are omitted. [#887](https://github.com/espresso3389/pdfrx/pull/887)
- Run PDFKit work off the main thread, prioritize visible render requests, and cancel obsolete work. Custom input is read in bounded chunks into a temporary file retained until the document closes. [#876](https://github.com/espresso3389/pdfrx/pull/876), [#884](https://github.com/espresso3389/pdfrx/pull/884)
- Update to `pdfrx_engine` 0.10.0 for use with `pdfrx` 3.2.0. [#887](https://github.com/espresso3389/pdfrx/pull/887)

# 0.5.3

- Requires Flutter 3.50 / Dart 3.14 or later.
- Updated to `pdfrx_engine` 0.9.4.

# 0.5.2

- Fixed the document completion event for progressive loading ([#800](https://github.com/espresso3389/pdfrx/pull/800)).
- Updated to `pdfrx_engine` 0.9.3.

# 0.5.1

- Updated compatibility to `pdfrx_engine` 0.9.0.

# 0.5.0

- BREAKING: Updated to `pdfrx_engine` 0.8.0 for compatibility with `pdfrx` 2.10.0. Custom page implementations must accept the optional `PdfPageRenderPriority? priority` parameter on `render` ([#758](https://github.com/espresso3389/pdfrx/pull/758)).
- Accepts the rendering priority hint without changing CoreGraphics scheduling. Hebrew normalization remains specific to the native PDFium backend.

# 0.4.2

- Updated compatibility to `pdfrx_engine` 0.7.0. Hebrew normalization and the process-wide PDFium gate remain specific to the native PDFium backend.

# 0.4.1

- Updated to `pdfrx_engine` 0.6.1.

## 0.4.0

- BREAKING: Raised the minimum requirements to Dart 3.13 and Flutter 3.47.
- Updated to `pdfrx_engine` 0.6.0.
- Added initial-page-aware measurement ordering for progressively loaded documents
  ([#706](https://github.com/espresso3389/pdfrx/pull/706)).

## 0.3.0

- Updated to `pdfrx_engine` 0.5.0.
- Added per-page link caching and improved progressive page-list update performance.

## 0.2.2

- Updated to `pdfrx_engine` 0.4.3.

## 0.2.1

- Updated to `pdfrx_engine` 0.4.2.

## 0.2.0

- Updated to `pdfrx_engine` 0.4.0.
- Updated documentation for use with `pdfrx` 2.3.0.

## 0.1.16

- Updated to pdfrx_engine 0.3.9
- NEW: [`PdfrxEntryFunctions.stopBackgroundWorker()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxEntryFunctions/stopBackgroundWorker.html) support ([#184](https://github.com/espresso3389/pdfrx/issues/184), [#430](https://github.com/espresso3389/pdfrx/issues/430))

## 0.1.15

- Updated to pdfrx_engine 0.3.8
- Implemented [PdfDocumentLoadCompleteEvent](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocumentLoadCompleteEvent-class.html) for CoreGraphics backend

## 0.1.12

- FIXED: Inconsistent environment constraints - Flutter version now correctly requires 3.35.1+ to match Dart 3.9.0 requirement ([#553](https://github.com/espresso3389/pdfrx/issues/553))

## 0.1.11

- Updated to pdfrx_engine 0.3.7
- Dependency configuration updates
- WIP: Adding [PdfDocument.useNativeDocumentHandle](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument/useNativeDocumentHandle.html)/[reloadPages](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument/reloadPages.html)

## 0.1.10

- Updated to pdfrx_engine 0.3.6
- NEW: [`PdfDateTime`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDateTime-extension-type.html) extension type for PDF date string parsing
- NEW: [`PdfAnnotation`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfAnnotation-class.html) class for PDF annotation metadata extraction ([#546](https://github.com/espresso3389/pdfrx/pull/546))

## 0.1.9

- Updated to pdfrx_engine 0.3.4
- NEW: Progressive loading helper functions - [`ensureLoaded()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPageBaseExtensions/ensureLoaded.html) and [`waitForLoaded()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPageBaseExtensions/waitForLoaded.html)
- NEW: [`PdfPageStatusChange.page`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPageStatusChange/page.html) property for easier access to updated page instances

## 0.1.8

- Updated to pdfrx_engine 0.3.0

## 0.1.7

- Updated to pdfrx_engine 0.2.4

## 0.1.6

- Updated to pdfrx_engine 0.2.3

## 0.1.5

- Fixed destination handling issues where some PDF destinations could not be processed correctly

## 0.1.4

- Updated to pdfrx_engine 0.2.2
- Updated README example to remove explicit `WidgetsFlutterBinding.ensureInitialized()` call (now handled internally by [`pdfrxFlutterInitialize()`](https://pub.dev/documentation/pdfrx/latest/pdfrx/pdfrxFlutterInitialize.html))
- Implemented [PdfrxBackendType](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxBackendType.html) enum support

## 0.1.3

- **BREAKING**: Renamed `PdfrxEntryFunctions.initPdfium()` to [`PdfrxEntryFunctions.init()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxEntryFunctions/init.html) for consistency
- Updated README with documentation for `dart run pdfrx:remove_darwin_pdfium_modules` command to reduce app size
- Updated to pdfrx_engine 0.2.0

## 0.1.2

- Added Swift Package Manager (SwiftPM) support for easier integration
- Internal code structure reorganization and formatting improvements

## 0.1.1

- Initial CoreGraphics-backed Pdfrx entry implementation for iOS/macOS
