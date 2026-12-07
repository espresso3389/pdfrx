part of 'pdfrx_pdfium.dart';

PdfPageStructTree? _extractPageStructure(
  Arena arena,
  ({int document, int pageNumber, PdfStructDetail detail, double left, double bottom}) params,
) {
  final page = _loadPageForFontReport(
    pdfium_bindings.FPDF_DOCUMENT.fromAddress(params.document),
    params.pageNumber - 1,
  );
  if (page == nullptr) throw const PdfException('Could not load page structure');
  try {
    final tree = pdfium.FPDF_StructTree_GetForPage(page);
    if (tree == nullptr) return null;
    try {
      final active = <int>{};
      Map<String, Object?> element(pdfium_bindings.FPDF_STRUCTELEMENT elementHandle) {
        if (active.length >= 256 || !active.add(elementHandle.address)) {
          throw const PdfException('Invalid or excessively deep structure tree');
        }
        String? read(int Function(pdfium_bindings.FPDF_STRUCTELEMENT, Pointer<Void>, int) getter) {
          final size = getter(elementHandle, nullptr, 0);
          if (size < 2) return null;
          final buffer = calloc<Uint16>((size + 1) ~/ 2);
          try {
            if (getter(elementHandle, buffer.cast(), size) != size) {
              throw const PdfException('Could not read structure metadata');
            }
            return String.fromCharCodes(buffer.asTypedList(size ~/ 2 - 1));
          } finally {
            calloc.free(buffer);
          }
        }

        final children = <Object>[];
        final count = pdfium.FPDF_StructElement_CountChildren(elementHandle);
        if (count < 0) throw const PdfException('Could not enumerate structure children');
        for (var i = 0; i < count; i++) {
          final child = pdfium.FPDF_StructElement_GetChildAtIndex(elementHandle, i);
          children.add(
            child == nullptr ? pdfium.FPDF_StructElement_GetChildMarkedContentID(elementHandle, i) : element(child),
          );
        }
        active.remove(elementHandle.address);
        return {
          'type': read(pdfium.FPDF_StructElement_GetType) ?? '',
          'actualText': read(pdfium.FPDF_StructElement_GetActualText),
          'altText': read(pdfium.FPDF_StructElement_GetAltText),
          'language': read(pdfium.FPDF_StructElement_GetLang),
          'children': children,
        };
      }

      final roots = <Map<String, Object?>>[];
      final count = pdfium.FPDF_StructTree_CountChildren(tree);
      if (count < 0) throw const PdfException('Could not enumerate structure roots');
      for (var i = 0; i < count; i++) {
        final root = pdfium.FPDF_StructTree_GetChildAtIndex(tree, i);
        if (root != nullptr) roots.add(element(root));
      }
      final objects = <List<int>>[], chars = <List<Object?>>[];
      if (params.detail != PdfStructDetail.hierarchy && roots.isNotEmpty) {
        final indices = <int, int>{};
        void visit(pdfium_bindings.FPDF_PAGEOBJECT object, int parent, int depth) {
          if (object == nullptr || depth > 256 || indices.containsKey(object.address)) {
            throw const PdfException('Could not identify a unique page object occurrence');
          }
          final index = objects.length;
          indices[object.address] = index;
          objects.add([parent, pdfium.FPDFPageObj_GetMarkedContentID(object)]);
          if (pdfium.FPDFPageObj_GetType(object) == pdfium_bindings.FPDF_PAGEOBJ_FORM) {
            final count = pdfium.FPDFFormObj_CountObjects(object);
            if (count < 0) throw const PdfException('Could not enumerate Form objects');
            for (var i = 0; i < count; i++) {
              visit(pdfium.FPDFFormObj_GetObject(object, i), index, depth + 1);
            }
          }
        }

        final count = pdfium.FPDFPage_CountObjects(page);
        if (count < 0) throw const PdfException('Could not enumerate page objects');
        for (var i = 0; i < count; i++) {
          visit(pdfium.FPDFPage_GetObject(page, i), -1, 0);
        }
        final textPage = pdfium.FPDFText_LoadPage(page);
        if (textPage == nullptr) throw const PdfException('Could not load page text');
        try {
          final box = arena<Double>(4);
          final length = pdfium.FPDFText_CountChars(textPage);
          if (length < 0) throw const PdfException('Could not read page text');
          for (var i = 0; i < length; i++) {
            final obj = pdfium.FPDFText_GetTextObject(textPage, i);
            final index = obj == nullptr ? -1 : indices[obj.address];
            if (index == null) throw const PdfException('Unrecognized text object');
            final hasBox =
                params.detail == PdfStructDetail.textAndRects &&
                pdfium.FPDFText_GetCharBox(textPage, i, box, box + 2, box + 3, box + 1) != 0;
            chars.add([
              index,
              pdfium.FPDFText_GetUnicode(textPage, i),
              pdfium.FPDFText_IsGenerated(textPage, i) == 1,
              hasBox ? box.asTypedList(4).toList() : null,
            ]);
          }
        } finally {
          pdfium.FPDFText_ClosePage(textPage);
        }
      }
      return resolvePdfiumStructure(
        {'roots': roots, 'objects': objects, 'chars': chars},
        params.detail,
        params.pageNumber,
        params.left,
        params.bottom,
      );
    } finally {
      pdfium.FPDF_StructTree_Close(tree);
    }
  } finally {
    pdfium.FPDF_ClosePage(page);
  }
}
