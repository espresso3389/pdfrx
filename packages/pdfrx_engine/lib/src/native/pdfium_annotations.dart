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
  PdfAnnotationSubtype.freeText => pdfium_bindings.FPDF_ANNOT_FREETEXT,
  PdfAnnotationSubtype.square => pdfium_bindings.FPDF_ANNOT_SQUARE,
  PdfAnnotationSubtype.circle => pdfium_bindings.FPDF_ANNOT_CIRCLE,
  PdfAnnotationSubtype.highlight => pdfium_bindings.FPDF_ANNOT_HIGHLIGHT,
  PdfAnnotationSubtype.underline => pdfium_bindings.FPDF_ANNOT_UNDERLINE,
  PdfAnnotationSubtype.squiggly => pdfium_bindings.FPDF_ANNOT_SQUIGGLY,
  PdfAnnotationSubtype.strikeOut => pdfium_bindings.FPDF_ANNOT_STRIKEOUT,
  PdfAnnotationSubtype.ink => pdfium_bindings.FPDF_ANNOT_INK,
  _ => throw UnsupportedError('Annotation subtype ${subtype.name} is not supported for editing.'),
};

const _freeTextAppearanceKey = 'pdfrx:FreeTextAppearance';
const _freeTextFlagsKey = 'pdfrx:Flags';
const _freeTextColorKey = 'pdfrx:Color';
const _freeTextInteriorColorKey = 'pdfrx:InteriorColor';
const _freeTextTextColorKey = 'pdfrx:TextColor';
const _freeTextFontSizeKey = 'pdfrx:FontSize';
const _freeTextFontFaceKey = 'pdfrx:FontFace';
const _freeTextAlignKey = 'pdfrx:TextAlign';
const _freeTextVerticalAlignKey = 'pdfrx:TextVerticalAlign';
const _freeTextRunsKey = 'pdfrx:FreeTextRuns';

final _freeTextRandom = Random.secure();

String _generateUniqueFreeTextNm(pdfium_bindings.FPDF_PAGE page, Arena arena) {
  final existing = <String>{};
  final count = pdfium.FPDFPage_GetAnnotCount(page);
  for (var i = 0; i < count; i++) {
    final candidate = pdfium.FPDFPage_GetAnnot(page, i);
    if (candidate == nullptr) continue;
    try {
      final nm = _PdfPagePdfium._getAnnotField('NM', candidate, arena);
      if (nm != null && nm.isNotEmpty) existing.add(nm);
    } finally {
      pdfium.FPDFPage_CloseAnnot(candidate);
    }
  }
  while (true) {
    final hi = _freeTextRandom.nextInt(0x100000000).toRadixString(16).padLeft(8, '0');
    final lo = _freeTextRandom.nextInt(0x100000000).toRadixString(16).padLeft(8, '0');
    final candidate = 'pdfrx-ft-$hi$lo';
    if (!existing.contains(candidate) && !existing.contains('$candidate:appearance')) {
      return candidate;
    }
  }
}

/// Per-document cache of `FPDF_FONT` handles loaded for FreeText appearances (worker isolate only).
final _freeTextFontsByDocument = <int, Map<String, pdfium_bindings.FPDF_FONT>>{};

/// Extracts the first standalone SFNT (TTF/OTF) font from a TrueType Collection (`.ttc`/`.otc`),
/// or returns [data] unchanged if it is already a single font.
Uint8List _extractSingleFontFromTtcIfNeeded(Uint8List data) {
  if (data.length < 16) return data;
  // Check for 'ttcf' tag (0x74746366).
  if (data[0] != 0x74 || data[1] != 0x74 || data[2] != 0x63 || data[3] != 0x66) {
    return data;
  }
  final bd = ByteData.sublistView(data);
  final numFonts = bd.getUint32(8, Endian.big);
  if (numFonts < 1) return data;
  final fontOffset = bd.getUint32(12, Endian.big);
  if (fontOffset + 12 > data.length) return data;
  final numTables = bd.getUint16(fontOffset + 4, Endian.big);
  final dirEnd = fontOffset + 12 + numTables * 16;
  if (dirEnd > data.length) return data;

  var totalSize = 12 + numTables * 16;
  for (var i = 0; i < numTables; i++) {
    final rec = fontOffset + 12 + i * 16;
    final tableOffset = bd.getUint32(rec + 8, Endian.big);
    final tableLength = bd.getUint32(rec + 12, Endian.big);
    if (tableOffset + tableLength > data.length) return data;
    totalSize += (tableLength + 3) & ~3;
  }

  final out = Uint8List(totalSize);
  final outBd = ByteData.sublistView(out);
  // Copy 12-byte SFNT offset table.
  out.setRange(0, 12, data, fontOffset);
  var writePos = 12 + numTables * 16;
  for (var i = 0; i < numTables; i++) {
    final srcRec = fontOffset + 12 + i * 16;
    final dstRec = 12 + i * 16;
    final tableOffset = bd.getUint32(srcRec + 8, Endian.big);
    final tableLength = bd.getUint32(srcRec + 12, Endian.big);
    // Copy tag (4B) and checkSum (4B), write new offset (4B) and length (4B).
    out.setRange(dstRec, dstRec + 8, data, srcRec);
    outBd.setUint32(dstRec + 8, writePos, Endian.big);
    outBd.setUint32(dstRec + 12, tableLength, Endian.big);
    out.setRange(writePos, writePos + tableLength, data, tableOffset);
    writePos += (tableLength + 3) & ~3;
  }
  return out;
}

pdfium_bindings.FPDF_FONT _loadFreeTextFont(pdfium_bindings.FPDF_DOCUMENT doc, String? face) {
  if (face == null || face.isEmpty) return nullptr;
  final docAddr = doc.address;
  final fonts = _freeTextFontsByDocument.putIfAbsent(docAddr, () => <String, pdfium_bindings.FPDF_FONT>{});
  final existing = fonts[face];
  if (existing != null) return existing;

  final rawData = _fontMapper?.getFontDataForFace(face);
  if (rawData == null || rawData.isEmpty) return nullptr;
  final data = _extractSingleFontFromTtcIfNeeded(rawData);

  final ptr = calloc<Uint8>(data.length);
  try {
    ptr.asTypedList(data.length).setAll(0, data);
    final isOtf =
        data.length >= 4 && data[0] == 0x4F && data[1] == 0x54 && data[2] == 0x54 && data[3] == 0x4F; // 'OTTO'
    final primaryType = isOtf ? pdfium_bindings.FPDF_FONT_TYPE1 : pdfium_bindings.FPDF_FONT_TRUETYPE;
    final fallbackType = isOtf ? pdfium_bindings.FPDF_FONT_TRUETYPE : pdfium_bindings.FPDF_FONT_TYPE1;
    var font = pdfium.FPDFText_LoadFont(doc, ptr, data.length, primaryType, 1);
    if (font == nullptr) {
      font = pdfium.FPDFText_LoadFont(doc, ptr, data.length, fallbackType, 1);
    }
    if (font != nullptr) {
      fonts[face] = font;
    }
    return font;
  } finally {
    calloc.free(ptr);
  }
}

void _closeFreeTextFonts(int docAddr) {
  final fonts = _freeTextFontsByDocument.remove(docAddr);
  if (fonts == null) return;
  for (final font in fonts.values) {
    pdfium.FPDFFont_Close(font);
  }
}

String _argbToHex(int color) => '#${(color & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}';

int? _hexToArgb(String? value) {
  if (value == null || !value.startsWith('#')) return null;
  final hex = value.substring(1);
  if (hex.length == 8) return int.tryParse(hex, radix: 16);
  if (hex.length == 6) {
    final rgb = int.tryParse(hex, radix: 16);
    return rgb == null ? null : (0xFF000000 | rgb);
  }
  return null;
}

({double? fontSize, int? textColor, String? fontFace}) _parseDefaultAppearance(String? da) {
  if (da == null || da.isEmpty) return (fontSize: null, textColor: null, fontFace: null);
  double? fontSize;
  String? fontFace;
  int? textColor;

  final tfMatch = RegExp(r'/([^\s/]+)\s+([0-9]+(?:\.[0-9]+)?)\s+Tf').firstMatch(da);
  if (tfMatch != null) {
    final rawFace = tfMatch.group(1);
    if (rawFace != null && rawFace.isNotEmpty) fontFace = rawFace;
    final parsedSize = double.tryParse(tfMatch.group(2)!);
    if (parsedSize != null && parsedSize > 0) fontSize = parsedSize;
  }

  final rgbMatch = RegExp(r'([0-9]*\.?[0-9]+)\s+([0-9]*\.?[0-9]+)\s+([0-9]*\.?[0-9]+)\s+rg\b').firstMatch(da);
  if (rgbMatch != null) {
    final r = ((double.tryParse(rgbMatch.group(1)!) ?? 0).clamp(0.0, 1.0) * 255).round();
    final g = ((double.tryParse(rgbMatch.group(2)!) ?? 0).clamp(0.0, 1.0) * 255).round();
    final b = ((double.tryParse(rgbMatch.group(3)!) ?? 0).clamp(0.0, 1.0) * 255).round();
    textColor = (0xFF << 24) | (r << 16) | (g << 8) | b;
  } else {
    final grayMatch = RegExp(r'([0-9]*\.?[0-9]+)\s+g\b').firstMatch(da);
    if (grayMatch != null) {
      final v = ((double.tryParse(grayMatch.group(1)!) ?? 0).clamp(0.0, 1.0) * 255).round();
      textColor = (0xFF << 24) | (v << 16) | (v << 8) | v;
    }
  }
  return (fontSize: fontSize, textColor: textColor, fontFace: fontFace);
}

String _formatDefaultAppearance(PdfFreeTextAnnotation annotation) {
  final fontSize = annotation.fontSize > 0 ? annotation.fontSize : 12.0;
  final tc = annotation.textColor ?? 0xFF000000;
  final r = (((tc >>> 16) & 0xFF) / 255.0).toStringAsFixed(4);
  final g = (((tc >>> 8) & 0xFF) / 255.0).toStringAsFixed(4);
  final b = ((tc & 0xFF) / 255.0).toStringAsFixed(4);
  return '/Helv ${fontSize.toStringAsFixed(2)} Tf $r $g $b rg';
}

PdfTextAlignment _parseTextAlignment(String? value) => switch (value) {
  'center' => PdfTextAlignment.center,
  'right' => PdfTextAlignment.right,
  _ => PdfTextAlignment.left,
};

PdfTextVerticalAlignment _parseTextVerticalAlignment(String? value) => switch (value) {
  'middle' => PdfTextVerticalAlignment.middle,
  'bottom' => PdfTextVerticalAlignment.bottom,
  _ => PdfTextVerticalAlignment.top,
};

PdfFreeTextRunImage? _extractImageObjRgba(
  pdfium_bindings.FPDF_DOCUMENT doc,
  pdfium_bindings.FPDF_PAGE page,
  pdfium_bindings.FPDF_PAGEOBJECT obj,
  double scale,
  double? advance,
) {
  var bmp = pdfium.FPDFImageObj_GetRenderedBitmap(doc, page, obj);
  if (bmp == nullptr) {
    bmp = pdfium.FPDFImageObj_GetBitmap(obj);
  }
  if (bmp == nullptr) return null;
  try {
    final width = pdfium.FPDFBitmap_GetWidth(bmp);
    final height = pdfium.FPDFBitmap_GetHeight(bmp);
    final stride = pdfium.FPDFBitmap_GetStride(bmp);
    final format = pdfium.FPDFBitmap_GetFormat(bmp);
    final bufPtr = pdfium.FPDFBitmap_GetBuffer(bmp).cast<Uint8>();
    if (width <= 0 || height <= 0 || stride <= 0 || bufPtr == nullptr) return null;
    final src = bufPtr.asTypedList(stride * height);
    final rgba = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      final rowSrc = y * stride;
      final rowDst = y * width * 4;
      for (var x = 0; x < width; x++) {
        final dstIdx = rowDst + x * 4;
        switch (format) {
          case pdfium_bindings.FPDFBitmap_BGRA:
          case pdfium_bindings.FPDFBitmap_BGRA_Premul:
            final s = rowSrc + x * 4;
            rgba[dstIdx] = src[s + 2];
            rgba[dstIdx + 1] = src[s + 1];
            rgba[dstIdx + 2] = src[s];
            rgba[dstIdx + 3] = src[s + 3];
          case pdfium_bindings.FPDFBitmap_BGRx:
            final s = rowSrc + x * 4;
            rgba[dstIdx] = src[s + 2];
            rgba[dstIdx + 1] = src[s + 1];
            rgba[dstIdx + 2] = src[s];
            rgba[dstIdx + 3] = 255;
          case pdfium_bindings.FPDFBitmap_BGR:
            final s = rowSrc + x * 3;
            rgba[dstIdx] = src[s + 2];
            rgba[dstIdx + 1] = src[s + 1];
            rgba[dstIdx + 2] = src[s];
            rgba[dstIdx + 3] = 255;
          case pdfium_bindings.FPDFBitmap_Gray:
            final v = src[rowSrc + x];
            rgba[dstIdx] = v;
            rgba[dstIdx + 1] = v;
            rgba[dstIdx + 2] = v;
            rgba[dstIdx + 3] = 255;
          default:
            return null;
        }
      }
    }
    return PdfFreeTextRunImage(width: width, height: height, scale: scale, pixels: rgba, advance: advance);
  } finally {
    pdfium.FPDFBitmap_Destroy(bmp);
  }
}

List<List<PdfFreeTextRun>>? _parseAppearanceRunsJson(
  String? raw,
  pdfium_bindings.FPDF_DOCUMENT doc,
  pdfium_bindings.FPDF_PAGE page,
  String? freeTextNm,
  Arena arena,
) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return null;

    var needsImages = false;
    for (final line in decoded) {
      if (line is! List) return null;
      for (final item in line) {
        if (item is Map && item['i'] is Map) {
          needsImages = true;
          break;
        }
      }
      if (needsImages) break;
    }

    pdfium_bindings.FPDF_ANNOTATION companion = nullptr;
    final imageObjects = <pdfium_bindings.FPDF_PAGEOBJECT>[];
    if (needsImages && freeTextNm != null && freeTextNm.isNotEmpty) {
      final compIdx = _findCompanionStampIndex(page, freeTextNm, arena);
      if (compIdx >= 0) {
        companion = pdfium.FPDFPage_GetAnnot(page, compIdx);
        if (companion != nullptr) {
          final objCount = pdfium.FPDFAnnot_GetObjectCount(companion);
          for (var k = 0; k < objCount; k++) {
            final obj = pdfium.FPDFAnnot_GetObject(companion, k);
            if (obj != nullptr && pdfium.FPDFPageObj_GetType(obj) == pdfium_bindings.FPDF_PAGEOBJ_IMAGE) {
              imageObjects.add(obj);
            }
          }
        }
      }
    }

    try {
      final lines = <List<PdfFreeTextRun>>[];
      for (final line in decoded) {
        if (line is! List) return null;
        final runs = <PdfFreeTextRun>[];
        for (final item in line) {
          if (item is! Map) return null;
          final text = item['t'] as String? ?? '';
          final fontFace = item['f'] as String?;
          final x = (item['x'] as num?)?.toDouble() ?? 0.0;
          PdfFreeTextRunImage? image;
          if (item['i'] case final Map imgMeta) {
            final idx = (imgMeta['idx'] as num?)?.toInt();
            final scale = (imgMeta['s'] as num?)?.toDouble();
            final advance = (imgMeta['a'] as num?)?.toDouble();
            if (idx != null && scale != null && scale > 0 && idx >= 0 && idx < imageObjects.length) {
              image = _extractImageObjRgba(doc, page, imageObjects[idx], scale, advance);
            }
          }
          runs.add(PdfFreeTextRun(text: text, x: x, fontFace: fontFace, image: image));
        }
        lines.add(runs);
      }
      return lines;
    } finally {
      if (companion != nullptr) pdfium.FPDFPage_CloseAnnot(companion);
    }
  } catch (_) {
    return null;
  }
}

String _encodeAppearanceRunsJson(List<List<PdfFreeTextRun>> runs) {
  var imgIdx = 0;
  return jsonEncode([
    for (final line in runs)
      [
        for (final run in line)
          {
            't': run.text,
            if (run.fontFace != null) 'f': run.fontFace,
            'x': run.x,
            if (run.image case final img?)
              'i': {'idx': imgIdx++, 's': img.scale, if (img.advance != null) 'a': img.advance},
          },
      ],
  ]);
}

bool _hasAnnotKeyOfType(pdfium_bindings.FPDF_ANNOTATION annot, String key, int expectedType, Arena arena) {
  final keyPtr = key.toNativeUtf8(allocator: arena).cast<Char>();
  return pdfium.FPDFAnnot_HasKey(annot, keyPtr) != 0 && pdfium.FPDFAnnot_GetValueType(annot, keyPtr) == expectedType;
}

int? _readAnnotColor(
  pdfium_bindings.FPDF_ANNOTATION annot,
  pdfium_bindings.FPDFANNOT_COLORTYPE colorType,
  PdfAnnotationSubtype subtype,
  Arena arena,
) {
  final key = colorType == pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor ? 'IC' : 'C';
  if (!_hasAnnotKeyOfType(annot, key, pdfium_bindings.FPDF_OBJECT_ARRAY, arena)) {
    return null;
  }
  final r = arena<UnsignedInt>();
  final g = arena<UnsignedInt>();
  final b = arena<UnsignedInt>();
  final a = arena<UnsignedInt>();
  if (pdfium.FPDFAnnot_GetColor(annot, colorType, r, g, b, a) != 0) {
    return ((a.value & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
  }
  // FPDFAnnot_GetColor fails whenever an /AP appearance stream exists.
  // Fall back to reading the appearance object's stroke/fill color and /CA
  // opacity without mutating /AP.
  final caPtr = arena<Float>();
  final hasCa = pdfium.FPDFAnnot_GetNumberValue(annot, 'CA'.toNativeUtf8(allocator: arena).cast<Char>(), caPtr) != 0;
  final caAlpha = hasCa ? (caPtr.value.clamp(0.0, 1.0) * 255.0).round() : null;
  final isInterior = colorType == pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor;
  final preferFill = isInterior || subtype == PdfAnnotationSubtype.highlight || subtype == PdfAnnotationSubtype.text;
  final objCount = pdfium.FPDFAnnot_GetObjectCount(annot);
  for (var i = 0; i < objCount; i++) {
    final obj = pdfium.FPDFAnnot_GetObject(annot, i);
    if (obj == nullptr) continue;
    final ok = preferFill
        ? (pdfium.FPDFPageObj_GetFillColor(obj, r, g, b, a) != 0)
        : (pdfium.FPDFPageObj_GetStrokeColor(obj, r, g, b, a) != 0 ||
              pdfium.FPDFPageObj_GetFillColor(obj, r, g, b, a) != 0);
    if (ok) {
      final alpha = caAlpha ?? (a.value & 0xFF);
      return ((alpha & 0xFF) << 24) | ((r.value & 0xFF) << 16) | ((g.value & 0xFF) << 8) | (b.value & 0xFF);
    }
  }
  return null;
}

double _readAnnotBorderWidth(
  pdfium_bindings.FPDF_PAGE page,
  pdfium_bindings.FPDF_ANNOTATION annot,
  Arena arena, {
  required double defaultWidth,
}) {
  if (_hasAnnotKeyOfType(annot, 'BS', pdfium_bindings.FPDF_OBJECT_DICTIONARY, arena)) {
    if (pdfium.FPDFAnnot_GetObjectCount(annot) == 0) {
      _forceAnnotAppearances(page);
    }
    final sw = arena<Float>();
    final objCount = pdfium.FPDFAnnot_GetObjectCount(annot);
    for (var i = 0; i < objCount; i++) {
      final obj = pdfium.FPDFAnnot_GetObject(annot, i);
      if (obj != nullptr &&
          pdfium.FPDFPageObj_GetType(obj) == pdfium_bindings.FPDF_PAGEOBJ_PATH &&
          pdfium.FPDFPageObj_GetStrokeWidth(obj, sw) != 0) {
        return sw.value.toDouble();
      }
    }
  }
  final hr = arena<Float>();
  final vr = arena<Float>();
  final bw = arena<Float>();
  return pdfium.FPDFAnnot_GetBorder(annot, hr, vr, bw) != 0 ? bw.value.toDouble() : defaultWidth;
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
  pdfium_bindings.FPDF_DOCUMENT doc,
  pdfium_bindings.FPDF_PAGE page,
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

  final name = _PdfPagePdfium._getAnnotField('NM', annot, arena);
  final color = _readAnnotColor(annot, pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color, subtype, arena);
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
        name: name,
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
        name: name,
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

    case PdfAnnotationSubtype.freeText:
      final storedFlagsStr = _PdfPagePdfium._getAnnotField(_freeTextFlagsKey, annot, arena);
      final effectiveFlags = storedFlagsStr != null ? (int.tryParse(storedFlagsStr) ?? flags) : flags;
      final da = _parseDefaultAppearance(_PdfPagePdfium._getAnnotField('DA', annot, arena));
      final storedColor = _hexToArgb(_PdfPagePdfium._getAnnotField(_freeTextColorKey, annot, arena)) ?? color;
      final storedInterior =
          _hexToArgb(_PdfPagePdfium._getAnnotField(_freeTextInteriorColorKey, annot, arena)) ??
          _readAnnotColor(annot, pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor, subtype, arena);
      final textColor = _hexToArgb(_PdfPagePdfium._getAnnotField(_freeTextTextColorKey, annot, arena)) ?? da.textColor;
      final storedFontSize = double.tryParse(_PdfPagePdfium._getAnnotField(_freeTextFontSizeKey, annot, arena) ?? '');
      final fontSize = (storedFontSize != null && storedFontSize > 0) ? storedFontSize : (da.fontSize ?? 12.0);
      final storedFontFace = _PdfPagePdfium._getAnnotField(_freeTextFontFaceKey, annot, arena);
      final fontFace = (storedFontFace != null && storedFontFace.isNotEmpty) ? storedFontFace : da.fontFace;
      final storedAlign = _PdfPagePdfium._getAnnotField(_freeTextAlignKey, annot, arena);
      final PdfTextAlignment textAlign;
      if (storedAlign != null && storedAlign.isNotEmpty) {
        textAlign = _parseTextAlignment(storedAlign);
      } else {
        final qVal = arena<Float>();
        final hasQ = pdfium.FPDFAnnot_GetNumberValue(annot, 'Q'.toNativeUtf8(allocator: arena).cast<Char>(), qVal) != 0;
        textAlign = switch (hasQ ? qVal.value.round() : 0) {
          1 => PdfTextAlignment.center,
          2 => PdfTextAlignment.right,
          _ => PdfTextAlignment.left,
        };
      }
      final textVerticalAlign = _parseTextVerticalAlignment(
        _PdfPagePdfium._getAnnotField(_freeTextVerticalAlignKey, annot, arena),
      );
      final borderWidth = _readAnnotBorderWidth(page, annot, arena, defaultWidth: 0.0);
      final appearanceRuns = _parseAppearanceRunsJson(
        _PdfPagePdfium._getAnnotField(_freeTextRunsKey, annot, arena),
        doc,
        page,
        name,
        arena,
      );
      return PdfFreeTextAnnotation(
        index: index,
        name: name,
        rect: rect,
        textColor: textColor,
        interiorColor: storedInterior,
        borderWidth: borderWidth,
        fontSize: fontSize,
        fontFace: fontFace,
        textAlign: textAlign,
        textVerticalAlign: textVerticalAlign,
        appearanceRuns: appearanceRuns,
        color: storedColor,
        flags: effectiveFlags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.square:
    case PdfAnnotationSubtype.circle:
      final borderWidth = _readAnnotBorderWidth(page, annot, arena, defaultWidth: 1.0);
      final interiorColor = _readAnnotColor(
        annot,
        pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor,
        subtype,
        arena,
      );
      return PdfShapeAnnotation(
        index: index,
        name: name,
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
      final borderWidth = _readAnnotBorderWidth(page, annot, arena, defaultWidth: 1.0);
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
        name: name,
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
        name: name,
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

  if (annotation.name case final nm? when nm.isNotEmpty) {
    _writeAnnotStringField(annot, 'NM', nm, arena, clearIfNull: false);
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
      // PDFium's C API cannot write PDF Name objects (/Name), so existing
      // /Name entries are preserved untouched when unchanged on update.
      break;

    case PdfFreeTextAnnotation():
      // Keep the semantic FreeText annotation hidden from both screen and print
      // because PDFium cannot append custom page objects to a FreeText /AP; its
      // deterministic appearance is painted by a managed companion Stamp.
      pdfium.FPDFAnnot_SetFlags(annot, (annotation.flags | PdfAnnotationFlags.noView) & ~PdfAnnotationFlags.print);
      pdfium.FPDFAnnot_SetBorder(annot, 0.0, 0.0, annotation.borderWidth);
      if (annotation.interiorColor case final ic?) {
        _writeAnnotColor(annot, pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor, ic);
      }
      _writeAnnotStringField(annot, 'DA', _formatDefaultAppearance(annotation), arena, clearIfNull: false);
      _writeAnnotStringField(annot, _freeTextFlagsKey, '${annotation.flags}', arena, clearIfNull: false);
      _writeAnnotStringField(
        annot,
        _freeTextColorKey,
        annotation.color != null ? _argbToHex(annotation.color!) : null,
        arena,
        clearIfNull: isUpdate,
      );
      _writeAnnotStringField(
        annot,
        _freeTextInteriorColorKey,
        annotation.interiorColor != null ? _argbToHex(annotation.interiorColor!) : null,
        arena,
        clearIfNull: isUpdate,
      );
      _writeAnnotStringField(
        annot,
        _freeTextTextColorKey,
        annotation.textColor != null ? _argbToHex(annotation.textColor!) : null,
        arena,
        clearIfNull: isUpdate,
      );
      _writeAnnotStringField(annot, _freeTextFontSizeKey, '${annotation.fontSize}', arena, clearIfNull: false);
      _writeAnnotStringField(annot, _freeTextFontFaceKey, annotation.fontFace, arena, clearIfNull: isUpdate);
      _writeAnnotStringField(annot, _freeTextAlignKey, annotation.textAlign.name, arena, clearIfNull: false);
      _writeAnnotStringField(
        annot,
        _freeTextVerticalAlignKey,
        annotation.textVerticalAlign.name,
        arena,
        clearIfNull: false,
      );
      _writeAnnotStringField(
        annot,
        _freeTextRunsKey,
        annotation.appearanceRuns != null ? _encodeAppearanceRunsJson(annotation.appearanceRuns!) : null,
        arena,
        clearIfNull: isUpdate,
      );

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

void _validateEditableAnnotation(PdfAnnotation annotation, {required bool isAdd}) {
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
      if (isAdd && annotation.iconName != null) {
        throw UnsupportedError(
          'PDFium does not provide an API to write sticky-note iconName as a PDF name object; '
          'omit iconName or use the CoreGraphics backend.',
        );
      }
    case PdfShapeAnnotation():
      break;
    case PdfFreeTextAnnotation():
      if (!annotation.fontSize.isFinite || annotation.fontSize <= 0) {
        throw ArgumentError.value(annotation.fontSize, 'annotation.fontSize', 'Font size must be positive and finite.');
      }
      if (!annotation.borderWidth.isFinite || annotation.borderWidth < 0) {
        throw ArgumentError.value(
          annotation.borderWidth,
          'annotation.borderWidth',
          'Border width must be non-negative and finite.',
        );
      }
    case PdfUnknownAnnotation():
      throw UnsupportedError('Annotation subtype ${annotation.subtype.name} is not supported for editing.');
  }
}

int _findCompanionStampIndex(pdfium_bindings.FPDF_PAGE page, String freeTextNm, Arena arena) {
  final count = pdfium.FPDFPage_GetAnnotCount(page);
  for (var i = 0; i < count; i++) {
    final candidate = pdfium.FPDFPage_GetAnnot(page, i);
    if (candidate == nullptr) continue;
    try {
      if (_PdfPagePdfium._getAnnotField(_freeTextAppearanceKey, candidate, arena) == freeTextNm) {
        return i;
      }
    } finally {
      pdfium.FPDFPage_CloseAnnot(candidate);
    }
  }
  return -1;
}

void _forceAnnotAppearances(pdfium_bindings.FPDF_PAGE page) {
  final buf = calloc<Uint8>(4);
  try {
    final bmp = pdfium.FPDFBitmap_CreateEx(1, 1, pdfium_bindings.FPDFBitmap_BGRA, buf.cast<Void>(), 4);
    if (bmp != nullptr) {
      pdfium.FPDF_RenderPageBitmap(bmp, page, 0, 0, 1, 1, 0, pdfium_bindings.FPDF_ANNOT);
      pdfium.FPDFBitmap_Destroy(bmp);
    }
  } finally {
    calloc.free(buf);
  }
}

void _populateFreeTextCompanionStamp(
  pdfium_bindings.FPDF_DOCUMENT doc,
  pdfium_bindings.FPDF_PAGE page,
  pdfium_bindings.FPDF_ANNOTATION stamp,
  PdfFreeTextAnnotation annotation,
  String freeTextNm,
  double bbLeft,
  double bbBottom,
  Arena arena,
  List<pdfium_bindings.FPDF_BITMAP> pendingBitmaps,
) {
  // Clear any existing objects and appearance stream when updating in place.
  pdfium.FPDFAnnot_SetAP(stamp, pdfium_bindings.FPDF_ANNOT_APPEARANCEMODE_NORMAL, nullptr);
  while (pdfium.FPDFAnnot_GetObjectCount(stamp) > 0) {
    if (pdfium.FPDFAnnot_RemoveObject(stamp, 0) == 0) break;
  }

  final rect = _normalizePdfRect(annotation.rect);
  final left = rect.left + bbLeft;
  final top = rect.top + bbBottom;
  final right = rect.right + bbLeft;
  final bottom = rect.bottom + bbBottom;

  final rectPtr = arena<pdfium_bindings.FS_RECTF>();
  rectPtr.ref
    ..left = left
    ..top = top
    ..right = right
    ..bottom = bottom;
  pdfium.FPDFAnnot_SetRect(stamp, rectPtr);
  pdfium.FPDFAnnot_SetFlags(stamp, annotation.flags);
  _writeAnnotStringField(stamp, 'NM', '$freeTextNm:appearance', arena, clearIfNull: false);
  _writeAnnotStringField(stamp, _freeTextAppearanceKey, freeTextNm, arena, clearIfNull: false);

  final width = max(0.0, right - left);
  final height = max(0.0, top - bottom);
  final borderWidth = max(0.0, annotation.borderWidth);
  final fill = annotation.interiorColor;
  final stroke = annotation.color;

  if (fill != null || (stroke != null && borderWidth > 0)) {
    final path = pdfium.FPDFPageObj_CreateNewRect(left, bottom, width, height);
    if (path != nullptr) {
      if (fill != null) {
        pdfium.FPDFPageObj_SetFillColor(
          path,
          (fill >>> 16) & 0xFF,
          (fill >>> 8) & 0xFF,
          fill & 0xFF,
          (fill >>> 24) & 0xFF,
        );
      }
      if (stroke != null && borderWidth > 0) {
        pdfium.FPDFPageObj_SetStrokeColor(
          path,
          (stroke >>> 16) & 0xFF,
          (stroke >>> 8) & 0xFF,
          stroke & 0xFF,
          (stroke >>> 24) & 0xFF,
        );
        pdfium.FPDFPageObj_SetStrokeWidth(path, borderWidth);
      }
      pdfium.FPDFPath_SetDrawMode(
        path,
        fill != null ? pdfium_bindings.FPDF_FILLMODE_ALTERNATE : pdfium_bindings.FPDF_FILLMODE_NONE,
        (stroke != null && borderWidth > 0) ? 1 : 0,
      );
      if (pdfium.FPDFAnnot_AppendObject(stamp, path) == 0) {
        pdfium.FPDFPageObj_Destroy(path);
      }
    }
  }

  final content = annotation.content;
  final prelaidRuns = annotation.appearanceRuns;
  if ((content != null && content.isNotEmpty) || (prelaidRuns != null && prelaidRuns.isNotEmpty)) {
    final fontSize = max(1.0, annotation.fontSize);
    final textColor = annotation.textColor ?? 0xFF000000;
    final lineHeight = fontSize * 1.2;
    const padding = 3.0;
    final linesRuns =
        prelaidRuns ??
        [
          for (final line in (content ?? '').replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n'))
            line.isEmpty ? const <PdfFreeTextRun>[] : [PdfFreeTextRun(text: line, fontFace: annotation.fontFace)],
        ];

    final descent = fontSize * 0.15;
    final contentHeight = linesRuns.isNotEmpty ? fontSize + (linesRuns.length - 1) * lineHeight + descent : 0.0;
    final availableHeight = max(0.0, top - bottom - borderWidth * 2 - padding * 2);
    final verticalOffset = switch (annotation.textVerticalAlign) {
      PdfTextVerticalAlignment.bottom => max(0.0, availableHeight - contentHeight),
      PdfTextVerticalAlignment.middle => max(0.0, (availableHeight - contentHeight) / 2),
      PdfTextVerticalAlignment.top => 0.0,
    };

    final pageArray = arena<pdfium_bindings.FPDF_PAGE>(1);
    pageArray[0] = page;
    final matrix = arena<pdfium_bindings.FS_MATRIX>();

    for (var lineIndex = 0; lineIndex < linesRuns.length; lineIndex++) {
      final runs = linesRuns[lineIndex];
      for (final run in runs) {
        if (run.image case final img?) {
          final stride = img.width * 4;
          final bgra = arena<Uint8>(stride * img.height);
          final dst = bgra.asTypedList(stride * img.height);
          final src = img.pixels;
          for (var i = 0; i + 3 < dst.length; i += 4) {
            dst[i] = src[i + 2]; // B
            dst[i + 1] = src[i + 1]; // G
            dst[i + 2] = src[i]; // R
            dst[i + 3] = src[i + 3]; // A
          }
          final bmp = pdfium.FPDFBitmap_CreateEx(
            img.width,
            img.height,
            pdfium_bindings.FPDFBitmap_BGRA,
            bgra.cast<Void>(),
            stride,
          );
          if (bmp == nullptr) continue;
          final imgObj = pdfium.FPDFPageObj_NewImageObj(doc);
          if (imgObj == nullptr || pdfium.FPDFImageObj_SetBitmap(pageArray, 1, imgObj, bmp) == 0) {
            if (imgObj != nullptr) pdfium.FPDFPageObj_Destroy(imgObj);
            pdfium.FPDFBitmap_Destroy(bmp);
            continue;
          }
          final imgW = img.width / img.scale;
          final imgH = img.height / img.scale;
          final x = left + borderWidth + padding + run.x;
          final lineTop = top - borderWidth - padding - verticalOffset - lineIndex * lineHeight;
          matrix.ref
            ..a = imgW
            ..b = 0
            ..c = 0
            ..d = imgH
            ..e = x
            ..f = lineTop - imgH;
          pdfium.FPDFPageObj_SetMatrix(imgObj, matrix);
          if (pdfium.FPDFAnnot_AppendObject(stamp, imgObj) != 0) {
            pendingBitmaps.add(bmp);
          } else {
            pdfium.FPDFPageObj_Destroy(imgObj);
            pdfium.FPDFBitmap_Destroy(bmp);
          }
          continue;
        }

        if (run.text.isEmpty) continue;
        final face = run.fontFace ?? annotation.fontFace;
        final loadedFont = _loadFreeTextFont(doc, face);
        final pdfium_bindings.FPDF_PAGEOBJECT textObj;
        if (loadedFont != nullptr) {
          textObj = pdfium.FPDFPageObj_CreateTextObj(doc, loadedFont, fontSize);
        } else {
          textObj = pdfium.FPDFPageObj_NewTextObj(
            doc,
            'Helvetica'.toNativeUtf8(allocator: arena).cast<Char>(),
            fontSize,
          );
        }
        if (textObj == nullptr) continue;
        final wideText = run.text.toNativeUtf16(allocator: arena).cast<UnsignedShort>();
        if (pdfium.FPDFText_SetText(textObj, wideText) == 0) {
          pdfium.FPDFPageObj_Destroy(textObj);
          continue;
        }
        pdfium.FPDFPageObj_SetFillColor(
          textObj,
          (textColor >>> 16) & 0xFF,
          (textColor >>> 8) & 0xFF,
          textColor & 0xFF,
          (textColor >>> 24) & 0xFF,
        );
        final tx = left + borderWidth + padding + run.x;
        final ty = top - borderWidth - padding - verticalOffset - fontSize - lineIndex * lineHeight;
        pdfium.FPDFPageObj_Transform(textObj, 1, 0, 0, 1, tx, ty);
        if (pdfium.FPDFAnnot_AppendObject(stamp, textObj) == 0) {
          pdfium.FPDFPageObj_Destroy(textObj);
        }
      }
    }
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
        // Hide internal companion appearance stamps created for FreeText annotations.
        if (_PdfPagePdfium._getAnnotField(_freeTextAppearanceKey, annot, arena) != null) continue;
        result.add(_readAnnotation(doc, page, annot, i, params.bbLeft, params.bbBottom, arena));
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
  pdfium_bindings.FPDF_ANNOTATION stamp = nullptr;
  final pendingBitmaps = <pdfium_bindings.FPDF_BITMAP>[];
  try {
    final pdfiumSubtype = _subtypeToPdfium(params.annotation.subtype);
    annot = pdfium.FPDFPage_CreateAnnot(page, pdfiumSubtype);
    if (annot == nullptr) {
      throw PdfException('Failed to create ${params.annotation.subtype.name} annotation.');
    }
    _applyAnnotationProperties(annot, params.annotation, params.bbLeft, params.bbBottom, arena, isUpdate: false);
    final index = pdfium.FPDFPage_GetAnnotCount(page) - 1;
    if (params.annotation case final PdfFreeTextAnnotation freeText) {
      var nm = freeText.name;
      if (nm == null || nm.isEmpty) {
        nm = _generateUniqueFreeTextNm(page, arena);
        _writeAnnotStringField(annot, 'NM', nm, arena, clearIfNull: false);
      }
      stamp = pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
      if (stamp != nullptr) {
        _populateFreeTextCompanionStamp(
          doc,
          page,
          stamp,
          freeText,
          nm,
          params.bbLeft,
          params.bbBottom,
          arena,
          pendingBitmaps,
        );
      }
      _forceAnnotAppearances(page);
      pdfium.FPDFPage_GenerateContent(page);
    }
    return _readAnnotation(doc, page, annot, index, params.bbLeft, params.bbBottom, arena);
  } finally {
    for (final bmp in pendingBitmaps) {
      pdfium.FPDFBitmap_Destroy(bmp);
    }
    if (stamp != nullptr) pdfium.FPDFPage_CloseAnnot(stamp);
    if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
    pdfium.FPDF_ClosePage(page);
  }
}

enum _AnnotUpdateErrorKind { none, outOfRange, loadFailed, subtypeMismatch, quadShrink, unsupported }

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
  pdfium_bindings.FPDF_ANNOTATION stamp = nullptr;
  final pendingBitmaps = <pdfium_bindings.FPDF_BITMAP>[];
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
    if (params.annotation case final PdfTextAnnotation textAnnot) {
      final existingIconName = _PdfPagePdfium._getAnnotField('Name', annot, arena);
      if (textAnnot.iconName != existingIconName) {
        return (
          annotation: null,
          errorKind: _AnnotUpdateErrorKind.unsupported,
          message:
              'PDFium does not provide an API to modify sticky-note iconName as a PDF name object; '
              'keep iconName unchanged or use the CoreGraphics backend.',
          count: count,
        );
      }
    }
    final existingNm = _PdfPagePdfium._getAnnotField('NM', annot, arena);
    final needsRecreate =
        (params.annotation is PdfShapeAnnotation &&
            (params.annotation as PdfShapeAnnotation).interiorColor == null &&
            _hasAnnotKeyOfType(annot, 'IC', pdfium_bindings.FPDF_OBJECT_ARRAY, arena)) ||
        ((params.annotation is PdfShapeAnnotation || params.annotation is PdfInkAnnotation) &&
            _hasAnnotKeyOfType(annot, 'BS', pdfium_bindings.FPDF_OBJECT_DICTIONARY, arena));
    var resultIndex = params.index;
    if (needsRecreate) {
      pdfium.FPDFPage_CloseAnnot(annot);
      annot = nullptr;
      if (pdfium.FPDFPage_RemoveAnnot(page, params.index) == 0) {
        return (
          annotation: null,
          errorKind: _AnnotUpdateErrorKind.loadFailed,
          message: 'Failed to replace annotation at index ${params.index}.',
          count: count,
        );
      }
      annot = pdfium.FPDFPage_CreateAnnot(page, _subtypeToPdfium(params.annotation.subtype));
      if (annot == nullptr) {
        return (
          annotation: null,
          errorKind: _AnnotUpdateErrorKind.loadFailed,
          message: 'Failed to recreate annotation at index ${params.index}.',
          count: count,
        );
      }
      if (existingNm != null &&
          existingNm.isNotEmpty &&
          (params.annotation.name == null || params.annotation.name!.isEmpty)) {
        _writeAnnotStringField(annot, 'NM', existingNm, arena, clearIfNull: false);
      }
      _applyAnnotationProperties(annot, params.annotation, params.bbLeft, params.bbBottom, arena, isUpdate: false);
      resultIndex = pdfium.FPDFPage_GetAnnotCount(page) - 1;
    } else {
      _applyAnnotationProperties(annot, params.annotation, params.bbLeft, params.bbBottom, arena, isUpdate: true);
    }
    if (params.annotation case final PdfFreeTextAnnotation freeText) {
      var nm = _PdfPagePdfium._getAnnotField('NM', annot, arena);
      if (nm == null || nm.isEmpty) {
        nm = _generateUniqueFreeTextNm(page, arena);
        _writeAnnotStringField(annot, 'NM', nm, arena, clearIfNull: false);
      }
      final lookupNm = (existingNm != null && existingNm.isNotEmpty) ? existingNm : nm;
      final existingStampIndex = _findCompanionStampIndex(page, lookupNm, arena);
      stamp = existingStampIndex >= 0
          ? pdfium.FPDFPage_GetAnnot(page, existingStampIndex)
          : pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
      if (stamp != nullptr) {
        _populateFreeTextCompanionStamp(
          doc,
          page,
          stamp,
          freeText,
          nm,
          params.bbLeft,
          params.bbBottom,
          arena,
          pendingBitmaps,
        );
      }
      _forceAnnotAppearances(page);
      pdfium.FPDFPage_GenerateContent(page);
    }
    return (
      annotation: _readAnnotation(doc, page, annot, resultIndex, params.bbLeft, params.bbBottom, arena),
      errorKind: _AnnotUpdateErrorKind.none,
      message: null,
      count: count,
    );
  } finally {
    for (final bmp in pendingBitmaps) {
      pdfium.FPDFBitmap_Destroy(bmp);
    }
    if (stamp != nullptr) pdfium.FPDFPage_CloseAnnot(stamp);
    if (annot != nullptr) pdfium.FPDFPage_CloseAnnot(annot);
    pdfium.FPDF_ClosePage(page);
  }
}

({PdfAnnotation? annotation, _AnnotUpdateErrorKind errorKind, String? message, int count}) _replacePageAnnotation(
  Arena arena,
  ({int document, int pageNumber, double bbLeft, double bbBottom, int index, PdfAnnotation annotation}) params,
) {
  final doc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document);
  final page = _loadPageForFontReport(doc, params.pageNumber - 1);
  if (page == nullptr) {
    return (annotation: null, errorKind: _AnnotUpdateErrorKind.loadFailed, message: 'Failed to load page.', count: 0);
  }
  pdfium_bindings.FPDF_ANNOTATION newAnnot = nullptr;
  pdfium_bindings.FPDF_ANNOTATION newStamp = nullptr;
  pdfium_bindings.FPDF_ANNOTATION reloaded = nullptr;
  final pendingBitmaps = <pdfium_bindings.FPDF_BITMAP>[];
  try {
    final initialCount = pdfium.FPDFPage_GetAnnotCount(page);
    if (params.index < 0 || params.index >= initialCount) {
      return (annotation: null, errorKind: _AnnotUpdateErrorKind.outOfRange, message: null, count: initialCount);
    }
    var oldCompanionIndex = -1;
    final oldAnnot = pdfium.FPDFPage_GetAnnot(page, params.index);
    if (oldAnnot == nullptr) {
      return (
        annotation: null,
        errorKind: _AnnotUpdateErrorKind.loadFailed,
        message: 'Failed to load annotation at index ${params.index}.',
        count: initialCount,
      );
    }
    try {
      if (_subtypeFromPdfium(pdfium.FPDFAnnot_GetSubtype(oldAnnot)) == PdfAnnotationSubtype.freeText) {
        final oldNm = _PdfPagePdfium._getAnnotField('NM', oldAnnot, arena);
        if (oldNm != null && oldNm.isNotEmpty) {
          oldCompanionIndex = _findCompanionStampIndex(page, oldNm, arena);
        }
      }
    } finally {
      pdfium.FPDFPage_CloseAnnot(oldAnnot);
    }

    // Create the replacement annotation before removing the old one so failures leave the page intact.
    final pdfiumSubtype = _subtypeToPdfium(params.annotation.subtype);
    newAnnot = pdfium.FPDFPage_CreateAnnot(page, pdfiumSubtype);
    if (newAnnot == nullptr) {
      return (
        annotation: null,
        errorKind: _AnnotUpdateErrorKind.loadFailed,
        message: 'Failed to create replacement ${params.annotation.subtype.name} annotation.',
        count: initialCount,
      );
    }
    _applyAnnotationProperties(newAnnot, params.annotation, params.bbLeft, params.bbBottom, arena, isUpdate: false);
    if (params.annotation case final PdfFreeTextAnnotation freeText) {
      var nm = freeText.name;
      if (nm == null || nm.isEmpty) {
        nm = _generateUniqueFreeTextNm(page, arena);
        _writeAnnotStringField(newAnnot, 'NM', nm, arena, clearIfNull: false);
      }
      newStamp = pdfium.FPDFPage_CreateAnnot(page, pdfium_bindings.FPDF_ANNOT_STAMP);
      if (newStamp != nullptr) {
        _populateFreeTextCompanionStamp(
          doc,
          page,
          newStamp,
          freeText,
          nm,
          params.bbLeft,
          params.bbBottom,
          arena,
          pendingBitmaps,
        );
      }
    }

    // Close handles to the newly created annotations before mutating /Annots indices.
    if (newStamp != nullptr) {
      pdfium.FPDFPage_CloseAnnot(newStamp);
      newStamp = nullptr;
    }
    pdfium.FPDFPage_CloseAnnot(newAnnot);
    newAnnot = nullptr;

    // Remove the old annotation (and its companion stamp, if any) in descending index order.
    var removedCount = 0;
    if (oldCompanionIndex >= 0 && oldCompanionIndex != params.index) {
      if (oldCompanionIndex > params.index) {
        if (pdfium.FPDFPage_RemoveAnnot(page, oldCompanionIndex) != 0) removedCount++;
        if (pdfium.FPDFPage_RemoveAnnot(page, params.index) != 0) removedCount++;
      } else {
        if (pdfium.FPDFPage_RemoveAnnot(page, params.index) != 0) removedCount++;
        if (pdfium.FPDFPage_RemoveAnnot(page, oldCompanionIndex) != 0) removedCount++;
      }
    } else {
      if (pdfium.FPDFPage_RemoveAnnot(page, params.index) != 0) removedCount++;
    }

    if (params.annotation is PdfFreeTextAnnotation || oldCompanionIndex >= 0) {
      _forceAnnotAppearances(page);
      pdfium.FPDFPage_GenerateContent(page);
    }

    final resultIndex = initialCount - removedCount;
    reloaded = pdfium.FPDFPage_GetAnnot(page, resultIndex);
    if (reloaded == nullptr) {
      return (
        annotation: null,
        errorKind: _AnnotUpdateErrorKind.loadFailed,
        message: 'Failed to reload replacement annotation at index $resultIndex.',
        count: initialCount,
      );
    }
    return (
      annotation: _readAnnotation(doc, page, reloaded, resultIndex, params.bbLeft, params.bbBottom, arena),
      errorKind: _AnnotUpdateErrorKind.none,
      message: null,
      count: initialCount,
    );
  } finally {
    for (final bmp in pendingBitmaps) {
      pdfium.FPDFBitmap_Destroy(bmp);
    }
    if (reloaded != nullptr) pdfium.FPDFPage_CloseAnnot(reloaded);
    if (newStamp != nullptr) pdfium.FPDFPage_CloseAnnot(newStamp);
    if (newAnnot != nullptr) pdfium.FPDFPage_CloseAnnot(newAnnot);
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
    var companionIndex = -1;
    final annot = pdfium.FPDFPage_GetAnnot(page, params.index);
    if (annot != nullptr) {
      try {
        if (_subtypeFromPdfium(pdfium.FPDFAnnot_GetSubtype(annot)) == PdfAnnotationSubtype.freeText) {
          final nm = _PdfPagePdfium._getAnnotField('NM', annot, arena);
          if (nm != null && nm.isNotEmpty) {
            companionIndex = _findCompanionStampIndex(page, nm, arena);
          }
        }
      } finally {
        pdfium.FPDFPage_CloseAnnot(annot);
      }
    }
    if (companionIndex >= 0 && companionIndex != params.index) {
      if (companionIndex > params.index) {
        pdfium.FPDFPage_RemoveAnnot(page, companionIndex);
        final ok = pdfium.FPDFPage_RemoveAnnot(page, params.index) != 0;
        pdfium.FPDFPage_GenerateContent(page);
        return ok;
      } else {
        final ok = pdfium.FPDFPage_RemoveAnnot(page, params.index) != 0;
        pdfium.FPDFPage_RemoveAnnot(page, companionIndex);
        pdfium.FPDFPage_GenerateContent(page);
        return ok;
      }
    }
    return pdfium.FPDFPage_RemoveAnnot(page, params.index) != 0;
  } finally {
    pdfium.FPDF_ClosePage(page);
  }
}
