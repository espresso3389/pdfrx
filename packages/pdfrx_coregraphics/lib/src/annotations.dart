part of '../pdfrx_coregraphics.dart';

void _validateEditableCoreGraphicsAnnotation(PdfAnnotation annotation) {
  if (annotation.subject != null || annotation.creationDate != null) {
    throw UnsupportedError(
      'PDFKit does not preserve subject or creationDate when saving.',
    );
  }
  final colors = [
    annotation.color,
    if (annotation is PdfShapeAnnotation) annotation.interiorColor,
    if (annotation is PdfFreeTextAnnotation) ...[
      annotation.interiorColor,
      annotation.textColor,
    ],
  ];
  if (colors.any((color) => color != null && (color >> 24) & 255 != 255)) {
    throw UnsupportedError(
      'PDFKit does not preserve annotation color opacity when saving.',
    );
  }
  switch (annotation) {
    case PdfTextMarkupAnnotation():
      if (annotation.markupType == PdfTextMarkupType.squiggly) {
        throw UnsupportedError(
          'PDFKit cannot preserve Squiggly annotation geometry when saving.',
        );
      }
      if (annotation.rects.isEmpty) {
        throw ArgumentError.value(
          annotation.rects,
          'annotation.rects',
          'Must contain at least one rectangle.',
        );
      }
    case PdfInkAnnotation():
      if (annotation.strokes.isEmpty ||
          annotation.strokes.any((s) => s.isEmpty)) {
        throw ArgumentError.value(
          annotation.strokes,
          'annotation.strokes',
          'Must contain at least one non-empty stroke.',
        );
      }
    case PdfFreeTextAnnotation():
      if (!annotation.fontSize.isFinite || annotation.fontSize <= 0) {
        throw ArgumentError.value(
          annotation.fontSize,
          'annotation.fontSize',
          'Font size must be positive and finite.',
        );
      }
      if (!annotation.borderWidth.isFinite || annotation.borderWidth < 0) {
        throw ArgumentError.value(
          annotation.borderWidth,
          'annotation.borderWidth',
          'Border width must be non-negative and finite.',
        );
      }
    case PdfTextAnnotation():
    case PdfShapeAnnotation():
      break;
    case PdfUnknownAnnotation():
      throw UnsupportedError(
        'Annotation subtype ${annotation.subtype.name} is not supported for editing.',
      );
  }
}

Map<String, Object?> _annotationToCoreGraphicsMap(PdfAnnotation annotation) {
  final rect = annotation.rect!;
  final modificationMilliseconds = annotation.modificationDate
      ?.toDateTime()
      .millisecondsSinceEpoch;
  final map = <String, Object?>{
    'subtype': annotation.subtype.name,
    'rect': [rect.left, rect.top, rect.right, rect.bottom],
    'name': annotation.name,
    'color': annotation.color,
    'flags': annotation.flags,
    'title': annotation.title,
    'content': annotation.content,
    'subject': annotation.subject,
    'modificationDate': annotation.modificationDate?.pdfDateString,
    'modificationDateSeconds': modificationMilliseconds == null
        ? null
        : modificationMilliseconds / 1000,
    'creationDate': annotation.creationDate?.pdfDateString,
  };
  switch (annotation) {
    case PdfTextMarkupAnnotation():
      map['rects'] = [
        for (final r in annotation.rects) [r.left, r.top, r.right, r.bottom],
      ];
    case PdfTextAnnotation():
      map['iconName'] = annotation.iconName;
    case PdfFreeTextAnnotation():
      map['textColor'] = annotation.textColor;
      map['interiorColor'] = annotation.interiorColor;
      map['borderWidth'] = annotation.borderWidth;
      map['fontSize'] = annotation.fontSize;
      map['fontFace'] = annotation.fontFace;
      map['textAlign'] = annotation.textAlign.name;
      map['textVerticalAlign'] = annotation.textVerticalAlign.name;
    case PdfShapeAnnotation():
      map['borderWidth'] = annotation.borderWidth;
      map['interiorColor'] = annotation.interiorColor;
    case PdfInkAnnotation():
      map['borderWidth'] = annotation.borderWidth;
      map['strokes'] = [
        for (final stroke in annotation.strokes)
          [
            for (final p in stroke) [p.x, p.y],
          ],
      ];
    case PdfUnknownAnnotation():
      throw UnsupportedError(
        'Annotation subtype ${annotation.subtype.name} is not supported for editing.',
      );
  }
  return map;
}

PdfAnnotation _annotationFromCoreGraphicsMap(Map<Object?, dynamic> raw) {
  final index = (raw['index'] as num).toInt();
  final name = raw['name'] as String?;
  final subtype = PdfAnnotationSubtype.values.firstWhere(
    (s) => s.name == raw['subtype'],
    orElse: () => PdfAnnotationSubtype.unknown,
  );
  final rawRect = raw['rect'] as List?;
  final rect = rawRect == null
      ? null
      : PdfRect(
          (rawRect[0] as num).toDouble(),
          (rawRect[1] as num).toDouble(),
          (rawRect[2] as num).toDouble(),
          (rawRect[3] as num).toDouble(),
        );
  final color = (raw['color'] as num?)?.toInt();
  final flags = (raw['flags'] as num?)?.toInt() ?? PdfAnnotationFlags.none;
  final title = raw['title'] as String?;
  final content = raw['content'] as String?;
  final subject = raw['subject'] as String?;
  final modificationDate = PdfDateTime.fromPdfDateString(
    raw['modificationDate'] as String?,
  );
  final creationDate = PdfDateTime.fromPdfDateString(
    raw['creationDate'] as String?,
  );

  switch (subtype) {
    case PdfAnnotationSubtype.highlight:
    case PdfAnnotationSubtype.underline:
    case PdfAnnotationSubtype.squiggly:
    case PdfAnnotationSubtype.strikeOut:
      final markupType = switch (subtype) {
        PdfAnnotationSubtype.highlight => PdfTextMarkupType.highlight,
        PdfAnnotationSubtype.underline => PdfTextMarkupType.underline,
        PdfAnnotationSubtype.squiggly => PdfTextMarkupType.squiggly,
        PdfAnnotationSubtype.strikeOut => PdfTextMarkupType.strikeOut,
        _ => throw StateError('Unreachable'),
      };
      final rawRects = (raw['rects'] as List?) ?? const [];
      final rects = [
        for (final item in rawRects)
          PdfRect(
            ((item as List)[0] as num).toDouble(),
            (item[1] as num).toDouble(),
            (item[2] as num).toDouble(),
            (item[3] as num).toDouble(),
          ),
      ];
      return PdfTextMarkupAnnotation(
        index: index,
        name: name,
        markupType: markupType,
        rects: rects,
        rect: rect ?? PdfRect.empty,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.text:
      return PdfTextAnnotation(
        index: index,
        name: name,
        rect: rect ?? PdfRect.empty,
        iconName: raw['iconName'] as String?,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.freeText:
      final textAlign = switch (raw['textAlign'] as String?) {
        'center' => PdfTextAlignment.center,
        'right' => PdfTextAlignment.right,
        _ => PdfTextAlignment.left,
      };
      final textVerticalAlign = switch (raw['textVerticalAlign'] as String?) {
        'middle' => PdfTextVerticalAlignment.middle,
        'bottom' => PdfTextVerticalAlignment.bottom,
        _ => PdfTextVerticalAlignment.top,
      };
      return PdfFreeTextAnnotation(
        index: index,
        name: name,
        rect: rect ?? PdfRect.empty,
        textColor: (raw['textColor'] as num?)?.toInt(),
        interiorColor: (raw['interiorColor'] as num?)?.toInt(),
        borderWidth: (raw['borderWidth'] as num?)?.toDouble() ?? 0.0,
        fontSize: (raw['fontSize'] as num?)?.toDouble() ?? 12.0,
        fontFace: raw['fontFace'] as String?,
        textAlign: textAlign,
        textVerticalAlign: textVerticalAlign,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.square:
    case PdfAnnotationSubtype.circle:
      return PdfShapeAnnotation(
        index: index,
        name: name,
        shapeType: subtype == PdfAnnotationSubtype.square
            ? PdfShapeAnnotationType.square
            : PdfShapeAnnotationType.circle,
        rect: rect ?? PdfRect.empty,
        borderWidth: (raw['borderWidth'] as num?)?.toDouble() ?? 1.0,
        interiorColor: (raw['interiorColor'] as num?)?.toInt(),
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.ink:
      final rawStrokes = (raw['strokes'] as List?) ?? const [];
      final strokes = [
        for (final stroke in rawStrokes)
          [
            for (final pt in stroke as List)
              PdfPoint(
                ((pt as List)[0] as num).toDouble(),
                (pt[1] as num).toDouble(),
              ),
          ],
      ];
      return PdfInkAnnotation(
        index: index,
        name: name,
        strokes: strokes,
        borderWidth: (raw['borderWidth'] as num?)?.toDouble() ?? 1.0,
        rect: rect ?? PdfRect.empty,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    default:
      return PdfUnknownAnnotation(
        index: index,
        name: name,
        subtype: subtype,
        rect: rect,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );
  }
}
