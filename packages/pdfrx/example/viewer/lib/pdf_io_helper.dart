import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

/// Result of a PDF save operation.
class SavePdfResult {
  const SavePdfResult({required this.saved, this.location});
  final bool saved;
  final String? location;
}

/// Saves [bytes] as a PDF file using `file_selector`.
///
/// On Web this triggers a browser download; on desktop platforms it opens a
/// native Save dialog. Returns `SavePdfResult(saved: false)` if cancelled.
Future<SavePdfResult> savePdfBytes(Uint8List bytes, {required String suggestedName}) async {
  final fileName = suggestedName.toLowerCase().endsWith('.pdf') ? suggestedName : '$suggestedName.pdf';

  if (kIsWeb) {
    final xFile = fs.XFile.fromData(bytes, mimeType: 'application/pdf', name: fileName);
    await xFile.saveTo(fileName);
    return SavePdfResult(saved: true, location: fileName);
  }

  final saveLocation = await fs.getSaveLocation(
    suggestedName: fileName,
    acceptedTypeGroups: const [
      fs.XTypeGroup(
        label: 'PDF document',
        extensions: ['pdf'],
        mimeTypes: ['application/pdf'],
        uniformTypeIdentifiers: ['com.adobe.pdf'],
      ),
    ],
  );
  if (saveLocation == null) {
    return const SavePdfResult(saved: false);
  }

  final xFile = fs.XFile.fromData(bytes, mimeType: 'application/pdf', name: fileName);
  await xFile.saveTo(saveLocation.path);
  return SavePdfResult(saved: true, location: saveLocation.path);
}

/// Creates a single-page [PdfDocument] from raw JPEG bytes, scaled to fit
/// within an A4 page (595 x 842 pt) while preserving aspect ratio.
Future<PdfDocument> createPdfDocumentFromJpeg(
  Uint8List jpegBytes, {
  required String sourceName,
  double fitWidth = 595,
  double fitHeight = 842,
}) async {
  final codec = await ui.instantiateImageCodec(jpegBytes);
  final frame = await codec.getNextFrame();
  final imgWidth = frame.image.width.toDouble();
  final imgHeight = frame.image.height.toDouble();
  frame.image.dispose();
  codec.dispose();

  final double pageWidth;
  final double pageHeight;
  final aspectRatio = imgWidth / imgHeight;
  if (imgWidth <= fitWidth && imgHeight <= fitHeight) {
    pageWidth = imgWidth;
    pageHeight = imgHeight;
  } else if (aspectRatio >= fitWidth / fitHeight) {
    pageWidth = fitWidth;
    pageHeight = fitWidth / aspectRatio;
  } else {
    pageHeight = fitHeight;
    pageWidth = fitHeight * aspectRatio;
  }

  return PdfDocument.createFromJpegData(jpegBytes, width: pageWidth, height: pageHeight, sourceName: sourceName);
}
