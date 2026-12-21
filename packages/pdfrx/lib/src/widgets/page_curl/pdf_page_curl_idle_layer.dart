import 'package:flutter/widgets.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../pdf_viewer.dart';
import 'pdf_book_edge_painter.dart';
import 'pdf_page_curl_stage.dart';

/// Renders book-edge decoration and offstage adjacent page warmers when idle.
class PdfPageCurlIdleLayer extends StatelessWidget {
  const PdfPageCurlIdleLayer({
    super.key,
    required this.document,
    required this.currentPage,
    required this.pageCount,
    required this.showBookEdge,
    required this.isZoomed,
    required this.isDark,
    required this.pageRect,
    required this.warmSize,
    required this.keyForPage,
    this.darkMode,
  });

  final PdfDocument document;
  final int currentPage;
  final int pageCount;
  final bool showBookEdge;
  final bool isZoomed;
  final bool isDark;
  final Rect? pageRect;
  final Size warmSize;
  final GlobalKey Function(int pageNumber) keyForPage;
  final PdfDarkModeSettings? darkMode;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (showBookEdge &&
            !isZoomed &&
            pageRect != null &&
            pageRect!.width > 0 &&
            pageRect!.height > 0)
          Positioned.fromRect(
            rect: pageRect!,
            child: IgnorePointer(
              child: CustomPaint(
                painter: PdfBookEdgePainter(
                  hasPrevious: currentPage > 1,
                  hasNext: currentPage < pageCount,
                  isDark: isDark,
                ),
              ),
            ),
          ),
        Offstage(
          child: SizedBox.fromSize(
            size: warmSize,
            child: Stack(
              children: [
                for (final p in [
                  if (currentPage > 1) currentPage - 1,
                  currentPage,
                  if (currentPage < pageCount) currentPage + 1,
                ])
                  PdfCurlPageCard(
                    key: keyForPage(p),
                    document: document,
                    pageNumber: p,
                    darkMode: darkMode,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
