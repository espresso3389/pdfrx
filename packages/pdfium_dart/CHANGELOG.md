# 0.4.6

- Updated the bundled PDFium binaries to chromium/8244 ([#943](https://github.com/espresso3389/pdfrx/issues/943)).

# 0.4.5

- Added `PdfiumFontTrampoline` native C trampoline for PDFium's `FPDF_SYSFONTINFO` callbacks so font lookups from non-worker threads or isolates safely fall back to PDFium's default system font info instead of aborting the Dart VM ([#928](https://github.com/espresso3389/pdfrx/issues/928)).

# 0.4.4

- Requires Dart 3.14 or later.
- Updated dependency constraints and added missing version constraints.

# 0.4.3

- Verify downloaded PDFium archives against pinned SHA-256 hashes ([#810](https://github.com/espresso3389/pdfrx/pull/810)).
- Retry transient download failures through the GitHub releases API ([#801](https://github.com/espresso3389/pdfrx/pull/801)).
- Resolve the current native asset manifest in Flutter tests.

# 0.4.2

- Fixed macOS framework name collisions that could prevent hardened apps from launching ([#814](https://github.com/espresso3389/pdfrx/issues/814)).
- Fixed PDFium loading in Flutter tests when an outdated native asset manifest is present ([#818](https://github.com/espresso3389/pdfrx/issues/818)).

# 0.4.1

- Updated the bundled PDFium binaries to chromium/8125.

# 0.4.0

- Added the bundled `PdfiumProcessGate` native coordinator for serializing PDFium access and claiming initialization once across engines or isolates in one process ([#723](https://github.com/espresso3389/pdfrx/pull/723)).
- Native builds now require a C toolchain to compile the gate library, including when coordination is not enabled. Flutter's platform build toolchains provide this compiler.
- Preserved the gate native asset when iOS obtains PDFium through `pdfium_flutter`.

# 0.3.1

- Fixed PDFium downloads to honor macOS and Windows system proxy settings.
- Improved PDFium download errors to include the HTTP status.

## 0.3.0

- BREAKING: Raised the minimum Dart SDK version to 3.13.
- Added HarmonyOS support for loading an application-bundled `libpdfium.so`
  ([#704](https://github.com/espresso3389/pdfrx/pull/704)).
- Added environment and Windows system proxy support for PDFium downloads.
- Added retries for transient PDFium download failures and retryable HTTP responses.

## 0.2.5

- Relaxed dependency constraints for broader compatibility with Dart package resolution.
- Improved the `ffigen` workflow for regenerating PDFium bindings.

## 0.2.4

- Improved PDFium loading diagnostics so fallback failures preserve the original dynamic library load error ([#645](https://github.com/espresso3389/pdfrx/issues/645)).

## 0.2.3

- Fixed PDFium native asset output paths so platform-specific libraries with the same CPU architecture do not collide ([#648](https://github.com/espresso3389/pdfrx/pull/648)).

## 0.2.2

- Fixed macOS universal builds by writing PDFium native assets to architecture-specific build hook output paths ([#643](https://github.com/espresso3389/pdfrx/issues/643)).

## 0.2.1

- Fixed PDFium loading in Flutter tests on macOS when PDFium is provided by the Flutter XCFramework ([#640](https://github.com/espresso3389/pdfrx/issues/640)).

## 0.2.0

- BREAKING: [`getPdfium()`](https://pub.dev/documentation/pdfium_dart/latest/pdfium_dart/getPdfium.html) now resolves PDFium synchronously.
- Updated PDFium native assets to chromium/7811.
- Added Dart native-assets packaging for PDFium on Android, Linux, macOS, and Windows.
- Improved runtime PDFium resolution across pure Dart commands and Flutter apps:
  - Pure Dart commands on macOS use the bundled `libpdfium.dylib` native asset.
  - Flutter apps on iOS/macOS use the PDFium XCFramework linked by `pdfium_flutter`.
  - Flutter apps on Linux resolve `libpdfium.so` from the app shared library directory.
- Added link-hook coordination so Darwin Flutter apps do not bundle a duplicate PDFium dylib.
- Skipped native PDFium asset builds on iOS, where `pdfium_flutter` supplies the XCFramework.

## 0.1.3

- Documentation updates.

## 0.1.2

- Updated PDFium to version 144.0.7520.0.
- Improved cache directory structure to support multiple PDFium releases.
- Changed `tmpPath` parameter to `cacheRootPath` in [`getPdfium()`](https://pub.dev/documentation/pdfium_dart/latest/pdfium_dart/getPdfium.html) for better clarity.
- Enhanced documentation for PDFium download and caching mechanism.

## 0.1.1

- Add comments on PDFium class.
- Several PDFium capitalization fixes affecting API names.

## 0.1.0

- First release.
