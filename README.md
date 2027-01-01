# pdfrx

This repository contains multiple Dart/Flutter packages for PDF rendering, viewing, and manipulation:

## Requirements

- Dart packages require Dart 3.14 or later.
- Flutter packages require Flutter 3.50 or later.
- Apple platform integrations target iOS 15 or later and macOS 12 or later.
- Native builds require a C toolchain to compile a small bundled library that prevents simultaneous PDFium access from multiple Flutter engines. This library is built even when that protection is disabled at runtime. See [build requirements](doc/pdfrx-Initialization.md#native-build-requirements).

## Packages

### [pdfrx_engine](https://pub.dev/packages/pdfrx_engine)

A platform-agnostic PDF rendering and manipulation API built on top of [PDFium](https://pdfium.googlesource.com/pdfium/).

- Pure Dart package (no Flutter dependencies)
- Provides low-level PDF document API for viewing and editing
- Supports annotation editing, page re-arrangement, PDF combining, image import, and document manipulation
- Can be used in CLI applications or non-Flutter Dart projects
- Supports all platforms: Android, iOS, Windows, macOS, Linux

[View repo](packages/pdfrx_engine/) | [API reference](https://pub.dev/documentation/pdfrx_engine/latest/)

### [pdfrx](https://pub.dev/packages/pdfrx)

A cross-platform PDF viewer and manipulation plugin for Flutter.

- Flutter plugin with UI widgets
- Built on top of [pdfrx_engine](https://pub.dev/packages/pdfrx_engine)
- Provides high-level viewer widgets and overlays
- Includes text selection, search, zoom controls, and more
- Supports PDF editing features like annotation editing, page manipulation, document combining, and image import

[View repo](packages/pdfrx/) | [API reference](https://pub.dev/documentation/pdfrx/latest/)

### [pdfrx_coregraphics](https://pub.dev/packages/pdfrx_coregraphics)

**⚠️ EXPERIMENTAL** - CoreGraphics-backed renderer for [pdfrx](https://pub.dev/packages/pdfrx) on iOS/macOS.

- Uses PDFKit/CoreGraphics instead of [PDFium](https://pdfium.googlesource.com/pdfium/) on Apple platforms
- Alternative backend for teams preferring the system PDF stack
- Supports pdfrx widgets, subject to the [backend limitations](packages/pdfrx_coregraphics/README.md#limitations)
- iOS and macOS only

[View repo](packages/pdfrx_coregraphics/) | [API reference](https://pub.dev/documentation/pdfrx_coregraphics/latest/)

### [pdfium_dart](https://pub.dev/packages/pdfium_dart)

Low-level Dart FFI bindings for the [PDFium](https://pdfium.googlesource.com/pdfium/) library.

- Pure Dart package with auto-generated FFI bindings using [ffigen](https://pub.dev/packages/ffigen)
- Provides direct access to PDFium's C API from Dart
- Provides PDFium as a Dart native asset, downloaded and bundled at build time
- Includes [getPdfium()](https://pub.dev/documentation/pdfium_dart/latest/pdfium_dart/getPdfium.html) for resolving PDFium from a custom module path, Flutter-packaged library, or bundled native asset
- Coordinates with `pdfium_flutter` so iOS/macOS Flutter apps use the PDFium XCFramework instead of bundling a duplicate dylib
- Used as a foundation by higher-level packages

[View repo](packages/pdfium_dart/) | [API reference](https://pub.dev/documentation/pdfium_dart/latest/)

### [pdfium_flutter](https://pub.dev/packages/pdfium_flutter)

Flutter FFI plugin for [PDFium](https://pdfium.googlesource.com/pdfium/) integration on native Flutter platforms.

- Supports Android, iOS, Windows, macOS, and Linux
- Provides the platform packaging needed to deploy PDFium in Flutter apps
- Uses Dart native assets for Android, Linux, and Windows
- Uses the iOS/macOS PDFium XCFramework through Swift Package Manager (CocoaPods support is deprecated)
- Includes low-level PDFium FFI bindings

[View repo](packages/pdfium_flutter/) | [API reference](https://pub.dev/documentation/pdfium_flutter/latest/)

## When to Use Which Package

- **Use [pdfrx](https://pub.dev/packages/pdfrx)** if you're building a Flutter application and need PDF viewing and manipulation capabilities with UI
- **Use [pdfrx_engine](https://pub.dev/packages/pdfrx_engine)** if you need PDF rendering and manipulation without Flutter dependencies (e.g., server-side PDF processing, CLI tools, PDF combining utilities)
- **Use [pdfrx_coregraphics](https://pub.dev/packages/pdfrx_coregraphics)** (experimental) if you want to use CoreGraphics/PDFKit instead of [PDFium](https://pdfium.googlesource.com/pdfium/) on iOS/macOS
- **Use [pdfium_flutter](https://pub.dev/packages/pdfium_flutter)** if you're building Flutter apps or plugins that need direct PDFium access on native platforms
- **Use [pdfium_dart](https://pub.dev/packages/pdfium_dart)** if you need low-level PDFium FFI bindings for pure Dart projects

## Getting Started

### For Flutter Applications

Add [pdfrx](https://pub.dev/packages/pdfrx) to your `pubspec.yaml`:

```yaml
dependencies:
  pdfrx: ^3.10.0
```

### For Pure Dart Applications

Add [pdfrx_engine](https://pub.dev/packages/pdfrx_engine) to your `pubspec.yaml`:

```yaml
dependencies:
  pdfrx_engine: ^0.12.0
```

## Documentation

Comprehensive documentation is available in the [doc/](doc/) directory, including:

- Getting started guides
- Feature tutorials
- Platform-specific configurations
- Code examples

## Development

This is a monorepo managed with pub workspaces. Just do `dart pub get` on some directory inside the repo to obtain all the dependencies.

## Example Applications

### PDF Viewer

The example viewer application is located in [packages/pdfrx/example/viewer/](packages/pdfrx/example/viewer/). It demonstrates the full capabilities of the [pdfrx](https://pub.dev/packages/pdfrx) Flutter plugin.

![pdfrx viewer demo](doc/images/viewer-demo.gif)

```bash
cd packages/pdfrx/example/viewer
flutter run
```

### PDF Combine

The [packages/pdfrx/example/pdf_combine/](packages/pdfrx/example/pdf_combine/) application demonstrates PDF page manipulation and combining features:

- Drag-and-drop interface for page re-arrangement
- Visual thumbnails of PDF pages
- Support for combining multiple PDF documents
- Platform file drag-and-drop support

```bash
cd packages/pdfrx/example/pdf_combine
flutter run
```

## Contributing

Contributions are welcome! Please read the individual package READMEs for specific development guidelines.

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
