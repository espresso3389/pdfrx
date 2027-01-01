# PDF Form Editing

`pdfrx_engine` provides value-based AcroForm inspection and editing APIs on [PdfPage](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfPage-class.html) via the `PdfPageFormEditing` extension (and `PdfDocumentFormInspection` on [PdfDocument](https://pub.dev/documentation/pdfrx_engine/latest/pdfrx_engine/PdfDocument-class.html)), backed by PDFium on native platforms (Android, iOS, Windows, macOS, Linux), Web (PDFium WASM), and Apple PDFKit (`pdfrx_coregraphics` on iOS and macOS).

## Backend Support

| Backend | `supportsFormEditing` | Behavior |
|---|---|---|
| Native PDFium (`pdfrx_engine` / `pdfrx`) | `true` | Full AcroForm inspection & editing |
| Web PDFium WASM (`pdfrx`) | `true` | Full AcroForm inspection & editing |
| CoreGraphics / PDFKit (`pdfrx_coregraphics`) | `true` | AcroForm inspection & editing via PDFKit |

Check `page.supportsFormEditing` before invoking form editing methods when targeting backends that may not support form editing.

## Form Field Model (`PdfFormField`)

`PdfFormField` is a `sealed class` hierarchy representing interactive form widgets on a page:

- `PdfTextFormField` — single- or multi-line text field (`value`, `isMultiline`, `isPassword`)
- `PdfCheckBoxFormField` — check box (`isChecked`, `exportValue`)
- `PdfRadioButtonFormField` — radio button within a group sharing `name` (`isChecked`, `exportValue`, `controlIndex`, `controlCount`)
- `PdfComboBoxFormField` — drop-down list, optionally editable (`options`, `selectedIndices`, `value`, `isEditable`)
- `PdfListBoxFormField` — single- or multi-select list box (`options`, `selectedIndices`, `isMultiSelect`)
- `PdfPushButtonFormField` / `PdfSignatureFormField` / `PdfUnknownFormField` — inspectable widgets that throw `UnsupportedError` if passed to `updateFormField(...)`

Coordinates (`rect`) use standard PDF page coordinates (origin at bottom-left, same as `PdfAnnotation.rect` and `PdfLink.rects`).

## Inspecting and Updating Form Fields

```dart
if (document.formType == PdfFormType.acroForm) {
  final page = document.pages[0];
  final fields = await page.loadFormFields();

  // Wrap multiple edits in batchUpdates so PdfViewer re-renders the page once.
  await document.batchUpdates(() async {
    for (final field in fields) {
      if (field.isReadOnly) continue;
      switch (field) {
        case PdfTextFormField():
          await page.updateFormField(field.copyWith(value: 'Alice'));
        case PdfCheckBoxFormField():
          await page.updateFormField(field.copyWith(isChecked: true));
        case PdfRadioButtonFormField():
          if (field.exportValue == 'Blue') {
            await page.updateFormField(field.copyWith(isChecked: true));
          }
        case PdfComboBoxFormField():
          if (field.options.isNotEmpty) {
            await page.updateFormField(field.copyWith(selectedIndices: const [0]));
          }
        case PdfListBoxFormField():
          if (field.options.isNotEmpty) {
            await page.updateFormField(field.copyWith(selectedIndices: const [0]));
          }
        case PdfPushButtonFormField():
        case PdfSignatureFormField():
        case PdfUnknownFormField():
          break;
      }
    }
  });
}
```

## Viewer Refresh and Saving Changes

`page.updateFormField(...)` sets `document.hasUnsavedChanges` to `true` and emits a `PdfDocumentPageStatusChangedEvent` with `PdfPageStatusChange.modified(isContentChanged: true, isTextChanged: false)` (participating in `document.batchUpdates(...)`), refreshing `PdfViewer` / `PdfPageView` in place while preserving text caches and active text selections.

Persist filled form values using `document.encodePdf()` or `document.saveTo(...)`:

```dart
final filledBytes = await document.encodePdf();
await File(outputPath).writeAsBytes(filledBytes, flush: true);
```
