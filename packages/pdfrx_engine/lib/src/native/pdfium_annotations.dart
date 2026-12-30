part of 'pdfrx_pdfium.dart';

/// Maps a PDFium `FPDF_ANNOT_*` constant to [PdfAnnotationSubtype].
PdfAnnotationSubtype _subtypeFromPdfium(int subtype) => switch (subtype) {
  pdfium_bindings.FPDF_ANNOT_TEXT => PdfAnnotationSubtype.text,
  pdfium_bindings.FPDF_ANNOT_LINK => PdfAnnotationSubtype.link,
  pdfium_bindings.FPDF_ANNOT_FREETEXT => PdfAnnotationSubtype.freeText,
  pdfium_bindings.FPDF_ANNOT_LINE => PdfAnnotationSubtype.line,
  pdfium_bindings.FPDF_ANNOT_SQUARE => PdfAnnotationSubtype.square,
  pdfium_bindings.FPDF_ANNOT_CIRCLE => PdfAnnotationSubtype.circle,
  pdfium_bindings.FPDF_ANNOT_POLYGON => PdfAnnotationSubtype.polygon,
  pdfium_bindings.FPDF_ANNOT_POLYLINE => PdfAnnotationSubtype.polyLine,
  pdfium_bindings.FPDF_ANNOT_HIGHLIGHT => PdfAnnotationSubtype.highlight,
  pdfium_bindings.FPDF_ANNOT_UNDERLINE => PdfAnnotationSubtype.underline,
  pdfium_bindings.FPDF_ANNOT_SQUIGGLY => PdfAnnotationSubtype.squiggly,
  pdfium_bindings.FPDF_ANNOT_STRIKEOUT => PdfAnnotationSubtype.strikeOut,
  pdfium_bindings.FPDF_ANNOT_STAMP => PdfAnnotationSubtype.stamp,
  pdfium_bindings.FPDF_ANNOT_CARET => PdfAnnotationSubtype.caret,
  pdfium_bindings.FPDF_ANNOT_INK => PdfAnnotationSubtype.ink,
  pdfium_bindings.FPDF_ANNOT_POPUP => PdfAnnotationSubtype.popup,
  pdfium_bindings.FPDF_ANNOT_FILEATTACHMENT => PdfAnnotationSubtype.fileAttachment,
  pdfium_bindings.FPDF_ANNOT_SOUND => PdfAnnotationSubtype.sound,
  pdfium_bindings.FPDF_ANNOT_MOVIE => PdfAnnotationSubtype.movie,
  pdfium_bindings.FPDF_ANNOT_WIDGET => PdfAnnotationSubtype.widget,
  pdfium_bindings.FPDF_ANNOT_SCREEN => PdfAnnotationSubtype.screen,
  pdfium_bindings.FPDF_ANNOT_PRINTERMARK => PdfAnnotationSubtype.printerMark,
  pdfium_bindings.FPDF_ANNOT_TRAPNET => PdfAnnotationSubtype.trapNet,
  pdfium_bindings.FPDF_ANNOT_WATERMARK => PdfAnnotationSubtype.watermark,
  pdfium_bindings.FPDF_ANNOT_THREED => PdfAnnotationSubtype.threeD,
  pdfium_bindings.FPDF_ANNOT_RICHMEDIA => PdfAnnotationSubtype.richMedia,
  pdfium_bindings.FPDF_ANNOT_XFAWIDGET => PdfAnnotationSubtype.xfaWidget,
  pdfium_bindings.FPDF_ANNOT_REDACT => PdfAnnotationSubtype.redact,
  _ => PdfAnnotationSubtype.unknown,
};

/// Maps a supported editable [PdfAnnotationSubtype] to its PDFium `FPDF_ANNOT_*` constant.
int _subtypeToPdfium(PdfAnnotationSubtype subtype) => switch (subtype) {
  PdfAnnotationSubtype.text => pdfium_bindings.FPDF_ANNOT_TEXT,
  PdfAnnotationSubtype.square => pdfium_bindings.FPDF_ANNOT_SQUARE,
  PdfAnnotationSubtype.circle => pdfium_bindings.FPDF_ANNOT_CIRCLE,
  PdfAnnotationSubtype.highlight => pdfium_bindings.FPDF_ANNOT_HIGHLIGHT,
  PdfAnnotationSubtype.underline => pdfium_bindings.FPDF_ANNOT_UNDERLINE,
  PdfAnnotationSubtype.squiggly => pdfium_bindings.FPDF_ANNOT_SQUIGGLY,
  PdfAnnotationSubtype.strikeOut => pdfium_bindings.FPDF_ANNOT_STRIKEOUT,
  PdfAnnotationSubtype.ink => pdfium_bindings.FPDF_ANNOT_INK,
  _ => throw UnsupportedError('Annotation subtype ${subtype.name} is not supported for editing.'),
};

int? _readAnnotColor(
  pdfium_bindings.FPDF_ANNOTATION annot,
  pdfium_bindings.FPDFANNOT_COLORTYPE colorType,
  Arena arena,
) {
  final key = colorType == pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor ? 'IC' : 'C';
  if (pdfium.FPDFAnnot_HasKey(annot, key.toNativeUtf8(allocator: arena).cast<Char>()) == 0) {
    return null;
  }
  final r = arena<UnsignedInt>();
  final g = arena<UnsignedInt>();
  final b = arena<UnsignedInt>();
  final a = arena<UnsignedInt>();
  if (pdfium.FPDFAnnot_GetColor(annot, colorType, r, g, b, a) == 0) return null;
  return ((a.value & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
}

void _writeAnnotColor(pdfium_bindings.FPDF_ANNOTATION annot, pdfium_bindings.FPDFANNOT_COLORTYPE colorType, int color) {
  pdfium.FPDFAnnot_SetColor(
    annot,
    colorType,
    (color >>> 16) & 0xFF,
    (color >>> 8) & 0xFF,
    color & 0xFF,
    (color >>> 24) & 0xFF,
  );
}

void _writeAnnotStringField(
  pdfium_bindings.FPDF_ANNOTATION annot,
  String key,
  String? value,
  Arena arena, {
  required bool clearIfNull,
}) {
  final keyPtr = key.toNativeUtf8(allocator: arena).cast<Char>();
  if (value != null) {
    pdfium.FPDFAnnot_SetStringValue(annot, keyPtr, value.toNativeUtf16(allocator: arena).cast<UnsignedShort>());
  } else if (clearIfNull && pdfium.FPDFAnnot_HasKey(annot, keyPtr) != 0) {
    pdfium.FPDFAnnot_SetStringValue(annot, keyPtr, ''.toNativeUtf16(allocator: arena).cast<UnsignedShort>());
  }
}

PdfRect _normalizePdfRect(PdfRect r) =>
    PdfRect(min(r.left, r.right), max(r.bottom, r.top), max(r.left, r.right), min(r.bottom, r.top));

PdfAnnotation _readAnnotation(
  pdfium_bindings.FPDF_ANNOTATION annot,
  int index,
  double bbLeft,
  double bbBottom,
  Arena arena,
) {
  final rawSubtype = pdfium.FPDFAnnot_GetSubtype(annot);
  final subtype = _subtypeFromPdfium(rawSubtype);
  final rectPtr = arena<pdfium_bindings.FS_RECTF>();
  final hasRect = pdfium.FPDFAnnot_GetRect(annot, rectPtr) != 0;
  final rect = hasRect
      ? PdfRect(
          rectPtr.ref.left - bbLeft,
          max(rectPtr.ref.top, rectPtr.ref.bottom) - bbBottom,
          rectPtr.ref.right - bbLeft,
          min(rectPtr.ref.top, rectPtr.ref.bottom) - bbBottom,
        )
      : PdfRect.empty;

  final color = _readAnnotColor(annot, pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color, arena);
  final flags = pdfium.FPDFAnnot_GetFlags(annot);
  final title = _PdfPagePdfium._getAnnotField('T', annot, arena);
  final content = _PdfPagePdfium._getAnnotField('Contents', annot, arena);
  final subject = _PdfPagePdfium._getAnnotField('Subj', annot, arena);
  final modDate = PdfDateTime.fromPdfDateString(_PdfPagePdfium._getAnnotField('M', annot, arena));
  final creationDate = PdfDateTime.fromPdfDateString(_PdfPagePdfium._getAnnotField('CreationDate', annot, arena));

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
        _ => unreachable(),
      };
      final quadRects = <PdfRect>[];
      if (pdfium.FPDFAnnot_HasAttachmentPoints(annot) != 0) {
        final qCount = pdfium.FPDFAnnot_CountAttachmentPoints(annot);
        final quadPtr = arena<pdfium_bindings.FS_QUADPOINTSF>();
        for (var q = 0; q < qCount; q++) {
          if (pdfium.FPDFAnnot_GetAttachmentPoints(annot, q, quadPtr) != 0) {
            final qr = quadPtr.ref;
            final minX = min(min(qr.x1, qr.x2), min(qr.x3, qr.x4));
            final maxX = max(max(qr.x1, qr.x2), max(qr.x3, qr.x4));
            final minY = min(min(qr.y1, qr.y2), min(qr.y3, qr.y4));
            final maxY = max(max(qr.y1, qr.y2), max(qr.y3, qr.y4));
            quadRects.add(PdfRect(minX - bbLeft, maxY - bbBottom, maxX - bbLeft, minY - bbBottom));
          }
        }
      }
      return PdfTextMarkupAnnotation(
        index: index,
        markupType: markupType,
        rects: quadRects,
        rect: rect,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.text:
      final iconName = _PdfPagePdfium._getAnnotField('Name', annot, arena);
      return PdfTextAnnotation(
        index: index,
        rect: rect,
        iconName: iconName,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.square:
    case PdfAnnotationSubtype.circle:
      final hr = arena<Float>();
      final vr = arena<Float>();
      final bw = arena<Float>();
      final borderWidth = pdfium.FPDFAnnot_GetBorder(annot, hr, vr, bw) != 0 ? bw.value.toDouble() : 1.0;
      final interiorColor = _readAnnotColor(
        annot,
        pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor,
        arena,
      );
      return PdfShapeAnnotation(
        index: index,
        shapeType: subtype == PdfAnnotationSubtype.square
            ? PdfShapeAnnotationType.square
            : PdfShapeAnnotationType.circle,
        rect: rect,
        borderWidth: borderWidth,
        interiorColor: interiorColor,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.ink:
      final hr = arena<Float>();
      final vr = arena<Float>();
      final bw = arena<Float>();
      final borderWidth = pdfium.FPDFAnnot_GetBorder(annot, hr, vr, bw) != 0 ? bw.value.toDouble() : 1.0;
      final strokeCount = pdfium.FPDFAnnot_GetInkListCount(annot);
      final strokes = <List<PdfPoint>>[];
      for (var s = 0; s < strokeCount; s++) {
        final ptCount = pdfium.FPDFAnnot_GetInkListPath(annot, s, nullptr, 0);
        if (ptCount <= 0) continue;
        final ptsPtr = arena<pdfium_bindings.FS_POINTF>(ptCount);
        final written = pdfium.FPDFAnnot_GetInkListPath(annot, s, ptsPtr, ptCount);
        final points = <PdfPoint>[];
        for (var k = 0; k < written; k++) {
          points.add(PdfPoint(ptsPtr[k].x - bbLeft, ptsPtr[k].y - bbBottom));
        }
        strokes.add(points);
      }
      return PdfInkAnnotation(
        index: index,
        strokes: strokes,
        borderWidth: borderWidth,
        rect: rect,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modDate,
        creationDate: creationDate,
      );

    default:
      return PdfUnknownAnnotation(
        index: index,
        subtype: subtype,
        rect: hasRect ? rect : null,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modDate,
        creationDate: creationDate,
      );
  }
}

Never unreachable() => throw StateError('Unreachable');

void _applyAnnotationProperties(
  pdfium_bindings.FPDF_ANNOTATION annot,
  PdfAnnotation annotation,
  double bbLeft,
  double bbBottom,
  Arena arena, {
  required bool isUpdate,
}) {
  // Remove any existing normal appearance stream first; PDFium refuses FPDFAnnot_SetColor
  // while an appearance stream is present, and clearing it ensures PDFium regenerates /AP on render.
  if (isUpdate) {
    pdfium.FPDFAnnot_SetAP(annot, pdfium_bindings.FPDF_ANNOT_APPEARANCEMODE_NORMAL, nullptr);
  }

  final rect = _normalizePdfRect(annotation.rect!);
  final rectPtr = arena<pdfium_bindings.FS_RECTF>();
  rectPtr.ref
    ..left = rect.left + bbLeft
    ..top = rect.top + bbBottom
    ..right = rect.right + bbLeft
    ..bottom = rect.bottom + bbBottom;
  pdfium.FPDFAnnot_SetRect(annot, rectPtr);

  pdfium.FPDFAnnot_SetFlags(annot, annotation.flags);

  if (annotation.color case final c?) {
    _writeAnnotColor(annot, pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color, c);
  }

  _writeAnnotStringField(annot, 'T', annotation.title, arena, clearIfNull: isUpdate);
  _writeAnnotStringField(annot, 'Contents', annotation.content, arena, clearIfNull: isUpdate);
  _writeAnnotStringField(annot, 'Subj', annotation.subject, arena, clearIfNull: isUpdate);
  _writeAnnotStringField(annot, 'M', annotation.modificationDate?.pdfDateString, arena, clearIfNull: isUpdate);
  _writeAnnotStringField(annot, 'CreationDate', annotation.creationDate?.pdfDateString, arena, clearIfNull: isUpdate);

  switch (annotation) {
    case PdfTextMarkupAnnotation():
      final existingCount = isUpdate && pdfium.FPDFAnnot_HasAttachmentPoints(annot) != 0
          ? pdfium.FPDFAnnot_CountAttachmentPoints(annot)
          : 0;
      final quad = arena<pdfium_bindings.FS_QUADPOINTSF>();
      for (var i = 0; i < annotation.rects.length; i++) {
        final r = _normalizePdfRect(annotation.rects[i]);
        final l = r.left + bbLeft;
        final t = r.top + bbBottom;
        final ri = r.right + bbLeft;
        final b = r.bottom + bbBottom;
        quad.ref
          ..x1 = l
          ..y1 = t
          ..x2 = ri
          ..y2 = t
          ..x3 = l
          ..y3 = b
          ..x4 = ri
          ..y4 = b;
        if (i < existingCount) {
          pdfium.FPDFAnnot_SetAttachmentPoints(annot, i, quad);
        } else {
          pdfium.FPDFAnnot_AppendAttachmentPoints(annot, quad);
        }
      }

    case PdfTextAnnotation():
      _writeAnnotStringField(annot, 'Name', annotation.iconName, arena, clearIfNull: isUpdate);

    case PdfShapeAnnotation():
      pdfium.FPDFAnnot_SetBorder(annot, 0.0, 0.0, annotation.borderWidth);
      if (annotation.interiorColor case final ic?) {
        _writeAnnotColor(annot, pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor, ic);
      }

    case PdfInkAnnotation():
      pdfium.FPDFAnnot_SetBorder(annot, 0.0, 0.0, annotation.borderWidth);
      if (isUpdate) {
        pdfium.FPDFAnnot_RemoveInkList(annot);
      }
      for (final stroke in annotation.strokes) {
        final ptsPtr = arena<pdfium_bindings.FS_POINTF>(stroke.length);
        for (var i = 0; i < stroke.length; i++) {
          ptsPtr[i]
            ..x = stroke[i].x + bbLeft
            ..y = stroke[i].y + bbBottom;
        }
        pdfium.FPDFAnnot_AddInkStroke(annot, ptsPtr, stroke.length);
      }

    case PdfUnknownAnnotation():
      throw UnsupportedError('Annotation subtype ${annotation.subtype.name} is not supported for editing.');
  }
}

void _validateEditableAnnotation(PdfAnnotation annotation) {
  switch (annotation) {
    case PdfTextMarkupAnnotation():
      if (annotation.rects.isEmpty) {
        throw ArgumentError.value(annotation.rects, 'annotation.rects', 'Must contain at least one rectangle.');
      }
    case PdfInkAnnotation():
      if (annotation.strokes.isEmpty || annotation.strokes.any((s) => s.isEmpty)) {
        throw ArgumentError.value(
          annotation.strokes,
          'annotation.strokes',
          'Must contain at least one non-empty stroke.',
        );
      }
    case PdfTextAnnotation():
    case PdfShapeAnnotation():
      break;
    case PdfUnknownAnnotation():
      throw UnsupportedError('Annotation subtype ${annotation.subtype.name} is not supported for editing.');
  }
}

List<PdfAnnotation> _loadPageAnnotations(
  Arena arena,
  ({int document, int pageNumber, double bbLeft, double bbBottom}) params,
) {
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
  final page = _loadPageForFontReport(doc, params.pageNumber - 1);
  if (page == nullptr) throw const PdfException('Failed to load page.');
  try {
    final count = pdfium.FPDFPage_GetAnnotCount(page);
    final result = <PdfAnnotation>[];
    for (var i = 0; i < count; i++) {
      final annot = pdfium.FPDFPage_GetAnnot(page, i);
      if (annot == nullptr) continue;
      try {
        result.add(_readAnnotation(annot, i, params.bbLeft, params.bbBottom, arena));
      } finally {
        pdfium.FPDFPage_CloseAnnot(annot);
      }
    }
    return List<PdfAnnotation>.unmodifiable(result);
  } finally {
    pdfium.FPDF_ClosePage(page);
  }
}

PdfAnnotation _addPageAnnotation(
  Arena arena,
  ({int document, int pageNumber, double bbLeft, double bbBottom, PdfAnnotation annotation}) params,
) {
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
  final page = _loadPageForFontReport(doc, params.pageNumber - 1);
  if (page == nullptr) throw const PdfException('Failed to load page.');
  pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
  try {
    final pdfiumSubtype = _subtypeToPdfium(params.annotation.subtype);
    annot = pdfium.FPDFPage_CreateAnnot(page, pdfiumSubtype);
    if (annot == nullptr) {
      throw PdfException('Failed to create ${params.annotation.subtype.name} annotation.');
    }
    _applyAnnotationProperties(annot, params.annotation, params.bbLeft, params.bbBottom, arena, isUpdate: false);
    final index = pdfium.FPDFPage_GetAnnotCount(page) - 1;
    return _readAnnotation(annot, index, params.bbLeft, params.bbBottom, arena);
  } finally {
    if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
    pdfium.FPDF_ClosePage(page);
  }
}

enum _AnnotUpdateErrorKind { none, outOfRange, loadFailed, subtypeMismatch, quadShrink }

({PdfAnnotation? annotation, _AnnotUpdateErrorKind errorKind, String? message, int count}) _updatePageAnnotation(
  Arena arena,
  ({int document, int pageNumber, double bbLeft, double bbBottom, int index, PdfAnnotation annotation}) params,
) {
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
  final page = _loadPageForFontReport(doc, params.pageNumber - 1);
  if (page == nullptr) {
    return (annotation: null, errorKind: _AnnotUpdateErrorKind.loadFailed, message: 'Failed to load page.', count: 0);
  }
  pdfium_bindings.FPDF_ANNOTATION annot = nullptr;
  try {
    final count = pdfium.FPDFPage_GetAnnotCount(page);
    if (params.index < 0 || params.index >= count) {
      return (annotation: null, errorKind: _AnnotUpdateErrorKind.outOfRange, message: null, count: count);
    }
    annot = pdfium.FPDFPage_GetAnnot(page, params.index);
    if (annot == nullptr) {
      return (
        annotation: null,
        errorKind: _AnnotUpdateErrorKind.loadFailed,
        message: 'Failed to load annotation at index ${params.index}.',
        count: count,
      );
    }
    final existingSubtype = _subtypeFromPdfium(pdfium.FPDFAnnot_GetSubtype(annot));
    if (existingSubtype != params.annotation.subtype) {
      return (
        annotation: null,
        errorKind: _AnnotUpdateErrorKind.subtypeMismatch,
        message:
            'Cannot update annotation at index ${params.index} of subtype ${existingSubtype.name} '
            'with subtype ${params.annotation.subtype.name}.',
        count: count,
      );
    }
    if (params.annotation case final PdfTextMarkupAnnotation markup) {
      final existingQuads = pdfium.FPDFAnnot_HasAttachmentPoints(annot) != 0
          ? pdfium.FPDFAnnot_CountAttachmentPoints(annot)
          : 0;
      if (markup.rects.length < existingQuads) {
        return (
          annotation: null,
          errorKind: _AnnotUpdateErrorKind.quadShrink,
          message:
              'Updating a text markup annotation with fewer rects ($existingQuads -> ${markup.rects.length}) '
              'is not supported in place; remove and re-add the annotation instead.',
          count: count,
        );
      }
    }
    _applyAnnotationProperties(annot, params.annotation, params.bbLeft, params.bbBottom, arena, isUpdate: true);
    return (
      annotation: _readAnnotation(annot, params.index, params.bbLeft, params.bbBottom, arena),
      errorKind: _AnnotUpdateErrorKind.none,
      message: null,
      count: count,
    );
  } finally {
    if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
    pdfium.FPDF_ClosePage(page);
  }
}

bool _removePageAnnotation(Arena arena, ({int document, int pageNumber, int index}) params) {
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
  final page = _loadPageForFontReport(doc, params.pageNumber - 1);
  if (page == nullptr) throw const PdfException('Failed to load page.');
  try {
    final count = pdfium.FPDFPage_GetAnnotCount(page);
    if (params.index < 0 || params.index >= count) return false;
    return pdfium.FPDFPage_RemoveAnnot(page, params.index) != 0;
  } finally {
    pdfium.FPDF_ClosePage(page);
  }
}
