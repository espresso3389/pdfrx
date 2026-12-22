// ignore_for_file: public_member_api_docs
part of '../pdf_viewer.dart';

class _PdfViewerTransformationController extends TransformationController {
  _PdfViewerTransformationController(this._state);

  final _PdfViewerState _state;

  @override
  set value(Matrix4 newValue) {
    super.value = _state._makeMatrixInSafeRange(newValue);
  }

  void setValueWithoutNormalization(Matrix4 newValue) {
    super.value = newValue;
  }

  bool _deferNotifications = false;
  bool _hasDeferredNotification = false;

  @override
  void notifyListeners() {
    if (_deferNotifications) {
      _hasDeferredNotification = true;
      return;
    }
    super.notifyListeners();
  }

  /// Runs [action] during layout: matrix changes take effect in the frame being built, and listeners (which may call
  /// `setState` on ancestors) are notified afterwards, outside the build phase.
  void runWithDeferredNotifications(VoidCallback action) {
    _deferNotifications = true;
    try {
      action();
    } finally {
      _deferNotifications = false;
    }
    if (!_hasDeferredNotification) return;
    _hasDeferredNotification = false;
    Future.microtask(() {
      if (_state.mounted) notifyListeners();
    });
  }
}

/// What selection part is moving by mouse-dragging/finger-panning.
enum _TextSelectionPart { none, free, a, b }

/// Whether a selection read was invalidated, skipped unavailable text, or read every selected page.
enum _SelectedTextVisitResult { invalid, incomplete, complete }

/// Represents a point (combination of page and character index) in the text selection.
/// It contains the [PdfPageText] and the index of the character in that text.
@immutable
class PdfTextSelectionPoint {
  const PdfTextSelectionPoint(this.text, this.index);

  /// The page text associated with this selection point.
  final PdfPageText text;

  /// The index of the character in the [text].
  ///
  /// Similar to [PdfPageText.getRangeFromAB], this index is inclusive; even for the end point of the selection.
  /// In other words, for the end of the selection, the index points to the last selected character.
  final int index;

  /// Whether the index is valid in the [text].
  bool get isValid => index >= 0 && index < text.charRects.length;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdfTextSelectionPoint) return false;
    return text == other.text && index == other.index;
  }

  bool operator <(PdfTextSelectionPoint other) {
    if (text.pageNumber != other.text.pageNumber) {
      return text.pageNumber < other.text.pageNumber;
    }
    return index < other.index;
  }

  bool operator >(PdfTextSelectionPoint other) => !(this <= other);

  bool operator <=(PdfTextSelectionPoint other) {
    if (text.pageNumber != other.text.pageNumber) {
      return text.pageNumber < other.text.pageNumber;
    }
    return index <= other.index;
  }

  bool operator >=(PdfTextSelectionPoint other) => !(this < other);

  @override
  int get hashCode => text.hashCode ^ index.hashCode;

  @override
  String toString() => '$PdfTextSelectionPoint(text: $text, index: $index)';
}

/// Represents a range of text selection between two points.
class PdfTextSelectionRange {
  /// Creates a [PdfTextSelectionRange] from two selection points.
  ///
  /// The points can be in any order; the constructor will ensure that [start] is less than or equal to [end].
  PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint a, PdfTextSelectionPoint b)
    : start = a <= b ? a : b,
      end = a <= b ? b : a;

  /// The start point of the text selection.
  final PdfTextSelectionPoint start;

  /// The end point of the text selection.
  ///
  /// Please note that the index of this point is inclusive; it points to the last selected character.
  final PdfTextSelectionPoint end;
}

/// Represents the anchor point of the text selection.
///
/// It contains the rectangle of the anchor point, the text direction, and the type of the anchor (A or B).
@immutable
class PdfTextSelectionAnchor {
  const PdfTextSelectionAnchor(this.rect, this.direction, this.type, this.page, this.index);

  /// The rectangle of the character, on which the anchor is associated to.
  ///
  /// This rectangle is in the document coordinates.
  final Rect rect;

  /// The text direction of the anchored character.
  final PdfTextDirection direction;

  /// The type of the anchor, either [PdfTextSelectionAnchorType.a] or [PdfTextSelectionAnchorType.b].
  final PdfTextSelectionAnchorType type;

  /// The page text on which the anchor is associated to.
  final PdfPageText page;

  /// The index of the character in [page].
  ///
  /// Please note that the index is always inclusive, even for the end anchor (B);
  ///
  /// When selecting `"Selection"` in `"This is a Selection."`, the index of the start anchor (A) is 10,
  /// and the index of the end anchor (B) is 19 (not 18).
  ///
  /// ```
  ///                                         A                               B
  /// 0   1   2   3   4   5   6   7   8   9   10  11  12  13  14  15  16  17  18  19
  /// +---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+
  /// | T | h | i | s |   | i | s |   | a |   | S | e | l | e | c | t | i | o | n | . |
  /// +---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+---+
  /// ```
  final int index;

  /// The point of the anchor in the document coordinates, which is an apex of [rect] depending on
  /// the [direction] and [type].
  Offset get anchorPoint {
    switch (direction) {
      case PdfTextDirection.ltr:
      case PdfTextDirection.unknown:
        return type == PdfTextSelectionAnchorType.a ? rect.topLeft : rect.bottomRight;
      case PdfTextDirection.rtl:
        return type == PdfTextSelectionAnchorType.a ? rect.topRight : rect.bottomLeft;
      case PdfTextDirection.vrtl:
        return type == PdfTextSelectionAnchorType.a ? rect.topRight : rect.bottomLeft;
    }
  }

  /// Copies the current instance with the given parameters.
  PdfTextSelectionAnchor copyWith({
    Rect? rect,
    PdfTextDirection? direction,
    PdfTextSelectionAnchorType? type,
    PdfPageText? page,
    int? index,
  }) {
    return PdfTextSelectionAnchor(
      rect ?? this.rect,
      direction ?? this.direction,
      type ?? this.type,
      page ?? this.page,
      index ?? this.index,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdfTextSelectionAnchor) return false;
    return rect == other.rect &&
        direction == other.direction &&
        type == other.type &&
        page == other.page &&
        index == other.index;
  }

  @override
  int get hashCode {
    return rect.hashCode ^ direction.hashCode ^ type.hashCode ^ page.hashCode ^ index.hashCode;
  }
}

/// Defines the type of the text selection anchor.
///
/// It can be either [a] or [b], which represents the start and end of the selection respectively.
enum PdfTextSelectionAnchorType { a, b }

String _fmtPageSize(PdfPage page) => '${page.width.toStringAsFixed(0)}x${page.height.toStringAsFixed(0)}';

/// The resolved page geometry produced by a [PdfPageLayoutStrategy].
class PdfPageLayout {
  PdfPageLayout({
    required this.pageLayouts,
    required this.documentSize,
    this.margin = 0.0,
    this.fitMode = PdfFitMode.none,
    this.primaryAxis,
    List<PdfPageRange>? spreads,
  }) : _spreads = spreads; // ignore: prefer_initializing_formals

  /// Page rectangles in document coordinates; index `i` is page `i + 1`.
  final List<Rect> pageLayouts;

  /// Overall document size in document coordinates.
  final Size documentSize;

  /// The margin around pages baked into this geometry, in document units.
  ///
  /// The viewer uses it for page navigation and fit-zoom, and passes it to the size delegate so
  /// its fit/min scale matches the geometry.
  final double margin;

  /// The [PdfFitMode] the geometry was produced with. Size delegates use it to floor the min scale
  /// (fit-width for `fill`/`cover`, fit-page for `fit`).
  final PdfFitMode fitMode;

  /// The axis pages are arranged and scrolled along, used for page turning ([PdfViewerParams.paging]).
  ///
  /// If null, it is inferred from [documentSize]: horizontal if the document is wider than tall,
  /// otherwise vertical. Layouts should set it when that guess can be wrong (e.g. a facing-pages
  /// layout of a short document).
  final Axis? primaryAxis;

  /// [primaryAxis], or the axis inferred from [documentSize] when it is null.
  Axis get effectivePrimaryAxis =>
      primaryAxis ?? (documentSize.width > documentSize.height ? Axis.horizontal : Axis.vertical);

  final List<PdfPageRange>? _spreads;

  /// The spreads (groups of pages shown side by side, such as facing pages), in order.
  ///
  /// If the layout did not specify them, consecutive pages whose rects overlap along
  /// [effectivePrimaryAxis] are grouped.
  late final List<PdfPageRange> spreads = _spreads ?? _calcSpreads();

  List<PdfPageRange> _calcSpreads() {
    final vertical = effectivePrimaryAxis == Axis.vertical;
    final result = <PdfPageRange>[];
    Rect? last;
    for (var i = 0; i < pageLayouts.length; i++) {
      final rect = pageLayouts[i];
      if (last != null &&
          (vertical
              ? rect.top < last.bottom && rect.bottom > last.top
              : rect.left < last.right && rect.right > last.left)) {
        result[result.length - 1] = PdfPageRange(result.last.firstPageNumber, i + 1);
        last = last.expandToInclude(rect);
        continue;
      }
      result.add(PdfPageRange.single(i + 1));
      last = rect;
    }
    return result;
  }

  /// Bounding rect of each spread in [spreads] (pages only, without [margin]).
  late final List<Rect> spreadBounds = [
    for (final spread in spreads)
      spread.pageNumbers.map((n) => pageLayouts[n - 1]).reduce((a, b) => a.expandToInclude(b)),
  ];

  /// The slot of each spread in [spreads]: the spread's area along [effectivePrimaryAxis] extended
  /// halfway into the gaps to its neighbors (and to the document edges), spanning the document on
  /// the cross axis. With [PdfViewerParams.paging], this is what the view shows at the home zoom.
  late final List<Rect> spreadSlots = _calcSpreadSlots();

  List<Rect> _calcSpreadSlots() {
    final vertical = effectivePrimaryAxis == Axis.vertical;
    final bounds = spreadBounds;
    final docEnd = vertical ? documentSize.height : documentSize.width;
    return [
      for (var i = 0; i < bounds.length; i++)
        () {
          final start = i == 0
              ? 0.0
              : ((vertical ? bounds[i - 1].bottom : bounds[i - 1].right) +
                        (vertical ? bounds[i].top : bounds[i].left)) /
                    2;
          final end = i == bounds.length - 1
              ? docEnd
              : ((vertical ? bounds[i].bottom : bounds[i].right) +
                        (vertical ? bounds[i + 1].top : bounds[i + 1].left)) /
                    2;
          return vertical
              ? Rect.fromLTRB(0, start, documentSize.width, end)
              : Rect.fromLTRB(start, 0, end, documentSize.height);
        }(),
    ];
  }

  /// Index into [spreads] of the spread that contains [pageNumber], or -1 if it is out of range.
  int spreadIndexOf(int pageNumber) {
    if (pageNumber < 1 || pageNumber > pageLayouts.length) return -1;
    final list = spreads;
    var lo = 0;
    var hi = list.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final range = list[mid];
      if (pageNumber < range.firstPageNumber) {
        hi = mid - 1;
      } else if (pageNumber > range.lastPageNumber) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return -1;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdfPageLayout) return false;
    return listEquals(pageLayouts, other.pageLayouts) &&
        documentSize == other.documentSize &&
        margin == other.margin &&
        fitMode == other.fitMode &&
        primaryAxis == other.primaryAxis &&
        listEquals(_spreads, other._spreads);
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(pageLayouts),
    documentSize,
    margin,
    fitMode,
    primaryAxis,
    _spreads == null ? null : Object.hashAll(_spreads),
  );
}

/// Represents the result of the hit test on the page.
class PdfPageHitTestResult {
  PdfPageHitTestResult({required this.page, required this.offset});

  /// The page that was hit.
  final PdfPage page;

  /// The offset in the PDF page coordinates; the origin is at the bottom-left corner.
  final PdfPoint offset;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;

    return other is PdfPageHitTestResult && other.page == page && other.offset == offset;
  }

  @override
  int get hashCode => page.hashCode ^ offset.hashCode;
}

/// [PdfViewerController.calcFitZoomMatrices] returns the list of this class.
@immutable
class PdfPageFitInfo {
  const PdfPageFitInfo({required this.pageNumber, required this.matrix, required this.visibleAreaRatio});

  /// The page number of the target page.
  final int pageNumber;

  /// The matrix to fit the page horizontally into the view.
  final Matrix4 matrix;

  /// The ratio of the visible area of the page. 1 means the whole page is visible inside the view.
  final double visibleAreaRatio;

  @override
  String toString() => 'PdfPageFitInfo(pageNumber=$pageNumber, visibleAreaRatio=$visibleAreaRatio, matrix=$matrix)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;

    return other is PdfPageFitInfo &&
        other.pageNumber == pageNumber &&
        other.matrix == matrix &&
        other.visibleAreaRatio == visibleAreaRatio;
  }

  @override
  int get hashCode => pageNumber.hashCode ^ matrix.hashCode ^ visibleAreaRatio.hashCode;
}

extension PdfMatrix4Ext on Matrix4 {
  /// Zoom ratio of the matrix.
  double get zoom => storage[0];

  /// X position of the matrix.
  double get xZoomed => storage[12];

  /// X position of the matrix.
  set xZoomed(double value) => storage[12] = value;

  /// Y position of the matrix.
  double get yZoomed => storage[13];

  /// Y position of the matrix.
  set yZoomed(double value) => storage[13] = value;

  double get x => xZoomed / zoom;

  set x(double value) => xZoomed = value * zoom;

  double get y => yZoomed / zoom;

  set y(double value) => yZoomed = value * zoom;

  /// Calculate the position of the matrix based on the specified view size.
  ///
  /// Because [Matrix4] does not have the information of the view size,
  /// this function calculates the position based on the specified view size.
  Offset calcPosition(Size viewSize) => Offset((viewSize.width / 2 - xZoomed), (viewSize.height / 2 - yZoomed)) / zoom;

  /// Calculate the visible rectangle based on the specified view size.
  ///
  /// [margin] adds extra margin to the area.
  /// Because [Matrix4] does not have the information of the view size,
  /// this function calculates the visible rectangle based on the specified view size.
  Rect calcVisibleRect(Size viewSize, {double margin = 0}) => Rect.fromCenter(
    center: calcPosition(viewSize),
    width: (viewSize.width - margin * 2) / zoom,
    height: (viewSize.height - margin * 2) / zoom,
  );

  Offset transformOffset(Offset xy) {
    final x = xy.dx;
    final y = xy.dy;
    final w = x * storage[3] + y * storage[7] + storage[15];
    return Offset(
      (x * storage[0] + y * storage[4] + storage[12]) / w,
      (x * storage[1] + y * storage[5] + storage[13]) / w,
    );
  }
}

extension RectExt on Rect {
  Rect operator *(double operand) => Rect.fromLTRB(left * operand, top * operand, right * operand, bottom * operand);

  Rect operator /(double operand) => Rect.fromLTRB(left / operand, top / operand, right / operand, bottom / operand);

  bool containsRect(Rect other) => contains(other.topLeft) && contains(other.bottomRight);

  Rect inflateHV({required double horizontal, required double vertical}) =>
      Rect.fromLTRB(left - horizontal, top - vertical, right + horizontal, bottom + vertical);
}
