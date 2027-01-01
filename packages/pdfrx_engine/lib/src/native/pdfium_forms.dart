import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium_bindings;

import '../pdf_dest.dart';
import '../pdf_exception.dart';
import '../pdf_form_field.dart';
import '../pdf_rect.dart';
import 'pdfium.dart';

/// Maps PDFium's `FORMTYPE_*` integer to [PdfFormType].
PdfFormType pdfFormTypeFromPdfium(int raw) => switch (raw) {
  pdfium_bindings.FORMTYPE_ACRO_FORM => PdfFormType.acroForm,
  pdfium_bindings.FORMTYPE_XFA_FULL => PdfFormType.xfaFull,
  pdfium_bindings.FORMTYPE_XFA_FOREGROUND => PdfFormType.xfaForeground,
  _ => PdfFormType.none,
};

PdfFormFieldType _fieldTypeFromPdfium(int raw) => switch (raw) {
  pdfium_bindings.FPDF_FORMFIELD_PUSHBUTTON => PdfFormFieldType.pushButton,
  pdfium_bindings.FPDF_FORMFIELD_CHECKBOX => PdfFormFieldType.checkBox,
  pdfium_bindings.FPDF_FORMFIELD_RADIOBUTTON => PdfFormFieldType.radioButton,
  pdfium_bindings.FPDF_FORMFIELD_COMBOBOX => PdfFormFieldType.comboBox,
  pdfium_bindings.FPDF_FORMFIELD_LISTBOX => PdfFormFieldType.listBox,
  pdfium_bindings.FPDF_FORMFIELD_TEXTFIELD => PdfFormFieldType.textField,
  pdfium_bindings.FPDF_FORMFIELD_SIGNATURE => PdfFormFieldType.signature,
  _ => PdfFormFieldType.unknown,
};

int _fieldTypeToPdfium(PdfFormFieldType type) => switch (type) {
  PdfFormFieldType.pushButton => pdfium_bindings.FPDF_FORMFIELD_PUSHBUTTON,
  PdfFormFieldType.checkBox => pdfium_bindings.FPDF_FORMFIELD_CHECKBOX,
  PdfFormFieldType.radioButton => pdfium_bindings.FPDF_FORMFIELD_RADIOBUTTON,
  PdfFormFieldType.comboBox => pdfium_bindings.FPDF_FORMFIELD_COMBOBOX,
  PdfFormFieldType.listBox => pdfium_bindings.FPDF_FORMFIELD_LISTBOX,
  PdfFormFieldType.textField => pdfium_bindings.FPDF_FORMFIELD_TEXTFIELD,
  PdfFormFieldType.signature => pdfium_bindings.FPDF_FORMFIELD_SIGNATURE,
  PdfFormFieldType.unknown => pdfium_bindings.FPDF_FORMFIELD_UNKNOWN,
};

/// Result of a native form-field update call returned across the worker isolate.
final class PdfiumFormFieldUpdateResult {
  const PdfiumFormFieldUpdateResult({
    this.field,
    this.affectedPageIndices = const [],
    this.errorKind = PdfiumFormFieldErrorKind.none,
    this.message,
    this.count = 0,
  });

  final PdfFormField? field;
  final List<int> affectedPageIndices;
  final PdfiumFormFieldErrorKind errorKind;
  final String? message;
  final int count;
}

enum PdfiumFormFieldErrorKind {
  none,
  outOfRange,
  notWidget,
  typeMismatch,
  readOnly,
  unsupported,
  invalidArgument,
  failed,
}

/// Validates [field] before dispatching to the PDFium worker isolate.
void validateEditableFormField(PdfFormField field) {
  if (field.annotationIndex < 0) {
    throw RangeError.value(field.annotationIndex, 'annotationIndex', 'Must be non-negative.');
  }
  switch (field) {
    case PdfTextFormField():
    case PdfCheckBoxFormField():
    case PdfRadioButtonFormField():
      break;
    case PdfComboBoxFormField():
      if (field.selectedIndices.length > 1) {
        throw ArgumentError.value(
          field.selectedIndices,
          'selectedIndices',
          'Combo box supports at most one selected index.',
        );
      }
      if (field.selectedIndices.isNotEmpty && field.selectedIndices.first < 0) {
        throw RangeError.value(field.selectedIndices.first, 'selectedIndices', 'Option index must be non-negative.');
      }
    case PdfListBoxFormField():
      for (final idx in field.selectedIndices) {
        if (idx < 0) {
          throw RangeError.value(idx, 'selectedIndices', 'Option index must be non-negative.');
        }
      }
      if (field.selectedIndices.length > 1 && !field.isMultiSelect) {
        throw ArgumentError.value(
          field.selectedIndices,
          'selectedIndices',
          'Multiple selection is not enabled on this list box.',
        );
      }
    case PdfPushButtonFormField():
    case PdfSignatureFormField():
    case PdfUnknownFormField():
      throw UnsupportedError('Form field type ${field.type.name} is not editable.');
  }
}

/// Throws the appropriate Dart exception for a non-success [PdfiumFormFieldUpdateResult].
PdfFormField unwrapFormFieldUpdateResult(PdfiumFormFieldUpdateResult result, int annotationIndex) {
  switch (result.errorKind) {
    case PdfiumFormFieldErrorKind.none:
      return result.field!;
    case PdfiumFormFieldErrorKind.outOfRange:
      if (result.message != null) {
        throw RangeError(result.message);
      }
      throw RangeError.range(annotationIndex, 0, result.count - 1, 'annotationIndex');
    case PdfiumFormFieldErrorKind.notWidget:
    case PdfiumFormFieldErrorKind.typeMismatch:
    case PdfiumFormFieldErrorKind.invalidArgument:
      throw ArgumentError(result.message ?? 'Invalid form field update.');
    case PdfiumFormFieldErrorKind.readOnly:
    case PdfiumFormFieldErrorKind.unsupported:
      throw UnsupportedError(result.message ?? 'Form field cannot be edited.');
    case PdfiumFormFieldErrorKind.failed:
      throw PdfException(result.message ?? 'Failed to update form field.');
  }
}

String? _readUtf16String(int Function(Pointer<pdfium_bindings.FPDF_WCHAR> buf, int buflen) getter) {
  final byteLen = getter(nullptr, 0);
  if (byteLen <= 2) return null;
  final charCount = byteLen ~/ 2;
  final buf = calloc<Uint16>(charCount);
  try {
    final written = getter(buf.cast<pdfium_bindings.FPDF_WCHAR>(), byteLen);
    if (written <= 2) return null;
    final units = buf.asTypedList(written ~/ 2);
    var end = units.length;
    while (end > 0 && units[end - 1] == 0) {
      end--;
    }
    return String.fromCharCodes(units.sublist(0, end));
  } finally {
    calloc.free(buf);
  }
}

Pointer<pdfium_bindings.FPDF_WCHAR> _allocUtf16(String value, Arena arena) {
  final units = value.codeUnits;
  final buf = arena<Uint16>(units.length + 1);
  for (var i = 0; i < units.length; i++) {
    buf[i] = units[i];
  }
  buf[units.length] = 0;
  return buf.cast<pdfium_bindings.FPDF_WCHAR>();
}

PdfFormField? _readFormField(
  pdfium_bindings.FPDF_FORMHANDLE formHandle,
  pdfium_bindings.FPDF_ANNOTATION annot,
  int annotationIndex,
  double bbLeft,
  double bbBottom,
) {
  if (pdfium.FPDFAnnot_GetSubtype(annot) != pdfium_bindings.FPDF_ANNOT_WIDGET) {
    return null;
  }
  final rawType = pdfium.FPDFAnnot_GetFormFieldType(formHandle, annot);
  final type = _fieldTypeFromPdfium(rawType);
  final name = _readUtf16String((buf, len) => pdfium.FPDFAnnot_GetFormFieldName(formHandle, annot, buf, len)) ?? '';
  final alternateName = _readUtf16String(
    (buf, len) => pdfium.FPDFAnnot_GetFormFieldAlternateName(formHandle, annot, buf, len),
  );
  final flags = pdfium.FPDFAnnot_GetFormFieldFlags(formHandle, annot);
  final annotationFlags = pdfium.FPDFAnnot_GetFlags(annot);
  final controlCountRaw = pdfium.FPDFAnnot_GetFormControlCount(formHandle, annot);
  final controlIndexRaw = pdfium.FPDFAnnot_GetFormControlIndex(formHandle, annot);
  final controlCount = controlCountRaw > 0 ? controlCountRaw : 1;
  final controlIndex = controlIndexRaw >= 0 ? controlIndexRaw : 0;

  final keystrokeScript = _readUtf16String(
    (buf, len) => pdfium.FPDFAnnot_GetFormAdditionalActionJavaScript(
      formHandle,
      annot,
      pdfium_bindings.FPDF_ANNOT_AACTION_KEY_STROKE,
      buf,
      len,
    ),
  );
  final formatScript = _readUtf16String(
    (buf, len) => pdfium.FPDFAnnot_GetFormAdditionalActionJavaScript(
      formHandle,
      annot,
      pdfium_bindings.FPDF_ANNOT_AACTION_FORMAT,
      buf,
      len,
    ),
  );
  final validateScript = _readUtf16String(
    (buf, len) => pdfium.FPDFAnnot_GetFormAdditionalActionJavaScript(
      formHandle,
      annot,
      pdfium_bindings.FPDF_ANNOT_AACTION_VALIDATE,
      buf,
      len,
    ),
  );
  final calculateScript = _readUtf16String(
    (buf, len) => pdfium.FPDFAnnot_GetFormAdditionalActionJavaScript(
      formHandle,
      annot,
      pdfium_bindings.FPDF_ANNOT_AACTION_CALCULATE,
      buf,
      len,
    ),
  );
  final rawActions = PdfFormFieldActions(
    keystrokeScript: keystrokeScript,
    formatScript: formatScript,
    validateScript: validateScript,
    calculateScript: calculateScript,
  );
  final actions = rawActions.isEmpty ? null : rawActions;

  final rectPtr = calloc<pdfium_bindings.FS_RECTF>();
  late final PdfRect rect;
  try {
    if (pdfium.FPDFAnnot_GetRect(annot, rectPtr) != 0) {
      rect = PdfRect(
        rectPtr.ref.left - bbLeft,
        rectPtr.ref.top - bbBottom,
        rectPtr.ref.right - bbLeft,
        rectPtr.ref.bottom - bbBottom,
      );
    } else {
      rect = PdfRect.empty;
    }
  } finally {
    calloc.free(rectPtr);
  }

  switch (type) {
    case PdfFormFieldType.textField:
      final value =
          _readUtf16String((buf, len) => pdfium.FPDFAnnot_GetFormFieldValue(formHandle, annot, buf, len)) ?? '';
      return PdfTextFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
        value: value,
      );

    case PdfFormFieldType.checkBox:
      final isChecked = pdfium.FPDFAnnot_IsChecked(formHandle, annot) != 0;
      final exportValue = _readUtf16String(
        (buf, len) => pdfium.FPDFAnnot_GetFormFieldExportValue(formHandle, annot, buf, len),
      );
      return PdfCheckBoxFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
        isChecked: isChecked,
        exportValue: exportValue,
      );

    case PdfFormFieldType.radioButton:
      final isChecked = pdfium.FPDFAnnot_IsChecked(formHandle, annot) != 0;
      final exportValue = _readUtf16String(
        (buf, len) => pdfium.FPDFAnnot_GetFormFieldExportValue(formHandle, annot, buf, len),
      );
      return PdfRadioButtonFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
        isChecked: isChecked,
        exportValue: exportValue,
      );

    case PdfFormFieldType.comboBox:
    case PdfFormFieldType.listBox:
      final optCount = pdfium.FPDFAnnot_GetOptionCount(formHandle, annot);
      final options = <PdfFormFieldOption>[];
      final selectedIndices = <int>[];
      if (optCount > 0) {
        for (var i = 0; i < optCount; i++) {
          final label =
              _readUtf16String((buf, len) => pdfium.FPDFAnnot_GetOptionLabel(formHandle, annot, i, buf, len)) ?? '';
          final isSel = pdfium.FPDFAnnot_IsOptionSelected(formHandle, annot, i) != 0;
          options.add(PdfFormFieldOption(index: i, label: label, isSelected: isSel));
          if (isSel) selectedIndices.add(i);
        }
      }
      if (type == PdfFormFieldType.comboBox) {
        final value = _readUtf16String((buf, len) => pdfium.FPDFAnnot_GetFormFieldValue(formHandle, annot, buf, len));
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
          selectedIndices: selectedIndices,
          value: value,
        );
      }
      return PdfListBoxFormField(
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
        selectedIndices: selectedIndices,
      );

    case PdfFormFieldType.pushButton:
      return PdfPushButtonFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
      );

    case PdfFormFieldType.signature:
      return PdfSignatureFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
      );

    case PdfFormFieldType.unknown:
      return PdfUnknownFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
      );
  }
}

/// Loads all interactive form fields on the page at [pageIndex].
List<PdfFormField> pdfiumLoadFormFields({
  required int docAddress,
  required int formHandleAddress,
  required int pageIndex,
  required double bbLeft,
  required double bbBottom,
}) {
  if (formHandleAddress == 0) return const [];
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(docAddress);
  final formHandle = pdfium_bindings.FPDF_FORMHANDLE.fromAddress(formHandleAddress);
  final page = pdfium.FPDF_LoadPage(doc, pageIndex);
  if (page == nullptr) {
    throw PdfException('Failed to load page ${pageIndex + 1}.');
  }
  pdfium.FORM_OnAfterLoadPage(page, formHandle);
  try {
    final count = pdfium.FPDFPage_GetAnnotCount(page);
    final result = <PdfFormField>[];
    for (var i = 0; i < count; i++) {
      final annot = pdfium.FPDFPage_GetAnnot(page, i);
      if (annot == nullptr) continue;
      try {
        final field = _readFormField(formHandle, annot, i, bbLeft, bbBottom);
        if (field != null) result.add(field);
      } finally {
        pdfium.FPDFPage_CloseAnnot(annot);
      }
    }
    return List<PdfFormField>.unmodifiable(result);
  } finally {
    pdfium.FORM_OnBeforeClosePage(page, formHandle);
    pdfium.FPDF_ClosePage(page);
  }
}

void _toggleButtonWidget(
  pdfium_bindings.FPDF_FORMHANDLE formHandle,
  pdfium_bindings.FPDF_PAGE page,
  pdfium_bindings.FPDF_ANNOTATION annot,
  bool wantChecked,
) {
  pdfium.FORM_SetFocusedAnnot(formHandle, annot);
  pdfium.FORM_OnChar(formHandle, page, 0x20, 0); // Space bar toggles button widgets
  final afterChar = pdfium.FPDFAnnot_IsChecked(formHandle, annot) != 0;
  if (afterChar != wantChecked) {
    final rectPtr = calloc<pdfium_bindings.FS_RECTF>();
    try {
      if (pdfium.FPDFAnnot_GetRect(annot, rectPtr) != 0) {
        final cx = (rectPtr.ref.left + rectPtr.ref.right) / 2.0;
        final cy = (rectPtr.ref.bottom + rectPtr.ref.top) / 2.0;
        pdfium.FORM_OnLButtonDown(formHandle, page, 0, cx, cy);
        pdfium.FORM_OnLButtonUp(formHandle, page, 0, cx, cy);
      }
    } finally {
      calloc.free(rectPtr);
    }
  }
}

/// Updates an existing form field on the page at [pageIndex].
PdfiumFormFieldUpdateResult pdfiumUpdateFormField({
  required int docAddress,
  required int formHandleAddress,
  required int pageIndex,
  required double bbLeft,
  required double bbBottom,
  required PdfFormField field,
  bool ignoreReadOnly = false,
}) {
  if (formHandleAddress == 0) {
    return const PdfiumFormFieldUpdateResult(
      errorKind: PdfiumFormFieldErrorKind.unsupported,
      message: 'Form fill environment is not available for this document.',
    );
  }
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(docAddress);
  final formHandle = pdfium_bindings.FPDF_FORMHANDLE.fromAddress(formHandleAddress);
  final page = pdfium.FPDF_LoadPage(doc, pageIndex);
  if (page == nullptr) {
    return PdfiumFormFieldUpdateResult(
      errorKind: PdfiumFormFieldErrorKind.failed,
      message: 'Failed to load page ${pageIndex + 1}.',
    );
  }
  pdfium.FORM_OnAfterLoadPage(page, formHandle);
  pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
  try {
    final count = pdfium.FPDFPage_GetAnnotCount(page);
    if (field.annotationIndex < 0 || field.annotationIndex >= count) {
      return PdfiumFormFieldUpdateResult(errorKind: PdfiumFormFieldErrorKind.outOfRange, count: count);
    }
    annot = pdfium.FPDFPage_GetAnnot(page, field.annotationIndex);
    if (annot == nullptr) {
      return PdfiumFormFieldUpdateResult(
        errorKind: PdfiumFormFieldErrorKind.failed,
        message: 'Failed to load annotation at index ${field.annotationIndex}.',
      );
    }
    if (pdfium.FPDFAnnot_GetSubtype(annot) != pdfium_bindings.FPDF_ANNOT_WIDGET) {
      return PdfiumFormFieldUpdateResult(
        errorKind: PdfiumFormFieldErrorKind.notWidget,
        message: 'Annotation at index ${field.annotationIndex} is not a form widget.',
      );
    }
    final actualType = pdfium.FPDFAnnot_GetFormFieldType(formHandle, annot);
    final expectedType = _fieldTypeToPdfium(field.type);
    if (actualType != expectedType) {
      return PdfiumFormFieldUpdateResult(
        errorKind: PdfiumFormFieldErrorKind.typeMismatch,
        message:
            'Form field type mismatch at index ${field.annotationIndex}: '
            'expected ${_fieldTypeFromPdfium(actualType).name}, got ${field.type.name}.',
      );
    }
    final actualFlags = pdfium.FPDFAnnot_GetFormFieldFlags(formHandle, annot);
    if (!ignoreReadOnly && (actualFlags & pdfium_bindings.FPDF_FORMFLAG_READONLY) != 0) {
      return PdfiumFormFieldUpdateResult(
        errorKind: PdfiumFormFieldErrorKind.readOnly,
        message: 'Form field at index ${field.annotationIndex} is read-only.',
      );
    }

    switch (field) {
      case PdfTextFormField():
        using((arena) {
          pdfium.FORM_SetFocusedAnnot(formHandle, annot);
          pdfium.FORM_SelectAllText(formHandle, page);
          pdfium.FORM_ReplaceSelection(formHandle, page, _allocUtf16(field.value, arena));
          pdfium.FORM_ForceToKillFocus(formHandle);
        });

      case PdfCheckBoxFormField():
        final currentlyChecked = pdfium.FPDFAnnot_IsChecked(formHandle, annot) != 0;
        if (currentlyChecked != field.isChecked) {
          _toggleButtonWidget(formHandle, page, annot, field.isChecked);
          pdfium.FORM_ForceToKillFocus(formHandle);
          final afterToggle = pdfium.FPDFAnnot_IsChecked(formHandle, annot) != 0;
          if (afterToggle != field.isChecked) {
            return PdfiumFormFieldUpdateResult(
              errorKind: PdfiumFormFieldErrorKind.unsupported,
              message: 'Check box at index ${field.annotationIndex} could not be changed to ${field.isChecked}.',
            );
          }
        }

      case PdfRadioButtonFormField():
        final currentlyChecked = pdfium.FPDFAnnot_IsChecked(formHandle, annot) != 0;
        if (currentlyChecked != field.isChecked) {
          _toggleButtonWidget(formHandle, page, annot, field.isChecked);
          pdfium.FORM_ForceToKillFocus(formHandle);
          final afterToggle = pdfium.FPDFAnnot_IsChecked(formHandle, annot) != 0;
          if (afterToggle != field.isChecked) {
            return PdfiumFormFieldUpdateResult(
              errorKind: PdfiumFormFieldErrorKind.unsupported,
              message: 'Radio button at index ${field.annotationIndex} could not be changed to ${field.isChecked}.',
            );
          }
        }

      case PdfComboBoxFormField():
        final optCount = pdfium.FPDFAnnot_GetOptionCount(formHandle, annot);
        if (field.selectedIndices.isNotEmpty) {
          final targetIdx = field.selectedIndices.first;
          if (targetIdx < 0 || targetIdx >= optCount) {
            return PdfiumFormFieldUpdateResult(
              errorKind: PdfiumFormFieldErrorKind.outOfRange,
              message: 'Combo box option index $targetIdx is out of range (0..${optCount - 1}).',
            );
          }
          pdfium.FORM_SetFocusedAnnot(formHandle, annot);
          pdfium.FORM_SetIndexSelected(formHandle, page, targetIdx, 1);
          pdfium.FORM_ForceToKillFocus(formHandle);
        } else if (field.value != null) {
          if ((actualFlags & pdfium_bindings.FPDF_FORMFLAG_CHOICE_EDIT) == 0) {
            return const PdfiumFormFieldUpdateResult(
              errorKind: PdfiumFormFieldErrorKind.invalidArgument,
              message: 'Cannot set custom text on a non-editable combo box.',
            );
          }
          using((arena) {
            pdfium.FORM_SetFocusedAnnot(formHandle, annot);
            pdfium.FORM_SelectAllText(formHandle, page);
            // Backspace clears the selected option and marks the editable combo box modified
            // so FORM_ForceToKillFocus commits the custom text instead of keeping the prior option.
            pdfium.FORM_OnChar(formHandle, page, 0x08, 0);
            if (field.value!.isNotEmpty) {
              pdfium.FORM_ReplaceSelection(formHandle, page, _allocUtf16(field.value!, arena));
            }
            pdfium.FORM_ForceToKillFocus(formHandle);
          });
        }

      case PdfListBoxFormField():
        final optCount = pdfium.FPDFAnnot_GetOptionCount(formHandle, annot);
        final multiSelect = (actualFlags & pdfium_bindings.FPDF_FORMFLAG_CHOICE_MULTI_SELECT) != 0;
        if (field.selectedIndices.length > 1 && !multiSelect) {
          return const PdfiumFormFieldUpdateResult(
            errorKind: PdfiumFormFieldErrorKind.invalidArgument,
            message: 'Multiple selection is not enabled on this list box.',
          );
        }
        final wanted = <int>{};
        for (final idx in field.selectedIndices) {
          if (idx < 0 || idx >= optCount) {
            return PdfiumFormFieldUpdateResult(
              errorKind: PdfiumFormFieldErrorKind.outOfRange,
              message: 'List box option index $idx is out of range (0..${optCount - 1}).',
            );
          }
          wanted.add(idx);
        }
        pdfium.FORM_SetFocusedAnnot(formHandle, annot);
        for (var i = 0; i < optCount; i++) {
          final isSel = pdfium.FPDFAnnot_IsOptionSelected(formHandle, annot, i) != 0;
          final want = wanted.contains(i);
          if (isSel != want) {
            pdfium.FORM_SetIndexSelected(formHandle, page, i, want ? 1 : 0);
          }
        }
        pdfium.FORM_ForceToKillFocus(formHandle);

      case PdfPushButtonFormField():
      case PdfSignatureFormField():
      case PdfUnknownFormField():
        return PdfiumFormFieldUpdateResult(
          errorKind: PdfiumFormFieldErrorKind.unsupported,
          message: 'Form field type ${field.type.name} is not editable.',
        );
    }

    final updated = _readFormField(formHandle, annot, field.annotationIndex, bbLeft, bbBottom);
    final affectedPages = <int>[pageIndex];
    if (updated != null && updated.controlCount > 1 && updated.name.isNotEmpty) {
      final totalPages = pdfium.FPDF_GetPageCount(doc);
      for (var pIdx = 0; pIdx < totalPages; pIdx++) {
        if (pIdx == pageIndex) continue;
        final otherPage = pdfium.FPDF_LoadPage(doc, pIdx);
        if (otherPage == nullptr) continue;
        try {
          final annotCount = pdfium.FPDFPage_GetAnnotCount(otherPage);
          for (var aIdx = 0; aIdx < annotCount; aIdx++) {
            final otherAnnot = pdfium.FPDFPage_GetAnnot(otherPage, aIdx);
            if (otherAnnot == nullptr) continue;
            try {
              if (pdfium.FPDFAnnot_GetSubtype(otherAnnot) != pdfium_bindings.FPDF_ANNOT_WIDGET) continue;
              final otherName = _readUtf16String(
                (buf, len) => pdfium.FPDFAnnot_GetFormFieldName(formHandle, otherAnnot, buf, len),
              );
              if (otherName == updated.name) {
                affectedPages.add(pIdx);
                break;
              }
            } finally {
              pdfium.FPDFPage_CloseAnnot(otherAnnot);
            }
          }
        } finally {
          pdfium.FPDF_ClosePage(otherPage);
        }
      }
    }
    return PdfiumFormFieldUpdateResult(field: updated, affectedPageIndices: affectedPages);
  } finally {
    if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
    pdfium.FORM_OnBeforeClosePage(page, formHandle);
    pdfium.FPDF_ClosePage(page);
  }
}

bool _capturingButtonAction = false;
String? _capturedButtonUri;
PdfDest? _capturedButtonDest;
String? _capturedButtonNamedAction;
bool _capturedButtonModified = false;

void _onFfiInvalidate(
  Pointer<pdfium_bindings.FPDF_FORMFILLINFO> pThis,
  pdfium_bindings.FPDF_PAGE page,
  double left,
  double top,
  double right,
  double bottom,
) {
  // Repaint invalidations fire even on plain focus/hover/URI clicks; do not treat as mutation.
}

String _snapshotPageFormState(pdfium_bindings.FPDF_FORMHANDLE formHandle, pdfium_bindings.FPDF_PAGE page) {
  final count = pdfium.FPDFPage_GetAnnotCount(page);
  final buf = StringBuffer();
  for (var i = 0; i < count; i++) {
    final a = pdfium.FPDFPage_GetAnnot(page, i);
    if (a == nullptr) continue;
    try {
      if (pdfium.FPDFAnnot_GetSubtype(a) != pdfium_bindings.FPDF_ANNOT_WIDGET) continue;
      final type = pdfium.FPDFAnnot_GetFormFieldType(formHandle, a);
      final aFlags = pdfium.FPDFAnnot_GetFlags(a);
      buf
        ..write(i)
        ..write(':')
        ..write(type)
        ..write(':')
        ..write(aFlags)
        ..write(':');
      if (type == pdfium_bindings.FPDF_FORMFIELD_CHECKBOX || type == pdfium_bindings.FPDF_FORMFIELD_RADIOBUTTON) {
        buf.write(pdfium.FPDFAnnot_IsChecked(formHandle, a));
      } else if (type == pdfium_bindings.FPDF_FORMFIELD_COMBOBOX || type == pdfium_bindings.FPDF_FORMFIELD_LISTBOX) {
        final optCnt = pdfium.FPDFAnnot_GetOptionCount(formHandle, a);
        for (var o = 0; o < optCnt; o++) {
          if (pdfium.FPDFAnnot_IsOptionSelected(formHandle, a, o) != 0) {
            buf
              ..write(o)
              ..write(',');
          }
        }
        buf.write(_readUtf16String((b, l) => pdfium.FPDFAnnot_GetFormFieldValue(formHandle, a, b, l)) ?? '');
      } else if (type == pdfium_bindings.FPDF_FORMFIELD_TEXTFIELD) {
        buf.write(_readUtf16String((b, l) => pdfium.FPDFAnnot_GetFormFieldValue(formHandle, a, b, l)) ?? '');
      }
      buf.write(';');
    } finally {
      pdfium.FPDFPage_CloseAnnot(a);
    }
  }
  return buf.toString();
}

void _onFfiOnChange(Pointer<pdfium_bindings.FPDF_FORMFILLINFO> pThis) {
  if (_capturingButtonAction) {
    _capturedButtonModified = true;
  }
}

void _onFfiExecuteNamedAction(
  Pointer<pdfium_bindings.FPDF_FORMFILLINFO> pThis,
  pdfium_bindings.FPDF_BYTESTRING namedAction,
) {
  if (_capturingButtonAction && namedAction != nullptr) {
    _capturedButtonNamedAction = namedAction.cast<Utf8>().toDartString();
  }
}

void _onFfiDoUriAction(Pointer<pdfium_bindings.FPDF_FORMFILLINFO> pThis, pdfium_bindings.FPDF_BYTESTRING bsURI) {
  if (_capturingButtonAction && bsURI != nullptr) {
    _capturedButtonUri = bsURI.cast<Utf8>().toDartString();
  }
}

void _onFfiDoGoToAction(
  Pointer<pdfium_bindings.FPDF_FORMFILLINFO> pThis,
  int nPageIndex,
  int zoomMode,
  Pointer<Float> fPosArray,
  int sizeofArray,
) {
  if (_capturingButtonAction && nPageIndex >= 0) {
    final params = <double?>[for (var i = 0; i < sizeofArray && fPosArray != nullptr; i++) fPosArray[i].toDouble()];
    final command = switch (zoomMode) {
      pdfium_bindings.PDFDEST_VIEW_XYZ => PdfDestCommand.xyz,
      pdfium_bindings.PDFDEST_VIEW_FIT => PdfDestCommand.fit,
      pdfium_bindings.PDFDEST_VIEW_FITH => PdfDestCommand.fitH,
      pdfium_bindings.PDFDEST_VIEW_FITV => PdfDestCommand.fitV,
      pdfium_bindings.PDFDEST_VIEW_FITR => PdfDestCommand.fitR,
      pdfium_bindings.PDFDEST_VIEW_FITB => PdfDestCommand.fitB,
      pdfium_bindings.PDFDEST_VIEW_FITBH => PdfDestCommand.fitBH,
      pdfium_bindings.PDFDEST_VIEW_FITBV => PdfDestCommand.fitBV,
      _ => PdfDestCommand.unknown,
    };
    _capturedButtonDest = PdfDest(nPageIndex + 1, command, params.isEmpty ? null : params);
  }
}

/// Attaches form-fill action callbacks to [formInfo] on the worker isolate.
void pdfiumAttachFormFillCallbacks(Pointer<pdfium_bindings.FPDF_FORMFILLINFO> formInfo) {
  formInfo.ref.FFI_Invalidate = Pointer.fromFunction(_onFfiInvalidate);
  formInfo.ref.FFI_OnChange = Pointer.fromFunction(_onFfiOnChange);
  formInfo.ref.FFI_ExecuteNamedAction = Pointer.fromFunction(_onFfiExecuteNamedAction);
  formInfo.ref.FFI_DoURIAction = Pointer.fromFunction(_onFfiDoUriAction);
  formInfo.ref.FFI_DoGoToAction = Pointer.fromFunction(_onFfiDoGoToAction);
}

/// Activates a push button form widget at [annotationIndex] on [pageIndex].
PdfFormActionResult pdfiumActivateFormButton({
  required int docAddress,
  required int formHandleAddress,
  required int pageIndex,
  required int annotationIndex,
}) {
  if (formHandleAddress == 0) {
    throw UnsupportedError('Form fill environment is not available for this document.');
  }
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(docAddress);
  final formHandle = pdfium_bindings.FPDF_FORMHANDLE.fromAddress(formHandleAddress);
  final page = pdfium.FPDF_LoadPage(doc, pageIndex);
  if (page == nullptr) {
    throw PdfException('Failed to load page ${pageIndex + 1}.');
  }
  pdfium.FORM_OnAfterLoadPage(page, formHandle);
  pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
  try {
    final count = pdfium.FPDFPage_GetAnnotCount(page);
    if (annotationIndex < 0 || annotationIndex >= count) {
      throw RangeError.index(annotationIndex, List<void>.filled(count, null), 'annotationIndex');
    }
    annot = pdfium.FPDFPage_GetAnnot(page, annotationIndex);
    if (annot == nullptr) {
      throw PdfException('Failed to load annotation at index $annotationIndex.');
    }
    if (pdfium.FPDFAnnot_GetSubtype(annot) != pdfium_bindings.FPDF_ANNOT_WIDGET) {
      throw ArgumentError('Annotation at index $annotationIndex is not a form widget.');
    }
    final rectPtr = calloc<pdfium_bindings.FS_RECTF>();
    try {
      if (pdfium.FPDFAnnot_GetRect(annot, rectPtr) == 0) {
        return const PdfFormActionResult();
      }
      final cx = (rectPtr.ref.left + rectPtr.ref.right) / 2.0;
      final cy = (rectPtr.ref.bottom + rectPtr.ref.top) / 2.0;

      final beforeSnapshot = _snapshotPageFormState(formHandle, page);
      _capturingButtonAction = true;
      _capturedButtonUri = null;
      _capturedButtonDest = null;
      _capturedButtonNamedAction = null;
      _capturedButtonModified = false;
      try {
        pdfium.FORM_OnLButtonDown(formHandle, page, 0, cx, cy);
        pdfium.FORM_OnLButtonUp(formHandle, page, 0, cx, cy);
        pdfium.FORM_ForceToKillFocus(formHandle);
      } finally {
        _capturingButtonAction = false;
      }
      final didModify = _capturedButtonModified || _snapshotPageFormState(formHandle, page) != beforeSnapshot;

      return PdfFormActionResult(
        uri: _capturedButtonUri != null ? Uri.tryParse(_capturedButtonUri!) : null,
        dest: _capturedButtonDest,
        namedAction: _capturedButtonNamedAction,
        didModifyForm: didModify,
      );
    } finally {
      calloc.free(rectPtr);
    }
  } finally {
    if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
    pdfium.FORM_OnBeforeClosePage(page, formHandle);
    pdfium.FPDF_ClosePage(page);
  }
}
