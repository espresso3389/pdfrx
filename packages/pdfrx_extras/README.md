# pdfrx_extras

Optional high-level Flutter UI widgets and headless controllers built on top of [`pdfrx`](https://pub.dev/packages/pdfrx):

- **Interactive Annotation Editor** (`package:pdfrx_extras/annotations.dart`)
  - `AnnotationEditorController` — state management, undo/redo, clipboard copy/cut/paste, step-and-repeat duplication, alignment snap guides, and FreeText emoji/CJK font handling.
  - Drop-in overlays & toolbars: `AnnotationPageOverlay`, `AnnotationTopToolbar`, `AnnotationFloatingPropertyBar`, `AnnotationTextSelectionBar`, `AnnotationNotePopupCard`, `AnnotationsView`.
- **Interactive AcroForm Editor** (`package:pdfrx_extras/forms.dart`)
  - `FormEditorController` — per-page lazy loading, undo/redo, required-field checks, and PushButton action dispatch (`Hide`, `Show`, `ResetForm`, `GoTo`, `URI`, `Named`).
  - `FormFieldPageOverlay` — direct interactive controls for TextField, CheckBox, RadioButton, ComboBox, in-place scrollable ListBox, and PushButton.
  - `FormScriptEvaluator` — safe, declarative evaluation of standard AcroForm `/AA` scripts (`AFSimple_Calculate`, `AFNumber_Format`, `AFPercent_Format`, `AFSpecial_Format`, `AFRange_Validate`, and simple regex checks) without executing arbitrary JavaScript.

## Usage

Import everything via the umbrella library:

```dart
import 'package:pdfrx_extras/pdfrx_extras.dart';
```

Or import only the feature you need:

```dart
import 'package:pdfrx_extras/annotations.dart';
import 'package:pdfrx_extras/forms.dart';
```

See `packages/pdfrx/example/viewer` for a complete integration example with `PdfViewer`.
