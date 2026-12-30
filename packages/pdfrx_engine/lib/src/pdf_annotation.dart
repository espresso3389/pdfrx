import 'dart:math';

import 'pdf_datetime.dart';
import 'pdf_point.dart';
import 'pdf_rect.dart';
import 'utils/list_equals.dart';

/// Standard PDF annotation subtypes (ISO 32000-1, Table 169).
enum PdfAnnotationSubtype {
  unknown,
  text,
  link,
  freeText,
  line,
  square,
  circle,
  polygon,
  polyLine,
  highlight,
  underline,
  squiggly,
  strikeOut,
  stamp,
  caret,
  ink,
  popup,
  fileAttachment,
  sound,
  movie,
  widget,
  screen,
  printerMark,
  trapNet,
  watermark,
  threeD,
  richMedia,
  xfaWidget,
  redact,
}

/// Text markup annotation subtypes.
enum PdfTextMarkupType { highlight, underline, squiggly, strikeOut }

/// Geometric shape annotation subtypes.
enum PdfShapeAnnotationType { square, circle }

/// Bit flags for PDF annotations (ISO 32000-1, Table 165).
abstract final class PdfAnnotationFlags {
  /// No flags set.
  static const none = 0;

  /// Do not display if the annotation does not belong to a standard type and no handler is available.
  static const invisible = 1 << 0;

  /// Do not display, print, or allow user interaction.
  static const hidden = 1 << 1;

  /// Print the annotation when the page is printed.
  static const print = 1 << 2;

  /// Do not scale the annotation's appearance to match page magnification.
  static const noZoom = 1 << 3;

  /// Do not rotate the annotation's appearance to match page rotation.
  static const noRotate = 1 << 4;

  /// Do not display on screen, though it may be printed if [print] is set.
  static const noView = 1 << 5;

  /// Do not allow the annotation to interact with the user.
  static const readOnly = 1 << 6;

  /// Do not allow the annotation to be deleted or its properties modified.
  static const locked = 1 << 7;

  /// Invert the interpretation of [noView] for certain events.
  static const toggleNoView = 1 << 8;

  /// Do not allow the contents of the annotation to be modified.
  static const lockedContents = 1 << 9;
}

/// Base class for PDF annotations on a page or attached to a link.
///
/// Use the concrete subclasses ([PdfTextMarkupAnnotation], [PdfTextAnnotation],
/// [PdfShapeAnnotation], [PdfInkAnnotation], or [PdfUnknownAnnotation]) to
/// represent specific PDF annotation subtypes, or call [PdfAnnotation.new] to
/// construct metadata-only annotation info.
sealed class PdfAnnotation {
  /// Creates a metadata-only [PdfAnnotation] (for example, attached to a link).
  const factory PdfAnnotation({
    String? title,
    String? content,
    String? subject,
    PdfDateTime? modificationDate,
    PdfDateTime? creationDate,
  }) = PdfUnknownAnnotation;

  const PdfAnnotation._({
    this.index,
    this.color,
    this.flags = PdfAnnotationFlags.print,
    this.title,
    this.content,
    this.subject,
    this.modificationDate,
    this.creationDate,
  });

  /// Zero-based annotation index on the page when loaded from a PDF, or `null` for an unsaved annotation.
  final int? index;

  /// Standard PDF annotation subtype.
  PdfAnnotationSubtype get subtype;

  /// Bounding rectangle in PDF page coordinates, or `null` for metadata-only instances.
  PdfRect? get rect;

  /// Annotation color in `0xAARRGGBB` format (PDF `/C` and `/CA`), or `null` if unset.
  final int? color;

  /// Annotation bit flags (PDF `/F`). See [PdfAnnotationFlags].
  final int flags;

  /// The author/creator of the annotation (PDF field: `T` - Title).
  final String? title;

  /// The content/text of the annotation (PDF field: `Contents`).
  final String? content;

  /// The subject of the annotation (PDF field: `Subj` - Subject).
  final String? subject;

  /// The modification date of the annotation (PDF field: `M` - ModificationDate).
  final PdfDateTime? modificationDate;

  /// The creation date of the annotation (PDF field: `CreationDate`).
  final PdfDateTime? creationDate;

  /// Returns true if all metadata fields ([title], [content], [subject], [modificationDate], [creationDate]) are null.
  bool get isEmpty =>
      title == null && content == null && subject == null && modificationDate == null && creationDate == null;

  /// Returns true if at least one metadata field is not null.
  bool get isNotEmpty => !isEmpty;

  bool _commonEquals(PdfAnnotation other) =>
      other.index == index &&
      other.subtype == subtype &&
      other.rect == rect &&
      other.color == color &&
      other.flags == flags &&
      other.title == title &&
      other.content == content &&
      other.subject == subject &&
      other.modificationDate == modificationDate &&
      other.creationDate == creationDate;

  int get _commonHashCode =>
      Object.hash(index, subtype, rect, color, flags, title, content, subject, modificationDate, creationDate);
}

/// Text markup annotation (`Highlight`, `Underline`, `Squiggly`, `StrikeOut`).
final class PdfTextMarkupAnnotation extends PdfAnnotation {
  /// Creates a text markup annotation spanning [rects] in PDF page coordinates.
  ///
  /// If [rect] is omitted, it is computed as the bounding box of [rects].
  PdfTextMarkupAnnotation({
    required this.markupType,
    required Iterable<PdfRect> rects,
    PdfRect? rect,
    super.index,
    super.color,
    super.flags = PdfAnnotationFlags.print,
    super.title,
    super.content,
    super.subject,
    super.modificationDate,
    super.creationDate,
  }) : rects = List<PdfRect>.unmodifiable(rects),
       rect = rect ?? _boundingRectOfRects(rects),
       super._();

  /// Specific text markup style.
  final PdfTextMarkupType markupType;

  /// Individual quad bounding rectangles in PDF page coordinates.
  final List<PdfRect> rects;

  @override
  final PdfRect rect;

  @override
  PdfAnnotationSubtype get subtype => switch (markupType) {
    PdfTextMarkupType.highlight => PdfAnnotationSubtype.highlight,
    PdfTextMarkupType.underline => PdfAnnotationSubtype.underline,
    PdfTextMarkupType.squiggly => PdfAnnotationSubtype.squiggly,
    PdfTextMarkupType.strikeOut => PdfAnnotationSubtype.strikeOut,
  };

  @override
  String toString() =>
      'PdfTextMarkupAnnotation(index: $index, markupType: $markupType, rect: $rect, rects: ${rects.length}, '
      'color: $color, content: $content)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfTextMarkupAnnotation &&
        _commonEquals(other) &&
        other.markupType == markupType &&
        listEquals(other.rects, rects);
  }

  @override
  int get hashCode => Object.hash(_commonHashCode, markupType, Object.hashAll(rects));
}

/// Sticky note (`Text`) annotation.
final class PdfTextAnnotation extends PdfAnnotation {
  /// Creates a sticky note (`Text`) annotation at [rect] in PDF page coordinates.
  const PdfTextAnnotation({
    required this.rect,
    this.iconName,
    super.index,
    super.color,
    super.flags = PdfAnnotationFlags.print,
    super.title,
    super.content,
    super.subject,
    super.modificationDate,
    super.creationDate,
  }) : super._();

  @override
  final PdfRect rect;

  /// Optional icon name (PDF `/Name`), such as `'Note'`, `'Comment'`, `'Key'`, `'Help'`, `'Insert'`.
  final String? iconName;

  @override
  PdfAnnotationSubtype get subtype => PdfAnnotationSubtype.text;

  @override
  String toString() =>
      'PdfTextAnnotation(index: $index, rect: $rect, iconName: $iconName, color: $color, content: $content)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfTextAnnotation && _commonEquals(other) && other.iconName == iconName;
  }

  @override
  int get hashCode => Object.hash(_commonHashCode, iconName);
}

/// Geometric shape (`Square` or `Circle`) annotation.
final class PdfShapeAnnotation extends PdfAnnotation {
  /// Creates a `Square` or `Circle` annotation bounded by [rect] in PDF page coordinates.
  const PdfShapeAnnotation({
    required this.shapeType,
    required this.rect,
    this.borderWidth = 1.0,
    this.interiorColor,
    super.index,
    super.color,
    super.flags = PdfAnnotationFlags.print,
    super.title,
    super.content,
    super.subject,
    super.modificationDate,
    super.creationDate,
  }) : super._();

  /// Whether this shape is a square (rectangle) or circle (oval).
  final PdfShapeAnnotationType shapeType;

  @override
  final PdfRect rect;

  /// Stroke border width in points (PDF `/BS` `/W`).
  final double borderWidth;

  /// Interior fill color in `0xAARRGGBB` format (PDF `/IC`), or `null` for no fill.
  ///
  /// Note that PDF markup annotations share a single opacity value (`/CA`) across
  /// stroke [color] and [interiorColor].
  final int? interiorColor;

  @override
  PdfAnnotationSubtype get subtype => switch (shapeType) {
    PdfShapeAnnotationType.square => PdfAnnotationSubtype.square,
    PdfShapeAnnotationType.circle => PdfAnnotationSubtype.circle,
  };

  @override
  String toString() =>
      'PdfShapeAnnotation(index: $index, shapeType: $shapeType, rect: $rect, borderWidth: $borderWidth, '
      'color: $color, interiorColor: $interiorColor)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfShapeAnnotation &&
        _commonEquals(other) &&
        other.shapeType == shapeType &&
        other.borderWidth == borderWidth &&
        other.interiorColor == interiorColor;
  }

  @override
  int get hashCode => Object.hash(_commonHashCode, shapeType, borderWidth, interiorColor);
}

/// Freehand ink (`Ink`) annotation composed of one or more strokes.
final class PdfInkAnnotation extends PdfAnnotation {
  /// Creates an ink annotation from [strokes] in PDF page coordinates.
  ///
  /// If [rect] is omitted, it is computed from [strokes] with padding for [borderWidth].
  PdfInkAnnotation({
    required Iterable<Iterable<PdfPoint>> strokes,
    this.borderWidth = 2.0,
    PdfRect? rect,
    super.index,
    super.color,
    super.flags = PdfAnnotationFlags.print,
    super.title,
    super.content,
    super.subject,
    super.modificationDate,
    super.creationDate,
  }) : strokes = List<List<PdfPoint>>.unmodifiable([for (final s in strokes) List<PdfPoint>.unmodifiable(s)]),
       rect = rect ?? _boundingRectOfStrokes(strokes, borderWidth),
       super._();

  /// List of freehand strokes, each represented as a list of points in PDF page coordinates.
  final List<List<PdfPoint>> strokes;

  /// Stroke width in points (PDF `/BS` `/W`).
  final double borderWidth;

  @override
  final PdfRect rect;

  @override
  PdfAnnotationSubtype get subtype => PdfAnnotationSubtype.ink;

  @override
  String toString() =>
      'PdfInkAnnotation(index: $index, rect: $rect, strokes: ${strokes.length}, borderWidth: $borderWidth, '
      'color: $color)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdfInkAnnotation || !_commonEquals(other) || other.borderWidth != borderWidth) return false;
    if (other.strokes.length != strokes.length) return false;
    for (var i = 0; i < strokes.length; i++) {
      if (!listEquals(other.strokes[i], strokes[i])) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(_commonHashCode, borderWidth, Object.hashAll([for (final s in strokes) Object.hashAll(s)]));
}

/// Annotation whose subtype is not yet modeled by a specialized [PdfAnnotation] subclass,
/// or a metadata-only annotation created via [PdfAnnotation.new].
final class PdfUnknownAnnotation extends PdfAnnotation {
  /// Creates a generic/unknown annotation representation.
  const PdfUnknownAnnotation({
    this.subtype = PdfAnnotationSubtype.unknown,
    this.rect,
    super.index,
    super.color,
    super.flags = PdfAnnotationFlags.none,
    super.title,
    super.content,
    super.subject,
    super.modificationDate,
    super.creationDate,
  }) : super._();

  @override
  final PdfAnnotationSubtype subtype;

  @override
  final PdfRect? rect;

  @override
  String toString() {
    if (rect == null && index == null && color == null && flags == PdfAnnotationFlags.none) {
      return 'PdfAnnotation{title: $title, content: $content, subject: $subject, '
          'modificationDate: $modificationDate, creationDate: $creationDate}';
    }
    return 'PdfUnknownAnnotation(index: $index, subtype: $subtype, rect: $rect, color: $color, content: $content)';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfUnknownAnnotation && _commonEquals(other);
  }

  @override
  int get hashCode => _commonHashCode;
}

PdfRect _boundingRectOfRects(Iterable<PdfRect> rects) {
  var minLeft = double.infinity;
  var maxTop = double.negativeInfinity;
  var maxRight = double.negativeInfinity;
  var minBottom = double.infinity;
  var hasAny = false;
  for (final r in rects) {
    final left = min(r.left, r.right);
    final right = max(r.left, r.right);
    final bottom = min(r.bottom, r.top);
    final top = max(r.bottom, r.top);
    if (left < minLeft) minLeft = left;
    if (top > maxTop) maxTop = top;
    if (right > maxRight) maxRight = right;
    if (bottom < minBottom) minBottom = bottom;
    hasAny = true;
  }
  return hasAny ? PdfRect(minLeft, maxTop, maxRight, minBottom) : PdfRect.empty;
}

PdfRect _boundingRectOfStrokes(Iterable<Iterable<PdfPoint>> strokes, double borderWidth) {
  var minX = double.infinity;
  var maxX = double.negativeInfinity;
  var minY = double.infinity;
  var maxY = double.negativeInfinity;
  var hasAny = false;
  for (final stroke in strokes) {
    for (final p in stroke) {
      if (p.x < minX) minX = p.x;
      if (p.x > maxX) maxX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.y > maxY) maxY = p.y;
      hasAny = true;
    }
  }
  if (!hasAny) return PdfRect.empty;
  final pad = max(borderWidth, 1.0);
  return PdfRect(minX - pad, maxY + pad, maxX + pad, minY - pad);
}
