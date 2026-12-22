import 'package:material_ui/material_ui.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../pdf_viewer.dart';
import '../pdf_widgets.dart';
import 'pdf_book_edge_painter.dart';
import 'pdf_page_curl_clippers.dart';
import 'pdf_page_curl_geometry.dart';
import 'pdf_page_curl_painter.dart';

/// Renders the two-page curl stage with bleed-through and cast shadow.
class PdfPageCurlStage extends StatelessWidget {
  const PdfPageCurlStage({
    super.key,
    required this.document,
    required this.topPage,
    required this.bottomPage,
    required this.topKey,
    required this.bottomKey,
    required this.progress,
    required this.verticalBias,
    required this.isBottomCurl,
    required this.isDark,
    this.showBookEdge = false,
    this.hasPrevious = false,
    this.hasNext = false,
    this.darkMode,
    this.pageRect,
  });

  final PdfDocument document;
  final int topPage;
  final int bottomPage;
  final GlobalKey topKey;
  final GlobalKey bottomKey;
  final double progress;
  final double verticalBias;
  final bool isBottomCurl;
  final bool isDark;
  final bool showBookEdge;
  final bool hasPrevious;
  final bool hasNext;
  final PdfDarkModeSettings? darkMode;
  final Rect? pageRect;

  @override
  Widget build(BuildContext context) {
    final page = document.pages[topPage - 1];
    final stage = LayoutBuilder(
      builder: (context, cardConstraints) => Stack(
        fit: StackFit.expand,
        children: [
          PdfCurlPageCard(
            key: bottomKey,
            document: document,
            pageNumber: bottomPage,
            darkMode: darkMode,
          ),
          ClipPath(
            clipper: PdfPageCurlClipper(
              progress: progress,
              verticalBias: verticalBias,
              isBottomCurl: isBottomCurl,
            ),
            child: PdfCurlPageCard(
              key: topKey,
              document: document,
              pageNumber: topPage,
              darkMode: darkMode,
            ),
          ),
          IgnorePointer(
            child: CustomPaint(
              painter: PdfPageCurlOverlayPainter(
                progress: progress,
                verticalBias: verticalBias,
                isBottomCurl: isBottomCurl,
                isDark: isDark,
              ),
            ),
          ),
          IgnorePointer(
            child: ClipPath(
              clipper: PdfPageCurlFlapClipper(
                progress: progress,
                verticalBias: verticalBias,
                isBottomCurl: isBottomCurl,
              ),
              child: Transform(
                transform: computeCurlReflectionMatrix(
                  cardConstraints.biggest,
                  progress,
                  verticalBias,
                  isBottomCurl: isBottomCurl,
                ),
                child: Opacity(
                  opacity: 0.07,
                  child: PdfCurlPageCard(
                    document: document,
                    pageNumber: topPage,
                    maximumDpi: 120,
                    darkMode: darkMode,
                  ),
                ),
              ),
            ),
          ),
          if (showBookEdge)
            IgnorePointer(
              child: CustomPaint(
                painter: PdfBookEdgePainter(
                  hasPrevious: hasPrevious,
                  hasNext: hasNext,
                  isDark: isDark,
                ),
              ),
            ),
        ],
      ),
    );

    if (pageRect != null && pageRect!.width > 0 && pageRect!.height > 0) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final snappedRect = Rect.fromLTRB(
        (pageRect!.left * dpr).roundToDouble() / dpr,
        (pageRect!.top * dpr).roundToDouble() / dpr,
        (pageRect!.right * dpr).roundToDouble() / dpr,
        (pageRect!.bottom * dpr).roundToDouble() / dpr,
      );
      return Stack(
        children: [
          Positioned.fromRect(rect: snappedRect, child: stage),
        ],
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: AspectRatio(
          aspectRatio: page.width / page.height,
          child: stage,
        ),
      ),
    );
  }
}

/// Paper-backed single page card used during curl animations and pre-warming.
class PdfCurlPageCard extends StatelessWidget {
  const PdfCurlPageCard({
    super.key,
    required this.document,
    required this.pageNumber,
    this.maximumDpi = double.infinity,
    this.darkMode,
  });

  final PdfDocument document;
  final int pageNumber;
  final double maximumDpi;
  final PdfDarkModeSettings? darkMode;

  @override
  Widget build(BuildContext context) {
    final paperColor = darkMode != null
        ? Color((darkMode!.toneCurve ?? PdfDarkModeToneCurve.invertedLightness)
            .paperColor)
        : Colors.white;
    return ColoredBox(
      color: paperColor,
      child: PdfPageView(
        document: document,
        pageNumber: pageNumber,
        maximumDpi: maximumDpi,
        darkMode: darkMode,
        renderScale: maximumDpi.isFinite ? 1.0 : 2.0,
      ),
    );
  }
}
