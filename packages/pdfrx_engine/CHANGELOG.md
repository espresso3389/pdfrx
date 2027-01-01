# 0.12.0

- Add standard PDF annotation inspection and editing APIs via `PdfPageAnnotationEditing` (`supportsAnnotationEditing`, `loadAnnotations`, `addAnnotation`, `updateAnnotation`, `replaceAnnotation`, `removeAnnotation`) backed by a `sealed class PdfAnnotation` hierarchy (`PdfTextMarkupAnnotation`, `PdfTextAnnotation`, `PdfFreeTextAnnotation`, `PdfShapeAnnotation`, `PdfInkAnnotation`, `PdfUnknownAnnotation`) with optional `/NM` (`name`) identifiers. [#945](https://github.com/espresso3389/pdfrx/pull/945)
- Add `prepareFreeTextAppearance(...)` and `createFreeTextFontResolverFromManager(...)` for wrapped, multilingual (CJK / RTL / non-Latin), custom-font-embedded (including TrueType Collection `.ttc` extraction), and emoji-containing `PdfFreeTextAnnotation` appearances. [#945](https://github.com/espresso3389/pdfrx/pull/945)
- Add `PdfDocument.hasUnsavedChanges`, `PdfPageStatusModified.isTextChanged` (defaulting to `isContentChanged`, set to `false` on annotation-only updates), and `PdfDocument.batchUpdates(...)` (`PdfDocumentUpdateBatcher` / `PdfPageStatusChangeBatcher`) to coalesce page status change events across bulk edits. [#945](https://github.com/espresso3389/pdfrx/pull/945)

# 0.11.2

- Require `pdfium_dart` 0.4.6 or later to bundle PDFium chromium/8244. [#943](https://github.com/espresso3389/pdfrx/issues/943)

# 0.11.1

- Prevent `PdfDocument.loadOutline()` from looping forever on PDFs with circular outline references (`/Next` or `/First` cycles) by tracking visited bookmark entries during traversal. [#940](https://github.com/espresso3389/pdfrx/issues/940), [#941](https://github.com/espresso3389/pdfrx/pull/941)

# 0.11.0

- Add `PdfPageImageObject.clipped` (`PdfPageClippedImage?`) to expose the visible bounding rectangle intersected with PDF clipping paths, enclosing form XObject `/BBox` rectangles, and the page's visible box, along with cropped pixel decoding via `loadImage()`. `PdfPageImageObject.bounds` and `loadImage()` keep their unclipped behavior. **Backend compatibility:** custom `PdfPageImageObject` implementations must implement `clipped`. [#938](https://github.com/espresso3389/pdfrx/issues/938)

# 0.10.9

- Wrap PDFium's `FPDF_SYSFONTINFO` callbacks with `PdfiumFontTrampoline` so system font lookups inside `suspendPdfiumWorkerDuringAction` and `PdfDocument.useNativeDocumentHandle` fall back to PDFium's default C++ system font mapper instead of aborting the Dart VM (`Cannot invoke native callback from a different isolate`). [#928](https://github.com/espresso3389/pdfrx/issues/928)

# 0.10.8

- With `PdfDarkModeSettings(preserveVectorArtwork: true)` / `PdfPageRenderFlags.preserveVectorArtwork`, preserve complete PDF Form XObjects (including vector text labels) while continuing to recolor page-level text and paths on PDFium. [#927](https://github.com/espresso3389/pdfrx/pull/927)

# 0.10.7

- Add `PdfDarkModeSettings` and `PdfPageRenderFlags.preserveVectorArtwork`. Combine the new flag with `PdfPageRenderFlags.darkMode` to keep vector fill and stroke colors while applying the tone curve to text on PDFium. Existing `PdfPage.render` calls keep their current behavior. [#925](https://github.com/espresso3389/pdfrx/pull/925)

# 0.10.6

- Render PDFs in dark mode with `PdfPageRenderFlags.darkMode`, preserving raster images and adjusting text and vector colors with `PdfDarkModeToneCurve`. Use `invertColors` for full-page inversion. [#916](https://github.com/espresso3389/pdfrx/pull/916)

# 0.10.5

- Read the logical structure of a tagged PDF page with `PdfPage.loadStructTree()`. Headings expose text and page coordinates when available. Ambiguous Form references are reported explicitly. [#911](https://github.com/espresso3389/pdfrx/pull/911)

# 0.10.4

- Correct document assembly permission checks for PDFs using security handler revision 3 or later. [#908](https://github.com/espresso3389/pdfrx/issues/908)

# 0.10.3

- Correct reversed print and copy permission checks for PDFs. [#908](https://github.com/espresso3389/pdfrx/issues/908)

# 0.10.2

- Run native PDFium work in steps with the optional `PdfrxCooperativeTaskRunner` interface. Rendering can run between steps, and a document supplied to a task stays open until the task completes. [#891](https://github.com/espresso3389/pdfrx/pull/891)
- Set `Pdfrx.pinHttpRangeRepresentation` to verify that partial native HTTP responses belong to the same version of a PDF. Enabling it refreshes unverified disk caches and uses a full download when a strong ETag is unavailable. The default continues to allow progressive downloads without an ETag. [#892](https://github.com/espresso3389/pdfrx/pull/892)

# 0.10.1

- Add `PdfPage.loadTextCancellable()`. Native PDFium can skip queued text extraction before it starts. Proxy pages forward cancellation, and existing backends can continue implementing `loadText()`. [#904](https://github.com/espresso3389/pdfrx/pull/904)
- Keep native HTTP cache working copies independently writable when several documents open the same cached URI concurrently. [#906](https://github.com/espresso3389/pdfrx/pull/906)
- Complete a blocked native worker task with an error when no queued task can release its resources, so subsequent requests can run. [#906](https://github.com/espresso3389/pdfrx/pull/906)

# 0.10.0

- Add `PdfPage.loadImages()` and `PdfRawImage` for on-demand embedded image extraction. Native PDFium reports individual placements inside nested forms and invalidates stale image handles after page edits. **Backend compatibility:** custom `PdfPage` implementations must implement `loadImages()`. [#877](https://github.com/espresso3389/pdfrx/pull/877), [#887](https://github.com/espresso3389/pdfrx/pull/887)
- Add `PdfDocument.saveTo()` for sequential asynchronous writes with cancellation. Native PDFium bounds memory use and releases the PDFium lock before delivering bytes. Native encoding failures now throw `PdfException`. [#872](https://github.com/espresso3389/pdfrx/pull/872), [#875](https://github.com/espresso3389/pdfrx/pull/875)
- Add `loadPageMetadata()` to measure unloaded pages without invalidating unchanged content, and `PdfPageSearchTextCache` for repeated searches without retaining character geometry. [#850](https://github.com/espresso3389/pdfrx/pull/850), [#873](https://github.com/espresso3389/pdfrx/pull/873)
- Bound native HTTP range requests and inactive disk-cache usage, and apply timeouts to response bodies. Complete, fresh legacy entries remain available offline at their original cache location. [#850](https://github.com/espresso3389/pdfrx/pull/850), [#885](https://github.com/espresso3389/pdfrx/pull/885)
- Share font data across native registrations, refresh changed font files, and report missing fonts for the document and page that requested them. Reduce cancellation overhead for native worker requests. [#850](https://github.com/espresso3389/pdfrx/pull/850), [#879](https://github.com/espresso3389/pdfrx/pull/879), [#880](https://github.com/espresso3389/pdfrx/pull/880)

# 0.9.6

- Share progressive page measurements across concurrent PDFium consumers, and reload native pages in chunks so other work can run between them. [#833](https://github.com/espresso3389/pdfrx/pull/833), [#841](https://github.com/espresso3389/pdfrx/pull/841)
- Honor HTTP freshness, validation and `no-store` directives. Complete cached PDFs reopen from the payload offset even with large cache headers. [#837](https://github.com/espresso3389/pdfrx/pull/837), [#844](https://github.com/espresso3389/pdfrx/pull/844)
- Close native document and form handles before releasing their backing data when opening a PDF fails. [#836](https://github.com/espresso3389/pdfrx/pull/836), [#844](https://github.com/espresso3389/pdfrx/pull/844)
- Share concurrent missing-font loads and coordinate registrations with font cache resets. [#838](https://github.com/espresso3389/pdfrx/pull/838)
- Bound cached page-link metadata and reduce text-cache bookkeeping for large selections. [#839](https://github.com/espresso3389/pdfrx/pull/839), [#834](https://github.com/espresso3389/pdfrx/pull/834)
- Reduce repeated character geometry scans when normalizing Hebrew text. [#832](https://github.com/espresso3389/pdfrx/pull/832)

# 0.9.5

- Reduced the overhead of progressive page loading in large PDFs, especially when using short load intervals. Pages replaced during loading retain their updated state. [#828](https://github.com/espresso3389/pdfrx/pull/828)

# 0.9.4

- Requires Dart 3.14 or later.
- Updated dependency constraints (`archive`, `image`, `synchronized`) and `pdfium_dart` 0.4.4.

# 0.9.3

- Isolated authenticated document caches and corrected HTTP range and compressed response handling ([#811](https://github.com/espresso3389/pdfrx/pull/811), [#808](https://github.com/espresso3389/pdfrx/pull/808)).
- Fixed error handling and synchronization for custom document reads ([#806](https://github.com/espresso3389/pdfrx/pull/806), [#807](https://github.com/espresso3389/pdfrx/pull/807)).
- Corrected HTTP cache directives and PDF text hashing ([#809](https://github.com/espresso3389/pdfrx/pull/809), [#799](https://github.com/espresso3389/pdfrx/pull/799)).
- Updated to `pdfium_dart` 0.4.3.

# 0.9.2

- Updated to `pdfium_dart` 0.4.2 for macOS framework and Flutter test fixes ([#814](https://github.com/espresso3389/pdfrx/issues/814), [#818](https://github.com/espresso3389/pdfrx/issues/818)).

# 0.9.1

- Fixed an error when a text selection spans a page with no text fragments ([#790](https://github.com/espresso3389/pdfrx/issues/790)).
- Fixed native URI loading for large PDFs served without a `Content-Length` header, and released the download cache file after a full download ([#778](https://github.com/espresso3389/pdfrx/issues/778)).

# 0.9.0

- Fixed a process-wide PDFium gate deadlock when concurrent workers stop ([#788](https://github.com/espresso3389/pdfrx/pull/788)).
- Updated to `pdfium_dart` 0.4.1.

- Added a bounded structured-text cache shared by document consumers and lightweight search results ([#759](https://github.com/espresso3389/pdfrx/pull/759), [#764](https://github.com/espresso3389/pdfrx/pull/764)).
- Improved native PDFium rendering cancellation and responsiveness to higher-priority work ([#763](https://github.com/espresso3389/pdfrx/pull/763)).
- `loadStructuredText(ensureLoaded: true)` now waits for progressive page loading; the default still returns empty text for an unloaded page. `waitForLoaded()` also supports cancellation and returns null on document closure ([#765](https://github.com/espresso3389/pdfrx/pull/765)).

# 0.8.0

- BREAKING: Added the optional `PdfPageRenderPriority? priority` named parameter to `PdfPage.render`. Custom page implementations must accept it; wrappers should forward it. Existing render calls remain compatible ([#758](https://github.com/espresso3389/pdfrx/pull/758)).
- Added high, normal, and low rendering priorities for native PDFium. Without an explicit priority, rendering is high priority normally and low priority inside `Pdfrx.runAsBackgroundWork`. Explicit priorities take precedence over the background-work scope ([#758](https://github.com/espresso3389/pdfrx/pull/758)).
- Fixed Hebrew text normalization for lines containing numbers, including punctuation and brackets around numbers, while preserving logically stored or ambiguous number tokens ([#756](https://github.com/espresso3389/pdfrx/pull/756)).

# 0.7.4

- Fixed Hebrew text normalization skipping or partially reversing words and lines containing punctuation. Punctuation now stays with Hebrew words during normalization, while mixed-script lines retain their existing order ([#754](https://github.com/espresso3389/pdfrx/pull/754)).

# 0.7.3

- Fixed static-analysis lint findings in native constructors without changing public APIs or runtime behavior ([#753](https://github.com/espresso3389/pdfrx/pull/753)).

# 0.7.2

- Added `Pdfrx.runAsBackgroundWork()` to give native PDFium background operations lower queue priority while preserving explicit rendering priorities ([#744](https://github.com/espresso3389/pdfrx/pull/744)).
- Fixed disposal racing with queued or running document operations, including assembly, encoding, and native-handle callbacks ([#744](https://github.com/espresso3389/pdfrx/pull/744), [#751](https://github.com/espresso3389/pdfrx/pull/751)).
- Fixed assembled pages retaining references to source documents. After awaiting assembly, the destination can be rendered or encoded after its sources are disposed ([#744](https://github.com/espresso3389/pdfrx/pull/744)).
- Clarified source-document lifetime and concurrent page-mutation restrictions during assembly.

# 0.7.1

- Keep documents open when native PDFium cannot load an individual page. Preserve page numbering and use fallback page dimensions; rendering an unloadable page still returns null ([#740](https://github.com/espresso3389/pdfrx/pull/740)).
- Apply unloadable-page recovery to full, progressive, and explicit page reloads, including first and consecutive broken pages ([#740](https://github.com/espresso3389/pdfrx/pull/740)).
- Correct README examples and explain the native library used to coordinate PDFium access ([#748](https://github.com/espresso3389/pdfrx/pull/748), [#749](https://github.com/espresso3389/pdfrx/pull/749)).

# 0.7.0

- Added opt-in process-wide PDFium coordination for multiple engines or isolates. Enable it before initialization on every engine; the mode serializes native access, uses PDFium's built-in font mapper, and keeps PDFium initialized until process exit ([#723](https://github.com/espresso3389/pdfrx/pull/723)).
- Serialized overlapping native-handle actions and rejected gate configuration changes after a worker starts ([#723](https://github.com/espresso3389/pdfrx/pull/723)).
- Added `PdfHebrewTextNormalizer` and opt-in `Pdfrx.normalizeHebrewText` for the native PDFium backend. Character positions follow reordered text; mixed-script content is preserved conservatively. Legacy encoding conversion additionally requires `Pdfrx.decodeLegacyHebrewText` ([#732](https://github.com/espresso3389/pdfrx/pull/732)).
- Improved rendering responsiveness while another document opens without progressive loading by measuring pages in short chunks ([#743](https://github.com/espresso3389/pdfrx/pull/743)).
- Updated to `pdfium_dart` 0.4.0; native builds require a C toolchain for the bundled gate library.

# 0.6.1

- Improved rendering responsiveness during background work by prioritizing page rendering and visible-page measurement ([#708](https://github.com/espresso3389/pdfrx/pull/708)).
- Improved progressive loading responsiveness by measuring pages in short chunks while preserving progress notification cadence ([#709](https://github.com/espresso3389/pdfrx/pull/709)).
- Updated to `pdfium_dart` 0.3.1.

## 0.6.0

- BREAKING: Raised the minimum Dart SDK version to 3.13.
- Updated to `pdfium_dart` 0.3.0.
- Added initial-page-aware measurement ordering for progressively loaded documents
  ([#706](https://github.com/espresso3389/pdfrx/pull/706)).
- Fixed PDFium open errors being mistaken for password prompts
  ([#707](https://github.com/espresso3389/pdfrx/pull/707)).
- Fixed canceled page previews so they can be rendered again.
- Fixed WebAssembly rendering and text search edge cases.
- Fixed a race while reading PDF data on Windows ([#595](https://github.com/espresso3389/pdfrx/issues/595)).

## 0.5.0

- Added demand-paged loading support for linearized PDFs, allowing viewers to defer off-screen page measurements.
- Added per-page link caching across native, Web, and Core Graphics backends.
- Added asynchronous missing-font load completion and a way to wait for pending font loads.
- Improved progressive loading so sparse page metadata remains available while a document is still loading.
- Improved platform font lookup by resolving requested fonts on demand instead of eagerly scanning font directories.
- FIXED: Native document buffers remain valid until asynchronous document opening completes.

## 0.4.7

- FIXED: `BackgroundWorker.compute()` now supports genuinely asynchronous callbacks and propagates callback errors instead of hanging ([#693](https://github.com/espresso3389/pdfrx/pull/693)).
- FIXED: Updating `PdfDocument.pages` no longer scales quadratically with the page count on the native backend ([#694](https://github.com/espresso3389/pdfrx/pull/694)).

## 0.4.6

- FIXED: Windows ARM64 builds no longer fail on nullable PDF file cache access.
- Added lower bounds for remaining dependencies required by package validation.

## 0.4.5

- FIXED: Removed a `@docImport` directive that could crash dartdoc 9.0.6 during pub.dev documentation generation ([#664](https://github.com/espresso3389/pdfrx/issues/664)).
- Added dependency lower bounds required by the current API usage.

## 0.4.4

- FIXED: Text selection no longer treats generated spaces between distant text runs as huge selectable gaps.
- FIXED: Nullable cache access in PDF file caching.

## 0.4.3

- Updated to `pdfium_dart` 0.2.5.
- FIXED: PDFium initialization is now tracked on the caller isolate, avoiding repeated initialization attempts after worker-isolate initialization ([#655](https://github.com/espresso3389/pdfrx/pull/655)).
- Relaxed dependency constraints for broader compatibility with Dart package resolution.

## 0.4.2

- Updated to `pdfium_dart` 0.2.1 to fix PDFium loading in Flutter tests on macOS ([#640](https://github.com/espresso3389/pdfrx/issues/640)).

## 0.4.1

- Added [PdfFontManager](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfFontManager-class.html) for improved font loading/downloading.

## 0.4.0

- Updated to `pdfium_dart` 0.2.0.
- Improved PDFium loading for pure Dart commands and Flutter apps through [`pdfium_dart.getPdfium()`](https://pub.dev/documentation/pdfium_dart/latest/pdfium_dart/getPdfium.html).
- Added support for Dart native-assets based PDFium packaging on native Dart targets.
- Improved compatibility with Flutter iOS/macOS apps that receive PDFium from `pdfium_flutter`'s XCFramework.

## 0.3.9

- NEW: [`PdfrxEntryFunctions.stopBackgroundWorker()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxEntryFunctions/stopBackgroundWorker.html) to stop the background worker thread ([#184](https://github.com/espresso3389/pdfrx/issues/184), [#430](https://github.com/espresso3389/pdfrx/issues/430))
- Code cleanup: removed unused native function lookup

## 0.3.8

- NEW: [PdfDocumentLoadCompleteEvent](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocumentLoadCompleteEvent-class.html) for document load completion notification

## 0.3.7

- IMPROVED: Add `isDirty` flag to page image cache to prevent cache removal before re-rendering page ([#567](https://github.com/espresso3389/pdfrx/issues/567))
- FIXED: `round10BitFrac` should not process `Infinity` or `NaN` ([#550](https://github.com/espresso3389/pdfrx/issues/550))
- WIP: Adding [PdfDocument.useNativeDocumentHandle](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument/useNativeDocumentHandle.html)/[reloadPages](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument/reloadPages.html)

## 0.3.6

- NEW: [`PdfDateTime`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDateTime-extension-type.html) extension type for PDF date string parsing ([PDF 32000-1:2008, 7.9.4 Dates](https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/PDF32000_2008.pdf#page=95))
- NEW: [`PdfAnnotation`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfAnnotation-class.html) class for PDF annotation metadata extraction ([#546](https://github.com/espresso3389/pdfrx/pull/546))

## 0.3.5

- Documentation updates.

## 0.3.4

- NEW: Added [`PdfPageBaseExtensions.ensureLoaded()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPageBaseExtensions/ensureLoaded.html) - Wait for page to load (waits indefinitely, never returns null)
- NEW: Added [`PdfPageBaseExtensions.waitForLoaded()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPageBaseExtensions/waitForLoaded.html) - Wait for page to load with optional timeout (may return null on timeout)
- NEW: [`PdfPageStatusChange.page`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPageStatusChange/page.html) property now provides the newest page instance directly
- NEW: Added comprehensive [Progressive Loading documentation](https://github.com/espresso3389/pdfrx/blob/master/doc/Progressive-Loading.md)
- IMPROVED: Better API for progressive loading - `ensureLoaded()` simplifies common use cases, `waitForLoaded()` for timeout scenarios

## 0.3.3

- Code refactoring and maintenance updates.
- Use shortened syntax for `Allocator.allocate`.

## 0.3.2

- Updated to `pdfium_dart` 0.1.2.
- Improved cache directory management with support for `PDFRX_CACHE_DIR` environment variable.
- Better default cache locations: `~/.pdfrx` on Unix-like systems, `%LOCALAPPDATA%\pdfrx` on Windows.
- Fallback to system temp directory for backward compatibility.

## 0.3.1

- Updated to pdfium_dart 0.1.1

## 0.3.0

- NEW: [`PdfDocument.createFromJpegData()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument/createFromJpegData.html) - Create PDF documents from JPEG image data
- CHANGED: Now uses `pdfium_dart` package for PDFium FFI bindings instead of bundled bindings
- CHANGED: File structure refactoring - moved from monolithic API file to separate files for better organization
- Dependency updates

## 0.2.4

- NEW: [PdfDocument](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument-class.html) now supports page re-arrangement and accepts [PdfPage](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPage-class.html) instances from other documents, enabling PDF combine/merge functionality
- Added additional PDFium functions for page manipulation
- FIXED: Type parameter 'T' shadowing issue in pdfium.dart

## 0.2.3

- Added configurable timeout parameter to [`PdfDocument.openUri`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument/openUri.html) and `pdfDocumentFromUri` functions ([#509](https://github.com/espresso3389/pdfrx/pull/509))

## 0.2.2

- Experimental support for Apple platforms direct symbol lookup to address TestFlight/App Store symbol lookup issues ([#501](https://github.com/espresso3389/pdfrx/issues/501))
- Added [PdfrxBackendType](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxBackendType.html) enum to identify which PDF backend is being used
- Internal refactoring to support lookup-based function loading on iOS/macOS

## 0.2.1

- FIXED: Handle servers that return 200 instead of 206 for content-range requests ([#468](https://github.com/espresso3389/pdfrx/issues/468))

## 0.2.0

- **BREAKING**: Renamed `PdfrxEntryFunctions.initPdfium()` to [`PdfrxEntryFunctions.init()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxEntryFunctions/init.html) for consistency

## 0.1.21

- FIXED: WASM+Safari StringBuffer issue with workaround ([#483](https://github.com/espresso3389/pdfrx/issues/483))
- Introduces `PdfDocumentRefKey` for more flexible `PdfDocumentRef` identification

## 0.1.20

- Maintenance release to keep version alignment and ensure code integrity alongside pdfrx 2.1.19.

## 0.1.19

- Remove broken docImport not to crash dartdoc ([dart-lang/dartdoc#4106](https://github.com/dart-lang/dartdoc/issues/4106))

## 0.1.18

- FIXED: `dart run pdfrx:remove_wasm_modules` could hit "Too many open files" on some platforms ([#476](https://github.com/espresso3389/pdfrx/issues/476))
- Dependency updates

## 0.1.17

- [#474](https://github.com/espresso3389/pdfrx/issues/474) Add PdfrxEntryFunctions.initPdfium to explicitly call FPDF_InitLibraryWithConfig and pdfrxInitialize/pdfrxFlutterInitialize internally call it
- [#474](https://github.com/espresso3389/pdfrx/issues/474) Add PdfrxEntryFunctions.suspendPdfiumWorkerDuringAction
- Documentation improvements for low-level PDFium bindings access/PDFium interoperability and initialization

## 0.1.16

- More error handling logic for improved stability ([#468](https://github.com/espresso3389/pdfrx/issues/468))

## 0.1.15

- **BREAKING**: Integrated `loadText()` and `loadTextCharRects()` into a single function `loadText()` to fix crash issue ([#434](https://github.com/espresso3389/pdfrx/issues/434))
- FIXED: Coordinate calculation errors when loading annotation links ([#458](https://github.com/espresso3389/pdfrx/issues/458))

## 0.1.14

- Experimental support for dynamic font installation on native platforms ([#456](https://github.com/espresso3389/pdfrx/issues/456))

## 0.1.13

- Add font loading APIs for WASM: [`reloadFonts()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxEntryFunctions/reloadFonts.html) and [`addFontData()`](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfrxEntryFunctions/addFontData.html) methods
- Add [PdfDocumentMissingFontsEvent](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocumentMissingFontsEvent-class.html) to notify about missing fonts in PDF documents
- FIXED: Text coordinate calculation when CropBox/MediaBox has non-zero origin ([#441](https://github.com/espresso3389/pdfrx/issues/441))
- Improve WASM stability and font handling

## 0.1.12

- Fix text character rectangle rotation handling in `loadTextCharRects()` and related methods

## 0.1.11

- Make PdfiumDownloader class private to native implementation

## 0.1.10

- Add mock pdfrxInitialize implementation for WASM compatibility to address pub.dev analyzer complaints

## 0.1.9

- Update example to include text extraction functionality

## 0.1.8

- More consistent behavior on disposed PdfDocument

## 0.1.7

- Improve `loadPagesProgressively` API by making `onPageLoadProgress` a named parameter
- Fix parentheses in premultiplied alpha flag check
- Improve documentation for enums

## 0.1.6

- Add premultiplied alpha support with new flag [PdfPageRenderFlags.premultipliedAlpha](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPageRenderFlags/premultipliedAlpha-constant.html)

## 0.1.5

- New text extraction API.

## 0.1.4

- Minor updates.

## 0.1.3

- Add an example for converting PDF pages to images.
- Add PdfImage.createImageNF() extension method to create Image (of image package) from PdfImage.

## 0.1.2

- Introduces new PDF text extraction API.

## 0.1.1

- Minor fixes.

## 0.1.0

- Initial version.
