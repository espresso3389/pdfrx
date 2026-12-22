import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:test/test.dart';

bool _loadStandardFont(String? modulePath, {String fontName = 'Helvetica'}) {
  final pdfium = getPdfium(modulePath: modulePath);
  final doc = pdfium.FPDF_CreateNewDocument();
  final name = fontName.toNativeUtf8();
  try {
    final font = pdfium.FPDFText_LoadStandardFont(doc, name.cast<Char>());
    return font != nullptr;
  } finally {
    calloc.free(name);
    pdfium.FPDF_CloseDocument(doc);
  }
}

void main() {
  setUpAll(() async {
    await pdfrxInitialize();
  });

  test('suspendPdfiumWorkerDuringAction handles system font lookups without aborting VM (#928)', () async {
    final workerOk = await PdfrxEntryFunctions.instance.compute(
      (modulePath) => _loadStandardFont(modulePath),
      Pdfrx.pdfiumModulePath,
    );
    expect(workerOk, isTrue);

    final suspendedOk = await PdfrxEntryFunctions.instance.suspendPdfiumWorkerDuringAction(
      () => _loadStandardFont(Pdfrx.pdfiumModulePath),
    );
    expect(suspendedOk, isTrue);

    // Worker font mapping continues to work after the suspended action completes.
    final workerAfterOk = await PdfrxEntryFunctions.instance.compute(
      (modulePath) => _loadStandardFont(modulePath, fontName: 'Times-Roman'),
      Pdfrx.pdfiumModulePath,
    );
    expect(workerAfterOk, isTrue);
  });

  test('useNativeDocumentHandle handles system font lookups from caller isolate (#928)', () async {
    final doc = await PdfDocument.createNew(sourceName: 'suspend-font-handle-test.pdf');
    addTearDown(doc.dispose);

    final loaded = await doc.useNativeDocumentHandle((handle) {
      final pdfium = getPdfium(modulePath: Pdfrx.pdfiumModulePath);
      final name = 'Helvetica'.toNativeUtf8();
      try {
        final font = pdfium.FPDFText_LoadStandardFont(Pointer.fromAddress(handle), name.cast<Char>());
        return font != nullptr;
      } finally {
        calloc.free(name);
      }
    });
    expect(loaded, isTrue);
  });
}
