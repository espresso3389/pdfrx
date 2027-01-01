import 'pdf_document.dart';
import 'pdf_form_field.dart';
import 'pdf_page.dart';
import 'pdf_page_proxies.dart';

/// Optional backend interface exposing the interactive form type of a [PdfDocument].
///
/// Consumers should use [PdfDocumentFormInspection.formType].
abstract interface class PdfDocumentFormInfo {
  /// The type of interactive form present in this document.
  PdfFormType get formType;
}

/// Interactive form inspection extension on [PdfDocument].
extension PdfDocumentFormInspection on PdfDocument {
  /// The type of interactive form present in this document.
  ///
  /// Returns [PdfFormType.none] if the document contains no form or the active
  /// backend does not expose form information.
  PdfFormType get formType {
    final doc = this;
    if (doc is PdfDocumentFormInfo) {
      return (doc as PdfDocumentFormInfo).formType;
    }
    return PdfFormType.none;
  }
}

/// Optional backend interface for inspecting and editing PDF interactive form
/// fields on a [PdfPage].
///
/// Consumers should use the [PdfPageFormEditing] extension on [PdfPage] instead
/// of casting to this interface directly.
abstract interface class PdfPageFormEditor {
  /// Loads all interactive form widget fields on this page.
  Future<List<PdfFormField>> loadFormFields();

  /// Updates an existing form field on this page identified by
  /// [PdfFormField.annotationIndex] and returns the reloaded [PdfFormField].
  ///
  /// Set [ignoreReadOnly] to `true` for programmatic updates such as
  /// recalculated read-only fields.
  Future<PdfFormField> updateFormField(PdfFormField field, {bool ignoreReadOnly = false});

  /// Activates a [PdfPushButtonFormField] widget at [annotationIndex] and
  /// returns any resulting navigation or form-modification effect.
  Future<PdfFormActionResult> activateFormButton(int annotationIndex);
}

/// Interactive PDF form inspection and editing APIs on [PdfPage].
extension PdfPageFormEditing on PdfPage {
  /// Whether this page's backend supports interactive form field editing.
  bool get supportsFormEditing => unwrapUntil((p) => p is! PdfPageProxy) is PdfPageFormEditor;

  /// Loads all interactive form widget fields on this page.
  ///
  /// Throws [UnsupportedError] if [supportsFormEditing] is `false`.
  Future<List<PdfFormField>> loadFormFields() {
    if (supportsFormEditing && this is PdfPageFormEditor) {
      return (this as PdfPageFormEditor).loadFormFields();
    }
    throw UnsupportedError('Form editing is not supported by this backend.');
  }

  /// Updates an existing interactive form field on this page and returns the
  /// reloaded [PdfFormField].
  ///
  /// The target widget is identified by [PdfFormField.annotationIndex].
  ///
  /// Throws:
  /// - [UnsupportedError] if [supportsFormEditing] is `false`, the field type
  ///   is not editable (such as [PdfPushButtonFormField],
  ///   [PdfSignatureFormField], or [PdfUnknownFormField]), or the field is
  ///   read-only.
  /// - [RangeError] if [PdfFormField.annotationIndex] or a selected option index
  ///   is out of range.
  /// - [ArgumentError] if the annotation at [PdfFormField.annotationIndex] is
  ///   not a matching form widget or the requested selection is invalid (for
  ///   example, multiple indices on a single-select choice field).
  Future<PdfFormField> updateFormField(PdfFormField field, {bool ignoreReadOnly = false}) {
    if (supportsFormEditing && this is PdfPageFormEditor) {
      return (this as PdfPageFormEditor).updateFormField(field, ignoreReadOnly: ignoreReadOnly);
    }
    throw UnsupportedError('Form editing is not supported by this backend.');
  }

  /// Activates a [PdfPushButtonFormField] widget at [annotationIndex]
  /// (executing standard PDF actions such as `/ResetForm`, `/Hide`, `/GoTo`,
  /// `/Named`, or `/URI`) and returns a [PdfFormActionResult].
  ///
  /// Throws [UnsupportedError] if [supportsFormEditing] is `false`.
  Future<PdfFormActionResult> activateFormButton(int annotationIndex) {
    if (supportsFormEditing && this is PdfPageFormEditor) {
      return (this as PdfPageFormEditor).activateFormButton(annotationIndex);
    }
    throw UnsupportedError('Form editing is not supported by this backend.');
  }
}
