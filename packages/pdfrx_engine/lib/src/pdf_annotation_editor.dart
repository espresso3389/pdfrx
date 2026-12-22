import 'pdf_page.dart';
import 'pdf_point.dart';
import 'pdf_rect.dart';

/// Supported geometric shape annotation types.
enum PdfShapeAnnotationType { rectangle, oval }

/// Supported text-markup annotation types.
enum PdfTextMarkupAnnotationType { highlight, underline, strikethrough, squiggly }

/// Subtype of an editable PDF annotation loaded from a page.
enum PdfEditableAnnotSubtype {
  rectangle,
  oval,
  ink,
  highlight,
  underline,
  strikethrough,
  squiggly,
  stickyNote,
  freeText,
}

/// Metadata for an editable shape/ink annotation on a PDF page.
class PdfEditableAnnotation {
  const PdfEditableAnnotation({
    required this.annotIndex,
    required this.pageNumber,
    required this.subtype,
    required this.rect,
    required this.color,
    required this.strokeWidth,
    this.fillColor,
    this.note,
    this.inkPoints = const [],
    this.quadRects = const [],
    this.cardOffset,
    this.fontSize = 14.0,
    this.rotationDegrees = 0.0,
  });

  final int annotIndex;
  final int pageNumber;
  final PdfEditableAnnotSubtype subtype;
  final PdfRect rect;
  final int color;
  final double strokeWidth;
  final int? fillColor;
  final String? note;
  final List<PdfPoint> inkPoints;
  final List<PdfRect> quadRects;
  final PdfPoint? cardOffset;
  final double fontSize;
  final double rotationDegrees;
}

/// Capability interface for pages that support creating/editing PDF annotations.
abstract interface class PdfPageAnnotationEditor {
  /// Adds a square (`rectangle`) or circle (`oval`) annotation and returns its index.
  Future<int?> addShapeAnnotation({
    required PdfShapeAnnotationType type,
    required PdfRect rect,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    int? fillColor,
    String? note,
  });

  /// Adds a straight line annotation between [start] and [end] and returns its index.
  Future<int?> addLineAnnotation({
    required PdfPoint start,
    required PdfPoint end,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  });

  /// Adds an ink polyline annotation through [points] and returns its index.
  Future<int?> addInkStrokeAnnotation({
    required List<PdfPoint> points,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  });

  /// Adds a vector path annotation (polygon, triangle, star, arrow) and returns its index.
  Future<int?> addPathAnnotation({
    required List<PdfPoint> points,
    bool closed = true,
    int color = 0xFFFF2D20,
    int? fillColor,
    double strokeWidth = 2.0,
    String? note,
  });

  /// Adds a text-markup annotation (highlight, underline, strikethrough, squiggly)
  /// across [rects] in PDF page coordinates and returns its index.
  Future<int?> addTextMarkupAnnotation({
    required PdfTextMarkupAnnotationType type,
    required List<PdfRect> rects,
    int color = 0xFFFF8C00,
    String? note,
  });

  /// Adds a sticky note (`FPDF_ANNOT_TEXT`) annotation at [rect] and returns its index.
  Future<int?> addStickyNoteAnnotation({
    required PdfRect rect,
    int color = 0xFFFF8C00,
    String? note,
    PdfPoint? cardOffset,
  });

  /// Adds a free-text box annotation at [rect] and returns its index.
  Future<int?> addTextBoxAnnotation({
    required PdfRect rect,
    required String text,
    int color = 0xFF1C1C1E,
    double fontSize = 14.0,
    double rotationDegrees = 0.0,
  });

  /// Loads editable shape/ink annotations on this page.
  Future<List<PdfEditableAnnotation>> loadEditableAnnotations();

  /// Removes the annotation at [annotIndex] from this page.
  Future<bool> removeAnnotation(int annotIndex);
}

/// Extension helpers on [PdfPage] for creating and editing PDF annotations.
extension PdfPageAnnotationExt on PdfPage {
  Future<int?> addShapeAnnotation({
    required PdfShapeAnnotationType type,
    required PdfRect rect,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    int? fillColor,
    String? note,
  }) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.addShapeAnnotation(
        type: type,
        rect: rect,
        color: color,
        strokeWidth: strokeWidth,
        fillColor: fillColor,
        note: note,
      );
    }
    return Future.value(null);
  }

  Future<int?> addLineAnnotation({
    required PdfPoint start,
    required PdfPoint end,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.addLineAnnotation(
        start: start,
        end: end,
        color: color,
        strokeWidth: strokeWidth,
        note: note,
      );
    }
    return Future.value(null);
  }

  Future<int?> addInkStrokeAnnotation({
    required List<PdfPoint> points,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.addInkStrokeAnnotation(
        points: points,
        color: color,
        strokeWidth: strokeWidth,
        note: note,
      );
    }
    return Future.value(null);
  }

  Future<int?> addPathAnnotation({
    required List<PdfPoint> points,
    bool closed = true,
    int color = 0xFFFF2D20,
    int? fillColor,
    double strokeWidth = 2.0,
    String? note,
  }) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.addPathAnnotation(
        points: points,
        closed: closed,
        color: color,
        fillColor: fillColor,
        strokeWidth: strokeWidth,
        note: note,
      );
    }
    return Future.value(null);
  }

  Future<int?> addTextMarkupAnnotation({
    required PdfTextMarkupAnnotationType type,
    required List<PdfRect> rects,
    int color = 0xFFFF8C00,
    String? note,
  }) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.addTextMarkupAnnotation(
        type: type,
        rects: rects,
        color: color,
        note: note,
      );
    }
    return Future.value(null);
  }

  Future<int?> addStickyNoteAnnotation({
    required PdfRect rect,
    int color = 0xFFFF8C00,
    String? note,
    PdfPoint? cardOffset,
  }) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.addStickyNoteAnnotation(
        rect: rect,
        color: color,
        note: note,
        cardOffset: cardOffset,
      );
    }
    return Future.value(null);
  }

  Future<int?> addTextBoxAnnotation({
    required PdfRect rect,
    required String text,
    int color = 0xFF1C1C1E,
    double fontSize = 14.0,
    double rotationDegrees = 0.0,
  }) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.addTextBoxAnnotation(
        rect: rect,
        text: text,
        color: color,
        fontSize: fontSize,
        rotationDegrees: rotationDegrees,
      );
    }
    return Future.value(null);
  }

  Future<List<PdfEditableAnnotation>> loadEditableAnnotations() {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.loadEditableAnnotations();
    }
    return Future.value(const []);
  }

  Future<bool> removeAnnotation(int annotIndex) {
    if (this case final PdfPageAnnotationEditor editor) {
      return editor.removeAnnotation(annotIndex);
    }
    return Future.value(false);
  }
}
