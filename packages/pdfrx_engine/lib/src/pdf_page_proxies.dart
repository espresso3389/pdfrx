import 'pdf_annotation_editor.dart';
import 'pdf_document.dart';
import 'pdf_image.dart';
import 'pdf_link.dart';
import 'pdf_page.dart';
import 'pdf_page_image_object.dart';
import 'pdf_point.dart';
import 'pdf_rect.dart';
import 'pdf_structure.dart';
import 'pdf_text.dart';

/// Proxy interface for [PdfPage].
///
/// Used for creating proxy pages that modify behavior of the base page.
///
/// For implementation, see [PdfPageRenumbered] and [PdfPageRotated].
abstract class PdfPageProxy implements PdfPage {
  PdfPage get basePage;
}

/// Extension to unwrap [PdfPageProxy] on [PdfPage].
extension PdfPageProxyExtension on PdfPage {
  /// Unwrap the page to get the base page of type [T].
  ///
  /// If the base page of type [T] is not found, returns null.
  T? unwrap<T extends PdfPage>() {
    final pThis = this;
    if (pThis is T) return pThis;
    if (pThis is PdfPageProxy) return pThis.basePage.unwrap();
    return null;
  }

  /// Unwrap the page until [stopCondition] is met.
  ///
  /// If the condition is met, returns null.
  PdfPage? unwrapUntil(bool Function(PdfPage page) stopCondition) {
    var current = this;
    while (true) {
      if (stopCondition(current)) return current;
      if (current is PdfPageProxy) {
        current = current.basePage;
      } else {
        return null;
      }
    }
  }
}

/// PDF page wrapper that renumbers the page number.
class PdfPageRenumbered
    implements
        PdfPageProxy,
        PdfPageSearchTextSource,
        PdfPageCancelableTextSource,
        PdfPageStructTreeSource,
        PdfPageAnnotationEditor {
  PdfPageRenumbered(PdfPage basePage, {required this.pageNumber})
    : basePage = basePage.unwrapUntil((p) => p is! PdfPageRenumbered)!;

  @override
  Future<int?> addShapeAnnotation({
    required PdfShapeAnnotationType type,
    required PdfRect rect,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    int? fillColor,
    String? note,
  }) => basePage.addShapeAnnotation(
    type: type,
    rect: rect,
    color: color,
    strokeWidth: strokeWidth,
    fillColor: fillColor,
    note: note,
  );

  @override
  Future<int?> addLineAnnotation({
    required PdfPoint start,
    required PdfPoint end,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) => basePage.addLineAnnotation(
    start: start,
    end: end,
    color: color,
    strokeWidth: strokeWidth,
    note: note,
  );

  @override
  Future<int?> addInkStrokeAnnotation({
    required List<PdfPoint> points,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) => basePage.addInkStrokeAnnotation(
    points: points,
    color: color,
    strokeWidth: strokeWidth,
    note: note,
  );

  @override
  Future<int?> addPathAnnotation({
    required List<PdfPoint> points,
    bool closed = true,
    int color = 0xFFFF2D20,
    int? fillColor,
    double strokeWidth = 2.0,
    String? note,
  }) => basePage.addPathAnnotation(
    points: points,
    closed: closed,
    color: color,
    fillColor: fillColor,
    strokeWidth: strokeWidth,
    note: note,
  );

  @override
  Future<int?> addTextMarkupAnnotation({
    required PdfTextMarkupAnnotationType type,
    required List<PdfRect> rects,
    int color = 0xFFFF8C00,
    String? note,
  }) => basePage.addTextMarkupAnnotation(
    type: type,
    rects: rects,
    color: color,
    note: note,
  );

  @override
  Future<int?> addStickyNoteAnnotation({
    required PdfRect rect,
    int color = 0xFFFF8C00,
    String? note,
    PdfPoint? cardOffset,
  }) => basePage.addStickyNoteAnnotation(
    rect: rect,
    color: color,
    note: note,
    cardOffset: cardOffset,
  );

  @override
  Future<int?> addTextBoxAnnotation({
    required PdfRect rect,
    required String text,
    int color = 0xFF1C1C1E,
    double fontSize = 14.0,
    double rotationDegrees = 0.0,
  }) => basePage.addTextBoxAnnotation(
    rect: rect,
    text: text,
    color: color,
    fontSize: fontSize,
    rotationDegrees: rotationDegrees,
  );

  @override
  Future<List<PdfEditableAnnotation>> loadEditableAnnotations() => basePage.loadEditableAnnotations();

  @override
  Future<bool> removeAnnotation(int annotIndex) => basePage.removeAnnotation(annotIndex);

  @override
  Future<PdfPageStructTree?> loadStructTree({PdfStructDetail detail = PdfStructDetail.textAndRects}) async {
    final tree = await basePage.loadStructTree(detail: detail);
    return tree == null ? null : PdfPageStructTree(pageNumber, tree.roots);
  }

  @override
  final PdfPage basePage;

  @override
  final int pageNumber;

  @override
  PdfPageRenderCancellationToken createCancellationToken() => basePage.createCancellationToken();

  @override
  PdfDocument get document => basePage.document;

  @override
  PdfPageRotation get rotation => basePage.rotation;

  @override
  double get width => basePage.width;

  @override
  double get height => basePage.height;

  @override
  bool get isLoaded => basePage.isLoaded;

  @override
  Future<List<PdfLink>> loadLinks({bool compact = false, bool enableAutoLinkDetection = true}) =>
      basePage.loadLinks(compact: compact, enableAutoLinkDetection: enableAutoLinkDetection);

  @override
  Future<PdfPageRawText?> loadText() => basePage.loadText();

  @override
  Future<PdfPageRawText?> loadTextWithCancellation(PdfPageRenderCancellationToken cancellationToken) =>
      basePage.loadTextCancellable(cancellationToken);

  @override
  Future<List<PdfPageImageObject>> loadImages() => basePage.loadImages();

  @override
  Future<String?> loadSearchTextUncached() => basePage.loadSearchText();

  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode = PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) => basePage.render(
    x: x,
    y: y,
    width: width,
    height: height,
    fullWidth: fullWidth,
    fullHeight: fullHeight,
    backgroundColor: backgroundColor,
    annotationRenderingMode: annotationRenderingMode,
    flags: flags,
    cancellationToken: cancellationToken,
    priority: priority,
    rotationOverride: rotationOverride,
  );
}

/// PDF page wrapper that applies an absolute rotation to the base page.
class PdfPageRotated
    implements
        PdfPageProxy,
        PdfPageSearchTextSource,
        PdfPageCancelableTextSource,
        PdfPageStructTreeSource,
        PdfPageAnnotationEditor {
  PdfPageRotated(PdfPage basePage, this.rotation) : basePage = basePage.unwrapUntil((p) => p is! PdfPageRotated)!;

  @override
  Future<int?> addShapeAnnotation({
    required PdfShapeAnnotationType type,
    required PdfRect rect,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    int? fillColor,
    String? note,
  }) => basePage.addShapeAnnotation(
    type: type,
    rect: rect,
    color: color,
    strokeWidth: strokeWidth,
    fillColor: fillColor,
    note: note,
  );

  @override
  Future<int?> addLineAnnotation({
    required PdfPoint start,
    required PdfPoint end,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) => basePage.addLineAnnotation(
    start: start,
    end: end,
    color: color,
    strokeWidth: strokeWidth,
    note: note,
  );

  @override
  Future<int?> addInkStrokeAnnotation({
    required List<PdfPoint> points,
    int color = 0xFFFF2D20,
    double strokeWidth = 2.0,
    String? note,
  }) => basePage.addInkStrokeAnnotation(
    points: points,
    color: color,
    strokeWidth: strokeWidth,
    note: note,
  );

  @override
  Future<int?> addPathAnnotation({
    required List<PdfPoint> points,
    bool closed = true,
    int color = 0xFFFF2D20,
    int? fillColor,
    double strokeWidth = 2.0,
    String? note,
  }) => basePage.addPathAnnotation(
    points: points,
    closed: closed,
    color: color,
    fillColor: fillColor,
    strokeWidth: strokeWidth,
    note: note,
  );

  @override
  Future<int?> addTextMarkupAnnotation({
    required PdfTextMarkupAnnotationType type,
    required List<PdfRect> rects,
    int color = 0xFFFF8C00,
    String? note,
  }) => basePage.addTextMarkupAnnotation(
    type: type,
    rects: rects,
    color: color,
    note: note,
  );

  @override
  Future<int?> addStickyNoteAnnotation({
    required PdfRect rect,
    int color = 0xFFFF8C00,
    String? note,
    PdfPoint? cardOffset,
  }) => basePage.addStickyNoteAnnotation(
    rect: rect,
    color: color,
    note: note,
    cardOffset: cardOffset,
  );

  @override
  Future<int?> addTextBoxAnnotation({
    required PdfRect rect,
    required String text,
    int color = 0xFF1C1C1E,
    double fontSize = 14.0,
    double rotationDegrees = 0.0,
  }) => basePage.addTextBoxAnnotation(
    rect: rect,
    text: text,
    color: color,
    fontSize: fontSize,
    rotationDegrees: rotationDegrees,
  );

  @override
  Future<List<PdfEditableAnnotation>> loadEditableAnnotations() => basePage.loadEditableAnnotations();

  @override
  Future<bool> removeAnnotation(int annotIndex) => basePage.removeAnnotation(annotIndex);

  @override
  Future<PdfPageStructTree?> loadStructTree({PdfStructDetail detail = PdfStructDetail.textAndRects}) =>
      basePage.loadStructTree(detail: detail);

  @override
  final PdfPage basePage;

  // Override rotation to return the effective rotation
  @override
  final PdfPageRotation rotation;

  /// Check if dimensions need to be swapped (for 90° or 270° rotations).
  /// This is relative to the source page's rotation.
  bool get _swapWH => shouldSwapWH(rotation);

  bool shouldSwapWH(PdfPageRotation rotation) => ((rotation.index - basePage.rotation.index) & 1) == 1;

  // Delegate basic properties
  @override
  PdfDocument get document => basePage.document;

  @override
  int get pageNumber => basePage.pageNumber;

  @override
  bool get isLoaded => basePage.isLoaded;

  // Swap width/height if additional rotation is 90° or 270°
  @override
  double get width => _swapWH ? basePage.height : basePage.width;

  @override
  double get height => _swapWH ? basePage.width : basePage.height;

  // Override render to pass the effective rotation as rotationOverride
  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode = PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) {
    return basePage.render(
      x: x,
      y: y,
      width: width,
      height: height,
      fullWidth: fullWidth,
      fullHeight: fullHeight,
      backgroundColor: backgroundColor,
      rotationOverride: rotationOverride ?? rotation,
      annotationRenderingMode: annotationRenderingMode,
      flags: flags,
      cancellationToken: cancellationToken,
      priority: priority,
    );
  }

  // All other methods just delegate - text/links work correctly because they use `rotation` property
  @override
  PdfPageRenderCancellationToken createCancellationToken() => basePage.createCancellationToken();

  @override
  Future<PdfPageRawText?> loadText() => basePage.loadText();

  @override
  Future<PdfPageRawText?> loadTextWithCancellation(PdfPageRenderCancellationToken cancellationToken) =>
      basePage.loadTextCancellable(cancellationToken);

  @override
  Future<String?> loadSearchTextUncached() => basePage.loadSearchText();

  @override
  Future<List<PdfLink>> loadLinks({bool compact = false, bool enableAutoLinkDetection = true}) =>
      basePage.loadLinks(compact: compact, enableAutoLinkDetection: enableAutoLinkDetection);

  @override
  Future<List<PdfPageImageObject>> loadImages() => basePage.loadImages();
}
