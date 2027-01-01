import 'dart:math';
import 'dart:typed_data';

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

/// Horizontal text alignment for [PdfFreeTextAnnotation].
enum PdfTextAlignment { left, center, right }

/// Vertical text alignment for [PdfFreeTextAnnotation].
enum PdfTextVerticalAlignment { top, middle, bottom }

/// RGBA8888 bitmap image used for a rasterized glyph or emoji run in a [PdfFreeTextAnnotation].
final class PdfFreeTextRunImage {
  /// Creates an RGBA8888 image for a [PdfFreeTextRun].
  PdfFreeTextRunImage({
    required this.width,
    required this.height,
    required this.scale,
    required Uint8List pixels,
    this.advance,
  }) : pixels = Uint8List.fromList(pixels).asUnmodifiableView() {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Image width and height must be positive.');
    }
    if (!scale.isFinite || scale <= 0) {
      throw ArgumentError.value(scale, 'scale', 'Scale must be a positive finite number.');
    }
    if (pixels.length < width * height * 4) {
      throw ArgumentError('RGBA pixel buffer length (${pixels.length}) is smaller than width * height * 4.');
    }
    if (advance != null && (!advance!.isFinite || advance! < 0)) {
      throw ArgumentError.value(advance, 'advance', 'Advance must be a non-negative finite number.');
    }
  }

  /// Image width in pixels.
  final int width;

  /// Image height in pixels.
  final int height;

  /// Raster scale in pixels per PDF point.
  final double scale;

  /// Unmodifiable RGBA8888 pixel buffer (`width * height * 4` bytes).
  final Uint8List pixels;

  /// Optional logical horizontal advance in PDF points. Defaults to `width / scale`.
  final double? advance;

  /// Effective logical advance in PDF points.
  double get effectiveAdvance => advance ?? (width / scale);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdfFreeTextRunImage ||
        other.width != width ||
        other.height != height ||
        other.scale != scale ||
        other.advance != advance ||
        other.pixels.length != pixels.length) {
      return false;
    }
    for (var i = 0; i < pixels.length; i++) {
      if (other.pixels[i] != pixels[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(width, height, scale, advance, pixels.length, Object.hashAll(pixels));
}

/// A single positioned text or image run within a line of a [PdfFreeTextAnnotation] appearance.
final class PdfFreeTextRun {
  /// Creates a FreeText appearance run.
  const PdfFreeTextRun({required this.text, this.x = 0.0, this.fontFace, this.image});

  /// Text content of this run.
  final String text;

  /// Horizontal offset in PDF points from the left text origin of the annotation box.
  final double x;

  /// Optional registered font face name to embed for this run.
  ///
  /// When `null`, the backend falls back to a default font.
  final String? fontFace;

  /// Optional RGBA image used instead of a font glyph (for example, color emoji).
  final PdfFreeTextRunImage? image;

  @override
  String toString() => 'PdfFreeTextRun(text: "$text", x: $x, fontFace: $fontFace, hasImage: ${image != null})';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfFreeTextRun &&
        other.text == text &&
        other.x == x &&
        other.fontFace == fontFace &&
        other.image == image;
  }

  @override
  int get hashCode => Object.hash(text, x, fontFace, image);
}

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
/// [PdfFreeTextAnnotation], [PdfShapeAnnotation], [PdfInkAnnotation], or
/// [PdfUnknownAnnotation]) to represent specific PDF annotation subtypes, or
/// call [PdfAnnotation.new] to construct metadata-only annotation info.
sealed class PdfAnnotation {
  /// Creates a metadata-only [PdfAnnotation] (for example, attached to a link).
  const factory PdfAnnotation({
    String? name,
    String? title,
    String? content,
    String? subject,
    PdfDateTime? modificationDate,
    PdfDateTime? creationDate,
  }) = PdfUnknownAnnotation;

  const PdfAnnotation._({
    this.index,
    this.name,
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

  /// Unique annotation name (PDF field: `NM` - Name), identifying the annotation across edits and reloads.
  final String? name;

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
      other.name == name &&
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
      Object.hash(index, name, subtype, rect, color, flags, title, content, subject, modificationDate, creationDate);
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
    super.name,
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
    super.name,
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

/// Free text (`FreeText`) annotation rendered directly on the page.
///
/// For multilingual text, custom embedded fonts, word wrapping, or color emoji
/// image runs, pass the annotation through `prepareFreeTextAppearance` before
/// calling `addAnnotation` or `updateAnnotation`.
final class PdfFreeTextAnnotation extends PdfAnnotation {
  /// Creates a `FreeText` annotation bounded by [rect] in PDF page coordinates.
  PdfFreeTextAnnotation({
    required this.rect,
    this.textColor,
    this.interiorColor,
    this.borderWidth = 0.0,
    this.fontSize = 12.0,
    this.fontFace,
    this.textAlign = PdfTextAlignment.left,
    this.textVerticalAlign = PdfTextVerticalAlignment.top,
    Iterable<Iterable<PdfFreeTextRun>>? appearanceRuns,
    super.index,
    super.name,
    super.color,
    super.flags = PdfAnnotationFlags.print,
    super.title,
    super.content,
    super.subject,
    super.modificationDate,
    super.creationDate,
  }) : appearanceRuns = appearanceRuns == null
           ? null
           : List<List<PdfFreeTextRun>>.unmodifiable([
               for (final line in appearanceRuns) List<PdfFreeTextRun>.unmodifiable(line),
             ]),
       super._();

  @override
  final PdfRect rect;

  /// Text glyph color in `0xAARRGGBB` format, or `null` for opaque black (`0xFF000000`).
  final int? textColor;

  /// Background fill color in `0xAARRGGBB` format, or `null` for a transparent background.
  final int? interiorColor;

  /// Border stroke width in points. Defaults to `0.0` (no border).
  final double borderWidth;

  /// Font size in points. Defaults to `12.0`.
  final double fontSize;

  /// Primary font face name registered with `Pdfrx.entries.addFontData` / `addFontFile`,
  /// or `null` to use the backend's default font.
  final String? fontFace;

  /// Horizontal text alignment within [rect]. Defaults to [PdfTextAlignment.left].
  final PdfTextAlignment textAlign;

  /// Vertical text alignment within [rect]. Defaults to [PdfTextVerticalAlignment.top].
  final PdfTextVerticalAlignment textVerticalAlign;

  /// Optional pre-laid-out lines of positioned text/image runs.
  ///
  /// Typically populated by `prepareFreeTextAppearance`. Each inner list represents
  /// one visual line; an empty inner list represents a blank line.
  final List<List<PdfFreeTextRun>>? appearanceRuns;

  @override
  PdfAnnotationSubtype get subtype => PdfAnnotationSubtype.freeText;

  /// Returns a copy of this annotation with selected fields replaced.
  PdfFreeTextAnnotation copyWith({
    PdfRect? rect,
    Object? textColor = _unset,
    Object? interiorColor = _unset,
    double? borderWidth,
    double? fontSize,
    Object? fontFace = _unset,
    PdfTextAlignment? textAlign,
    PdfTextVerticalAlignment? textVerticalAlign,
    Object? appearanceRuns = _unset,
    Object? index = _unset,
    Object? name = _unset,
    Object? color = _unset,
    int? flags,
    Object? title = _unset,
    Object? content = _unset,
    Object? subject = _unset,
    Object? modificationDate = _unset,
    Object? creationDate = _unset,
  }) => PdfFreeTextAnnotation(
    rect: rect ?? this.rect,
    textColor: identical(textColor, _unset) ? this.textColor : textColor as int?,
    interiorColor: identical(interiorColor, _unset) ? this.interiorColor : interiorColor as int?,
    borderWidth: borderWidth ?? this.borderWidth,
    fontSize: fontSize ?? this.fontSize,
    fontFace: identical(fontFace, _unset) ? this.fontFace : fontFace as String?,
    textAlign: textAlign ?? this.textAlign,
    textVerticalAlign: textVerticalAlign ?? this.textVerticalAlign,
    appearanceRuns: identical(appearanceRuns, _unset)
        ? this.appearanceRuns
        : appearanceRuns as Iterable<Iterable<PdfFreeTextRun>>?,
    index: identical(index, _unset) ? this.index : index as int?,
    name: identical(name, _unset) ? this.name : name as String?,
    color: identical(color, _unset) ? this.color : color as int?,
    flags: flags ?? this.flags,
    title: identical(title, _unset) ? this.title : title as String?,
    content: identical(content, _unset) ? this.content : content as String?,
    subject: identical(subject, _unset) ? this.subject : subject as String?,
    modificationDate: identical(modificationDate, _unset) ? this.modificationDate : modificationDate as PdfDateTime?,
    creationDate: identical(creationDate, _unset) ? this.creationDate : creationDate as PdfDateTime?,
  );

  @override
  String toString() =>
      'PdfFreeTextAnnotation(index: $index, rect: $rect, fontSize: $fontSize, fontFace: $fontFace, '
      'textColor: $textColor, interiorColor: $interiorColor, content: $content)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdfFreeTextAnnotation ||
        !_commonEquals(other) ||
        other.textColor != textColor ||
        other.interiorColor != interiorColor ||
        other.borderWidth != borderWidth ||
        other.fontSize != fontSize ||
        other.fontFace != fontFace ||
        other.textAlign != textAlign ||
        other.textVerticalAlign != textVerticalAlign) {
      return false;
    }
    final a = appearanceRuns;
    final b = other.appearanceRuns;
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!listEquals(a[i], b[i])) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    _commonHashCode,
    textColor,
    interiorColor,
    borderWidth,
    fontSize,
    fontFace,
    textAlign,
    textVerticalAlign,
    appearanceRuns == null ? null : Object.hashAll([for (final line in appearanceRuns!) Object.hashAll(line)]),
  );
}

const _unset = Object();

/// Geometric shape (`Square` or `Circle`) annotation.
final class PdfShapeAnnotation extends PdfAnnotation {
  /// Creates a `Square` or `Circle` annotation bounded by [rect] in PDF page coordinates.
  const PdfShapeAnnotation({
    required this.shapeType,
    required this.rect,
    this.borderWidth = 1.0,
    this.interiorColor,
    super.index,
    super.name,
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
    super.name,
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
    super.name,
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
    if (rect == null && index == null && name == null && color == null && flags == PdfAnnotationFlags.none) {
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
