# 0.4.5

- Updated PDFium Darwin XCFramework and `pdfium_dart` dependency to chromium/8244 (`pdfium_dart` 0.4.6) ([#943](https://github.com/espresso3389/pdfrx/issues/943)).
- Marked CocoaPods support as deprecated in favor of Swift Package Manager.

# 0.4.4

- Requires Flutter 3.50 / Dart 3.14 or later.
- Updated to `pdfium_dart` 0.4.4 and added missing dependency version constraints.

# 0.4.3

- Updated to `pdfium_dart` 0.4.3 for download verification and loading fixes.

# 0.4.2

- Updated to `pdfium_dart` 0.4.2 for macOS framework and Flutter test fixes ([#814](https://github.com/espresso3389/pdfrx/issues/814), [#818](https://github.com/espresso3389/pdfrx/issues/818)).

# 0.4.1

- Updated PDFium binaries to chromium/8125 and `pdfium_dart` to 0.4.1.
- Fixed CocoaPods package version metadata to follow the package version ([#786](https://github.com/espresso3389/pdfrx/pull/786)).

# 0.4.0

- Updated to `pdfium_dart` 0.4.0, exposing the process-wide PDFium gate for multi-engine applications ([#723](https://github.com/espresso3389/pdfrx/pull/723)).
- Native builds now compile the bundled gate library using the platform C toolchain. PDFium binaries are unchanged.

# 0.3.1

- Updated to `pdfium_dart` 0.3.1 for system proxy support and clearer PDFium download errors.

## 0.3.0

- BREAKING: Raised the minimum requirements to Dart 3.13 and Flutter 3.47.
- Updated to `pdfium_dart` 0.3.0.

## 0.2.3

- Fixed iOS/macOS plugin metadata so Flutter and pub.dev recognize Swift Package Manager support.

## 0.2.2

- Updated to `pdfium_dart` 0.2.5.
- Relaxed dependency constraints for broader compatibility with Flutter package resolution.

## 0.2.1

- Updated to `pdfium_dart` 0.2.1 to fix PDFium loading in Flutter tests on macOS ([#640](https://github.com/espresso3389/pdfrx/issues/640)).

## 0.2.0

- Updated to `pdfium_dart` 0.2.0.
- Updated native PDFium binaries to chromium/7811.
- Updated the iOS/macOS PDFium XCFramework build to chromium/7811.
- Delegated PDFium runtime loading to [`pdfium_dart.getPdfium()`](https://pub.dev/documentation/pdfium_dart/latest/pdfium_dart/getPdfium.html).
- Added native-assets link-hook metadata so iOS/macOS Flutter apps use the PDFium XCFramework without bundling a duplicate `libpdfium.dylib`.
- Improved native platform packaging:
  - Android, Linux, and Windows use Dart native assets.
  - iOS and macOS continue to use the PDFium XCFramework through CocoaPods or Swift Package Manager.
- Fixed link-hook handling for Flutter Web and other non-code-asset builds.

## 0.1.9

- FIXED: Inconsistent environment constraints - Flutter version now correctly requires 3.35.1+ to match Dart 3.9.0 requirement ([#553](https://github.com/espresso3389/pdfrx/issues/553))

## 0.1.8

- Dependency configuration updates.

## 0.1.7

- Documentation updates.

## 0.1.6

- Updated PDFium to version 144.0.7520.0 for Android, Linux, and Windows platforms.
- Updated `pdfium_dart` dependency to ^0.1.2.

## 0.1.5

- Updated PDFium to version 144.0.7520.0 (build 20251111-190355).

## 0.1.4

- Updated PDFium to version 144.0.7520.0 (build 20251111-183119).

## 0.1.3

- Updated PDFium to version 144.0.7520.0 (build 20251111-181257).

## 0.1.2

- Updated PDFium to version 144.0.7520.0 (build 20251111-173323).

## 0.1.1

- Fixed SwiftPM package name inconsistency.
- Several PDFium capitalization affecting API names

## 0.1.0

- First release.
