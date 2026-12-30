import 'pdf_annotation.dart';
import 'pdf_document_event.dart';
import 'pdf_page.dart';
import 'pdf_page_proxies.dart';

/// Optional backend capability for reading and editing PDF annotations on a page.
///
/// Consumers should use the [PdfPageAnnotationEditing] extension on [PdfPage]
/// rather than calling this interface directly.
abstract interface class PdfPageAnnotationEditor {
  /// Loads all annotations currently present on this page.
  Future<List<PdfAnnotation>> loadAnnotations();

  /// Adds [annotation] to this page and returns the stored annotation with its assigned [PdfAnnotation.index].
  Future<PdfAnnotation> addAnnotation(PdfAnnotation annotation);

  /// Updates the existing annotation at zero-based [index] with the properties of [annotation].
  ///
  /// The existing annotation's subtype must match [PdfAnnotation.subtype] of [annotation].
  Future<PdfAnnotation> updateAnnotation(int index, PdfAnnotation annotation);

  /// Atomically replaces the existing annotation at zero-based [index] with [annotation].
  ///
  /// Unlike [updateAnnotation], [annotation] may have a different [PdfAnnotation.subtype]
  /// (for example, converting a [PdfShapeAnnotation] into a [PdfFreeTextAnnotation]).
  /// If validation or creation of [annotation] fails, the existing annotation is left intact.
  ///
  /// Returns the stored annotation with its assigned [PdfAnnotation.index].
  Future<PdfAnnotation> replaceAnnotation(int index, PdfAnnotation annotation);

  /// Removes the annotation at zero-based [index] from this page.
  ///
  /// Returns `true` if an annotation was removed.
  Future<bool> removeAnnotation(int index);
}

/// Extension methods on [PdfPage] for inspecting and editing PDF annotations.
extension PdfPageAnnotationEditing on PdfPage {
  /// Whether this page's backend supports reading and editing annotations.
  bool get supportsAnnotationEditing => unwrapUntil((p) => p is! PdfPageProxy) is PdfPageAnnotationEditor;

  /// Loads all annotations currently present on this page.
  ///
  /// Throws [UnsupportedError] on backends that do not support annotation editing.
  Future<List<PdfAnnotation>> loadAnnotations() async {
    if (supportsAnnotationEditing && this is PdfPageAnnotationEditor) {
      return (this as PdfPageAnnotationEditor).loadAnnotations();
    }
    throw UnsupportedError('This backend does not support annotation editing.');
  }

  /// Adds [annotation] to this page and returns the stored annotation with its assigned [PdfAnnotation.index].
  ///
  /// Emits a [PdfDocumentPageStatusChangedEvent] with `isContentChanged: true` on success.
  /// Throws [UnsupportedError] on backends that do not support annotation editing or for unsupported subtypes.
  Future<PdfAnnotation> addAnnotation(PdfAnnotation annotation) async {
    if (supportsAnnotationEditing && this is PdfPageAnnotationEditor) {
      return (this as PdfPageAnnotationEditor).addAnnotation(annotation);
    }
    throw UnsupportedError('This backend does not support annotation editing.');
  }

  /// Updates the existing annotation at zero-based [index] with the properties of [annotation].
  ///
  /// Emits a [PdfDocumentPageStatusChangedEvent] with `isContentChanged: true` on success.
  /// Throws [UnsupportedError] on backends that do not support annotation editing or for unsupported subtypes.
  Future<PdfAnnotation> updateAnnotation(int index, PdfAnnotation annotation) async {
    if (supportsAnnotationEditing && this is PdfPageAnnotationEditor) {
      return (this as PdfPageAnnotationEditor).updateAnnotation(index, annotation);
    }
    throw UnsupportedError('This backend does not support annotation editing.');
  }

  /// Atomically replaces the existing annotation at zero-based [index] with [annotation].
  ///
  /// Unlike [updateAnnotation], [annotation] may have a different [PdfAnnotation.subtype]
  /// (for example, converting a [PdfShapeAnnotation] into a [PdfFreeTextAnnotation]).
  /// If validation or creation of [annotation] fails, the existing annotation is left intact.
  ///
  /// Emits a [PdfDocumentPageStatusChangedEvent] with `isContentChanged: true` on success.
  /// Throws [UnsupportedError] on backends that do not support annotation editing or for unsupported subtypes.
  Future<PdfAnnotation> replaceAnnotation(int index, PdfAnnotation annotation) async {
    if (supportsAnnotationEditing && this is PdfPageAnnotationEditor) {
      return (this as PdfPageAnnotationEditor).replaceAnnotation(index, annotation);
    }
    throw UnsupportedError('This backend does not support annotation editing.');
  }

  /// Removes the annotation at zero-based [index] from this page.
  ///
  /// Emits a [PdfDocumentPageStatusChangedEvent] with `isContentChanged: true` when an annotation is removed.
  /// Throws [UnsupportedError] on backends that do not support annotation editing.
  Future<bool> removeAnnotation(int index) async {
    if (supportsAnnotationEditing && this is PdfPageAnnotationEditor) {
      return (this as PdfPageAnnotationEditor).removeAnnotation(index);
    }
    throw UnsupportedError('This backend does not support annotation editing.');
  }
}
