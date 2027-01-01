import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import 'pdf_annotation.dart';
import 'pdf_dest.dart';
import 'pdf_rect.dart';

/// The type of interactive form present in a PDF document.
enum PdfFormType {
  /// The document contains no interactive form.
  none,

  /// Standard AcroForm interactive form.
  acroForm,

  /// Full XFA form.
  xfaFull,

  /// XFA foreground form.
  xfaForeground,
}

/// The widget field type of an AcroForm [PdfFormField].
enum PdfFormFieldType {
  /// Unknown or unsupported form field type.
  unknown,

  /// Push button control (action trigger, no persistent value).
  pushButton,

  /// Check box control.
  checkBox,

  /// Radio button control.
  radioButton,

  /// Combo box (drop-down, optionally editable) control.
  comboBox,

  /// List box (single- or multi-select) control.
  listBox,

  /// Single- or multi-line text input field.
  textField,

  /// Digital signature field.
  signature,
}

/// Bitmask constants for PDF form field flags (`/Ff`, ISO 32000-1 Table 221, 228, 231).
abstract final class PdfFormFieldFlags {
  /// No flags set.
  static const int none = 0;

  /// The user may not change the value of the field.
  static const int readOnly = 1 << 0;

  /// The field must have a value at the time it is exported by a submit-form action.
  static const int required = 1 << 1;

  /// The field must not be exported by a submit-form action.
  static const int noExport = 1 << 2;

  /// Text field may contain multiple lines of text.
  static const int textMultiline = 1 << 12;

  /// Text field is intended for entering a secure password.
  static const int textPassword = 1 << 13;

  /// Choice field is a combo box; if clear, it is a list box.
  static const int choiceCombo = 1 << 17;

  /// Combo box includes an editable text box in addition to the drop-down list.
  static const int choiceEdit = 1 << 18;

  /// More than one of the list box's option items may be selected simultaneously.
  static const int choiceMultiSelect = 1 << 21;
}

/// An option item inside a [PdfComboBoxFormField] or [PdfListBoxFormField].
@immutable
class PdfFormFieldOption {
  /// Creates a form field option.
  const PdfFormFieldOption({required this.index, required this.label, this.isSelected = false});

  /// Zero-based index of this option in the field's `/Opt` array.
  final int index;

  /// Human-readable option label.
  final String label;

  /// Whether this option is currently selected.
  final bool isSelected;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfFormFieldOption &&
        other.index == index &&
        other.label == label &&
        other.isSelected == isSelected;
  }

  @override
  int get hashCode => Object.hash(index, label, isSelected);

  @override
  String toString() => 'PdfFormFieldOption(index: $index, label: $label, isSelected: $isSelected)';
}

/// Optional AcroForm additional-action scripts (`/AA`) attached to a [PdfFormField].
///
/// These raw script strings are exposed for safe, declarative inspection
/// (for example, evaluating standard `AFSimple_Calculate`, `AFNumber_Format`,
/// `AFRange_Validate`, or simple regex patterns) without executing arbitrary
/// untrusted JavaScript.
@immutable
class PdfFormFieldActions {
  /// Creates a container for form field additional-action scripts.
  const PdfFormFieldActions({this.keystrokeScript, this.formatScript, this.validateScript, this.calculateScript});

  /// Keystroke script (`/AA /K`).
  final String? keystrokeScript;

  /// Format script (`/AA /F`).
  final String? formatScript;

  /// Validation script (`/AA /V`).
  final String? validateScript;

  /// Calculation script (`/AA /C`).
  final String? calculateScript;

  /// Whether all action scripts are null or empty.
  bool get isEmpty =>
      (keystrokeScript == null || keystrokeScript!.isEmpty) &&
      (formatScript == null || formatScript!.isEmpty) &&
      (validateScript == null || validateScript!.isEmpty) &&
      (calculateScript == null || calculateScript!.isEmpty);

  /// Whether at least one action script is present.
  bool get isNotEmpty => !isEmpty;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfFormFieldActions &&
        other.keystrokeScript == keystrokeScript &&
        other.formatScript == formatScript &&
        other.validateScript == validateScript &&
        other.calculateScript == calculateScript;
  }

  @override
  int get hashCode => Object.hash(keystrokeScript, formatScript, validateScript, calculateScript);

  @override
  String toString() =>
      'PdfFormFieldActions(K: ${keystrokeScript != null}, F: ${formatScript != null}, V: ${validateScript != null}, C: ${calculateScript != null})';
}

/// Result returned when activating a [PdfPushButtonFormField] via `page.activateFormButton`.
@immutable
class PdfFormActionResult {
  /// Creates a form button action result.
  const PdfFormActionResult({this.uri, this.dest, this.namedAction, this.didModifyForm = false});

  /// External URI requested by a `/URI` action (for example, `https://example.com`).
  final Uri? uri;

  /// Internal destination requested by a `/GoTo` action.
  final PdfDest? dest;

  /// PDF named action string (for example, `'NextPage'`, `'PrevPage'`, `'FirstPage'`, `'LastPage'`).
  final String? namedAction;

  /// Whether the action modified form field values or visibility on the document
  /// (for example, `/Hide` or `/ResetForm`).
  final bool didModifyForm;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfFormActionResult &&
        other.uri == uri &&
        other.dest == dest &&
        other.namedAction == namedAction &&
        other.didModifyForm == didModifyForm;
  }

  @override
  int get hashCode => Object.hash(uri, dest, namedAction, didModifyForm);

  @override
  String toString() =>
      'PdfFormActionResult(uri: $uri, dest: $dest, namedAction: $namedAction, didModifyForm: $didModifyForm)';
}

/// A PDF interactive form widget field on a page.
///
/// Use pattern matching on this `sealed class` hierarchy to inspect or update
/// specific field types via `page.loadFormFields()` and
/// `page.updateFormField(field)`.
@immutable
sealed class PdfFormField {
  const PdfFormField({
    required this.annotationIndex,
    required this.name,
    required this.rect,
    this.alternateName,
    this.flags = PdfFormFieldFlags.none,
    this.annotationFlags = 0,
    this.controlIndex = 0,
    this.controlCount = 1,
    this.actions,
  });

  /// Zero-based annotation index of this widget on its page.
  final int annotationIndex;

  /// Fully qualified PDF field name (`/T`).
  final String name;

  /// Optional alternate field name / tooltip (`/TU`).
  final String? alternateName;

  /// Bounding rectangle of this widget in PDF page coordinates (origin at bottom-left).
  final PdfRect rect;

  /// PDF form field flags bitmask (`/Ff`); see [PdfFormFieldFlags].
  final int flags;

  /// PDF widget annotation flags bitmask (`/F`); see [PdfAnnotationFlags].
  final int annotationFlags;

  /// Zero-based index of this control among sibling widgets sharing [name]
  /// (for example, individual buttons in a radio group).
  final int controlIndex;

  /// Total number of sibling controls sharing [name].
  final int controlCount;

  /// Optional AcroForm additional-action scripts (`/AA`), if present.
  final PdfFormFieldActions? actions;

  /// The field type of this widget.
  PdfFormFieldType get type;

  /// Whether [PdfFormFieldFlags.readOnly] is set.
  bool get isReadOnly => (flags & PdfFormFieldFlags.readOnly) != 0;

  /// Whether [PdfFormFieldFlags.required] is set.
  bool get isRequired => (flags & PdfFormFieldFlags.required) != 0;

  /// Whether [PdfAnnotationFlags.hidden] is set on this widget annotation.
  bool get isHidden => (annotationFlags & PdfAnnotationFlags.hidden) != 0;
}

/// A single- or multi-line PDF text input form field.
@immutable
final class PdfTextFormField extends PdfFormField {
  /// Creates a text form field model.
  const PdfTextFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
    this.value = '',
  });

  /// Current text value of the field.
  final String value;

  /// Whether [PdfFormFieldFlags.textMultiline] is set.
  bool get isMultiline => (flags & PdfFormFieldFlags.textMultiline) != 0;

  /// Whether [PdfFormFieldFlags.textPassword] is set.
  bool get isPassword => (flags & PdfFormFieldFlags.textPassword) != 0;

  @override
  PdfFormFieldType get type => PdfFormFieldType.textField;

  /// Returns a copy of this field with an updated [value].
  PdfTextFormField copyWith({String? value}) => PdfTextFormField(
    annotationIndex: annotationIndex,
    name: name,
    alternateName: alternateName,
    rect: rect,
    flags: flags,
    annotationFlags: annotationFlags,
    controlIndex: controlIndex,
    controlCount: controlCount,
    actions: actions,
    value: value ?? this.value,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfTextFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount &&
        other.value == value;
  }

  @override
  int get hashCode => Object.hash(annotationIndex, name, alternateName, rect, flags, controlIndex, controlCount, value);

  @override
  String toString() => 'PdfTextFormField(index: $annotationIndex, name: $name, value: $value)';
}

/// A PDF check box form field.
@immutable
final class PdfCheckBoxFormField extends PdfFormField {
  /// Creates a check box form field model.
  const PdfCheckBoxFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
    this.isChecked = false,
    this.exportValue,
  });

  /// Whether the check box is currently checked.
  final bool isChecked;

  /// Optional export value when checked (for example, `'Yes'`).
  final String? exportValue;

  @override
  PdfFormFieldType get type => PdfFormFieldType.checkBox;

  /// Returns a copy of this field with an updated [isChecked] state.
  PdfCheckBoxFormField copyWith({bool? isChecked}) => PdfCheckBoxFormField(
    annotationIndex: annotationIndex,
    name: name,
    alternateName: alternateName,
    rect: rect,
    flags: flags,
    annotationFlags: annotationFlags,
    controlIndex: controlIndex,
    controlCount: controlCount,
    actions: actions,
    isChecked: isChecked ?? this.isChecked,
    exportValue: exportValue,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfCheckBoxFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount &&
        other.isChecked == isChecked &&
        other.exportValue == exportValue;
  }

  @override
  int get hashCode => Object.hash(
    annotationIndex,
    name,
    alternateName,
    rect,
    flags,
    controlIndex,
    controlCount,
    isChecked,
    exportValue,
  );

  @override
  String toString() => 'PdfCheckBoxFormField(index: $annotationIndex, name: $name, isChecked: $isChecked)';
}

/// A PDF radio button widget belonging to a radio button group sharing [name].
@immutable
final class PdfRadioButtonFormField extends PdfFormField {
  /// Creates a radio button form field model.
  const PdfRadioButtonFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
    this.isChecked = false,
    this.exportValue,
  });

  /// Whether this radio button is currently selected.
  final bool isChecked;

  /// Optional export value identifying this button within its group.
  final String? exportValue;

  @override
  PdfFormFieldType get type => PdfFormFieldType.radioButton;

  /// Returns a copy of this field with an updated [isChecked] state.
  PdfRadioButtonFormField copyWith({bool? isChecked}) => PdfRadioButtonFormField(
    annotationIndex: annotationIndex,
    name: name,
    alternateName: alternateName,
    rect: rect,
    flags: flags,
    annotationFlags: annotationFlags,
    controlIndex: controlIndex,
    controlCount: controlCount,
    actions: actions,
    isChecked: isChecked ?? this.isChecked,
    exportValue: exportValue,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfRadioButtonFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount &&
        other.isChecked == isChecked &&
        other.exportValue == exportValue;
  }

  @override
  int get hashCode => Object.hash(
    annotationIndex,
    name,
    alternateName,
    rect,
    flags,
    controlIndex,
    controlCount,
    isChecked,
    exportValue,
  );

  @override
  String toString() =>
      'PdfRadioButtonFormField(index: $annotationIndex, name: $name, exportValue: $exportValue, isChecked: $isChecked)';
}

/// A PDF combo box (drop-down) form field.
@immutable
final class PdfComboBoxFormField extends PdfFormField {
  /// Creates a combo box form field model.
  PdfComboBoxFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
    List<PdfFormFieldOption> options = const [],
    List<int> selectedIndices = const [],
    this.value,
  }) : options = List.unmodifiable(options),
       selectedIndices = List.unmodifiable(selectedIndices);

  /// Available drop-down options.
  final List<PdfFormFieldOption> options;

  /// Currently selected option indices (at most one for standard combo boxes).
  final List<int> selectedIndices;

  /// Current text value (selected option text, or custom text when [isEditable] is `true`).
  final String? value;

  /// Whether [PdfFormFieldFlags.choiceEdit] is set, allowing arbitrary text entry.
  bool get isEditable => (flags & PdfFormFieldFlags.choiceEdit) != 0;

  @override
  PdfFormFieldType get type => PdfFormFieldType.comboBox;

  /// Returns a copy of this field with updated [selectedIndices] and/or [value].
  ///
  /// When updating a non-editable combo box, set [selectedIndices] to a
  /// single-element list `[optionIndex]`. When updating an editable combo box
  /// with custom text, set [value] (and optionally pass `selectedIndices: const []`).
  PdfComboBoxFormField copyWith({List<int>? selectedIndices, Object? value = _sentinel}) {
    final hasExplicitValue = !identical(value, _sentinel);
    return PdfComboBoxFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
      options: options,
      // When a custom value is supplied without explicit selectedIndices, clear the
      // inherited selection so updateFormField applies the custom text rather than
      // re-selecting the previous option.
      selectedIndices: selectedIndices ?? (hasExplicitValue ? const [] : this.selectedIndices),
      value: hasExplicitValue ? value as String? : this.value,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfComboBoxFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount &&
        const ListEquality<PdfFormFieldOption>().equals(other.options, options) &&
        const ListEquality<int>().equals(other.selectedIndices, selectedIndices) &&
        other.value == value;
  }

  @override
  int get hashCode => Object.hash(
    annotationIndex,
    name,
    alternateName,
    rect,
    flags,
    controlIndex,
    controlCount,
    const ListEquality<PdfFormFieldOption>().hash(options),
    const ListEquality<int>().hash(selectedIndices),
    value,
  );

  @override
  String toString() =>
      'PdfComboBoxFormField(index: $annotationIndex, name: $name, selectedIndices: $selectedIndices, value: $value)';
}

/// A PDF list box form field supporting single or multiple selection.
@immutable
final class PdfListBoxFormField extends PdfFormField {
  /// Creates a list box form field model.
  PdfListBoxFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
    List<PdfFormFieldOption> options = const [],
    List<int> selectedIndices = const [],
  }) : options = List.unmodifiable(options),
       selectedIndices = List.unmodifiable(selectedIndices);

  /// Available list options.
  final List<PdfFormFieldOption> options;

  /// Currently selected option indices.
  final List<int> selectedIndices;

  /// Whether [PdfFormFieldFlags.choiceMultiSelect] is set.
  bool get isMultiSelect => (flags & PdfFormFieldFlags.choiceMultiSelect) != 0;

  @override
  PdfFormFieldType get type => PdfFormFieldType.listBox;

  /// Returns a copy of this field with updated [selectedIndices].
  PdfListBoxFormField copyWith({List<int>? selectedIndices}) => PdfListBoxFormField(
    annotationIndex: annotationIndex,
    name: name,
    alternateName: alternateName,
    rect: rect,
    flags: flags,
    annotationFlags: annotationFlags,
    controlIndex: controlIndex,
    controlCount: controlCount,
    actions: actions,
    options: options,
    selectedIndices: selectedIndices ?? this.selectedIndices,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfListBoxFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount &&
        const ListEquality<PdfFormFieldOption>().equals(other.options, options) &&
        const ListEquality<int>().equals(other.selectedIndices, selectedIndices);
  }

  @override
  int get hashCode => Object.hash(
    annotationIndex,
    name,
    alternateName,
    rect,
    flags,
    controlIndex,
    controlCount,
    const ListEquality<PdfFormFieldOption>().hash(options),
    const ListEquality<int>().hash(selectedIndices),
  );

  @override
  String toString() => 'PdfListBoxFormField(index: $annotationIndex, name: $name, selectedIndices: $selectedIndices)';
}

/// A PDF push button form widget (not editable via `updateFormField`).
@immutable
final class PdfPushButtonFormField extends PdfFormField {
  /// Creates a push button form field model.
  const PdfPushButtonFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
  });

  @override
  PdfFormFieldType get type => PdfFormFieldType.pushButton;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfPushButtonFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount;
  }

  @override
  int get hashCode => Object.hash(annotationIndex, name, alternateName, rect, flags, controlIndex, controlCount);
}

/// A PDF digital signature form widget (not editable via `updateFormField`).
@immutable
final class PdfSignatureFormField extends PdfFormField {
  /// Creates a signature form field model.
  const PdfSignatureFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
  });

  @override
  PdfFormFieldType get type => PdfFormFieldType.signature;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfSignatureFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount;
  }

  @override
  int get hashCode => Object.hash(annotationIndex, name, alternateName, rect, flags, controlIndex, controlCount);
}

/// A PDF form widget whose type is unknown or unsupported for editing.
@immutable
final class PdfUnknownFormField extends PdfFormField {
  /// Creates an unknown form field model.
  const PdfUnknownFormField({
    required super.annotationIndex,
    required super.name,
    required super.rect,
    super.alternateName,
    super.flags,
    super.annotationFlags,
    super.controlIndex,
    super.controlCount,
    super.actions,
  });

  @override
  PdfFormFieldType get type => PdfFormFieldType.unknown;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfUnknownFormField &&
        other.annotationIndex == annotationIndex &&
        other.name == name &&
        other.alternateName == alternateName &&
        other.rect == rect &&
        other.flags == flags &&
        other.controlIndex == controlIndex &&
        other.controlCount == controlCount;
  }

  @override
  int get hashCode => Object.hash(annotationIndex, name, alternateName, rect, flags, controlIndex, controlCount);
}

const Object _sentinel = Object();
