# pdfrx Documentation

Welcome to the pdfrx documentation! These guides describe the current repository code. They can include changes not yet published on pub.dev. Check the pub.dev API reference for the version you use.

## Getting Started

- [pdfrx Initialization](pdfrx-Initialization.md) - How to properly initialize pdfrx in your app
- [Migrating to pdfrx 3.0](Migrating-to-pdfrx-3.0.md) - Layout strategies replacing `layoutPages`/`margin`, and removed deprecated APIs
- [Progressive Loading](Progressive-Loading.md) - Understanding and using progressive page loading for large PDFs

## Core Features

### Text Features

- [Text Search](Text-Search.md) - Implementing text search functionality
- [Text Selection](Text-Selection.md) - Selection control, asynchronous extraction, and cached text
- [Exploring tagged PDF structure](Tagged-PDF-Structure.md) - Inspect page tags, read headings in logical order, and locate their text

### Navigation & Display

- [Document Outline (Bookmarks)](Document-Outline-(a.k.a-Bookmarks).md) - Working with PDF bookmarks
- [PDF Link Handling](PDF-Link-Handling.md) - Handling links within PDFs
- [Page Layout Customization](Page-Layout-Customization.md) - Layout strategies, fit modes, facing pages, and one page at a time
- [Zoom Gestures](Double-tap-to-Zoom.md) - Double-tap zoom, pinch sensitivity, and inertia limits
- [Visible Page Rendering State](Visible-Page-Rendering-State.md) - Knowing when the pages on screen are fully rendered

### UI Customization

- [Adding Page Number on Page Bottom](Adding-Page-Number-on-Page-Bottom.md) - Display page numbers
- [Document Loading Indicator](Document-Loading-Indicator.md) - Show loading progress
- [Showing Scroll Thumbs](Showing-Scroll-Thumbs.md) - Display scroll indicators
- [Dark/Night Mode Support](Dark-Night-Mode-Support.md) - Implement dark mode

### Advanced Topics

- [Coordinate Conversion](Coordinate-Conversion.md) - Understanding and converting between coordinate systems
- [Customizing Key Handling](Customizing-Key-Handling-on-PdfViewer.md) - Keyboard shortcuts
- [Password Protected PDFs](Deal-with-Password-Protected-PDF-Files-using-PasswordProvider.md) - Handle encrypted PDFs
- [Overlay Builders](Deal-with-viewerOverlayBuilder-and-pageOverlaysBuilder.md) - Custom overlays
- [Loading Fonts Dynamically](Loading-Fonts-Dynamically.md) - Add custom fonts
- [Low-Level PDFium Bindings Access](Low-Level-PDFium-Bindings-Access.md) - Using PDFium function directly
- [Interoperability with other PDFium Libraries](Interoperability-with-other-PDFium-Libraries.md) - Using pdfrx alongside other PDFium-based libraries

### PDF Editing

- [PDF Annotation Editing](PDF-Annotation-Editing.md) - Inspect, add, update, replace, and remove standard PDF annotations
- [PDF Form Editing](PDF-Form-Editing.md) - Inspect and fill interactive PDF AcroForm fields
- [Extracting Embedded Images](Extracting-Embedded-Images.md) - Read image bounds and export decoded pixels
- [PDF Page Manipulation](PDF-Page-Manipulation.md) - Re-arrange, combine, and extract PDF pages
- [Importing Images to PDF](Importing-Images-to-PDF.md) - Convert images to PDF and insert images into PDFs

## Platform-Specific

- [macOS: App Sandbox]([macOS]-Deal-with-App-Sandbox.md) - macOS sandbox configuration

## API Reference

For detailed API documentation, visit the [pub.dev documentation](https://pub.dev/documentation/pdfrx/latest/).


## Development and Diagnostics

- [Development commands](agents/COMMANDS.md) - Tests, builds, and binding generation
- [PDF open benchmark](../packages/pdfrx_engine/README.md#pdf-open-benchmark) - Manual measurements of loading and link extraction
- [Android native-loading test](../packages/pdfrx/example/viewer/README.md#android-native-loading-test) - Device or emulator check
