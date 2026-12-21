import 'package:flutter/widgets.dart';

import 'pdf_page_curl_geometry.dart';

/// Clips the curling top page to the unfolded region.
class PdfPageCurlClipper extends CustomClipper<Path> {
  const PdfPageCurlClipper({
    required this.progress,
    required this.verticalBias,
    required this.isBottomCurl,
  });

  final double progress;
  final double verticalBias;
  final bool isBottomCurl;

  @override
  Path getClip(Size size) => computeCurlGeometry(
        size,
        progress,
        verticalBias,
        isBottomCurl: isBottomCurl,
      ).buildUnfoldedPath(size);

  @override
  bool shouldReclip(covariant PdfPageCurlClipper oldClipper) =>
      oldClipper.progress != progress ||
      oldClipper.verticalBias != verticalBias ||
      oldClipper.isBottomCurl != isBottomCurl;
}

/// Clips the curled-back paper flap for the mirrored bleed-through layer.
class PdfPageCurlFlapClipper extends CustomClipper<Path> {
  const PdfPageCurlFlapClipper({
    required this.progress,
    required this.verticalBias,
    required this.isBottomCurl,
  });

  final double progress;
  final double verticalBias;
  final bool isBottomCurl;

  @override
  Path getClip(Size size) => computeCurlGeometry(
        size,
        progress,
        verticalBias,
        isBottomCurl: isBottomCurl,
      ).buildFlapPath();

  @override
  bool shouldReclip(covariant PdfPageCurlFlapClipper oldClipper) =>
      oldClipper.progress != progress ||
      oldClipper.verticalBias != verticalBias ||
      oldClipper.isBottomCurl != isBottomCurl;
}
